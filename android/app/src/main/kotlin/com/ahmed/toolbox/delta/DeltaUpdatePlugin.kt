package com.ahmed.toolbox.delta

import android.app.Activity
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import com.github.sisong.ApkPatch
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.Executors

/**
 * Delta (incremental) self-update for direct/GitHub distribution builds only.
 *
 * Flow: Dart checks update.json, downloads the small ZipDiff patch, then asks
 * here to (1) verify the patch file hash, (2) reconstruct the new APK from the
 * installed APK via libapkpatch.so, (3) verify the rebuilt APK hash, package
 * name, higher versionCode and identical signing certificate, and only then
 * (4) hand it to the system installer. Any failure returns an error code and
 * Dart falls back to downloading the full APK. Nothing is installed silently.
 */
object DeltaUpdatePlugin {
    private const val CHANNEL = "com.ahmed.toolbox/delta_update"
    private val io = Executors.newSingleThreadExecutor()

    fun register(engine: FlutterEngine, activity: Activity) {
        MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getInstalledInfo" -> io.execute {
                        runCatching { installedInfo(activity) }
                            .onSuccess { v -> activity.runOnUiThread { result.success(v) } }
                            .onFailure { e -> activity.runOnUiThread { result.error("INFO", e.message, null) } }
                    }
                    "verifyFileSha256" -> io.execute {
                        val path = call.argument<String>("path")!!
                        val expected = call.argument<String>("expectedSha256")!!.lowercase()
                        val ok = runCatching { sha256(File(path)) == expected }.getOrDefault(false)
                        activity.runOnUiThread { result.success(ok) }
                    }
                    "applyPatch" -> io.execute {
                        val patchPath = call.argument<String>("patchPath")!!
                        val expectedSha = call.argument<String>("expectedApkSha256")!!.lowercase()
                        val outcome = runCatching { applyPatch(activity, patchPath, expectedSha) }
                        activity.runOnUiThread {
                            outcome.onSuccess { result.success(it) }
                                .onFailure { e -> result.error("PATCH", e.message, null) }
                        }
                    }
                    "isDirectBuild" -> result.success(
                        runCatching {
                            activity.packageManager.getPackageInfo(
                                activity.packageName,
                                PackageManager.GET_PERMISSIONS
                            ).requestedPermissions?.contains(
                                "android.permission.REQUEST_INSTALL_PACKAGES"
                            ) == true
                        }.getOrDefault(false)
                    )
                    "canInstall" -> result.success(
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O)
                            activity.packageManager.canRequestPackageInstalls() else true
                    )
                    "openInstallSettings" -> {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            activity.startActivity(
                                Intent(
                                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                    Uri.parse("package:${activity.packageName}")
                                )
                            )
                        }
                        result.success(null)
                    }
                    "installApk" -> {
                        val path = call.argument<String>("path")!!
                        runCatching { launchInstaller(activity, File(path)) }
                            .onSuccess { result.success(null) }
                            .onFailure { e -> result.error("INSTALL", e.message, null) }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun installedInfo(activity: Activity): Map<String, Any?> {
        val pm = activity.packageManager
        val info = pm.getPackageInfo(activity.packageName, 0)
        val sourceDir = info.applicationInfo!!.sourceDir
        return mapOf(
            "packageName" to activity.packageName,
            "versionName" to info.versionName,
            "versionCode" to longVersionCode(info),
            "sourceDir" to sourceDir,
            "sha256" to sha256(File(sourceDir)),
            "splitApks" to (info.applicationInfo!!.splitSourceDirs?.size ?: 0)
        )
    }

    private fun applyPatch(activity: Activity, patchPath: String, expectedSha: String): Map<String, Any?> {
        val pm = activity.packageManager
        val installed = pm.getPackageInfo(activity.packageName, PackageManager.GET_SIGNING_CERTIFICATES)
        val sourceDir = installed.applicationInfo!!.sourceDir
        require(installed.applicationInfo!!.splitSourceDirs.isNullOrEmpty()) {
            "split APK install: delta not supported, use full APK"
        }
        val dir = File(activity.cacheDir, "delta-update").apply { mkdirs() }
        val outApk = File(dir, "rebuilt.apk")
        val temp = File(dir, "uncompress.tmp")
        outApk.delete(); temp.delete()

        // threadNum = 1 on purpose (see ApkPatch.java note).
        val rc = ApkPatch.patch(sourceDir, patchPath, outApk.absolutePath, 8L * 1024 * 1024, temp.absolutePath, 1)
        temp.delete()
        check(rc == 0 && outApk.length() > 0) { "ApkPatch failed rc=$rc" }
        check(sha256(outApk) == expectedSha) { "rebuilt APK sha256 mismatch" }

        val archive = pm.getPackageArchiveInfo(outApk.absolutePath, PackageManager.GET_SIGNING_CERTIFICATES)
            ?: error("rebuilt file is not a valid APK")
        check(archive.packageName == activity.packageName) { "package name mismatch" }
        check(longVersionCode(archive) > longVersionCode(installed)) { "versionCode not newer" }
        check(certDigests(archive) == certDigests(installed)) { "signing certificate mismatch" }

        return mapOf(
            "apkPath" to outApk.absolutePath,
            "versionName" to archive.versionName,
            "versionCode" to longVersionCode(archive)
        )
    }

    private fun launchInstaller(activity: Activity, apk: File) {
        check(apk.exists() && apk.length() > 0) { "APK file missing" }
        val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.fileprovider", apk)
        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, "application/vnd.android.package-archive")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        activity.startActivity(intent)
    }

    private fun longVersionCode(info: PackageInfo): Long =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) info.longVersionCode
        else @Suppress("DEPRECATION") info.versionCode.toLong()

    private fun certDigests(info: PackageInfo): Set<String> {
        val signers = info.signingInfo?.apkContentsSigners ?: return emptySet()
        return signers.map { sig ->
            MessageDigest.getInstance("SHA-256").digest(sig.toByteArray())
                .joinToString("") { "%02x".format(it) }
        }.toSet()
    }

    private fun sha256(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val read = input.read(buffer)
                if (read < 0) break
                digest.update(buffer, 0, read)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }
}
