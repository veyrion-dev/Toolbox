package com.ahmed.toolbox

import android.Manifest
import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.graphics.SurfaceTexture
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.media.MediaMuxer
import android.media.MediaPlayer
import android.media.MediaRecorder
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.net.Uri
import android.opengl.EGL14
import android.opengl.EGLConfig
import android.opengl.EGLContext
import android.opengl.EGLDisplay
import android.opengl.EGLExt
import android.opengl.EGLSurface
import android.opengl.GLES11Ext
import android.opengl.GLES20
import android.os.Build
import android.os.IBinder
import android.provider.MediaStore
import android.util.DisplayMetrics
import android.view.Surface
import androidx.activity.ComponentActivity
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import java.util.concurrent.Executors
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Native media engine for Toolbox, channel "toolbox/media".
 *
 * Integration (parent must do; this file intentionally does not edit
 * MainActivity/AndroidManifest):
 *  - In MainActivity.configureFlutterEngine: MediaPlugin.register(this, flutterEngine.dartExecutor.binaryMessenger)
 *  - Manifest permissions + ScreenRecordService declaration: see report.
 *
 * Methods: probe, decodeAudio, encodeAac, transcodeVideo, remux,
 * extractFrames, play, stopPlay, capturePhoto, captureVideo,
 * startVoiceRecord, stopVoiceRecord, startScreenRecord, stopScreenRecord.
 * Heavy codec work runs on a single background thread; results are
 * delivered on the UI thread. Failures return PlatformException-style
 * errors with honest messages (never fake success).
 */
object MediaPlugin {
    private var activity: Activity? = null
    private val executor = Executors.newSingleThreadExecutor()

    private var permissionLauncher: ActivityResultLauncher<Array<String>>? = null
    private var pendingPermission: ((Boolean) -> Unit)? = null
    private var captureLauncher: ActivityResultLauncher<Intent>? = null
    private var pendingCapture: MethodChannel.Result? = null
    private var pendingCaptureFile: File? = null
    private var projectionLauncher: ActivityResultLauncher<Intent>? = null
    private var pendingScreenStart: MethodChannel.Result? = null
    private var pendingScreenStop: MethodChannel.Result? = null
    private var screenWithMic = false

    private var player: MediaPlayer? = null
    private var voiceRecorder: MediaRecorder? = null
    private var voiceFile: File? = null
    private var wavRecordThread: Thread? = null
    @Volatile private var wavRecording = false

    fun register(activity: Activity, messenger: BinaryMessenger) {
        this.activity = activity
        val component = activity as? ComponentActivity
        if (component != null) {
            try {
                permissionLauncher = component.registerForActivityResult(
                    ActivityResultContracts.RequestMultiplePermissions()
                ) { grants ->
                    val cb = pendingPermission
                    pendingPermission = null
                    cb?.invoke(grants.values.all { it })
                }
                captureLauncher = component.registerForActivityResult(
                    ActivityResultContracts.StartActivityForResult()
                ) { res ->
                    val result = pendingCapture
                    val file = pendingCaptureFile
                    pendingCapture = null
                    pendingCaptureFile = null
                    if (res.resultCode == Activity.RESULT_OK &&
                        file != null && file.exists() && file.length() > 0
                    ) {
                        result?.success(mapOf("path" to file.absolutePath))
                    } else {
                        // Cancelled or empty: no path -> Dart shows "cancelled".
                        result?.success(emptyMap<String, Any>())
                    }
                }
                projectionLauncher = component.registerForActivityResult(
                    ActivityResultContracts.StartActivityForResult()
                ) { res ->
                    val result = pendingScreenStart
                    if (res.resultCode != Activity.RESULT_OK || res.data == null) {
                        pendingScreenStart = null
                        result?.error(
                            "screen-denied",
                            "Screen recording permission was denied",
                            null
                        )
                        return@registerForActivityResult
                    }
                    val out = File(mediaDir(activity), "screen-${System.currentTimeMillis()}.mp4")
                    ScreenRecordService.listener = { event, path, error ->
                        activity.runOnUiThread {
                            when (event) {
                                "started" -> {
                                    pendingScreenStart = null
                                    result?.success(mapOf("started" to true))
                                }
                                "stopped" -> {
                                    val stop = pendingScreenStop
                                    pendingScreenStop = null
                                    if (path != null) {
                                        stop?.success(mapOf("path" to path))
                                    } else {
                                        stop?.error(
                                            "screen-failed",
                                            error ?: "Screen recording failed",
                                            null
                                        )
                                    }
                                }
                                "error" -> {
                                    val r = pendingScreenStart ?: pendingScreenStop
                                    pendingScreenStart = null
                                    pendingScreenStop = null
                                    r?.error(
                                        "screen-failed",
                                        error ?: "Screen recording failed",
                                        null
                                    )
                                }
                            }
                        }
                    }
                    val svc = Intent(activity, ScreenRecordService::class.java).apply {
                        action = ScreenRecordService.ACTION_START
                        putExtra(ScreenRecordService.EXTRA_RESULT_CODE, res.resultCode)
                        putExtra(ScreenRecordService.EXTRA_DATA, res.data)
                        putExtra(ScreenRecordService.EXTRA_WITH_MIC, screenWithMic)
                        putExtra(ScreenRecordService.EXTRA_OUT, out.absolutePath)
                    }
                    try {
                        ContextCompat.startForegroundService(activity, svc)
                    } catch (e: Exception) {
                        pendingScreenStart = null
                        result?.error("screen-failed", e.message, null)
                    }
                }
            } catch (e: Exception) {
                // Registered too late in lifecycle: capture/screen methods
                // will report this honestly instead of crashing.
                permissionLauncher = null
                captureLauncher = null
                projectionLauncher = null
            }
        }
        MethodChannel(messenger, "toolbox/media").setMethodCallHandler { call, result ->
            handle(call, result)
        }
    }

    private fun mediaDir(context: Context): File {
        val d = File(context.cacheDir, "toolbox_media")
        if (!d.exists()) d.mkdirs()
        return d
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        val act = activity
        if (act == null) {
            result.error("no-activity", "Activity not available", null)
            return
        }
        when (call.method) {
            "probe", "decodeAudio", "encodeAac", "transcodeVideo", "remux",
            "extractFrames" -> runBackground(act, result) { doCodec(call) }
            "play" -> {
                try {
                    val path = call.argument<String>("path")
                        ?: throw IllegalArgumentException("path missing")
                    val loop = call.argument<Boolean>("loop") ?: false
                    player?.release()
                    player = MediaPlayer().apply {
                        setAudioAttributes(
                            AudioAttributes.Builder()
                                .setUsage(AudioAttributes.USAGE_MEDIA)
                                .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                                .build()
                        )
                        setDataSource(path)
                        isLooping = loop
                        prepare()
                        start()
                    }
                    result.success(mapOf("playing" to true))
                } catch (e: Exception) {
                    result.error("play-failed", e.message, null)
                }
            }
            "stopPlay" -> {
                try {
                    player?.stop()
                } catch (_: Exception) {
                }
                player?.release()
                player = null
                result.success(mapOf("stopped" to true))
            }
            "capturePhoto" -> capture(act, result, video = false)
            "captureVideo" -> capture(act, result, video = true)
            "startVoiceRecord" -> startVoice(act, call, result)
            "stopVoiceRecord" -> stopVoice(result)
            "startScreenRecord" -> startScreen(act, call, result)
            "stopScreenRecord" -> {
                if (!ScreenRecordService.isRecording) {
                    result.error("not-recording", "Screen recording is not running", null)
                } else {
                    pendingScreenStop = result
                    val svc = Intent(act, ScreenRecordService::class.java).apply {
                        action = ScreenRecordService.ACTION_STOP
                    }
                    act.startService(svc)
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun runBackground(
        act: Activity,
        result: MethodChannel.Result,
        work: () -> Map<String, Any?>
    ) {
        executor.execute {
            try {
                val out = work()
                act.runOnUiThread { result.success(out) }
            } catch (e: Exception) {
                act.runOnUiThread {
                    result.error("media-failed", e.message ?: e.javaClass.simpleName, null)
                }
            } catch (e: OutOfMemoryError) {
                act.runOnUiThread {
                    result.error(
                        "media-failed",
                        "Out of memory: file too large for on-device processing",
                        null
                    )
                }
            }
        }
    }

    private fun ensurePermissions(
        act: Activity,
        perms: Array<String>,
        result: MethodChannel.Result,
        onGranted: () -> Unit
    ) {
        val missing = perms.filter {
            ContextCompat.checkSelfPermission(act, it) != PackageManager.PERMISSION_GRANTED
        }
        if (missing.isEmpty()) {
            onGranted()
            return
        }
        val launcher = permissionLauncher
        if (launcher == null) {
            result.error(
                "permission-unavailable",
                "Permission request unavailable (plugin registered too late?)",
                null
            )
            return
        }
        pendingPermission = { granted ->
            if (granted) {
                onGranted()
            } else {
                result.error("permission-denied", "Permission denied: ${missing.joinToString()}", null)
            }
        }
        launcher.launch(missing.toTypedArray())
    }

    private fun capture(act: Activity, result: MethodChannel.Result, video: Boolean) {
        val launcher = captureLauncher
        if (launcher == null) {
            result.error(
                "capture-unavailable",
                "Camera capture unavailable (plugin registered too late?)",
                null
            )
            return
        }
        try {
            val ext = if (video) "mp4" else "jpg"
            val file = File(mediaDir(act), "capture-${System.currentTimeMillis()}.$ext")
            val uri: Uri = FileProvider.getUriForFile(
                act, "${act.packageName}.fileprovider", file
            )
            val intent = Intent(
                if (video) MediaStore.ACTION_VIDEO_CAPTURE
                else MediaStore.ACTION_IMAGE_CAPTURE
            ).apply {
                putExtra(MediaStore.EXTRA_OUTPUT, uri)
                // Grant the camera app access to the output Uri via ClipData
                // (intent flags alone do not cover extras).
                clipData = ClipData.newUri(act.contentResolver, "capture", uri)
                addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                if (video) putExtra(MediaStore.EXTRA_VIDEO_QUALITY, 1)
            }
            pendingCapture = result
            pendingCaptureFile = file
            launcher.launch(intent)
        } catch (e: Exception) {
            pendingCapture = null
            pendingCaptureFile = null
            result.error(
                "capture-failed",
                e.message ?: "No camera app available on this device",
                null
            )
        }
    }

    private fun startVoice(act: Activity, call: MethodCall, result: MethodChannel.Result) {
        if (voiceRecorder != null || wavRecording) {
            result.error("already-recording", "Voice recording already running", null)
            return
        }
        ensurePermissions(act, arrayOf(Manifest.permission.RECORD_AUDIO), result) {
            try {
                val format = call.argument<String>("format") ?: "m4a"
                if (format == "wav") {
                    startWavRecord(act)
                } else {
                    val file = File(mediaDir(act), "voice-${System.currentTimeMillis()}.m4a")
                    @Suppress("DEPRECATION")
                    val rec = if (Build.VERSION.SDK_INT >= 31) {
                        MediaRecorder(act)
                    } else {
                        MediaRecorder()
                    }
                    rec.setAudioSource(MediaRecorder.AudioSource.MIC)
                    rec.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
                    rec.setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
                    rec.setAudioSamplingRate(44100)
                    rec.setAudioEncodingBitRate(128000)
                    rec.setOutputFile(file.absolutePath)
                    rec.prepare()
                    rec.start()
                    voiceRecorder = rec
                    voiceFile = file
                }
                result.success(mapOf("started" to true))
            } catch (e: Exception) {
                result.error("record-failed", e.message, null)
            }
        }
    }

    private fun startWavRecord(act: Activity) {
        val rate = 44100
        val minBuf = AudioRecord.getMinBufferSize(
            rate, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT
        )
        if (minBuf <= 0) throw IllegalStateException("Microphone not available")
        @Suppress("MissingPermission")
        val recorder = AudioRecord(
            android.media.MediaRecorder.AudioSource.MIC,
            rate,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT,
            max(minBuf, rate)
        )
        if (recorder.state != AudioRecord.STATE_INITIALIZED) {
            recorder.release()
            throw IllegalStateException("Microphone could not be initialized")
        }
        val file = File(mediaDir(act), "voice-${System.currentTimeMillis()}.wav")
        voiceFile = file
        wavRecording = true
        wavRecordThread = Thread {
            val out = FileOutputStream(file)
            out.write(wavHeader(rate, 1, 0))
            var dataBytes = 0L
            val buffer = ByteArray(8192)
            recorder.startRecording()
            while (wavRecording) {
                val read = recorder.read(buffer, 0, buffer.size)
                if (read > 0) {
                    out.write(buffer, 0, read)
                    dataBytes += read
                }
            }
            recorder.stop()
            recorder.release()
            out.flush()
            out.close()
            patchWavHeader(file, rate, 1, dataBytes)
        }.apply { start() }
    }

    private fun stopVoice(result: MethodChannel.Result) {
        try {
            if (wavRecording) {
                wavRecording = false
                wavRecordThread?.join(3000)
                wavRecordThread = null
            } else if (voiceRecorder != null) {
                try {
                    voiceRecorder?.stop()
                } catch (e: Exception) {
                    // Too-short recording: file may be invalid.
                    voiceRecorder?.release()
                    voiceRecorder = null
                    result.error("record-failed", "Recording too short", null)
                    return
                }
                voiceRecorder?.release()
                voiceRecorder = null
            } else {
                result.error("not-recording", "Voice recording is not running", null)
                return
            }
            val file = voiceFile
            voiceFile = null
            if (file == null || !file.exists() || file.length() == 0L) {
                result.error("record-failed", "Recording produced no file", null)
            } else {
                result.success(mapOf("path" to file.absolutePath))
            }
        } catch (e: Exception) {
            result.error("record-failed", e.message, null)
        }
    }

    private fun startScreen(act: Activity, call: MethodCall, result: MethodChannel.Result) {
        if (ScreenRecordService.isRecording) {
            result.error("already-recording", "Screen recording already running", null)
            return
        }
        val launcher = projectionLauncher
        if (launcher == null) {
            result.error(
                "screen-unavailable",
                "Screen recording unavailable (plugin registered too late?)",
                null
            )
            return
        }
        screenWithMic = call.argument<Boolean>("withMic") ?: false
        val perms = mutableListOf<String>()
        if (screenWithMic) perms.add(Manifest.permission.RECORD_AUDIO)
        if (Build.VERSION.SDK_INT >= 33) perms.add(Manifest.permission.POST_NOTIFICATIONS)
        val launch = {
            val manager =
                act.getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
            pendingScreenStart = result
            try {
                launcher.launch(manager.createScreenCaptureIntent())
            } catch (e: Exception) {
                pendingScreenStart = null
                result.error("screen-failed", e.message, null)
            }
        }
        if (perms.isEmpty()) {
            launch()
        } else {
            // Notification permission is optional: proceed even if denied,
            // unless the microphone was requested and denied.
            ensurePermissions(act, perms.toTypedArray(), result) { launch() }
        }
    }

    // ------------------------------------------------------------------
    // Codec dispatch (background thread)
    // ------------------------------------------------------------------
    private fun doCodec(call: MethodCall): Map<String, Any?> {
        fun str(name: String): String =
            call.argument<String>(name) ?: throw IllegalArgumentException("$name missing")
        fun int(name: String, def: Int = 0): Int = call.argument<Int>(name) ?: def
        fun dbl(name: String, def: Double = 0.0): Double =
            (call.argument<Number>(name)?.toDouble()) ?: def
        fun bool(name: String, def: Boolean = false): Boolean =
            call.argument<Boolean>(name) ?: def
        return when (call.method) {
            "probe" -> probe(str("path"))
            "decodeAudio" -> decodeAudio(str("path"), str("outPath"))
            "encodeAac" -> encodeAac(str("path"), str("outPath"), int("bitrate", 192000))
            "remux" -> remux(
                str("path"), str("outPath"), bool("includeAudio", true),
                int("startMs").toLong(), int("endMs").toLong()
            )
            "extractFrames" -> extractFrames(
                str("path"), str("outDir"), int("count", 8),
                int("startMs").toLong(), int("endMs").toLong(), int("maxWidth", 1280)
            )
            "transcodeVideo" -> transcodeVideo(
                path = str("path"),
                outPath = str("outPath"),
                outW = int("width"),
                outH = int("height"),
                bitrate = int("bitrate"),
                startMs = int("startMs").toLong(),
                endMs = int("endMs").toLong(),
                cropRatio = dbl("cropRatio"),
                rotate = int("rotate"),
                flipH = bool("flipH"),
                flipV = bool("flipV"),
                speed = dbl("speed", 1.0),
                mute = bool("mute"),
                format = call.argument<String>("format") ?: "mp4"
            )
            else -> throw IllegalArgumentException("Unknown method ${call.method}")
        }
    }

    // ------------------------------------------------------------------
    // Probe / metadata
    // ------------------------------------------------------------------
    private fun probe(path: String): Map<String, Any?> {
        val out = mutableMapOf<String, Any?>()
        val retriever = MediaMetadataRetriever()
        val extractor = MediaExtractor()
        try {
            retriever.setDataSource(path)
            fun meta(key: Int): String? = retriever.extractMetadata(key)
            out["durationMs"] =
                meta(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0L
            out["rotation"] =
                meta(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)?.toIntOrNull() ?: 0
            out["bitrate"] =
                meta(MediaMetadataRetriever.METADATA_KEY_BITRATE)?.toLongOrNull()
            out["title"] = meta(MediaMetadataRetriever.METADATA_KEY_TITLE)
            out["artist"] = meta(MediaMetadataRetriever.METADATA_KEY_ARTIST)
            out["album"] = meta(MediaMetadataRetriever.METADATA_KEY_ALBUM)
            out["date"] = meta(MediaMetadataRetriever.METADATA_KEY_DATE)
            out["location"] = meta(MediaMetadataRetriever.METADATA_KEY_LOCATION)
            out["mime"] = meta(MediaMetadataRetriever.METADATA_KEY_MIMETYPE)

            extractor.setDataSource(path)
            var hasVideo = false
            var hasAudio = false
            for (i in 0 until extractor.trackCount) {
                val f = extractor.getTrackFormat(i)
                val mime = f.getString(MediaFormat.KEY_MIME) ?: continue
                if (mime.startsWith("video/") && !hasVideo) {
                    hasVideo = true
                    out["videoMime"] = mime
                    // Coded dimensions (rotation reported separately).
                    out["width"] = if (f.containsKey(MediaFormat.KEY_WIDTH)) {
                        f.getInteger(MediaFormat.KEY_WIDTH)
                    } else {
                        meta(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)?.toIntOrNull() ?: 0
                    }
                    out["height"] = if (f.containsKey(MediaFormat.KEY_HEIGHT)) {
                        f.getInteger(MediaFormat.KEY_HEIGHT)
                    } else {
                        meta(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)?.toIntOrNull() ?: 0
                    }
                    if (f.containsKey(MediaFormat.KEY_FRAME_RATE)) {
                        out["frameRate"] = f.getInteger(MediaFormat.KEY_FRAME_RATE)
                    }
                } else if (mime.startsWith("audio/") && !hasAudio) {
                    hasAudio = true
                    out["audioMime"] = mime
                    if (f.containsKey(MediaFormat.KEY_SAMPLE_RATE)) {
                        out["sampleRate"] = f.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                    }
                    if (f.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) {
                        out["channels"] = f.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                    }
                }
            }
            out["hasVideo"] = hasVideo
            out["hasAudio"] = hasAudio
            if (!out.containsKey("width")) {
                out["width"] =
                    meta(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)?.toIntOrNull() ?: 0
                out["height"] =
                    meta(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)?.toIntOrNull() ?: 0
            }
        } finally {
            try {
                retriever.release()
            } catch (_: Exception) {
            }
            extractor.release()
        }
        return out
    }

    private fun findTrack(extractor: MediaExtractor, prefix: String): Int {
        for (i in 0 until extractor.trackCount) {
            val mime = extractor.getTrackFormat(i).getString(MediaFormat.KEY_MIME) ?: continue
            if (mime.startsWith(prefix)) return i
        }
        return -1
    }

    private fun rotationOf(path: String): Int {
        val r = MediaMetadataRetriever()
        return try {
            r.setDataSource(path)
            r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)
                ?.toIntOrNull() ?: 0
        } catch (_: Exception) {
            0
        } finally {
            try {
                r.release()
            } catch (_: Exception) {
            }
        }
    }

    // ------------------------------------------------------------------
    // WAV helpers
    // ------------------------------------------------------------------
    private fun wavHeader(rate: Int, channels: Int, dataBytes: Long): ByteArray {
        val b = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN)
        b.put("RIFF".toByteArray(Charsets.US_ASCII))
        b.putInt((36 + dataBytes).toInt())
        b.put("WAVE".toByteArray(Charsets.US_ASCII))
        b.put("fmt ".toByteArray(Charsets.US_ASCII))
        b.putInt(16)
        b.putShort(1)
        b.putShort(channels.toShort())
        b.putInt(rate)
        b.putInt(rate * channels * 2)
        b.putShort((channels * 2).toShort())
        b.putShort(16)
        b.put("data".toByteArray(Charsets.US_ASCII))
        b.putInt(dataBytes.toInt())
        return b.array()
    }

    private fun patchWavHeader(file: File, rate: Int, channels: Int, dataBytes: Long) {
        RandomAccessFile(file, "rw").use { raf ->
            raf.seek(0)
            raf.write(wavHeader(rate, channels, dataBytes))
        }
    }

    /** Decoded PCM16 audio held in memory. */
    private class Pcm(val rate: Int, val channels: Int, val data: ByteArray)

    /**
     * Decode the first audio track to PCM16. Optionally limited to
     * [startMs, endMs] (0 = to the end). Used by decodeAudio and by the
     * video transcoder's audio path.
     */
    private fun decodeAudioToPcm(path: String, startMs: Long = 0, endMs: Long = 0): Pcm {
        val extractor = MediaExtractor()
        var decoder: MediaCodec? = null
        try {
            extractor.setDataSource(path)
            val track = findTrack(extractor, "audio/")
            if (track < 0) throw IllegalStateException("No audio track in this file")
            extractor.selectTrack(track)
            val format = extractor.getTrackFormat(track)
            val mime = format.getString(MediaFormat.KEY_MIME)
                ?: throw IllegalStateException("Unknown audio codec")
            if (startMs > 0) {
                extractor.seekTo(startMs * 1000, MediaExtractor.SEEK_TO_CLOSEST_SYNC)
            }
            val dec = MediaCodec.createDecoderByType(mime)
            decoder = dec
            dec.configure(format, null, null, 0)
            dec.start()
            var rate = if (format.containsKey(MediaFormat.KEY_SAMPLE_RATE)) {
                format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            } else {
                44100
            }
            var channels = if (format.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) {
                format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            } else {
                2
            }
            var pcmEncoding = AudioFormat.ENCODING_PCM_16BIT
            val out = ByteArrayOutputStream()
            var firstPtsUs = -1L
            val info = MediaCodec.BufferInfo()
            var inputDone = false
            var outputDone = false
            while (!outputDone) {
                if (!inputDone) {
                    val inIndex = dec.dequeueInputBuffer(10_000)
                    if (inIndex >= 0) {
                        val buf = dec.getInputBuffer(inIndex)
                        val size = if (buf == null) -1 else extractor.readSampleData(buf, 0)
                        val pts = extractor.sampleTime
                        if (size < 0 || (endMs > 0 && pts > endMs * 1000)) {
                            dec.queueInputBuffer(
                                inIndex, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM
                            )
                            inputDone = true
                        } else {
                            dec.queueInputBuffer(inIndex, 0, size, max(0L, pts), 0)
                            extractor.advance()
                        }
                    }
                }
                val outIndex = dec.dequeueOutputBuffer(info, 10_000)
                when {
                    outIndex == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        val f = dec.outputFormat
                        if (f.containsKey(MediaFormat.KEY_SAMPLE_RATE)) {
                            rate = f.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                        }
                        if (f.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) {
                            channels = f.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                        }
                        if (f.containsKey(MediaFormat.KEY_PCM_ENCODING)) {
                            pcmEncoding = f.getInteger(MediaFormat.KEY_PCM_ENCODING)
                        }
                    }
                    outIndex >= 0 -> {
                        val buf = dec.getOutputBuffer(outIndex)
                        if (buf != null && info.size > 0) {
                            if (firstPtsUs < 0) firstPtsUs = info.presentationTimeUs
                            buf.position(info.offset)
                            buf.limit(info.offset + info.size)
                            if (pcmEncoding == AudioFormat.ENCODING_PCM_FLOAT) {
                                val floats = buf.order(ByteOrder.LITTLE_ENDIAN).asFloatBuffer()
                                val bb = ByteBuffer.allocate(floats.remaining() * 2)
                                    .order(ByteOrder.LITTLE_ENDIAN)
                                while (floats.hasRemaining()) {
                                    val v = floats.get().coerceIn(-1f, 1f)
                                    bb.putShort((v * 32767).roundToInt().toShort())
                                }
                                out.write(bb.array())
                            } else {
                                val chunk = ByteArray(info.size)
                                buf.get(chunk)
                                out.write(chunk)
                            }
                        }
                        dec.releaseOutputBuffer(outIndex, false)
                        if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) {
                            outputDone = true
                        }
                    }
                }
            }
            if (out.size() == 0) throw IllegalStateException("Audio decoding produced no samples")
            var data = out.toByteArray()
            if (startMs > 0 && firstPtsUs >= 0) {
                // Align to the requested start: drop pre-start samples
                // (seek may land on an earlier sync point) or pad silence.
                val frameBytes = channels * 2
                val deltaUs = startMs * 1000 - firstPtsUs
                val deltaFrames = (deltaUs * rate / 1_000_000).toInt()
                data = when {
                    deltaFrames > 0 -> {
                        val drop = min(deltaFrames * frameBytes, data.size)
                        data.copyOfRange(drop, data.size)
                    }
                    deltaFrames < 0 -> {
                        ByteArray(-deltaFrames * frameBytes) + data
                    }
                    else -> data
                }
            }
            return Pcm(rate, channels, data)
        } finally {
            try {
                decoder?.stop()
            } catch (_: Exception) {
            }
            decoder?.release()
            extractor.release()
        }
    }

    private fun decodeAudio(path: String, outPath: String): Map<String, Any?> {
        val pcm = decodeAudioToPcm(path)
        val file = File(outPath)
        file.parentFile?.mkdirs()
        FileOutputStream(file).use { fos ->
            fos.write(wavHeader(pcm.rate, pcm.channels, pcm.data.size.toLong()))
            fos.write(pcm.data)
        }
        return mapOf(
            "path" to outPath,
            "sampleRate" to pcm.rate,
            "channels" to pcm.channels,
            "durationMs" to (pcm.data.size * 1000L / (pcm.rate * pcm.channels * 2))
        )
    }

    /** Parse a 16-bit PCM WAV (as produced by the Dart engine). */
    private fun readWavPcm(path: String): Pcm {
        val bytes = File(path).readBytes()
        if (bytes.size < 44 ||
            String(bytes, 0, 4, Charsets.US_ASCII) != "RIFF"
        ) {
            throw IllegalArgumentException("Not a WAV file")
        }
        val bb = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
        var channels = 2
        var rate = 44100
        var bits = 16
        var dataOff = -1
        var dataLen = 0
        var off = 12
        while (off + 8 <= bytes.size) {
            val id = String(bytes, off, 4, Charsets.US_ASCII)
            val size = bb.getInt(off + 4)
            if (id == "fmt ") {
                channels = bb.getShort(off + 10).toInt()
                rate = bb.getInt(off + 12)
                bits = bb.getShort(off + 22).toInt()
            } else if (id == "data") {
                dataOff = off + 8
                dataLen = min(size, bytes.size - dataOff)
                break
            }
            off += 8 + size + (size % 2)
        }
        if (dataOff < 0 || bits != 16) {
            throw IllegalArgumentException("Only 16-bit PCM WAV is supported here")
        }
        return Pcm(rate, channels, bytes.copyOfRange(dataOff, dataOff + dataLen))
    }

    private class EncodedSample(val data: ByteArray, val ptsUs: Long, val flags: Int)
    private class EncodedTrack(val format: MediaFormat, val samples: List<EncodedSample>)

    /** Encode PCM16 to AAC (mp4) or Opus (webm); returns muxer-ready track. */
    private fun encodeAudioTrack(pcmIn: Pcm, webm: Boolean, bitrate: Int): EncodedTrack {
        var pcm = pcmIn
        val mime: String
        val format: MediaFormat
        if (webm) {
            if (Build.VERSION.SDK_INT < 29) {
                throw IllegalStateException("WebM/Opus encoding needs Android 10+")
            }
            mime = MediaFormat.MIMETYPE_AUDIO_OPUS
            val opusRates = intArrayOf(8000, 12000, 16000, 24000, 48000)
            if (pcm.rate !in opusRates) {
                pcm = resamplePcm(pcm, 48000)
            }
            format = MediaFormat.createAudioFormat(mime, pcm.rate, pcm.channels)
            format.setInteger(MediaFormat.KEY_BIT_RATE, max(bitrate, 64000))
        } else {
            mime = MediaFormat.MIMETYPE_AUDIO_AAC
            format = MediaFormat.createAudioFormat(mime, pcm.rate, pcm.channels)
            format.setInteger(
                MediaFormat.KEY_AAC_PROFILE,
                MediaCodecInfo.CodecProfileLevel.AACObjectLC
            )
            format.setInteger(MediaFormat.KEY_BIT_RATE, max(bitrate, 32000))
            format.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 16384)
        }
        val encoder = MediaCodec.createEncoderByType(mime)
        try {
            encoder.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            encoder.start()
            val samples = mutableListOf<EncodedSample>()
            var outFormat: MediaFormat? = null
            val info = MediaCodec.BufferInfo()
            var inputPos = 0
            var inputDone = false
            var outputDone = false
            val bytesPerFrame = pcm.channels * 2
            while (!outputDone) {
                if (!inputDone) {
                    val inIndex = encoder.dequeueInputBuffer(10_000)
                    if (inIndex >= 0) {
                        val buf = encoder.getInputBuffer(inIndex)
                        if (buf == null || inputPos >= pcm.data.size) {
                            encoder.queueInputBuffer(
                                inIndex, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM
                            )
                            inputDone = true
                        } else {
                            val chunk = min(
                                min(buf.capacity(), 16384),
                                pcm.data.size - inputPos
                            )
                            buf.clear()
                            buf.put(pcm.data, inputPos, chunk)
                            val ptsUs = inputPos.toLong() * 1_000_000 /
                                (pcm.rate.toLong() * bytesPerFrame)
                            encoder.queueInputBuffer(inIndex, 0, chunk, ptsUs, 0)
                            inputPos += chunk
                        }
                    }
                }
                val outIndex = encoder.dequeueOutputBuffer(info, 10_000)
                when {
                    outIndex == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        outFormat = encoder.outputFormat
                    }
                    outIndex >= 0 -> {
                        if (info.size > 0 &&
                            info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0
                        ) {
                            val buf = encoder.getOutputBuffer(outIndex)
                            if (buf != null) {
                                buf.position(info.offset)
                                buf.limit(info.offset + info.size)
                                val data = ByteArray(info.size)
                                buf.get(data)
                                samples.add(EncodedSample(data, info.presentationTimeUs, info.flags))
                            }
                        }
                        encoder.releaseOutputBuffer(outIndex, false)
                        if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) {
                            outputDone = true
                        }
                    }
                }
            }
            val fmt = outFormat ?: throw IllegalStateException("Audio encoder produced no format")
            if (samples.isEmpty()) throw IllegalStateException("Audio encoding produced no samples")
            return EncodedTrack(fmt, samples)
        } finally {
            try {
                encoder.stop()
            } catch (_: Exception) {
            }
            encoder.release()
        }
    }

    private fun encodeAac(path: String, outPath: String, bitrate: Int): Map<String, Any?> {
        val pcm = readWavPcm(path)
        val track = encodeAudioTrack(pcm, webm = false, bitrate = bitrate)
        val file = File(outPath)
        file.parentFile?.mkdirs()
        val muxer = MediaMuxer(outPath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        try {
            val idx = muxer.addTrack(track.format)
            muxer.start()
            val info = MediaCodec.BufferInfo()
            for (s in track.samples) {
                info.set(0, s.data.size, s.ptsUs, s.flags)
                muxer.writeSampleData(idx, ByteBuffer.wrap(s.data), info)
            }
        } finally {
            try {
                muxer.stop()
            } catch (_: Exception) {
            }
            muxer.release()
        }
        return mapOf("path" to outPath)
    }

    /** Linear-interpolation PCM16 sample-rate conversion. */
    private fun resamplePcm(pcm: Pcm, targetRate: Int): Pcm {
        if (pcm.rate == targetRate) return pcm
        val ch = pcm.channels
        val src = ByteBuffer.wrap(pcm.data).order(ByteOrder.LITTLE_ENDIAN).asShortBuffer()
        val srcFrames = src.remaining() / ch
        val dstFrames = (srcFrames.toLong() * targetRate / pcm.rate).toInt()
        val out = ByteBuffer.allocate(dstFrames * ch * 2).order(ByteOrder.LITTLE_ENDIAN)
        val ratio = pcm.rate.toDouble() / targetRate
        for (f in 0 until dstFrames) {
            val pos = f * ratio
            val i0 = min(pos.toInt(), srcFrames - 1)
            val i1 = min(i0 + 1, srcFrames - 1)
            val frac = pos - pos.toInt()
            for (c in 0 until ch) {
                val v = src.get(i0 * ch + c) * (1 - frac) + src.get(i1 * ch + c) * frac
                out.putShort(v.roundToInt().coerceIn(-32768, 32767).toShort())
            }
        }
        return Pcm(targetRate, ch, out.array())
    }

    /**
     * WSOLA-lite time stretch of PCM16 (factor >1 = faster), pitch kept.
     * Mirrors the Dart implementation used for audio-only tools.
     */
    private fun wsolaPcm(pcm: Pcm, factor: Double): Pcm {
        if (abs(factor - 1.0) < 0.001) return pcm
        val ch = pcm.channels
        val src = ByteBuffer.wrap(pcm.data).order(ByteOrder.LITTLE_ENDIAN).asShortBuffer()
        val frames = src.remaining() / ch
        if (frames < 4096) return pcm
        fun sample(frame: Int, c: Int): Double =
            if (frame < 0 || frame >= frames) 0.0 else src.get(frame * ch + c) / 32768.0
        val grain = 1024
        val hopOut = 256
        val hopIn = hopOut * factor
        val outFrames = (frames / factor).roundToInt() + grain
        val out = DoubleArray(outFrames * ch)
        val norm = DoubleArray(outFrames)
        val win = DoubleArray(grain) { i ->
            0.5 - 0.5 * kotlin.math.cos(2 * Math.PI * i / (grain - 1))
        }
        var inPos = 0.0
        var outPos = 0
        var first = true
        while (outPos + grain <= outFrames && inPos < frames) {
            var srcPos = inPos.roundToInt()
            if (!first) {
                val overlap = grain - hopOut
                var best = -1e18
                var bestOff = 0
                var off = -128
                while (off <= 128) {
                    var score = 0.0
                    var i = 0
                    while (i < overlap) {
                        val existing = if (norm[outPos + i] > 0.01) {
                            out[(outPos + i) * ch] / norm[outPos + i]
                        } else {
                            0.0
                        }
                        score += existing * sample(srcPos + off + i, 0)
                        i += 8
                    }
                    if (score > best) {
                        best = score
                        bestOff = off
                    }
                    off += 4
                }
                srcPos += bestOff
            }
            for (i in 0 until grain) {
                val o = outPos + i
                if (o >= outFrames) break
                norm[o] += win[i]
                for (c in 0 until ch) {
                    out[o * ch + c] += sample(srcPos + i, c) * win[i]
                }
            }
            first = false
            inPos += hopIn
            outPos += hopOut
        }
        val target = (frames / factor).roundToInt()
        val bb = ByteBuffer.allocate(target * ch * 2).order(ByteOrder.LITTLE_ENDIAN)
        for (f in 0 until target) {
            val n = if (f < norm.size && norm[f] > 0.05) norm[f] else 1.0
            for (c in 0 until ch) {
                val v = if (f < outFrames) out[f * ch + c] / n else 0.0
                bb.putShort((v.coerceIn(-1.0, 1.0) * 32767).roundToInt().toShort())
            }
        }
        return Pcm(pcm.rate, ch, bb.array())
    }

    // ------------------------------------------------------------------
    // Remux (lossless container copy, optional audio drop / trim)
    // ------------------------------------------------------------------
    private fun remux(
        path: String,
        outPath: String,
        includeAudio: Boolean,
        startMs: Long,
        endMs: Long
    ): Map<String, Any?> {
        val extractor = MediaExtractor()
        var muxer: MediaMuxer? = null
        try {
            extractor.setDataSource(path)
            File(outPath).parentFile?.mkdirs()
            muxer = MediaMuxer(outPath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            val trackMap = mutableMapOf<Int, Int>()
            for (i in 0 until extractor.trackCount) {
                val f = extractor.getTrackFormat(i)
                val mime = f.getString(MediaFormat.KEY_MIME) ?: continue
                val keep = mime.startsWith("video/") ||
                    (includeAudio && mime.startsWith("audio/"))
                if (keep) {
                    extractor.selectTrack(i)
                    trackMap[i] = muxer.addTrack(f)
                }
            }
            if (trackMap.isEmpty()) throw IllegalStateException("No tracks to copy")
            val rotation = rotationOf(path)
            if (rotation != 0) muxer.setOrientationHint(rotation)
            if (startMs > 0) {
                extractor.seekTo(startMs * 1000, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
            }
            muxer.start()
            val buffer = ByteBuffer.allocate(1024 * 1024)
            val info = MediaCodec.BufferInfo()
            var ptsOffset = -1L
            var written = 0
            while (true) {
                val trackIndex = extractor.sampleTrackIndex
                if (trackIndex < 0) break
                val size = extractor.readSampleData(buffer, 0)
                if (size < 0) break
                val pts = extractor.sampleTime
                if (endMs > 0 && pts > endMs * 1000) break
                val outTrack = trackMap[trackIndex]
                if (outTrack != null && pts >= startMs * 1000) {
                    if (ptsOffset < 0) ptsOffset = pts
                    info.set(
                        0, size, max(0L, pts - ptsOffset),
                        extractor.sampleFlags
                    )
                    buffer.position(0)
                    buffer.limit(size)
                    muxer.writeSampleData(outTrack, buffer, info)
                    written++
                }
                extractor.advance()
            }
            if (written == 0) throw IllegalStateException("Remux produced no samples")
            return mapOf("path" to outPath)
        } finally {
            try {
                muxer?.stop()
            } catch (_: Exception) {
            }
            muxer?.release()
            extractor.release()
        }
    }

    // ------------------------------------------------------------------
    // Frame extraction
    // ------------------------------------------------------------------
    private fun extractFrames(
        path: String,
        outDir: String,
        count: Int,
        startMs: Long,
        endMs: Long,
        maxWidth: Int
    ): Map<String, Any?> {
        val retriever = MediaMetadataRetriever()
        try {
            retriever.setDataSource(path)
            val durationMs = retriever
                .extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)
                ?.toLongOrNull() ?: 0L
            val start = max(0L, startMs)
            val end = if (endMs > start) min(endMs, max(durationMs, endMs)) else durationMs
            if (end <= start) throw IllegalStateException("Invalid time range for frames")
            val dir = File(outDir)
            dir.mkdirs()
            val stamp = System.currentTimeMillis()
            val paths = mutableListOf<String>()
            val n = count.coerceIn(1, 240)
            for (i in 0 until n) {
                val timeUs = (start + (end - start) * (2L * i + 1) / (2L * n)) * 1000
                var bmp: Bitmap? = retriever.getFrameAtTime(
                    timeUs, MediaMetadataRetriever.OPTION_CLOSEST_SYNC
                ) ?: retriever.getFrameAtTime(
                    timeUs, MediaMetadataRetriever.OPTION_CLOSEST
                )
                if (bmp == null) continue
                var frame: Bitmap = bmp
                if (maxWidth > 0 && frame.width > maxWidth) {
                    val h = max(1, frame.height * maxWidth / frame.width)
                    val scaled = Bitmap.createScaledBitmap(frame, maxWidth, h, true)
                    if (scaled != frame) frame.recycle()
                    frame = scaled
                }
                val file = File(dir, "frame-$stamp-$i.jpg")
                FileOutputStream(file).use { fos ->
                    frame.compress(Bitmap.CompressFormat.JPEG, 90, fos)
                }
                frame.recycle()
                paths.add(file.absolutePath)
            }
            if (paths.isEmpty()) throw IllegalStateException("Could not extract any frames")
            return mapOf("paths" to paths)
        } finally {
            try {
                retriever.release()
            } catch (_: Exception) {
            }
        }
    }

    // ------------------------------------------------------------------
    // Video transcode: MediaCodec decode -> GLES (crop/flip/rotate) ->
    // MediaCodec encode -> MediaMuxer. Encoded samples are buffered in
    // memory, then muxed (simple and robust; very long/high-bitrate
    // videos can run out of memory, which is reported honestly).
    // Audio: decode to PCM, WSOLA time-stretch when speed != 1 (pitch
    // kept), re-encode AAC (MP4) or Opus (WebM).
    // ------------------------------------------------------------------
    private fun transcodeVideo(
        path: String,
        outPath: String,
        outW: Int,
        outH: Int,
        bitrate: Int,
        startMs: Long,
        endMs: Long,
        cropRatio: Double,
        rotate: Int,
        flipH: Boolean,
        flipV: Boolean,
        speed: Double,
        mute: Boolean,
        format: String
    ): Map<String, Any?> {
        val webm = format == "webm"
        val extractor = MediaExtractor()
        var decoder: MediaCodec? = null
        var encoder: MediaCodec? = null
        var gl: GlRenderer? = null
        try {
            extractor.setDataSource(path)
            val track = findTrack(extractor, "video/")
            if (track < 0) throw IllegalStateException("No video track in this file")
            extractor.selectTrack(track)
            val srcFormat = extractor.getTrackFormat(track)
            val srcMime = srcFormat.getString(MediaFormat.KEY_MIME)
                ?: throw IllegalStateException("Unknown video codec")
            val srcW = if (srcFormat.containsKey(MediaFormat.KEY_WIDTH)) {
                srcFormat.getInteger(MediaFormat.KEY_WIDTH)
            } else {
                outW
            }
            val srcH = if (srcFormat.containsKey(MediaFormat.KEY_HEIGHT)) {
                srcFormat.getInteger(MediaFormat.KEY_HEIGHT)
            } else {
                outH
            }
            var width = max(16, if (outW > 0) outW else srcW)
            var height = max(16, if (outH > 0) outH else srcH)
            width -= width % 2
            height -= height % 2
            val videoMime = if (webm) {
                MediaFormat.MIMETYPE_VIDEO_VP9
            } else {
                MediaFormat.MIMETYPE_VIDEO_AVC
            }
            val encFormat = MediaFormat.createVideoFormat(videoMime, width, height)
            encFormat.setInteger(
                MediaFormat.KEY_COLOR_FORMAT,
                MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface
            )
            val defaultBitrate = (width.toLong() * height * 30 * 0.12)
                .toInt().coerceIn(300_000, 16_000_000)
            encFormat.setInteger(
                MediaFormat.KEY_BIT_RATE,
                if (bitrate > 0) bitrate else defaultBitrate
            )
            encFormat.setInteger(MediaFormat.KEY_FRAME_RATE, 30)
            encFormat.setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 2)

            val enc = MediaCodec.createEncoderByType(videoMime)
            encoder = enc
            enc.configure(encFormat, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            val encoderSurface = enc.createInputSurface()
            val glr = GlRenderer(
                encoderSurface,
                uvCoords(srcW, srcH, cropRatio, rotate, flipH, flipV)
            )
            gl = glr
            enc.start()

            val dec = MediaCodec.createDecoderByType(srcMime)
            decoder = dec
            dec.configure(srcFormat, glr.decoderSurface, null, 0)
            dec.start()

            if (startMs > 0) {
                extractor.seekTo(startMs * 1000, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
            }
            val speedFactor = if (speed > 0) speed else 1.0
            val ptsOffsetUs = startMs * 1000
            val samples = mutableListOf<EncodedSample>()
            var encFormatOut: MediaFormat? = null
            val info = MediaCodec.BufferInfo()
            var inputDone = false
            var decoderDone = false
            var encoderDone = false
            var lastOutPtsUs = -1L
            var framesRendered = 0

            fun drainEncoder(endOfStream: Boolean) {
                if (endOfStream) {
                    enc.signalEndOfInputStream()
                }
                while (true) {
                    val index = enc.dequeueOutputBuffer(
                        info, if (endOfStream) 10_000 else 0
                    )
                    when {
                        index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                            encFormatOut = enc.outputFormat
                        }
                        index >= 0 -> {
                            if (info.size > 0 &&
                                info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0
                            ) {
                                val buf = enc.getOutputBuffer(index)
                                if (buf != null) {
                                    buf.position(info.offset)
                                    buf.limit(info.offset + info.size)
                                    val data = ByteArray(info.size)
                                    buf.get(data)
                                    samples.add(
                                        EncodedSample(
                                            data, info.presentationTimeUs, info.flags
                                        )
                                    )
                                }
                            }
                            enc.releaseOutputBuffer(index, false)
                            if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) {
                                encoderDone = true
                                return
                            }
                        }
                        else -> return
                    }
                }
            }

            while (!decoderDone) {
                if (!inputDone) {
                    val inIndex = dec.dequeueInputBuffer(10_000)
                    if (inIndex >= 0) {
                        val buf = dec.getInputBuffer(inIndex)
                        val size = if (buf == null) -1 else extractor.readSampleData(buf, 0)
                        val pts = extractor.sampleTime
                        if (size < 0 || (endMs > 0 && pts > endMs * 1000)) {
                            dec.queueInputBuffer(
                                inIndex, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM
                            )
                            inputDone = true
                        } else {
                            dec.queueInputBuffer(inIndex, 0, size, max(0L, pts), 0)
                            extractor.advance()
                        }
                    }
                }
                val outIndex = dec.dequeueOutputBuffer(info, 10_000)
                if (outIndex >= 0) {
                    val isEos =
                        info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                    val ptsUs = info.presentationTimeUs
                    val inRange = ptsUs >= ptsOffsetUs &&
                        (endMs <= 0 || ptsUs <= endMs * 1000)
                    if (info.size > 0 && inRange) {
                        dec.releaseOutputBuffer(outIndex, true)
                        glr.awaitFrame()
                        var outPtsUs = ((ptsUs - ptsOffsetUs) / speedFactor).toLong()
                        if (outPtsUs <= lastOutPtsUs) outPtsUs = lastOutPtsUs + 1000
                        lastOutPtsUs = outPtsUs
                        glr.drawFrame(outPtsUs * 1000)
                        framesRendered++
                        drainEncoder(false)
                    } else {
                        dec.releaseOutputBuffer(outIndex, false)
                    }
                    if (isEos) decoderDone = true
                }
            }
            if (framesRendered == 0) {
                throw IllegalStateException("No video frames could be decoded")
            }
            drainEncoder(true)
            var guard = 0
            while (!encoderDone && guard < 200) {
                drainEncoder(false)
                if (!encoderDone) Thread.sleep(10)
                guard++
            }
            val videoFormat = encFormatOut
                ?: throw IllegalStateException("Video encoder produced no format")
            if (samples.isEmpty()) {
                throw IllegalStateException("Video encoding produced no samples")
            }

            // Audio path.
            var audioTrack: EncodedTrack? = null
            if (!mute) {
                val hasAudio = run {
                    val probeEx = MediaExtractor()
                    try {
                        probeEx.setDataSource(path)
                        findTrack(probeEx, "audio/") >= 0
                    } finally {
                        probeEx.release()
                    }
                }
                if (hasAudio) {
                    var pcm = decodeAudioToPcm(path, startMs, endMs)
                    if (abs(speedFactor - 1.0) > 0.001) {
                        pcm = wsolaPcm(pcm, speedFactor)
                    }
                    audioTrack = encodeAudioTrack(
                        pcm, webm = webm, bitrate = 160_000
                    )
                }
            }

            // Mux, interleaved by presentation time.
            File(outPath).parentFile?.mkdirs()
            val muxer = MediaMuxer(
                outPath,
                if (webm) {
                    MediaMuxer.OutputFormat.MUXER_OUTPUT_WEBM
                } else {
                    MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4
                }
            )
            try {
                val videoIndex = muxer.addTrack(videoFormat)
                val audioIndex = audioTrack?.let { muxer.addTrack(it.format) } ?: -1
                val rotation = rotationOf(path)
                if (rotation != 0 && !webm) muxer.setOrientationHint(rotation)
                muxer.start()
                val bufInfo = MediaCodec.BufferInfo()
                var vi = 0
                var ai = 0
                val audioSamples = audioTrack?.samples ?: emptyList()
                while (vi < samples.size || ai < audioSamples.size) {
                    val takeVideo = when {
                        ai >= audioSamples.size -> true
                        vi >= samples.size -> false
                        else -> samples[vi].ptsUs <= audioSamples[ai].ptsUs
                    }
                    if (takeVideo) {
                        val s = samples[vi++]
                        bufInfo.set(0, s.data.size, s.ptsUs, s.flags)
                        muxer.writeSampleData(videoIndex, ByteBuffer.wrap(s.data), bufInfo)
                    } else {
                        val s = audioSamples[ai++]
                        bufInfo.set(0, s.data.size, s.ptsUs, s.flags)
                        muxer.writeSampleData(audioIndex, ByteBuffer.wrap(s.data), bufInfo)
                    }
                }
            } finally {
                try {
                    muxer.stop()
                } catch (_: Exception) {
                }
                muxer.release()
            }
            return mapOf("path" to outPath, "frames" to framesRendered)
        } finally {
            gl?.release()
            try {
                decoder?.stop()
            } catch (_: Exception) {
            }
            decoder?.release()
            try {
                encoder?.stop()
            } catch (_: Exception) {
            }
            encoder?.release()
            extractor.release()
        }
    }

    /**
     * Texture coordinates for the fullscreen quad, applying center-crop,
     * flips and content rotation in sampling space.
     * Vertex order: (-1,-1) (1,-1) (-1,1) (1,1); base UVs follow the
     * Grafika convention, with the SurfaceTexture matrix applied in-shader.
     */
    private fun uvCoords(
        srcW: Int,
        srcH: Int,
        cropRatio: Double,
        rotate: Int,
        flipH: Boolean,
        flipV: Boolean
    ): FloatArray {
        var fracW = 1.0
        var fracH = 1.0
        if (cropRatio > 0 && srcW > 0 && srcH > 0) {
            val srcAspect = srcW.toDouble() / srcH
            if (srcAspect > cropRatio) {
                fracW = cropRatio / srcAspect
            } else {
                fracH = srcAspect / cropRatio
            }
        }
        val base = arrayOf(
            doubleArrayOf(0.0, 0.0),
            doubleArrayOf(1.0, 0.0),
            doubleArrayOf(0.0, 1.0),
            doubleArrayOf(1.0, 1.0)
        )
        val out = FloatArray(8)
        for (i in base.indices) {
            var u = 0.5 + (base[i][0] - 0.5) * fracW
            var v = 0.5 + (base[i][1] - 0.5) * fracH
            if (flipH) u = 1 - u
            if (flipV) v = 1 - v
            val (ru, rv) = when (((rotate % 360) + 360) % 360) {
                90 -> Pair(1 - v, u)
                180 -> Pair(1 - u, 1 - v)
                270 -> Pair(v, 1 - u)
                else -> Pair(u, v)
            }
            out[i * 2] = ru.toFloat()
            out[i * 2 + 1] = rv.toFloat()
        }
        return out
    }

    /** EGL/GLES renderer: decoder SurfaceTexture -> encoder input surface. */
    private class GlRenderer(
        private val encoderSurface: Surface,
        private val uv: FloatArray
    ) {
        private var eglDisplay: EGLDisplay = EGL14.EGL_NO_DISPLAY
        private var eglContext: EGLContext = EGL14.EGL_NO_CONTEXT
        private var eglSurface: EGLSurface = EGL14.EGL_NO_SURFACE
        private var program = 0
        private var textureId = 0
        private val surfaceTexture: SurfaceTexture
        val decoderSurface: Surface
        private val lock = Object()
        @Volatile private var frameAvailable = false
        private val handlerThread = android.os.HandlerThread("toolbox-gl").apply { start() }
        private val texMatrix = FloatArray(16)

        init {
            eglDisplay = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
            if (eglDisplay == EGL14.EGL_NO_DISPLAY) {
                throw IllegalStateException("EGL display unavailable")
            }
            val version = IntArray(2)
            if (!EGL14.eglInitialize(eglDisplay, version, 0, version, 1)) {
                throw IllegalStateException("EGL initialize failed")
            }
            val configAttribs = intArrayOf(
                EGL14.EGL_RED_SIZE, 8,
                EGL14.EGL_GREEN_SIZE, 8,
                EGL14.EGL_BLUE_SIZE, 8,
                EGL14.EGL_ALPHA_SIZE, 8,
                EGL14.EGL_RENDERABLE_TYPE, 0x0004 /* EGL_OPENGL_ES2_BIT */,
                EGL14.EGL_SURFACE_TYPE, EGL14.EGL_WINDOW_BIT,
                EGL14.EGL_NONE
            )
            val configs = arrayOfNulls<EGLConfig>(1)
            val numConfigs = IntArray(1)
            if (!EGL14.eglChooseConfig(
                    eglDisplay, configAttribs, 0, configs, 0, 1, numConfigs, 0
                ) || numConfigs[0] == 0
            ) {
                throw IllegalStateException("EGL config unavailable")
            }
            val config = configs[0]
            val contextAttribs = intArrayOf(
                EGL14.EGL_CONTEXT_CLIENT_VERSION, 2, EGL14.EGL_NONE
            )
            eglContext = EGL14.eglCreateContext(
                eglDisplay, config, EGL14.EGL_NO_CONTEXT, contextAttribs, 0
            )
            val surfaceAttribs = intArrayOf(EGL14.EGL_NONE)
            eglSurface = EGL14.eglCreateWindowSurface(
                eglDisplay, config, encoderSurface, surfaceAttribs, 0
            )
            if (!EGL14.eglMakeCurrent(eglDisplay, eglSurface, eglSurface, eglContext)) {
                throw IllegalStateException("EGL make-current failed")
            }
            program = buildProgram()
            val textures = IntArray(1)
            GLES20.glGenTextures(1, textures, 0)
            textureId = textures[0]
            GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, textureId)
            GLES20.glTexParameteri(
                GLES11Ext.GL_TEXTURE_EXTERNAL_OES,
                GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR
            )
            GLES20.glTexParameteri(
                GLES11Ext.GL_TEXTURE_EXTERNAL_OES,
                GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR
            )
            GLES20.glTexParameteri(
                GLES11Ext.GL_TEXTURE_EXTERNAL_OES,
                GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE
            )
            GLES20.glTexParameteri(
                GLES11Ext.GL_TEXTURE_EXTERNAL_OES,
                GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE
            )
            surfaceTexture = SurfaceTexture(textureId)
            surfaceTexture.setOnFrameAvailableListener(
                {
                    synchronized(lock) {
                        frameAvailable = true
                        lock.notifyAll()
                    }
                },
                android.os.Handler(handlerThread.looper)
            )
            decoderSurface = Surface(surfaceTexture)
            // Viewport = encoder surface size.
            val w = IntArray(1)
            val h = IntArray(1)
            EGL14.eglQuerySurface(eglDisplay, eglSurface, EGL14.EGL_WIDTH, w, 0)
            EGL14.eglQuerySurface(eglDisplay, eglSurface, EGL14.EGL_HEIGHT, h, 0)
            GLES20.glViewport(0, 0, max(1, w[0]), max(1, h[0]))
        }

        private fun buildProgram(): Int {
            val vertex = """
                attribute vec4 aPosition;
                attribute vec4 aTextureCoord;
                uniform mat4 uTexMatrix;
                varying vec2 vTextureCoord;
                void main() {
                    gl_Position = aPosition;
                    vTextureCoord = (uTexMatrix * aTextureCoord).xy;
                }
            """.trimIndent()
            val fragment = """
                #extension GL_OES_EGL_image_external : require
                precision mediump float;
                varying vec2 vTextureCoord;
                uniform samplerExternalOES sTexture;
                void main() {
                    gl_FragColor = texture2D(sTexture, vTextureCoord);
                }
            """.trimIndent()
            fun shader(type: Int, source: String): Int {
                val id = GLES20.glCreateShader(type)
                GLES20.glShaderSource(id, source)
                GLES20.glCompileShader(id)
                val status = IntArray(1)
                GLES20.glGetShaderiv(id, GLES20.GL_COMPILE_STATUS, status, 0)
                if (status[0] == 0) {
                    val log = GLES20.glGetShaderInfoLog(id)
                    GLES20.glDeleteShader(id)
                    throw IllegalStateException("Shader compile failed: $log")
                }
                return id
            }
            val prog = GLES20.glCreateProgram()
            GLES20.glAttachShader(prog, shader(GLES20.GL_VERTEX_SHADER, vertex))
            GLES20.glAttachShader(prog, shader(GLES20.GL_FRAGMENT_SHADER, fragment))
            GLES20.glLinkProgram(prog)
            val status = IntArray(1)
            GLES20.glGetProgramiv(prog, GLES20.GL_LINK_STATUS, status, 0)
            if (status[0] == 0) {
                throw IllegalStateException(
                    "Program link failed: ${GLES20.glGetProgramInfoLog(prog)}"
                )
            }
            return prog
        }

        fun awaitFrame() {
            synchronized(lock) {
                var waited = 0
                while (!frameAvailable && waited < 2000) {
                    lock.wait(100)
                    waited += 100
                }
                frameAvailable = false
            }
        }

        fun drawFrame(ptsNs: Long) {
            surfaceTexture.updateTexImage()
            surfaceTexture.getTransformMatrix(texMatrix)
            GLES20.glClearColor(0f, 0f, 0f, 1f)
            GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT)
            GLES20.glUseProgram(program)
            GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
            GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, textureId)
            val vertices = floatArrayOf(
                -1f, -1f, 1f, -1f, -1f, 1f, 1f, 1f
            )
            fun buffer(data: FloatArray): FloatBuffer =
                ByteBuffer.allocateDirect(data.size * 4)
                    .order(ByteOrder.nativeOrder())
                    .asFloatBuffer()
                    .apply {
                        put(data)
                        position(0)
                    }
            val posLoc = GLES20.glGetAttribLocation(program, "aPosition")
            val texLoc = GLES20.glGetAttribLocation(program, "aTextureCoord")
            val matLoc = GLES20.glGetUniformLocation(program, "uTexMatrix")
            GLES20.glEnableVertexAttribArray(posLoc)
            GLES20.glVertexAttribPointer(posLoc, 2, GLES20.GL_FLOAT, false, 0, buffer(vertices))
            GLES20.glEnableVertexAttribArray(texLoc)
            GLES20.glVertexAttribPointer(texLoc, 2, GLES20.GL_FLOAT, false, 0, buffer(uv))
            GLES20.glUniformMatrix4fv(matLoc, 1, false, texMatrix, 0)
            GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
            GLES20.glDisableVertexAttribArray(posLoc)
            GLES20.glDisableVertexAttribArray(texLoc)
            EGLExt.eglPresentationTimeANDROID(eglDisplay, eglSurface, ptsNs)
            EGL14.eglSwapBuffers(eglDisplay, eglSurface)
        }

        fun release() {
            try {
                decoderSurface.release()
            } catch (_: Exception) {
            }
            try {
                surfaceTexture.release()
            } catch (_: Exception) {
            }
            handlerThread.quitSafely()
            if (eglDisplay != EGL14.EGL_NO_DISPLAY) {
                EGL14.eglMakeCurrent(
                    eglDisplay,
                    EGL14.EGL_NO_SURFACE,
                    EGL14.EGL_NO_SURFACE,
                    EGL14.EGL_NO_CONTEXT
                )
                if (eglSurface != EGL14.EGL_NO_SURFACE) {
                    EGL14.eglDestroySurface(eglDisplay, eglSurface)
                }
                if (eglContext != EGL14.EGL_NO_CONTEXT) {
                    EGL14.eglDestroyContext(eglDisplay, eglContext)
                }
                EGL14.eglTerminate(eglDisplay)
            }
            try {
                encoderSurface.release()
            } catch (_: Exception) {
            }
        }
    }
}

/**
 * Foreground service for screen recording (MediaProjection).
 * Must be declared in AndroidManifest with
 * android:foregroundServiceType="mediaProjection|microphone".
 */
class ScreenRecordService : Service() {
    companion object {
        const val ACTION_START = "com.ahmed.toolbox.SCREEN_START"
        const val ACTION_STOP = "com.ahmed.toolbox.SCREEN_STOP"
        const val EXTRA_RESULT_CODE = "resultCode"
        const val EXTRA_DATA = "data"
        const val EXTRA_WITH_MIC = "withMic"
        const val EXTRA_OUT = "out"
        @Volatile var isRecording = false
        @Volatile var listener: ((String, String?, String?) -> Unit)? = null
    }

    private var projection: MediaProjection? = null
    private var virtualDisplay: VirtualDisplay? = null
    private var recorder: MediaRecorder? = null
    private var outPath: String? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_START -> {
                val resultCode = intent.getIntExtra(EXTRA_RESULT_CODE, Activity.RESULT_CANCELED)
                @Suppress("DEPRECATION")
                val data: Intent? = if (Build.VERSION.SDK_INT >= 33) {
                    intent.getParcelableExtra(EXTRA_DATA, Intent::class.java)
                } else {
                    intent.getParcelableExtra(EXTRA_DATA)
                }
                val withMic = intent.getBooleanExtra(EXTRA_WITH_MIC, false)
                outPath = intent.getStringExtra(EXTRA_OUT)
                if (data == null || outPath == null) {
                    listener?.invoke("error", null, "Missing screen-capture consent data")
                    stopSelf()
                    return START_NOT_STICKY
                }
                try {
                    startForegroundWithNotification(withMic)
                    startRecording(resultCode, data, withMic)
                    isRecording = true
                    listener?.invoke("started", null, null)
                } catch (e: Exception) {
                    cleanup()
                    listener?.invoke("error", null, e.message ?: "Screen recording failed")
                    stopSelf()
                }
            }
            ACTION_STOP -> {
                val path = outPath
                var error: String? = null
                try {
                    recorder?.stop()
                } catch (e: Exception) {
                    error = "Recording too short or recorder failed: ${e.message}"
                }
                cleanup()
                isRecording = false
                val file = path?.let { File(it) }
                if (error == null && file != null && file.exists() && file.length() > 0) {
                    listener?.invoke("stopped", path, null)
                } else {
                    listener?.invoke("stopped", null, error ?: "Screen recording produced no file")
                }
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf()
            }
        }
        return START_NOT_STICKY
    }

    private fun startForegroundWithNotification(withMic: Boolean) {
        val channelId = "toolbox_screen_record"
        val manager = getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= 26) {
            manager.createNotificationChannel(
                NotificationChannel(
                    channelId,
                    "Screen recording",
                    NotificationManager.IMPORTANCE_LOW
                )
            )
        }
        val notification: Notification =
            (if (Build.VERSION.SDK_INT >= 26) {
                Notification.Builder(this, channelId)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(this)
            })
                .setContentTitle("Toolbox")
                .setContentText("Recording screen…")
                .setSmallIcon(android.R.drawable.presence_video_online)
                .setOngoing(true)
                .build()
        if (Build.VERSION.SDK_INT >= 29) {
            var type = ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION
            if (withMic) type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
            startForeground(4711, notification, type)
        } else {
            startForeground(4711, notification)
        }
    }

    private fun startRecording(resultCode: Int, data: Intent, withMic: Boolean) {
        val manager =
            getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
        val proj = manager.getMediaProjection(resultCode, data)
            ?: throw IllegalStateException("Could not obtain MediaProjection")
        projection = proj
        // Required on Android 14+ before creating the virtual display.
        proj.registerCallback(object : MediaProjection.Callback() {
            override fun onStop() {
                if (isRecording) {
                    try {
                        recorder?.stop()
                    } catch (_: Exception) {
                    }
                    cleanup()
                    isRecording = false
                    listener?.invoke("stopped", outPath, null)
                    stopForeground(STOP_FOREGROUND_REMOVE)
                    stopSelf()
                }
            }
        }, null)

        val metrics = DisplayMetrics()
        @Suppress("DEPRECATION")
        windowManagerDefaultDisplay(metrics)
        var width = metrics.widthPixels
        var height = metrics.heightPixels
        val maxSide = 1280
        if (max(width, height) > maxSide) {
            val scale = maxSide.toDouble() / max(width, height)
            width = (width * scale).roundToInt()
            height = (height * scale).roundToInt()
        }
        width -= width % 2
        height -= height % 2
        val density = metrics.densityDpi

        @Suppress("DEPRECATION")
        val rec = if (Build.VERSION.SDK_INT >= 31) MediaRecorder(this) else MediaRecorder()
        if (withMic) {
            rec.setAudioSource(MediaRecorder.AudioSource.MIC)
        }
        rec.setVideoSource(MediaRecorder.VideoSource.SURFACE)
        rec.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
        rec.setVideoEncoder(MediaRecorder.VideoEncoder.H264)
        if (withMic) {
            rec.setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
            rec.setAudioSamplingRate(44100)
            rec.setAudioEncodingBitRate(128000)
        }
        rec.setVideoSize(width, height)
        rec.setVideoFrameRate(30)
        rec.setVideoEncodingBitRate(
            (width.toLong() * height * 30 * 0.12).toInt().coerceIn(1_000_000, 12_000_000)
        )
        rec.setOutputFile(outPath)
        rec.prepare()
        recorder = rec

        virtualDisplay = proj.createVirtualDisplay(
            "ToolboxScreen",
            width,
            height,
            density,
            DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
            rec.surface,
            null,
            null
        ) ?: throw IllegalStateException("Could not create virtual display")
        rec.start()
    }

    private fun windowManagerDefaultDisplay(metrics: DisplayMetrics) {
        val wm = getSystemService(Context.WINDOW_SERVICE) as android.view.WindowManager
        if (Build.VERSION.SDK_INT >= 30) {
            val bounds = wm.currentWindowMetrics.bounds
            metrics.widthPixels = bounds.width()
            metrics.heightPixels = bounds.height()
            metrics.densityDpi = resources.displayMetrics.densityDpi
        } else {
            @Suppress("DEPRECATION")
            wm.defaultDisplay.getRealMetrics(metrics)
        }
    }

    private fun cleanup() {
        try {
            virtualDisplay?.release()
        } catch (_: Exception) {
        }
        virtualDisplay = null
        try {
            recorder?.release()
        } catch (_: Exception) {
        }
        recorder = null
        try {
            projection?.stop()
        } catch (_: Exception) {
        }
        projection = null
    }

    override fun onDestroy() {
        if (isRecording) {
            try {
                recorder?.stop()
            } catch (_: Exception) {
            }
            isRecording = false
        }
        cleanup()
        super.onDestroy()
    }
}
