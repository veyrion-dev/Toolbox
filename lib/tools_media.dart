// Media tools: pure-Dart WAV/PCM engine + DSP + generators, GIF tools via
// the `image` package, and native Android codec/camera/mic/screen work via
// the 'toolbox/media' MethodChannel (see MediaPlugin.kt).
//
// Audio editing always works on decoded PCM. WAV files decode in Dart;
// mp3/aac/ogg/m4a/video soundtracks decode natively (MediaCodec) to WAV.
// Processed audio exports as WAV, or M4A (AAC) via the native encoder.
// Video operations re-encode natively (MediaCodec + GLES -> MediaMuxer).
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

// Matches core.dart, which uses material_ui for shared widgets.
// ignore: deprecated_member_use
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:archive/archive.dart';
import 'package:image/image.dart' as img;
import 'package:path_provider/path_provider.dart';

import 'core.dart';

// ===========================================================================
// WAV / PCM engine (pure Dart, unit-tested in test/media_test.dart)
// ===========================================================================

/// Interleaved float PCM in [-1, 1].
class WavAudio {
  final int sampleRate;
  final int channels;
  final Float64List samples;
  WavAudio(this.sampleRate, this.channels, this.samples);
  int get frames => channels == 0 ? 0 : samples.length ~/ channels;
  double get durationSec => sampleRate == 0 ? 0 : frames / sampleRate;
  double get peak {
    var p = 0.0;
    for (final s in samples) {
      final a = s.abs();
      if (a > p) p = a;
    }
    return p;
  }

  double get rms {
    if (samples.isEmpty) return 0;
    var sum = 0.0;
    for (final s in samples) {
      sum += s * s;
    }
    return math.sqrt(sum / samples.length);
  }

  WavAudio clone() =>
      WavAudio(sampleRate, channels, Float64List.fromList(samples));
}

bool isWavBytes(Uint8List b) =>
    b.length >= 12 &&
    String.fromCharCodes(b.sublist(0, 4)) == 'RIFF' &&
    String.fromCharCodes(b.sublist(8, 12)) == 'WAVE';

/// Decode WAV: PCM 8/16/24/32-bit int, 32/64-bit float, extensible fmt.
WavAudio decodeWav(Uint8List bytes) {
  if (!isWavBytes(bytes)) throw const FormatException('Not a WAV file');
  final bd = ByteData.sublistView(bytes);
  var fmt = -1, channels = 0, rate = 0, bits = 0;
  var dataOff = -1, dataLen = 0;
  var off = 12;
  while (off + 8 <= bytes.length) {
    final id = String.fromCharCodes(bytes.sublist(off, off + 4));
    final size = bd.getUint32(off + 4, Endian.little);
    final body = off + 8;
    if (id == 'fmt ' && size >= 16) {
      fmt = bd.getUint16(body, Endian.little);
      channels = bd.getUint16(body + 2, Endian.little);
      rate = bd.getUint32(body + 4, Endian.little);
      bits = bd.getUint16(body + 14, Endian.little);
      if (fmt == 0xFFFE && size >= 40) {
        // WAVE_FORMAT_EXTENSIBLE: real format is first 2 bytes of SubFormat GUID.
        fmt = bd.getUint16(body + 24, Endian.little);
      }
    } else if (id == 'data') {
      dataOff = body;
      dataLen = math.min(size, bytes.length - body);
      if (fmt >= 0) break;
    }
    off = body + size + (size.isOdd ? 1 : 0);
  }
  if (fmt < 0 || dataOff < 0 || channels <= 0 || rate <= 0) {
    throw const FormatException('Invalid WAV structure');
  }
  final bytesPer = (bits + 7) ~/ 8;
  if (bytesPer <= 0) throw const FormatException('Invalid WAV bit depth');
  final frames = dataLen ~/ (bytesPer * channels);
  final out = Float64List(frames * channels);
  for (var i = 0; i < out.length; i++) {
    final p = dataOff + i * bytesPer;
    out[i] = switch ((fmt, bits)) {
      (1, 8) => (bytes[p] - 128) / 128.0,
      (1, 16) => bd.getInt16(p, Endian.little) / 32768.0,
      (1, 24) =>
        ((((bytes[p] | (bytes[p + 1] << 8) | (bytes[p + 2] << 16)) << 8) >> 8) /
            8388608.0),
      (1, 32) => bd.getInt32(p, Endian.little) / 2147483648.0,
      (3, 32) => bd.getFloat32(p, Endian.little).toDouble(),
      (3, 64) => bd.getFloat64(p, Endian.little),
      _ => throw FormatException('Unsupported WAV format $fmt/$bits-bit'),
    };
  }
  return WavAudio(rate, channels, out);
}

/// Encode 16-bit PCM WAV.
Uint8List encodeWav(WavAudio a) {
  final dataLen = a.samples.length * 2;
  final out = Uint8List(44 + dataLen);
  final bd = ByteData.sublistView(out);
  void tag(int o, String s) => out.setRange(o, o + 4, s.codeUnits);
  tag(0, 'RIFF');
  bd.setUint32(4, 36 + dataLen, Endian.little);
  tag(8, 'WAVE');
  tag(12, 'fmt ');
  bd.setUint32(16, 16, Endian.little);
  bd.setUint16(20, 1, Endian.little);
  bd.setUint16(22, a.channels, Endian.little);
  bd.setUint32(24, a.sampleRate, Endian.little);
  bd.setUint32(28, a.sampleRate * a.channels * 2, Endian.little);
  bd.setUint16(32, a.channels * 2, Endian.little);
  bd.setUint16(34, 16, Endian.little);
  tag(36, 'data');
  bd.setUint32(40, dataLen, Endian.little);
  for (var i = 0; i < a.samples.length; i++) {
    final v = (a.samples[i].clamp(-1.0, 1.0) * 32767).round();
    bd.setInt16(44 + i * 2, v, Endian.little);
  }
  return out;
}

// ---------- DSP operations (all return new WavAudio) ----------

WavAudio trimAudio(WavAudio a, double startSec, double endSec) {
  final s = (startSec * a.sampleRate).round().clamp(0, a.frames);
  final e = (endSec * a.sampleRate).round().clamp(s, a.frames);
  return WavAudio(
    a.sampleRate,
    a.channels,
    Float64List.fromList(
      Float64List.sublistView(a.samples, s * a.channels, e * a.channels),
    ),
  );
}

double _fadeCurve(double t, int curve) => switch (curve) {
  1 => t * t, // exponential-ish
  2 => 0.5 - 0.5 * math.cos(math.pi * t), // cosine / equal-power-ish
  _ => t, // linear
};

/// curve: 0 linear, 1 exponential, 2 cosine.
WavAudio fadeAudio(
  WavAudio a, {
  double fadeInSec = 0,
  double fadeOutSec = 0,
  int curve = 2,
}) {
  final out = Float64List.fromList(a.samples);
  final inF = (fadeInSec * a.sampleRate).round();
  final outF = (fadeOutSec * a.sampleRate).round();
  for (var f = 0; f < a.frames; f++) {
    var g = 1.0;
    if (inF > 0 && f < inF) g *= _fadeCurve(f / inF, curve);
    final fromEnd = a.frames - 1 - f;
    if (outF > 0 && fromEnd < outF) g *= _fadeCurve(fromEnd / outF, curve);
    if (g != 1.0) {
      for (var c = 0; c < a.channels; c++) {
        out[f * a.channels + c] *= g;
      }
    }
  }
  return WavAudio(a.sampleRate, a.channels, out);
}

WavAudio gainAudio(WavAudio a, double gainDb) {
  final g = math.pow(10, gainDb / 20).toDouble();
  final out = Float64List(a.samples.length);
  for (var i = 0; i < out.length; i++) {
    out[i] = (a.samples[i] * g).clamp(-1.0, 1.0);
  }
  return WavAudio(a.sampleRate, a.channels, out);
}

/// Peak-normalize to [targetDb] (<= 0). Optional DC-offset removal first.
WavAudio normalizeAudio(
  WavAudio a, {
  double targetDb = -1,
  bool removeDc = true,
}) {
  var src = a.samples;
  if (removeDc && src.isNotEmpty) {
    final dc = Float64List(a.channels);
    for (var i = 0; i < src.length; i++) {
      dc[i % a.channels] += src[i];
    }
    for (var c = 0; c < a.channels; c++) {
      dc[c] /= a.frames;
    }
    src = Float64List.fromList([
      for (var i = 0; i < src.length; i++) src[i] - dc[i % a.channels],
    ]);
  }
  var peak = 0.0;
  for (final s in src) {
    peak = math.max(peak, s.abs());
  }
  if (peak <= 0) return WavAudio(a.sampleRate, a.channels, src);
  final g = math.pow(10, targetDb / 20).toDouble() / peak;
  return WavAudio(
    a.sampleRate,
    a.channels,
    Float64List.fromList([for (final s in src) (s * g).clamp(-1.0, 1.0)]),
  );
}

WavAudio reverseAudio(WavAudio a) {
  final out = Float64List(a.samples.length);
  for (var f = 0; f < a.frames; f++) {
    for (var c = 0; c < a.channels; c++) {
      out[f * a.channels + c] = a.samples[(a.frames - 1 - f) * a.channels + c];
    }
  }
  return WavAudio(a.sampleRate, a.channels, out);
}

/// Remove silent spans longer than [minSilenceMs] below [thresholdDb],
/// keeping [keepMs] of silence at each cut edge. Also trims lead/trail.
WavAudio removeSilence(
  WavAudio a, {
  double thresholdDb = -40,
  int minSilenceMs = 400,
  int keepMs = 80,
}) {
  final thr = math.pow(10, thresholdDb / 20).toDouble();
  final win = math.max(1, a.sampleRate ~/ 100); // 10 ms windows
  final nWin = (a.frames + win - 1) ~/ win;
  final loud = List<bool>.filled(nWin, false);
  for (var w = 0; w < nWin; w++) {
    var peak = 0.0;
    final end = math.min(a.frames, (w + 1) * win);
    for (var f = w * win; f < end; f++) {
      for (var c = 0; c < a.channels; c++) {
        peak = math.max(peak, a.samples[f * a.channels + c].abs());
      }
    }
    loud[w] = peak >= thr;
  }
  final minWin = math.max(1, (minSilenceMs / 10).round());
  final keepWin = (keepMs / 10).round();
  final keep = List<bool>.filled(nWin, true);
  var runStart = -1;
  for (var w = 0; w <= nWin; w++) {
    final silent = w < nWin && !loud[w];
    if (silent && runStart < 0) runStart = w;
    if (!silent && runStart >= 0) {
      final len = w - runStart;
      if (len >= minWin) {
        for (var k = runStart + keepWin; k < w - keepWin; k++) {
          if (k >= 0 && k < nWin) keep[k] = false;
        }
      }
      runStart = -1;
    }
  }
  final out = <double>[];
  for (var w = 0; w < nWin; w++) {
    if (!keep[w]) continue;
    final end = math.min(a.frames, (w + 1) * win);
    for (var f = w * win; f < end; f++) {
      for (var c = 0; c < a.channels; c++) {
        out.add(a.samples[f * a.channels + c]);
      }
    }
  }
  if (out.isEmpty) {
    return WavAudio(a.sampleRate, a.channels, Float64List(0));
  }
  return WavAudio(a.sampleRate, a.channels, Float64List.fromList(out));
}

/// Resample by [factor] (>1 = faster/shorter, pitch follows). Linear interp
/// with a simple one-pole anti-alias filter when downsampling in time.
WavAudio resampleSpeed(WavAudio a, double factor) {
  if (factor <= 0) throw ArgumentError('factor must be > 0');
  final outFrames = (a.frames / factor).round();
  final out = Float64List(outFrames * a.channels);
  // Pre-filter when factor > 1 to reduce aliasing.
  var src = a.samples;
  if (factor > 1.05) {
    final alpha = 1.0 / factor;
    final filtered = Float64List(src.length);
    for (var c = 0; c < a.channels; c++) {
      var y = 0.0;
      for (var f = 0; f < a.frames; f++) {
        final i = f * a.channels + c;
        y += alpha * (src[i] - y);
        filtered[i] = y;
      }
    }
    src = filtered;
  }
  for (var f = 0; f < outFrames; f++) {
    final pos = f * factor;
    final i0 = math.min(math.max(0, pos.floor()), math.max(0, a.frames - 1));
    final i1 = math.min(a.frames - 1, i0 + 1);
    final frac = pos - pos.floor();
    for (var c = 0; c < a.channels; c++) {
      out[f * a.channels + c] =
          src[i0 * a.channels + c] * (1 - frac) +
          src[i1 * a.channels + c] * frac;
    }
  }
  return WavAudio(a.sampleRate, a.channels, out);
}

/// WSOLA-lite time stretch: [factor] >1 = faster (shorter), pitch preserved.
/// Overlap-add of Hann-windowed grains with similarity search.
WavAudio tempoWsola(WavAudio a, double factor) {
  if (factor <= 0) throw ArgumentError('factor must be > 0');
  if ((factor - 1).abs() < 0.001 || a.frames < 4096) {
    return factor == 1 ? a.clone() : resampleSpeed(a, factor);
  }
  final ch = a.channels;
  const grain = 1024;
  const hopOut = 256;
  final hopIn = hopOut * factor;
  final outFrames = (a.frames / factor).round() + grain;
  final out = Float64List(outFrames * ch);
  final norm = Float64List(outFrames);
  final win = Float64List(grain);
  for (var i = 0; i < grain; i++) {
    win[i] = 0.5 - 0.5 * math.cos(2 * math.pi * i / (grain - 1));
  }
  double sampleAt(int frame, int c) =>
      (frame < 0 || frame >= a.frames) ? 0 : a.samples[frame * ch + c];
  var inPos = 0.0;
  var outPos = 0;
  var first = true;
  while (outPos + grain <= outFrames && inPos < a.frames) {
    var srcPos = inPos.round();
    if (!first) {
      // Similarity search: align grain start with already-written overlap.
      final overlap = grain - hopOut;
      const search = 128;
      var best = -1e18;
      var bestOff = 0;
      for (var off = -search; off <= search; off += 4) {
        var score = 0.0;
        for (var i = 0; i < overlap; i += 8) {
          final existing = norm[outPos + i] > 0.01
              ? out[(outPos + i) * ch] / norm[outPos + i]
              : 0.0;
          score += existing * sampleAt(srcPos + off + i, 0);
        }
        if (score > best) {
          best = score;
          bestOff = off;
        }
      }
      srcPos += bestOff;
    }
    for (var i = 0; i < grain; i++) {
      final o = outPos + i;
      if (o >= outFrames) break;
      norm[o] += win[i];
      for (var c = 0; c < ch; c++) {
        out[o * ch + c] += sampleAt(srcPos + i, c) * win[i];
      }
    }
    first = false;
    inPos += hopIn;
    outPos += hopOut;
  }
  final target = (a.frames / factor).round();
  final result = Float64List(target * ch);
  for (var f = 0; f < target; f++) {
    final n = f < norm.length && norm[f] > 0.05 ? norm[f] : 1.0;
    for (var c = 0; c < ch; c++) {
      result[f * ch + c] = (f < outFrames ? out[f * ch + c] / n : 0.0).clamp(
        -1.0,
        1.0,
      );
    }
  }
  return WavAudio(a.sampleRate, ch, result);
}

/// Pitch shift by semitones, duration preserved (resample + WSOLA back).
WavAudio pitchShift(WavAudio a, double semitones) {
  final ratio = math.pow(2, semitones / 12).toDouble();
  if ((ratio - 1).abs() < 0.001) return a.clone();
  final sped = resampleSpeed(a, ratio); // pitch * ratio, duration / ratio
  return tempoWsola(sped, 1 / ratio); // stretch duration back, keep pitch
}

/// mode: 0 stereo->mono mix, 1 mono->stereo duplicate, 2 swap L/R,
/// 3 left only (mono), 4 right only (mono), 5 invert right (karaoke-ish).
WavAudio channelMode(WavAudio a, int mode) {
  final ch = a.channels;
  double at(int f, int c) => a.samples[f * ch + math.min(c, ch - 1)];
  switch (mode) {
    case 0:
      return WavAudio(
        a.sampleRate,
        1,
        Float64List.fromList([
          for (var f = 0; f < a.frames; f++)
            [for (var c = 0; c < ch; c++) at(f, c)].reduce((x, y) => x + y) /
                ch,
        ]),
      );
    case 1:
      final out = Float64List(a.frames * 2);
      for (var f = 0; f < a.frames; f++) {
        out[f * 2] = at(f, 0);
        out[f * 2 + 1] = at(f, 0);
      }
      return WavAudio(a.sampleRate, 2, out);
    case 2:
      final out = Float64List(a.frames * 2);
      for (var f = 0; f < a.frames; f++) {
        out[f * 2] = at(f, 1);
        out[f * 2 + 1] = at(f, 0);
      }
      return WavAudio(a.sampleRate, 2, out);
    case 3:
      return WavAudio(
        a.sampleRate,
        1,
        Float64List.fromList([for (var f = 0; f < a.frames; f++) at(f, 0)]),
      );
    case 4:
      return WavAudio(
        a.sampleRate,
        1,
        Float64List.fromList([for (var f = 0; f < a.frames; f++) at(f, 1)]),
      );
    default:
      final out = Float64List(a.frames * 2);
      for (var f = 0; f < a.frames; f++) {
        final v = (at(f, 0) - at(f, 1)) / 2;
        out[f * 2] = v;
        out[f * 2 + 1] = v;
      }
      return WavAudio(a.sampleRate, 2, out);
  }
}

WavAudio convertRateChannels(WavAudio a, int rate, int channels) {
  var cur = a;
  if (channels != a.channels) {
    cur = channelMode(a, channels == 1 ? 0 : 1);
  }
  if (rate != a.sampleRate) {
    // Speed-resample then relabel rate = sample-rate conversion.
    final sped = resampleSpeed(cur, a.sampleRate / rate);
    cur = WavAudio(rate, sped.channels, sped.samples);
  }
  return cur;
}

/// Join clips with silence gap and/or crossfade. Converts to first clip's
/// rate and max channel count.
WavAudio joinAudio(List<WavAudio> clips, {int gapMs = 0, int crossfadeMs = 0}) {
  if (clips.isEmpty) throw ArgumentError('no clips');
  final rate = clips.first.sampleRate;
  final ch = clips.map((c) => c.channels).reduce(math.max);
  final norm = [for (final c in clips) convertRateChannels(c, rate, ch)];
  final gap = (gapMs * rate / 1000).round();
  final xf = crossfadeMs > 0 ? (crossfadeMs * rate / 1000).round() : 0;
  var total = norm.fold(0, (s, c) => s + c.frames);
  total += gap * (norm.length - 1) - xf * (norm.length - 1);
  final out = Float64List(math.max(0, total) * ch);
  var pos = 0;
  for (var i = 0; i < norm.length; i++) {
    final clip = norm[i];
    final start = i == 0 ? 0 : pos - xf;
    for (var f = 0; f < clip.frames; f++) {
      final o = start + f;
      if (o < 0 || o * ch >= out.length) continue;
      var g = 1.0;
      if (i > 0 && xf > 0 && f < xf) g = f / xf;
      for (var c = 0; c < ch; c++) {
        if (i > 0 && xf > 0 && f < xf) {
          out[o * ch + c] =
              out[o * ch + c] * (1 - g) + clip.samples[f * ch + c] * g;
        } else {
          out[o * ch + c] = clip.samples[f * ch + c];
        }
      }
    }
    pos = start + clip.frames + (i < norm.length - 1 ? gap : 0);
  }
  return WavAudio(rate, ch, out);
}

/// Peak (min,max) pairs per bucket for waveform drawing.
List<(double, double)> waveformPeaks(WavAudio a, int buckets) {
  final out = <(double, double)>[];
  if (a.frames == 0) return out;
  final per = a.frames / buckets;
  for (var b = 0; b < buckets; b++) {
    var lo = 0.0, hi = 0.0;
    final s = (b * per).floor();
    final e = math.min(a.frames, ((b + 1) * per).ceil());
    for (var f = s; f < e; f++) {
      var v = 0.0;
      for (var c = 0; c < a.channels; c++) {
        v += a.samples[f * a.channels + c];
      }
      v /= a.channels;
      lo = math.min(lo, v);
      hi = math.max(hi, v);
    }
    out.add((lo, hi));
  }
  return out;
}

/// Radix-2 FFT magnitudes (Hann windowed), length = n/2.
Float64List fftMagnitudes(Float64List frame) {
  var n = 1;
  while (n < frame.length) {
    n <<= 1;
  }
  final re = Float64List(n);
  final im = Float64List(n);
  for (var i = 0; i < frame.length; i++) {
    final w = 0.5 - 0.5 * math.cos(2 * math.pi * i / (frame.length - 1));
    re[i] = frame[i] * w;
  }
  // Bit reversal.
  for (var i = 1, j = 0; i < n; i++) {
    var bit = n >> 1;
    for (; j & bit != 0; bit >>= 1) {
      j ^= bit;
    }
    j ^= bit;
    if (i < j) {
      final t = re[i];
      re[i] = re[j];
      re[j] = t;
      final t2 = im[i];
      im[i] = im[j];
      im[j] = t2;
    }
  }
  for (var len = 2; len <= n; len <<= 1) {
    final ang = -2 * math.pi / len;
    final wr = math.cos(ang), wi = math.sin(ang);
    for (var i = 0; i < n; i += len) {
      var cwr = 1.0, cwi = 0.0;
      for (var j = 0; j < len ~/ 2; j++) {
        final u = i + j, v = i + j + len ~/ 2;
        final vr = re[v] * cwr - im[v] * cwi;
        final vi = re[v] * cwi + im[v] * cwr;
        re[v] = re[u] - vr;
        im[v] = im[u] - vi;
        re[u] += vr;
        im[u] += vi;
        final nwr = cwr * wr - cwi * wi;
        cwi = cwr * wi + cwi * wr;
        cwr = nwr;
      }
    }
  }
  final mags = Float64List(n ~/ 2);
  for (var i = 0; i < mags.length; i++) {
    mags[i] = math.sqrt(re[i] * re[i] + im[i] * im[i]) / n;
  }
  return mags;
}

/// STFT magnitude grid [time][freqBin] for spectrogram painting.
List<Float64List> spectrogram(
  WavAudio a, {
  int fftSize = 1024,
  int maxCols = 220,
}) {
  final mono = a.channels == 1 ? a : channelMode(a, 0);
  if (mono.frames < fftSize) return [];
  final hop = math.max(fftSize ~/ 2, mono.frames ~/ maxCols);
  final cols = <Float64List>[];
  for (var start = 0; start + fftSize <= mono.frames; start += hop) {
    cols.add(
      fftMagnitudes(
        Float64List.sublistView(mono.samples, start, start + fftSize),
      ),
    );
    if (cols.length >= maxCols) break;
  }
  return cols;
}

double dominantFrequency(WavAudio a) {
  final mono = a.channels == 1 ? a : channelMode(a, 0);
  const n = 8192;
  if (mono.frames < 256) return 0;
  final start = math.max(0, (mono.frames - n) ~/ 2);
  final len = math.min(n, mono.frames - start);
  final mags = fftMagnitudes(
    Float64List.sublistView(mono.samples, start, start + len),
  );
  var best = 1;
  for (var i = 2; i < mags.length; i++) {
    if (mags[i] > mags[best]) best = i;
  }
  final fftN = mags.length * 2;
  return best * a.sampleRate / fftN;
}

// ---------- Generators ----------

const int kGenRate = 44100;

WavAudio _stereo(Float64List left, Float64List right) {
  final out = Float64List(left.length * 2);
  for (var i = 0; i < left.length; i++) {
    out[i * 2] = left[i];
    out[i * 2 + 1] = right[i];
  }
  return WavAudio(kGenRate, 2, out);
}

double _waveSample(int wave, double phase) => switch (wave) {
  1 => phase % 1.0 < 0.5 ? 0.8 : -0.8, // square
  2 => 2 * (phase % 1.0) - 1, // sawtooth
  3 => 2 * (2 * (phase % 1.0) - 1).abs() - 1, // triangle (inverted, fine)
  _ => math.sin(2 * math.pi * phase),
};

/// wave: 0 sine, 1 square, 2 sawtooth, 3 triangle.
WavAudio genTone({
  double freq = 440,
  double seconds = 3,
  int wave = 0,
  double amp = 0.7,
  bool stereo = false,
}) {
  final n = (seconds * kGenRate).round();
  final mono = Float64List(n);
  for (var i = 0; i < n; i++) {
    mono[i] = amp * _waveSample(wave, freq * i / kGenRate);
  }
  final a = WavAudio(kGenRate, 1, mono);
  final faded = fadeAudio(a, fadeInSec: 0.01, fadeOutSec: 0.05);
  return stereo ? _stereo(faded.samples, faded.samples) : faded;
}

/// kind: 0 white, 1 pink, 2 brown.
WavAudio genNoise({
  int kind = 0,
  double seconds = 10,
  double amp = 0.6,
  int seed = 42,
  bool stereo = true,
}) {
  Float64List channel(int s) {
    final rnd = math.Random(s);
    final n = (seconds * kGenRate).round();
    final out = Float64List(n);
    // Paul Kellet pink filter state.
    var b0 = 0.0, b1 = 0.0, b2 = 0.0, brown = 0.0;
    for (var i = 0; i < n; i++) {
      final white = rnd.nextDouble() * 2 - 1;
      out[i] = switch (kind) {
        1 => () {
          b0 = 0.99765 * b0 + white * 0.0990460;
          b1 = 0.96300 * b1 + white * 0.2965164;
          b2 = 0.57000 * b2 + white * 1.0526913;
          return (b0 + b1 + b2 + white * 0.1848) * 0.22;
        }(),
        2 => () {
          brown = (brown + 0.02 * white) / 1.02;
          return brown * 3.5;
        }(),
        _ => white,
      };
    }
    // Normalize to amp peak.
    var peak = 0.0;
    for (final v in out) {
      peak = math.max(peak, v.abs());
    }
    if (peak > 0) {
      for (var i = 0; i < n; i++) {
        out[i] = out[i] / peak * amp;
      }
    }
    return out;
  }

  if (!stereo) return WavAudio(kGenRate, 1, channel(seed));
  return _stereo(channel(seed), channel(seed + 7919));
}

WavAudio genSweep({
  double fromHz = 20,
  double toHz = 20000,
  double seconds = 10,
  bool logarithmic = true,
  double amp = 0.7,
}) {
  final n = (seconds * kGenRate).round();
  final out = Float64List(n);
  var phase = 0.0;
  for (var i = 0; i < n; i++) {
    final t = i / n;
    final f = logarithmic
        ? fromHz * math.pow(toHz / fromHz, t).toDouble()
        : fromHz + (toHz - fromHz) * t;
    phase += f / kGenRate;
    out[i] = amp * math.sin(2 * math.pi * phase);
  }
  return fadeAudio(
    WavAudio(kGenRate, 1, out),
    fadeInSec: 0.02,
    fadeOutSec: 0.05,
  );
}

WavAudio genBinaural({
  double baseHz = 200,
  double beatHz = 10,
  double seconds = 60,
  double amp = 0.6,
}) {
  final n = (seconds * kGenRate).round();
  final l = Float64List(n);
  final r = Float64List(n);
  for (var i = 0; i < n; i++) {
    l[i] = amp * math.sin(2 * math.pi * baseHz * i / kGenRate);
    r[i] = amp * math.sin(2 * math.pi * (baseHz + beatHz) * i / kGenRate);
  }
  return fadeAudio(_stereo(l, r), fadeInSec: 0.5, fadeOutSec: 0.5);
}

const dtmfFreqs = <String, (double, double)>{
  '1': (697, 1209),
  '2': (697, 1336),
  '3': (697, 1477),
  'A': (697, 1633),
  '4': (770, 1209),
  '5': (770, 1336),
  '6': (770, 1477),
  'B': (770, 1633),
  '7': (852, 1209),
  '8': (852, 1336),
  '9': (852, 1477),
  'C': (852, 1633),
  '*': (941, 1209),
  '0': (941, 1336),
  '#': (941, 1477),
  'D': (941, 1633),
};

WavAudio genDtmf(String digits, {int toneMs = 160, int gapMs = 80}) {
  final toneN = toneMs * kGenRate ~/ 1000;
  final gapN = gapMs * kGenRate ~/ 1000;
  final chars = digits
      .toUpperCase()
      .split('')
      .where(dtmfFreqs.containsKey)
      .toList();
  final out = Float64List(chars.length * (toneN + gapN));
  var pos = 0;
  for (final ch in chars) {
    final (f1, f2) = dtmfFreqs[ch]!;
    for (var i = 0; i < toneN; i++) {
      final env = math.min(1.0, math.min(i, toneN - i) / 200);
      out[pos + i] =
          0.35 *
          env *
          (math.sin(2 * math.pi * f1 * i / kGenRate) +
              math.sin(2 * math.pi * f2 * i / kGenRate));
    }
    pos += toneN + gapN;
  }
  return WavAudio(kGenRate, 1, out);
}

WavAudio genMetronome({
  int bpm = 100,
  int beats = 32,
  int beatsPerBar = 4,
  bool accent = true,
}) {
  final beatN = (60.0 / bpm * kGenRate).round();
  final out = Float64List(beatN * beats);
  for (var b = 0; b < beats; b++) {
    final isAccent = accent && beatsPerBar > 0 && b % beatsPerBar == 0;
    final freq = isAccent ? 2000.0 : 1200.0;
    final clickN = math.min(beatN, (0.05 * kGenRate).round());
    for (var i = 0; i < clickN; i++) {
      final env = math.exp(-i / (0.012 * kGenRate));
      out[b * beatN + i] =
          (isAccent ? 0.9 : 0.65) *
          env *
          math.sin(2 * math.pi * freq * i / kGenRate);
    }
  }
  return WavAudio(kGenRate, 1, out);
}

String fmtDuration(double sec) {
  if (!sec.isFinite) return '—';
  final m = sec ~/ 60;
  final s = sec - m * 60;
  return m > 0
      ? '$m:${s.toStringAsFixed(1).padLeft(4, '0')}'
      : '${s.toStringAsFixed(2)}s';
}

// ===========================================================================
// Native bridge ('toolbox/media', MediaPlugin.kt)
// ===========================================================================

const _channel = MethodChannel('toolbox/media');

Future<Directory> _mediaDir() async {
  final base = await getTemporaryDirectory();
  final d = Directory('${base.path}/toolbox_media');
  if (!await d.exists()) await d.create(recursive: true);
  return d;
}

int _seq = 0;
Future<String> _tempPath(String ext) async {
  final d = await _mediaDir();
  return '${d.path}/m${DateTime.now().millisecondsSinceEpoch}_${_seq++}.$ext';
}

Future<String> _writeTemp(Uint8List bytes, String ext) async {
  final p = await _tempPath(ext);
  await File(p).writeAsBytes(bytes, flush: true);
  return p;
}

/// Invoke native method; returns map (possibly empty). Throws with an
/// honest, user-readable message on failure / missing plugin.
Future<Map<String, dynamic>> nativeCall(
  String method, [
  Map<String, dynamic>? args,
]) async {
  try {
    final r = await _channel.invokeMethod<dynamic>(method, args);
    if (r is Map) return Map<String, dynamic>.from(r);
    return {'value': r};
  } on MissingPluginException {
    throw Exception(
      tr(
        'المكوّن الأصلي للوسائط غير مسجّل في هذا البناء',
        'Native media component is not registered in this build',
      ),
    );
  } on PlatformException catch (e) {
    throw Exception(e.message ?? e.code);
  }
}

Future<void> nativePlay(String path, {bool loop = false}) =>
    nativeCall('play', {'path': path, 'loop': loop});
Future<void> nativeStopPlay() async {
  try {
    await nativeCall('stopPlay');
  } catch (_) {}
}

/// Decode any audio/video file to PCM via native codec (WAV passes through
/// Dart). Returns decoded audio.
Future<WavAudio> loadAudio(PickedInput input) async {
  if (isWavBytes(input.bytes)) return decodeWav(input.bytes);
  final inPath = await _writeTemp(
    input.bytes,
    input.ext.isEmpty ? 'bin' : input.ext,
  );
  final outPath = await _tempPath('wav');
  final r = await nativeCall('decodeAudio', {
    'path': inPath,
    'outPath': outPath,
  });
  final wavPath = (r['path'] as String?) ?? outPath;
  final bytes = await File(wavPath).readAsBytes();
  return decodeWav(bytes);
}

Future<Map<String, dynamic>> probeMedia(PickedInput input) async {
  final p = await _writeTemp(
    input.bytes,
    input.ext.isEmpty ? 'bin' : input.ext,
  );
  final r = await nativeCall('probe', {'path': p});
  r['_path'] = p;
  return r;
}

// ---------- shared UI bits ----------

Widget _sp([double h = 14]) => SizedBox(height: h);

Widget _actions(List<Widget> children) =>
    Wrap(spacing: 10, runSpacing: 10, children: children);

Widget _note(String s) => Glass(
  radius: 14,
  padding: const EdgeInsets.all(12),
  child: Text(s, style: const TextStyle(fontSize: 13)),
);

Widget _busyRow(String label) => Glass(
  radius: 14,
  padding: const EdgeInsets.all(14),
  child: Row(
    children: [
      const SizedBox(
        width: 20,
        height: 20,
        child: CircularProgressIndicator(strokeWidth: 2.5),
      ),
      const SizedBox(width: 12),
      Expanded(child: Text(label)),
    ],
  ),
);

/// Save / share / play row for a produced file.
class _ResultBar extends StatelessWidget {
  final Uint8List bytes;
  final String fileName;
  final String mime;
  final bool playable;
  const _ResultBar({
    required this.bytes,
    required this.fileName,
    required this.mime,
    this.playable = false,
  });
  @override
  Widget build(BuildContext context) {
    return _actions([
      if (playable)
        GhostButton(
          label: tr('تشغيل', 'Play'),
          icon: Icons.play_arrow,
          onTap: () async {
            try {
              final p = await _writeTemp(bytes, fileName.split('.').last);
              await nativePlay(p);
            } catch (e) {
              if (context.mounted) snack(context, '$e');
            }
          },
        ),
      if (playable)
        GhostButton(
          label: tr('إيقاف', 'Stop'),
          icon: Icons.stop,
          onTap: nativeStopPlay,
        ),
      PrimaryButton(
        label: tr('حفظ', 'Save'),
        icon: Icons.save_alt,
        onTap: () => saveBytes(context, bytes, fileName, mimeType: mime),
      ),
      GhostButton(
        label: tr('مشاركة', 'Share'),
        icon: Icons.share,
        onTap: () => shareBytes(bytes, fileName, mimeType: mime),
      ),
    ]);
  }
}

class _WavePainter extends CustomPainter {
  final List<(double, double)> peaks;
  final Color color;
  _WavePainter(this.peaks, this.color);
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = math.max(1.0, size.width / peaks.length * 0.7)
      ..strokeCap = StrokeCap.round;
    final mid = size.height / 2;
    for (var i = 0; i < peaks.length; i++) {
      final x = (i + 0.5) * size.width / peaks.length;
      final (lo, hi) = peaks[i];
      canvas.drawLine(
        Offset(x, mid - hi * mid * 0.95),
        Offset(x, mid - lo * mid * 0.95),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_WavePainter old) => old.peaks != peaks;
}

Widget _waveform(WavAudio a, {double height = 110}) => Glass(
  radius: 16,
  padding: const EdgeInsets.all(10),
  child: SizedBox(
    height: height,
    width: double.infinity,
    child: CustomPaint(painter: _WavePainter(waveformPeaks(a, 160), kAccent)),
  ),
);

class _SpectrogramPainter extends CustomPainter {
  final List<Float64List> cols;
  _SpectrogramPainter(this.cols);
  @override
  void paint(Canvas canvas, Size size) {
    if (cols.isEmpty) return;
    var maxV = 0.0;
    for (final c in cols) {
      for (final v in c) {
        maxV = math.max(maxV, v);
      }
    }
    if (maxV <= 0) return;
    final cw = size.width / cols.length;
    const rows = 96;
    final ch = size.height / rows;
    final paint = Paint();
    for (var x = 0; x < cols.length; x++) {
      final bins = cols[x].length;
      for (var r = 0; r < rows; r++) {
        // Log-frequency rows.
        final frac = r / rows;
        final bin = (math.pow(bins, frac)).floor().clamp(1, bins - 1);
        final db = 20 * math.log(cols[x][bin] / maxV + 1e-9) / math.ln10;
        final t = ((db + 80) / 80).clamp(0.0, 1.0);
        paint.color = Color.lerp(
          const Color(0xFF0B1226),
          t > 0.75 ? const Color(0xFFFFD60A) : const Color(0xFF0A84FF),
          t,
        )!;
        canvas.drawRect(
          Rect.fromLTWH(x * cw, size.height - (r + 1) * ch, cw + 0.6, ch + 0.6),
          paint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_SpectrogramPainter old) => old.cols != cols;
}

// ===========================================================================
// Audio edit / inspect tools
// ===========================================================================

enum AudioMode {
  fade,
  trim,
  volume,
  normalize,
  reverse,
  silence,
  speed,
  tempo,
  pitch,
  channels,
  toWav,
  extract,
  inspector,
  waveform,
  spectrogram,
}

class AudioTool extends StatefulWidget {
  final AudioMode mode;
  final String title;
  final PickedInput? input;
  const AudioTool({
    super.key,
    required this.mode,
    required this.title,
    this.input,
  });
  @override
  State<AudioTool> createState() => _AudioToolState();
}

class _AudioToolState extends State<AudioTool> {
  PickedInput? _input;
  WavAudio? _audio;
  WavAudio? _result;
  Uint8List? _outBytes;
  String _outName = 'audio.wav';
  String _outMime = 'audio/wav';
  bool _busy = false;
  String? _error;
  Map<String, dynamic>? _probe;
  List<Float64List> _spec = [];
  final _repaintKey = GlobalKey();

  // Controls (defaults per mode, all shown only where relevant).
  double _start = 0, _end = 0; // trim seconds
  double _fadeIn = 1, _fadeOut = 1;
  int _curve = 2;
  double _gainDb = 0;
  double _targetDb = -1;
  bool _removeDc = true;
  double _thresholdDb = -40, _minSilenceMs = 400, _keepMs = 80;
  double _factor = 1.25;
  double _semitones = 2;
  int _chanMode = 0;
  int _outFormat = 0; // 0 wav, 1 m4a
  int _outRate = 0; // 0 keep

  bool get _isVideoInput =>
      _input != null &&
      ['mp4', 'mkv', 'webm', 'mov', 'avi', '3gp', 'm4v'].contains(_input!.ext);

  @override
  void initState() {
    super.initState();
    if (widget.input != null) {
      _input = widget.input;
      WidgetsBinding.instance.addPostFrameCallback((_) => _load());
    }
  }

  @override
  void dispose() {
    nativeStopPlay();
    super.dispose();
  }

  Future<void> _pick() async {
    final exts = widget.mode == AudioMode.extract
        ? ['mp4', 'mkv', 'webm', 'mov', 'avi', '3gp', 'm4v']
        : [
            'wav',
            'mp3',
            'm4a',
            'aac',
            'ogg',
            'opus',
            'flac',
            'amr',
            'mp4',
            'mkv',
            'webm',
            'mov',
          ];
    final f = await pickOne(extensions: exts);
    if (f == null) return;
    setState(() {
      _input = f;
      _audio = null;
      _result = null;
      _outBytes = null;
      _probe = null;
      _spec = [];
    });
    await _load();
  }

  Future<void> _load() async {
    if (_input == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (widget.mode == AudioMode.inspector) {
        try {
          _probe = await probeMedia(_input!);
        } catch (_) {
          _probe = null; // WAV-only info still shown
        }
      }
      final a = await loadAudio(_input!);
      if (!mounted) return;
      setState(() {
        _audio = a;
        _start = 0;
        _end = a.durationSec;
        if (widget.mode == AudioMode.spectrogram) _spec = spectrogram(a);
      });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  WavAudio _process(WavAudio a) => switch (widget.mode) {
    AudioMode.fade => fadeAudio(
      a,
      fadeInSec: _fadeIn,
      fadeOutSec: _fadeOut,
      curve: _curve,
    ),
    AudioMode.trim => trimAudio(a, _start, _end),
    AudioMode.volume => fadeAudio(
      gainAudio(a, _gainDb),
      fadeInSec: _fadeIn > 0 ? _fadeIn : 0,
      fadeOutSec: _fadeOut > 0 ? _fadeOut : 0,
      curve: _curve,
    ),
    AudioMode.normalize => normalizeAudio(
      a,
      targetDb: _targetDb,
      removeDc: _removeDc,
    ),
    AudioMode.reverse => reverseAudio(a),
    AudioMode.silence => removeSilence(
      a,
      thresholdDb: _thresholdDb,
      minSilenceMs: _minSilenceMs.round(),
      keepMs: _keepMs.round(),
    ),
    AudioMode.speed => resampleSpeed(a, _factor),
    AudioMode.tempo => tempoWsola(a, _factor),
    AudioMode.pitch => pitchShift(a, _semitones),
    AudioMode.channels => channelMode(a, _chanMode),
    AudioMode.toWav || AudioMode.extract =>
      _outRate == 0 ? a : convertRateChannels(a, _outRate, a.channels),
    _ => a,
  };

  Future<void> _run() async {
    final a = _audio;
    if (a == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      // Heavy DSP off the UI isolate would need compute(); clips are
      // typically short, and WSOLA is bounded — run directly but yield first.
      await Future<void>.delayed(const Duration(milliseconds: 30));
      final r = _process(a);
      final wav = encodeWav(r);
      Uint8List bytes = wav;
      var name = '${baseName(_input?.name ?? 'audio')}-${widget.mode.name}.wav';
      var mime = 'audio/wav';
      if (_outFormat == 1) {
        final inP = await _writeTemp(wav, 'wav');
        final outP = await _tempPath('m4a');
        final res = await nativeCall('encodeAac', {
          'path': inP,
          'outPath': outP,
          'bitrate': 192000,
        });
        bytes = await File((res['path'] as String?) ?? outP).readAsBytes();
        name = name.replaceAll('.wav', '.m4a');
        mime = 'audio/mp4';
      }
      if (!mounted) return;
      setState(() {
        _result = r;
        _outBytes = bytes;
        _outName = name;
        _outMime = mime;
      });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _infoText(WavAudio a) {
    final lines = <String>[
      '${tr('الملف', 'File')}: ${_input?.name ?? '-'} (${fmtBytes(_input?.bytes.length ?? 0)})',
      '${tr('المدة', 'Duration')}: ${fmtDuration(a.durationSec)}',
      '${tr('معدل العينة', 'Sample rate')}: ${a.sampleRate} Hz',
      '${tr('القنوات', 'Channels')}: ${a.channels}',
      '${tr('الذروة', 'Peak')}: ${(20 * math.log(a.peak + 1e-12) / math.ln10).toStringAsFixed(1)} dBFS',
      '${tr('RMS', 'RMS')}: ${(20 * math.log(a.rms + 1e-12) / math.ln10).toStringAsFixed(1)} dBFS',
      '${tr('التردد السائد', 'Dominant freq')}: ${dominantFrequency(a).toStringAsFixed(0)} Hz',
    ];
    final p = _probe;
    if (p != null) {
      for (final k in [
        'mime',
        'title',
        'artist',
        'album',
        'bitrate',
        'hasVideo',
      ]) {
        if (p[k] != null && '${p[k]}'.isNotEmpty) lines.add('$k: ${p[k]}');
      }
    }
    return lines.join('\n');
  }

  List<Widget> _controls(WavAudio a) {
    final dur = a.durationSec;
    switch (widget.mode) {
      case AudioMode.fade:
      case AudioMode.volume:
        return [
          if (widget.mode == AudioMode.volume)
            LabeledSlider(
              label: tr('الحجم (ديسيبل)', 'Volume (dB)'),
              value: _gainDb,
              min: -30,
              max: 30,
              divisions: 120,
              format: (v) => '${v.toStringAsFixed(1)} dB',
              onChanged: (v) => setState(() => _gainDb = v),
            ),
          LabeledSlider(
            label: tr('تلاشي البداية', 'Fade in'),
            value: _fadeIn.clamp(0, math.max(0.1, dur)),
            min: 0,
            max: math.max(0.1, dur),
            format: (v) => '${v.toStringAsFixed(1)}s',
            onChanged: (v) => setState(() => _fadeIn = v),
          ),
          LabeledSlider(
            label: tr('تلاشي النهاية', 'Fade out'),
            value: _fadeOut.clamp(0, math.max(0.1, dur)),
            min: 0,
            max: math.max(0.1, dur),
            format: (v) => '${v.toStringAsFixed(1)}s',
            onChanged: (v) => setState(() => _fadeOut = v),
          ),
          SegControl<int>(
            options: [
              (0, tr('خطي', 'Linear')),
              (1, tr('أسي', 'Exp')),
              (2, tr('جيبي', 'Cosine')),
            ],
            value: _curve,
            onChanged: (v) => setState(() => _curve = v),
          ),
        ];
      case AudioMode.trim:
        return [
          LabeledSlider(
            label: tr('البداية', 'Start'),
            value: _start.clamp(0, dur),
            min: 0,
            max: math.max(0.1, dur),
            format: (v) => fmtDuration(v),
            onChanged: (v) => setState(() {
              _start = v;
              if (_end <= _start) _end = math.min(dur, _start + 0.1);
            }),
          ),
          LabeledSlider(
            label: tr('النهاية', 'End'),
            value: _end.clamp(0, dur),
            min: 0,
            max: math.max(0.1, dur),
            format: (v) => fmtDuration(v),
            onChanged: (v) => setState(() {
              _end = v;
              if (_start >= _end) _start = math.max(0, _end - 0.1);
            }),
          ),
          _note(
            tr(
              'المقطع: ${fmtDuration(_end - _start)} من ${fmtDuration(dur)}',
              'Clip: ${fmtDuration(_end - _start)} of ${fmtDuration(dur)}',
            ),
          ),
        ];
      case AudioMode.normalize:
        return [
          LabeledSlider(
            label: tr('الذروة المستهدفة', 'Target peak'),
            value: _targetDb,
            min: -12,
            max: 0,
            divisions: 48,
            format: (v) => '${v.toStringAsFixed(1)} dBFS',
            onChanged: (v) => setState(() => _targetDb = v),
          ),
          SwitchListTile(
            title: Text(tr('إزالة انحراف DC', 'Remove DC offset')),
            value: _removeDc,
            onChanged: (v) => setState(() => _removeDc = v),
          ),
        ];
      case AudioMode.silence:
        return [
          LabeledSlider(
            label: tr('عتبة الصمت', 'Silence threshold'),
            value: _thresholdDb,
            min: -70,
            max: -10,
            divisions: 60,
            format: (v) => '${v.toStringAsFixed(0)} dBFS',
            onChanged: (v) => setState(() => _thresholdDb = v),
          ),
          LabeledSlider(
            label: tr('أقل صمت يُحذف', 'Min silence to cut'),
            value: _minSilenceMs,
            min: 100,
            max: 3000,
            divisions: 29,
            format: (v) => '${v.round()} ms',
            onChanged: (v) => setState(() => _minSilenceMs = v),
          ),
          LabeledSlider(
            label: tr('إبقاء عند الحواف', 'Keep at edges'),
            value: _keepMs,
            min: 0,
            max: 500,
            divisions: 20,
            format: (v) => '${v.round()} ms',
            onChanged: (v) => setState(() => _keepMs = v),
          ),
        ];
      case AudioMode.speed:
      case AudioMode.tempo:
        return [
          LabeledSlider(
            label: widget.mode == AudioMode.speed
                ? tr('السرعة (تتبعها الحدة)', 'Speed (pitch follows)')
                : tr('الإيقاع (حدة ثابتة)', 'Tempo (pitch kept)'),
            value: _factor,
            min: 0.25,
            max: 3,
            divisions: 55,
            format: (v) => '${v.toStringAsFixed(2)}×',
            onChanged: (v) => setState(() => _factor = v),
          ),
          _note(
            tr(
              'المدة الجديدة تقريبًا ${fmtDuration(dur / _factor)}',
              'New duration ≈ ${fmtDuration(dur / _factor)}',
            ),
          ),
        ];
      case AudioMode.pitch:
        return [
          LabeledSlider(
            label: tr('نصف نغمة', 'Semitones'),
            value: _semitones,
            min: -12,
            max: 12,
            divisions: 48,
            format: (v) => '${v > 0 ? '+' : ''}${v.toStringAsFixed(1)} st',
            onChanged: (v) => setState(() => _semitones = v),
          ),
        ];
      case AudioMode.channels:
        return [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final (i, label) in [
                (0, tr('ستيريو ← أحادي', 'Stereo → Mono')),
                (1, tr('أحادي ← ستيريو', 'Mono → Stereo')),
                (2, tr('تبديل يسار/يمين', 'Swap L/R')),
                (3, tr('اليسرى فقط', 'Left only')),
                (4, tr('اليمنى فقط', 'Right only')),
                (5, tr('عكس اليمنى (كاريوكي)', 'Invert right (karaoke)')),
              ])
                ChoiceChip(
                  label: Text(label),
                  selected: _chanMode == i,
                  onSelected: (_) => setState(() => _chanMode = i),
                ),
            ],
          ),
        ];
      case AudioMode.toWav:
      case AudioMode.extract:
        return [
          SegControl<int>(
            options: [
              (0, tr('نفس المعدل', 'Keep rate')),
              (22050, '22.05k'),
              (44100, '44.1k'),
              (48000, '48k'),
            ],
            value: _outRate,
            onChanged: (v) => setState(() => _outRate = v),
          ),
          if (widget.mode == AudioMode.extract)
            _note(
              tr(
                'يُستخرج المسار الصوتي من الفيديو ويُحفظ WAV (أو M4A).',
                'The video soundtrack is extracted and saved as WAV (or M4A).',
              ),
            ),
        ];
      default:
        return [];
    }
  }

  @override
  Widget build(BuildContext context) {
    final a = _audio;
    final isView = [
      AudioMode.inspector,
      AudioMode.waveform,
      AudioMode.spectrogram,
    ].contains(widget.mode);
    return ToolScaffold(
      title: widget.title,
      child: ToolBody(
        children: [
          PickFileCard(
            label: widget.mode == AudioMode.extract
                ? tr('اختر فيديو', 'Pick a video')
                : tr('اختر ملف صوت/فيديو', 'Pick audio/video file'),
            fileName: _input?.name,
            onPick: _pick,
          ),
          _sp(),
          if (_busy) ...[_busyRow(tr('جارٍ العمل…', 'Working…')), _sp()],
          if (_error != null) ...[
            _note('${tr('خطأ', 'Error')}: $_error'),
            _sp(),
          ],
          if (a != null) ...[
            if (widget.mode == AudioMode.spectrogram && _spec.isNotEmpty) ...[
              RepaintBoundary(
                key: _repaintKey,
                child: Glass(
                  radius: 16,
                  padding: const EdgeInsets.all(8),
                  child: SizedBox(
                    height: 220,
                    width: double.infinity,
                    child: CustomPaint(painter: _SpectrogramPainter(_spec)),
                  ),
                ),
              ),
              _sp(),
              _note(
                tr(
                  'المحور الرأسي: التردد (لوغاريتمي) • الأفقي: الزمن • التردد السائد ${dominantFrequency(a).toStringAsFixed(0)} Hz',
                  'Vertical: frequency (log) • Horizontal: time • Dominant ${dominantFrequency(a).toStringAsFixed(0)} Hz',
                ),
              ),
              _sp(),
            ] else if (widget.mode == AudioMode.waveform) ...[
              RepaintBoundary(
                key: _repaintKey,
                child: _waveform(a, height: 170),
              ),
              _sp(),
            ] else ...[
              _waveform(a),
              _sp(),
            ],
            OutputBox(text: _infoText(a), maxLines: 10),
            _sp(),
            ..._controls(a),
            if (_controls(a).isNotEmpty) _sp(),
            if (!isView) ...[
              SegControl<int>(
                options: const [(0, 'WAV'), (1, 'M4A (AAC)')],
                value: _outFormat,
                onChanged: (v) => setState(() => _outFormat = v),
              ),
              _sp(),
              PrimaryButton(
                label: tr('معالجة', 'Process'),
                icon: Icons.auto_fix_high,
                onTap: _busy ? null : _run,
              ),
              _sp(),
            ],
            if (isView)
              _actions([
                GhostButton(
                  label: tr('تشغيل', 'Play'),
                  icon: Icons.play_arrow,
                  onTap: () async {
                    try {
                      final p = await _writeTemp(encodeWav(a), 'wav');
                      await nativePlay(p);
                    } catch (e) {
                      if (context.mounted) snack(context, '$e');
                    }
                  },
                ),
                GhostButton(
                  label: tr('إيقاف', 'Stop'),
                  icon: Icons.stop,
                  onTap: nativeStopPlay,
                ),
                if (widget.mode != AudioMode.inspector)
                  PrimaryButton(
                    label: tr('حفظ كصورة PNG', 'Save as PNG'),
                    icon: Icons.image,
                    onTap: () async {
                      final png = await capturePng(_repaintKey);
                      if (png != null && context.mounted) {
                        await saveBytes(
                          context,
                          png,
                          '${widget.mode.name}.png',
                          mimeType: 'image/png',
                        );
                      }
                    },
                  ),
                if (widget.mode == AudioMode.inspector)
                  GhostButton(
                    label: tr('نسخ المعلومات', 'Copy info'),
                    icon: Icons.copy,
                    onTap: () => copyText(context, _infoText(a)),
                  ),
              ]),
            if (_result != null && _outBytes != null) ...[
              _sp(),
              _waveform(_result!),
              _sp(),
              _note(
                tr(
                  'الناتج: ${fmtDuration(_result!.durationSec)} • ${_result!.sampleRate} Hz • ${_result!.channels} ch • ${fmtBytes(_outBytes!.length)}',
                  'Result: ${fmtDuration(_result!.durationSec)} • ${_result!.sampleRate} Hz • ${_result!.channels} ch • ${fmtBytes(_outBytes!.length)}',
                ),
              ),
              _sp(),
              _ResultBar(
                bytes: _outBytes!,
                fileName: _outName,
                mime: _outMime,
                playable: true,
              ),
            ],
            if (_isVideoInput && widget.mode != AudioMode.extract) ...[
              _sp(),
              _note(
                tr(
                  'تم فك ترميز صوت الفيديو؛ الناتج صوتي فقط.',
                  'Video audio was decoded; output is audio only.',
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }
}

/// Audio joiner: multiple clips, gap / crossfade.
class AudioJoinerTool extends StatefulWidget {
  final String title;
  final PickedInput? input;
  const AudioJoinerTool({super.key, required this.title, this.input});
  @override
  State<AudioJoinerTool> createState() => _AudioJoinerToolState();
}

class _AudioJoinerToolState extends State<AudioJoinerTool> {
  final List<(String, WavAudio)> _clips = [];
  double _gapMs = 0, _xfMs = 0;
  bool _busy = false;
  String? _error;
  Uint8List? _out;
  WavAudio? _result;

  Future<void> _add() async {
    final files = await pickInputs(
      extensions: [
        'wav',
        'mp3',
        'm4a',
        'aac',
        'ogg',
        'opus',
        'flac',
        'mp4',
        'mkv',
        'webm',
        'mov',
      ],
      multiple: true,
    );
    if (files.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      for (final f in files) {
        _clips.add((f.name, await loadAudio(f)));
      }
    } catch (e) {
      _error = '$e';
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _run() async {
    if (_clips.length < 2) return;
    setState(() => _busy = true);
    try {
      await Future<void>.delayed(const Duration(milliseconds: 30));
      final r = joinAudio(
        [for (final c in _clips) c.$2],
        gapMs: _gapMs.round(),
        crossfadeMs: _xfMs.round(),
      );
      setState(() {
        _result = r;
        _out = encodeWav(r);
      });
    } catch (e) {
      setState(() => _error = '$e');
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    return ToolScaffold(
      title: widget.title,
      child: ToolBody(
        children: [
          PrimaryButton(
            label: tr('إضافة مقاطع صوتية', 'Add audio clips'),
            icon: Icons.playlist_add,
            onTap: _busy ? null : _add,
          ),
          _sp(),
          if (_busy) ...[_busyRow(tr('جارٍ العمل…', 'Working…')), _sp()],
          if (_error != null) ...[
            _note('${tr('خطأ', 'Error')}: $_error'),
            _sp(),
          ],
          for (var i = 0; i < _clips.length; i++) ...[
            Glass(
              radius: 14,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              child: Row(
                children: [
                  Text(
                    '${i + 1}.',
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      '${_clips[i].$1} • ${fmtDuration(_clips[i].$2.durationSec)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.arrow_upward, size: 18),
                    onPressed: i == 0
                        ? null
                        : () => setState(() {
                            final t = _clips[i - 1];
                            _clips[i - 1] = _clips[i];
                            _clips[i] = t;
                          }),
                  ),
                  IconButton(
                    icon: const Icon(Icons.delete_outline, size: 18),
                    onPressed: () => setState(() => _clips.removeAt(i)),
                  ),
                ],
              ),
            ),
            _sp(8),
          ],
          LabeledSlider(
            label: tr('فجوة صمت بين المقاطع', 'Silence gap between clips'),
            value: _gapMs,
            min: 0,
            max: 5000,
            divisions: 50,
            format: (v) => '${v.round()} ms',
            onChanged: (v) => setState(() => _gapMs = v),
          ),
          LabeledSlider(
            label: tr('مزج متداخل (Crossfade)', 'Crossfade'),
            value: _xfMs,
            min: 0,
            max: 5000,
            divisions: 50,
            format: (v) => '${v.round()} ms',
            onChanged: (v) => setState(() => _xfMs = v),
          ),
          _sp(),
          PrimaryButton(
            label: tr('دمج', 'Join'),
            icon: Icons.call_merge,
            onTap: _clips.length < 2 || _busy ? null : _run,
          ),
          if (_result != null && _out != null) ...[
            _sp(),
            _waveform(_result!),
            _sp(),
            _ResultBar(
              bytes: _out!,
              fileName: 'joined.wav',
              mime: 'audio/wav',
              playable: true,
            ),
          ],
        ],
      ),
    );
  }
}

// ===========================================================================
// Generators: tone / noise / sweep / binaural / DTMF / metronome
// ===========================================================================

enum GenMode { tone, noise, sweep, binaural, dtmf, metronome }

class GeneratorTool extends StatefulWidget {
  final GenMode mode;
  final String title;
  const GeneratorTool({super.key, required this.mode, required this.title});
  @override
  State<GeneratorTool> createState() => _GeneratorToolState();
}

class _GeneratorToolState extends State<GeneratorTool> {
  double _freq = 440, _seconds = 5, _amp = 0.7;
  int _wave = 0, _noiseKind = 0;
  double _from = 20, _to = 20000;
  bool _log = true;
  double _base = 200, _beat = 10;
  final _digits = TextEditingController(text: '0123456789');
  double _toneMs = 160, _gapMs = 80;
  double _bpm = 100, _beats = 32;
  int _perBar = 4;
  bool _accent = true;
  bool _playing = false;
  Uint8List? _out;
  WavAudio? _result;
  String? _error;
  Timer? _playTimer;

  @override
  void dispose() {
    _digits.dispose();
    _playTimer?.cancel();
    nativeStopPlay();
    super.dispose();
  }

  WavAudio _generate() => switch (widget.mode) {
    GenMode.tone => genTone(
      freq: _freq,
      seconds: _seconds,
      wave: _wave,
      amp: _amp,
      stereo: true,
    ),
    GenMode.noise => genNoise(kind: _noiseKind, seconds: _seconds, amp: _amp),
    GenMode.sweep => genSweep(
      fromHz: _from,
      toHz: _to,
      seconds: _seconds,
      logarithmic: _log,
      amp: _amp,
    ),
    GenMode.binaural => genBinaural(
      baseHz: _base,
      beatHz: _beat,
      seconds: _seconds,
      amp: _amp,
    ),
    GenMode.dtmf => genDtmf(
      _digits.text,
      toneMs: _toneMs.round(),
      gapMs: _gapMs.round(),
    ),
    GenMode.metronome => genMetronome(
      bpm: _bpm.round(),
      beats: _beats.round(),
      beatsPerBar: _perBar,
      accent: _accent,
    ),
  };

  Future<void> _run({bool play = false, bool loop = false}) async {
    try {
      final r = _generate();
      final bytes = encodeWav(r);
      setState(() {
        _result = r;
        _out = bytes;
        _error = null;
      });
      if (play) {
        final p = await _writeTemp(bytes, 'wav');
        await nativePlay(p, loop: loop);
        setState(() => _playing = true);
        _playTimer?.cancel();
        if (!loop) {
          _playTimer = Timer(
            Duration(milliseconds: (r.durationSec * 1000).round() + 300),
            () {
              if (mounted) setState(() => _playing = false);
            },
          );
        }
      }
    } catch (e) {
      setState(() => _error = '$e');
    }
  }

  Future<void> _stop() async {
    await nativeStopPlay();
    _playTimer?.cancel();
    if (mounted) setState(() => _playing = false);
  }

  List<Widget> _controls() {
    final ampSlider = LabeledSlider(
      label: tr('مستوى الصوت', 'Volume'),
      value: _amp,
      min: 0.05,
      max: 1,
      divisions: 19,
      format: (v) => '${(v * 100).round()}%',
      onChanged: (v) => setState(() => _amp = v),
    );
    final secSlider = LabeledSlider(
      label: tr('المدة', 'Duration'),
      value: _seconds,
      min: 1,
      max: widget.mode == GenMode.binaural ? 600 : 60,
      divisions: widget.mode == GenMode.binaural ? 119 : 59,
      format: (v) => fmtDuration(v),
      onChanged: (v) => setState(() => _seconds = v),
    );
    switch (widget.mode) {
      case GenMode.tone:
        return [
          LabeledSlider(
            label: tr('التردد', 'Frequency'),
            value: math.log(_freq) / math.ln10,
            min: 1,
            max: 4.3,
            divisions: 165,
            format: (_) => '${_freq.toStringAsFixed(_freq < 100 ? 1 : 0)} Hz',
            onChanged: (v) =>
                setState(() => _freq = math.pow(10, v).toDouble()),
          ),
          Wrap(
            spacing: 8,
            children: [
              for (final f in [110.0, 220.0, 440.0, 880.0, 1000.0, 4000.0])
                ChoiceChip(
                  label: Text('${f.round()} Hz'),
                  selected: _freq == f,
                  onSelected: (_) => setState(() => _freq = f),
                ),
            ],
          ),
          _sp(),
          SegControl<int>(
            options: [
              (0, tr('جيبية', 'Sine')),
              (1, tr('مربعة', 'Square')),
              (2, tr('منشارية', 'Saw')),
              (3, tr('مثلثة', 'Triangle')),
            ],
            value: _wave,
            onChanged: (v) => setState(() => _wave = v),
          ),
          secSlider,
          ampSlider,
        ];
      case GenMode.noise:
        return [
          SegControl<int>(
            options: [
              (0, tr('أبيض', 'White')),
              (1, tr('وردي', 'Pink')),
              (2, tr('بني', 'Brown')),
            ],
            value: _noiseKind,
            onChanged: (v) => setState(() => _noiseKind = v),
          ),
          secSlider,
          ampSlider,
          _note(
            tr(
              'ضوضاء ستيريو مولّدة محليًا. الوردية أهدأ على الأذن، والبنية أعمق.',
              'Locally generated stereo noise. Pink is gentler, brown is deeper.',
            ),
          ),
        ];
      case GenMode.sweep:
        return [
          LabeledSlider(
            label: tr('من', 'From'),
            value: math.log(_from) / math.ln10,
            min: 1,
            max: 4.3,
            divisions: 165,
            format: (_) => '${_from.round()} Hz',
            onChanged: (v) =>
                setState(() => _from = math.pow(10, v).toDouble()),
          ),
          LabeledSlider(
            label: tr('إلى', 'To'),
            value: math.log(_to) / math.ln10,
            min: 1,
            max: 4.3,
            divisions: 165,
            format: (_) => '${_to.round()} Hz',
            onChanged: (v) => setState(() => _to = math.pow(10, v).toDouble()),
          ),
          SegControl<bool>(
            options: [
              (true, tr('لوغاريتمي', 'Log')),
              (false, tr('خطي', 'Linear')),
            ],
            value: _log,
            onChanged: (v) => setState(() => _log = v),
          ),
          secSlider,
          ampSlider,
          _note(
            tr(
              'ابدأ بصوت منخفض — الترددات العالية قد تكون مزعجة.',
              'Start at low volume — high frequencies can be harsh.',
            ),
          ),
        ];
      case GenMode.binaural:
        return [
          LabeledSlider(
            label: tr('التردد الأساسي', 'Carrier frequency'),
            value: _base,
            min: 40,
            max: 800,
            divisions: 76,
            format: (v) => '${v.round()} Hz',
            onChanged: (v) => setState(() => _base = v),
          ),
          LabeledSlider(
            label: tr('تردد النبض', 'Beat frequency'),
            value: _beat,
            min: 0.5,
            max: 40,
            divisions: 79,
            format: (v) => '${v.toStringAsFixed(1)} Hz',
            onChanged: (v) => setState(() => _beat = v),
          ),
          Wrap(
            spacing: 8,
            children: [
              for (final (hz, label) in [
                (2.0, 'Delta 2'),
                (6.0, 'Theta 6'),
                (10.0, 'Alpha 10'),
                (18.0, 'Beta 18'),
                (35.0, 'Gamma 35'),
              ])
                ChoiceChip(
                  label: Text(label),
                  selected: _beat == hz,
                  onSelected: (_) => setState(() => _beat = hz),
                ),
            ],
          ),
          secSlider,
          ampSlider,
          _note(
            tr(
              'استخدم سماعات: الأذن اليسرى ${_base.round()} Hz واليمنى ${(_base + _beat).round()} Hz.',
              'Use headphones: left ear ${_base.round()} Hz, right ${(_base + _beat).round()} Hz.',
            ),
          ),
        ];
      case GenMode.dtmf:
        return [
          TextField(
            controller: _digits,
            decoration: fieldDeco(
              tr('الأرقام (0-9 * # A-D)', 'Digits (0-9 * # A-D)'),
            ),
            keyboardType: TextInputType.phone,
          ),
          _sp(),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final k in '123A456B789C*0#D'.split(''))
                ActionChip(
                  label: Text(k),
                  onPressed: () async {
                    _digits.text += k;
                    // Audition the single key.
                    final bytes = encodeWav(genDtmf(k));
                    try {
                      await nativePlay(await _writeTemp(bytes, 'wav'));
                    } catch (e) {
                      if (mounted) snack(context, '$e');
                    }
                    setState(() {});
                  },
                ),
              ActionChip(
                label: Text(tr('مسح', 'Clear')),
                onPressed: () => setState(() => _digits.clear()),
              ),
            ],
          ),
          _sp(),
          LabeledSlider(
            label: tr('مدة النغمة', 'Tone length'),
            value: _toneMs,
            min: 50,
            max: 500,
            divisions: 45,
            format: (v) => '${v.round()} ms',
            onChanged: (v) => setState(() => _toneMs = v),
          ),
          LabeledSlider(
            label: tr('الفجوة', 'Gap'),
            value: _gapMs,
            min: 20,
            max: 500,
            divisions: 48,
            format: (v) => '${v.round()} ms',
            onChanged: (v) => setState(() => _gapMs = v),
          ),
        ];
      case GenMode.metronome:
        return [
          LabeledSlider(
            label: 'BPM',
            value: _bpm,
            min: 30,
            max: 260,
            divisions: 230,
            format: (v) => '${v.round()} BPM',
            onChanged: (v) => setState(() => _bpm = v),
          ),
          Wrap(
            spacing: 8,
            children: [
              for (final b in [60.0, 80.0, 100.0, 120.0, 140.0, 180.0])
                ChoiceChip(
                  label: Text('${b.round()}'),
                  selected: _bpm == b,
                  onSelected: (_) => setState(() => _bpm = b),
                ),
            ],
          ),
          _sp(),
          SegControl<int>(
            options: const [(2, '2/4'), (3, '3/4'), (4, '4/4'), (6, '6/8')],
            value: _perBar,
            onChanged: (v) => setState(() => _perBar = v),
          ),
          SwitchListTile(
            title: Text(tr('نبرة على أول الضربة', 'Accent first beat')),
            value: _accent,
            onChanged: (v) => setState(() => _accent = v),
          ),
          LabeledSlider(
            label: tr('عدد الضربات عند الحفظ', 'Beats when saved'),
            value: _beats,
            min: 8,
            max: 256,
            divisions: 31,
            format: (v) => '${v.round()}',
            onChanged: (v) => setState(() => _beats = v),
          ),
        ];
    }
  }

  @override
  Widget build(BuildContext context) {
    return ToolScaffold(
      title: widget.title,
      child: ToolBody(
        children: [
          ..._controls(),
          _sp(),
          _actions([
            PrimaryButton(
              label: _playing ? tr('إيقاف', 'Stop') : tr('تشغيل', 'Play'),
              icon: _playing ? Icons.stop : Icons.play_arrow,
              onTap: _playing
                  ? _stop
                  : () => _run(
                      play: true,
                      loop: widget.mode == GenMode.metronome,
                    ),
            ),
            GhostButton(
              label: tr('توليد', 'Generate'),
              icon: Icons.graphic_eq,
              onTap: () => _run(),
            ),
          ]),
          if (_error != null) ...[
            _sp(),
            _note('${tr('خطأ', 'Error')}: $_error'),
          ],
          if (_result != null && _out != null) ...[
            _sp(),
            _waveform(_result!),
            _sp(),
            _note(
              tr(
                '${fmtDuration(_result!.durationSec)} • WAV • ${fmtBytes(_out!.length)}',
                '${fmtDuration(_result!.durationSec)} • WAV • ${fmtBytes(_out!.length)}',
              ),
            ),
            _sp(),
            _ResultBar(
              bytes: _out!,
              fileName: '${widget.mode.name}.wav',
              mime: 'audio/wav',
              playable: true,
            ),
          ],
        ],
      ),
    );
  }
}

// ===========================================================================
// Pomodoro timer
// ===========================================================================

class PomodoroTool extends StatefulWidget {
  final String title;
  const PomodoroTool({super.key, required this.title});
  @override
  State<PomodoroTool> createState() => _PomodoroToolState();
}

class _PomodoroToolState extends State<PomodoroTool> {
  double _focusMin = 25, _breakMin = 5, _longBreakMin = 15;
  int _rounds = 4;
  int _round = 1;
  int _phase = 0; // 0 focus, 1 break, 2 long break
  int _leftSec = 25 * 60;
  bool _running = false;
  bool _sound = true;
  Timer? _timer;

  int get _phaseTotal =>
      ((_phase == 0
                  ? _focusMin
                  : _phase == 1
                  ? _breakMin
                  : _longBreakMin) *
              60)
          .round();

  String get _phaseLabel => switch (_phase) {
    0 => tr('تركيز', 'Focus'),
    1 => tr('استراحة', 'Break'),
    _ => tr('استراحة طويلة', 'Long break'),
  };

  void _resetPhase() => setState(() => _leftSec = _phaseTotal);

  Future<void> _chime() async {
    if (!_sound) return;
    try {
      final tone = genMetronome(bpm: 120, beats: 3, beatsPerBar: 3);
      await nativePlay(await _writeTemp(encodeWav(tone), 'wav'));
    } catch (_) {}
  }

  void _advance() {
    _chime();
    if (_phase == 0) {
      _phase = _round >= _rounds ? 2 : 1;
    } else {
      if (_phase == 2) {
        _round = 1;
      } else {
        _round++;
      }
      _phase = 0;
    }
    _leftSec = _phaseTotal;
  }

  void _toggle() {
    if (_running) {
      _timer?.cancel();
      setState(() => _running = false);
    } else {
      setState(() => _running = true);
      _timer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        setState(() {
          if (_leftSec > 0) {
            _leftSec--;
          } else {
            _advance();
          }
        });
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final mm = (_leftSec ~/ 60).toString().padLeft(2, '0');
    final ss = (_leftSec % 60).toString().padLeft(2, '0');
    final progress = _phaseTotal == 0 ? 0.0 : 1 - _leftSec / _phaseTotal;
    return ToolScaffold(
      title: widget.title,
      child: ToolBody(
        children: [
          Glass(
            radius: 24,
            padding: const EdgeInsets.all(24),
            child: Column(
              children: [
                SizedBox(
                  width: 190,
                  height: 190,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      SizedBox(
                        width: 190,
                        height: 190,
                        child: CircularProgressIndicator(
                          value: progress,
                          strokeWidth: 10,
                          color: _phase == 0 ? kAccent : kAccent2,
                          backgroundColor: Colors.white.withValues(alpha: 0.12),
                        ),
                      ),
                      Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '$mm:$ss',
                            style: const TextStyle(
                              fontSize: 44,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            '$_phaseLabel • ${tr('جولة', 'Round')} $_round/$_rounds',
                            style: const TextStyle(fontSize: 14),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                _sp(18),
                _actions([
                  PrimaryButton(
                    label: _running
                        ? tr('إيقاف مؤقت', 'Pause')
                        : tr('بدء', 'Start'),
                    icon: _running ? Icons.pause : Icons.play_arrow,
                    onTap: _toggle,
                  ),
                  GhostButton(
                    label: tr('التالي', 'Skip'),
                    icon: Icons.skip_next,
                    onTap: () => setState(_advance),
                  ),
                  GhostButton(
                    label: tr('تصفير', 'Reset'),
                    icon: Icons.restart_alt,
                    onTap: () {
                      _timer?.cancel();
                      setState(() {
                        _running = false;
                        _round = 1;
                        _phase = 0;
                        _leftSec = _phaseTotal;
                      });
                    },
                  ),
                ]),
              ],
            ),
          ),
          _sp(),
          LabeledSlider(
            label: tr('التركيز (دقائق)', 'Focus (minutes)'),
            value: _focusMin,
            min: 5,
            max: 90,
            divisions: 17,
            format: (v) => '${v.round()}',
            onChanged: (v) {
              setState(() => _focusMin = v);
              if (!_running && _phase == 0) _resetPhase();
            },
          ),
          LabeledSlider(
            label: tr('الاستراحة (دقائق)', 'Break (minutes)'),
            value: _breakMin,
            min: 1,
            max: 30,
            divisions: 29,
            format: (v) => '${v.round()}',
            onChanged: (v) => setState(() => _breakMin = v),
          ),
          LabeledSlider(
            label: tr('الاستراحة الطويلة (دقائق)', 'Long break (minutes)'),
            value: _longBreakMin,
            min: 5,
            max: 45,
            divisions: 40,
            format: (v) => '${v.round()}',
            onChanged: (v) => setState(() => _longBreakMin = v),
          ),
          LabeledSlider(
            label: tr(
              'الجولات قبل الاستراحة الطويلة',
              'Rounds before long break',
            ),
            value: _rounds.toDouble(),
            min: 2,
            max: 8,
            divisions: 6,
            format: (v) => '${v.round()}',
            onChanged: (v) => setState(() => _rounds = v.round()),
          ),
          SwitchListTile(
            title: Text(tr('صوت عند انتهاء المرحلة', 'Sound at phase end')),
            value: _sound,
            onChanged: (v) => setState(() => _sound = v),
          ),
          _note(
            tr(
              'يعمل المؤقّت أثناء بقاء الشاشة مفتوحة؛ أبقِ التطبيق في المقدمة.',
              'Timer runs while this screen is open; keep the app in the foreground.',
            ),
          ),
        ],
      ),
    );
  }
}

// ===========================================================================
// GIF tools (image package)
// ===========================================================================

Future<List<PickedInput>> _pickMany(List<String> extensions) =>
    pickInputs(extensions: extensions, multiple: true);

class GifTool extends StatefulWidget {
  final String title;
  final bool extract; // true: GIF -> frames; false: images -> GIF
  final PickedInput? input;
  const GifTool({
    super.key,
    required this.title,
    required this.extract,
    this.input,
  });
  @override
  State<GifTool> createState() => _GifToolState();
}

class _GifToolState extends State<GifTool> {
  final List<PickedInput> _images = [];
  PickedInput? _gif;
  List<Uint8List> _frames = [];
  double _fps = 10, _width = 480;
  int _repeat = 0; // 0 forever
  bool _busy = false;
  String? _error;
  Uint8List? _out;

  @override
  void initState() {
    super.initState();
    if (widget.input != null) {
      if (widget.extract) {
        _gif = widget.input;
        WidgetsBinding.instance.addPostFrameCallback((_) => _extractFrames());
      } else {
        _images.add(widget.input!);
      }
    }
  }

  Future<void> _pickImages() async {
    final files = await _pickMany(['jpg', 'jpeg', 'png', 'webp', 'bmp', 'gif']);
    if (files.isEmpty) return;
    setState(() => _images.addAll(files));
  }

  Future<void> _pickGif() async {
    final f = await pickOne(extensions: ['gif']);
    if (f == null) return;
    setState(() => _gif = f);
    await _extractFrames();
  }

  Future<void> _extractFrames() async {
    if (_gif == null) return;
    setState(() {
      _busy = true;
      _error = null;
      _frames = [];
    });
    try {
      await Future<void>.delayed(const Duration(milliseconds: 30));
      final decoded = img.decodeGif(_gif!.bytes);
      if (decoded == null) {
        throw Exception(tr('ملف GIF غير صالح', 'Invalid GIF file'));
      }
      final frames = decoded.frames.isEmpty ? [decoded] : decoded.frames;
      _frames = [for (final f in frames) img.encodePng(f)];
      if (!mounted) return;
      setState(() {});
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _makeGif() async {
    if (_images.length < 2) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await Future<void>.delayed(const Duration(milliseconds: 30));
      img.Image? anim;
      for (final input in _images) {
        final decoded = img.decodeImage(input.bytes);
        if (decoded == null) {
          throw Exception(
            tr('تعذّرت قراءة ${input.name}', 'Could not decode ${input.name}'),
          );
        }
        var frame = decoded.frames.isNotEmpty ? decoded.frames.first : decoded;
        if (frame.width != _width.round()) {
          frame = img.copyResize(frame, width: _width.round());
        }
        frame.frameDuration = (1000 / _fps).round();
        if (anim == null) {
          anim = frame;
        } else {
          // Match canvas of first frame.
          if (frame.width != anim.width || frame.height != anim.height) {
            final canvas = img.Image(width: anim.width, height: anim.height);
            img.compositeImage(canvas, frame);
            canvas.frameDuration = frame.frameDuration;
            frame = canvas;
          }
          anim.addFrame(frame);
        }
      }
      anim!.loopCount = _repeat; // 0 = loop forever
      final bytes = img.encodeGif(anim);
      if (!mounted) return;
      setState(() => _out = bytes);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.extract) {
      return ToolScaffold(
        title: widget.title,
        child: ToolBody(
          children: [
            PickFileCard(
              label: tr('اختر ملف GIF', 'Pick a GIF'),
              fileName: _gif?.name,
              onPick: _pickGif,
            ),
            _sp(),
            if (_busy) ...[
              _busyRow(tr('جارٍ استخراج الإطارات…', 'Extracting frames…')),
              _sp(),
            ],
            if (_error != null) ...[
              _note('${tr('خطأ', 'Error')}: $_error'),
              _sp(),
            ],
            if (_frames.isNotEmpty) ...[
              _note(
                tr(
                  '${_frames.length} إطارًا. اضغط أي إطار لحفظه PNG.',
                  '${_frames.length} frames. Tap a frame to save it as PNG.',
                ),
              ),
              _sp(),
              GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 3,
                  crossAxisSpacing: 8,
                  mainAxisSpacing: 8,
                ),
                itemCount: _frames.length,
                itemBuilder: (_, i) => PressScale(
                  onTap: () => saveBytes(
                    context,
                    _frames[i],
                    'frame-${i + 1}.png',
                    mimeType: 'image/png',
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: Image.memory(_frames[i], fit: BoxFit.cover),
                  ),
                ),
              ),
              _sp(),
              _actions([
                PrimaryButton(
                  label: tr('حفظ كل الإطارات ZIP', 'Save all frames (ZIP)'),
                  icon: Icons.archive,
                  onTap: () {
                    final archive = Archive();
                    for (var i = 0; i < _frames.length; i++) {
                      archive.addFile(
                        ArchiveFile(
                          'frame-${(i + 1).toString().padLeft(3, '0')}.png',
                          _frames[i].length,
                          _frames[i],
                        ),
                      );
                    }
                    saveBytes(
                      context,
                      Uint8List.fromList(ZipEncoder().encode(archive)),
                      'gif-frames.zip',
                      mimeType: 'application/zip',
                    );
                  },
                ),
                GhostButton(
                  label: tr('مشاركة أول إطار', 'Share first frame'),
                  icon: Icons.share,
                  onTap: () => shareBytes(
                    _frames.first,
                    'frame-1.png',
                    mimeType: 'image/png',
                  ),
                ),
              ]),
            ],
          ],
        ),
      );
    }
    return ToolScaffold(
      title: widget.title,
      child: ToolBody(
        children: [
          PrimaryButton(
            label: tr('إضافة صور', 'Add images'),
            icon: Icons.add_photo_alternate,
            onTap: _busy ? null : _pickImages,
          ),
          _sp(),
          if (_images.isNotEmpty) ...[
            SizedBox(
              height: 84,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: _images.length,
                separatorBuilder: (_, _) => const SizedBox(width: 8),
                itemBuilder: (_, i) => Stack(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: Image.memory(
                        _images[i].bytes,
                        width: 84,
                        height: 84,
                        fit: BoxFit.cover,
                      ),
                    ),
                    PositionedDirectional(
                      end: 2,
                      top: 2,
                      child: GestureDetector(
                        onTap: () => setState(() => _images.removeAt(i)),
                        child: const CircleAvatar(
                          radius: 11,
                          backgroundColor: Colors.black54,
                          child: Icon(
                            Icons.close,
                            size: 14,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            _sp(),
            _note(
              tr(
                '${_images.length} صورة بالترتيب المعروض.',
                '${_images.length} images in shown order.',
              ),
            ),
            _sp(),
          ],
          LabeledSlider(
            label: tr('الإطارات بالثانية', 'Frames per second'),
            value: _fps,
            min: 1,
            max: 30,
            divisions: 29,
            format: (v) => '${v.round()} fps',
            onChanged: (v) => setState(() => _fps = v),
          ),
          LabeledSlider(
            label: tr('العرض (بكسل)', 'Width (px)'),
            value: _width,
            min: 120,
            max: 1080,
            divisions: 24,
            format: (v) => '${v.round()} px',
            onChanged: (v) => setState(() => _width = v),
          ),
          SegControl<int>(
            options: [
              (0, tr('تكرار دائم', 'Loop forever')),
              (1, tr('تكرار مرة', 'Repeat once')),
              (3, tr('تكرار 3 مرات', 'Repeat 3×')),
            ],
            value: _repeat,
            onChanged: (v) => setState(() => _repeat = v),
          ),
          _sp(),
          PrimaryButton(
            label: tr('صنع GIF', 'Make GIF'),
            icon: Icons.gif,
            onTap: _images.length < 2 || _busy ? null : _makeGif,
          ),
          if (_busy) ...[_sp(), _busyRow(tr('جارٍ الترميز…', 'Encoding…'))],
          if (_error != null) ...[
            _sp(),
            _note('${tr('خطأ', 'Error')}: $_error'),
          ],
          if (_out != null) ...[
            _sp(),
            ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: Image.memory(_out!),
            ),
            _sp(),
            _note(fmtBytes(_out!.length)),
            _sp(),
            _ResultBar(
              bytes: _out!,
              fileName: 'animation.gif',
              mime: 'image/gif',
            ),
          ],
        ],
      ),
    );
  }
}

// ===========================================================================
// Video tools (native MediaCodec/MediaMuxer pipeline)
// ===========================================================================

enum VideoMode {
  trim,
  compress,
  resize,
  crop,
  rotateFlip,
  speed,
  mute,
  convert,
  metadata,
  frames,
  thumbnails,
  toGif,
}

class VideoTool extends StatefulWidget {
  final VideoMode mode;
  final String title;
  final PickedInput? input;
  const VideoTool({
    super.key,
    required this.mode,
    required this.title,
    this.input,
  });
  @override
  State<VideoTool> createState() => _VideoToolState();
}

class _VideoToolState extends State<VideoTool> {
  PickedInput? _input;
  String? _inPath;
  Map<String, dynamic>? _probe;
  bool _busy = false;
  String? _error;
  Uint8List? _out;
  String _outName = 'video.mp4';
  String _outMime = 'video/mp4';
  List<Uint8List> _frameImages = [];

  double _start = 0, _end = 0;
  double _scale = 0.5; // compress/resize factor
  double _bitrateMbps = 2;
  double _cropRatio = 1; // w/h, 0 = original
  int _rotate = 0;
  bool _flipH = false, _flipV = false;
  double _speed = 1.5;
  int _outFormat = 0; // 0 mp4, 1 webm
  double _frameCount = 8;
  double _gifFps = 10, _gifWidth = 360, _gifSeconds = 5;

  double get _duration =>
      ((_probe?['durationMs'] as num?)?.toDouble() ?? 0) / 1000;
  int get _vw => (_probe?['width'] as num?)?.toInt() ?? 0;
  int get _vh => (_probe?['height'] as num?)?.toInt() ?? 0;

  @override
  void initState() {
    super.initState();
    if (widget.input != null) {
      _input = widget.input;
      WidgetsBinding.instance.addPostFrameCallback((_) => _load());
    }
  }

  Future<void> _pick() async {
    final f = await pickOne(
      extensions: ['mp4', 'mkv', 'webm', 'mov', 'avi', '3gp', 'm4v', 'ts'],
    );
    if (f == null) return;
    setState(() {
      _input = f;
      _probe = null;
      _out = null;
      _frameImages = [];
    });
    await _load();
  }

  Future<void> _load() async {
    if (_input == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final p = await probeMedia(_input!);
      if (!mounted) return;
      setState(() {
        _probe = p;
        _inPath = p['_path'] as String?;
        _start = 0;
        _end = _duration;
        _gifSeconds = math.min(5, math.max(1, _duration));
      });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _probeText() {
    final p = _probe!;
    String v(String k) => p[k] == null ? '—' : '${p[k]}';
    final lines = <String>[
      '${tr('الملف', 'File')}: ${_input?.name} (${fmtBytes(_input?.bytes.length ?? 0)})',
      '${tr('المدة', 'Duration')}: ${fmtDuration(_duration)}',
      '${tr('الأبعاد', 'Dimensions')}: $_vw×$_vh',
      '${tr('الدوران', 'Rotation')}: ${v('rotation')}°',
      '${tr('معدل البت', 'Bitrate')}: ${p['bitrate'] == null ? '—' : '${((p['bitrate'] as num) / 1000).round()} kbps'}',
      '${tr('فيه صوت', 'Has audio')}: ${v('hasAudio')}',
      '${tr('نوع الفيديو', 'Video codec')}: ${v('videoMime')}',
      '${tr('نوع الصوت', 'Audio codec')}: ${v('audioMime')}',
      '${tr('معدل العينة', 'Sample rate')}: ${v('sampleRate')} Hz',
      '${tr('القنوات', 'Channels')}: ${v('channels')}',
    ];
    for (final k in ['title', 'artist', 'album', 'date', 'location']) {
      if (p[k] != null && '${p[k]}'.isNotEmpty) lines.add('$k: ${p[k]}');
    }
    return lines.join('\n');
  }

  Future<void> _run() async {
    if (_inPath == null) return;
    setState(() {
      _busy = true;
      _error = null;
      _out = null;
      _frameImages = [];
    });
    try {
      switch (widget.mode) {
        case VideoMode.metadata:
          break; // probe already shown
        case VideoMode.frames:
        case VideoMode.thumbnails:
          final count = _frameCount.round();
          final outDir = (await _mediaDir()).path;
          final r = await nativeCall('extractFrames', {
            'path': _inPath,
            'outDir': outDir,
            'count': count,
            'startMs': 0,
            'endMs': (_duration * 1000).round(),
            'maxWidth': widget.mode == VideoMode.thumbnails ? 320 : 1280,
          });
          final paths = (r['paths'] as List?)?.cast<String>() ?? [];
          final images = <Uint8List>[];
          for (final p in paths) {
            images.add(await File(p).readAsBytes());
          }
          if (images.isEmpty) {
            throw Exception(tr('لم تُستخرج إطارات', 'No frames extracted'));
          }
          if (widget.mode == VideoMode.thumbnails) {
            // Composite a contact sheet.
            final decoded = [for (final b in images) img.decodeImage(b)]
                .whereType<img.Image>()
                .toList();
            if (decoded.isEmpty) throw Exception('Could not decode frames');
            final cols = math.sqrt(decoded.length).ceil();
            final rows = (decoded.length / cols).ceil();
            final tw = decoded.first.width, th = decoded.first.height;
            final sheet = img.Image(width: cols * tw, height: rows * th);
            for (var i = 0; i < decoded.length; i++) {
              img.compositeImage(
                sheet,
                decoded[i],
                dstX: (i % cols) * tw,
                dstY: (i ~/ cols) * th,
              );
            }
            _out = img.encodeJpg(sheet, quality: 88);
            _outName = 'thumbnails.jpg';
            _outMime = 'image/jpeg';
          }
          _frameImages = images;
        case VideoMode.toGif:
          final framesWanted = math.max(2, (_gifFps * _gifSeconds).round());
          final outDir = (await _mediaDir()).path;
          final r = await nativeCall('extractFrames', {
            'path': _inPath,
            'outDir': outDir,
            'count': framesWanted,
            'startMs': (_start * 1000).round(),
            'endMs': ((_start + _gifSeconds) * 1000).round(),
            'maxWidth': _gifWidth.round(),
          });
          final paths = (r['paths'] as List?)?.cast<String>() ?? [];
          img.Image? anim;
          for (final p in paths) {
            final decoded = img.decodeImage(await File(p).readAsBytes());
            if (decoded == null) continue;
            decoded.frameDuration = (1000 / _gifFps).round();
            if (anim == null) {
              anim = decoded;
            } else {
              if (decoded.width != anim.width ||
                  decoded.height != anim.height) {
                final canvas = img.Image(
                  width: anim.width,
                  height: anim.height,
                );
                img.compositeImage(canvas, decoded);
                canvas.frameDuration = decoded.frameDuration;
                anim.addFrame(canvas);
              } else {
                anim.addFrame(decoded);
              }
            }
          }
          if (anim == null) {
            throw Exception(tr('لم تُستخرج إطارات', 'No frames extracted'));
          }
          _out = img.encodeGif(anim); // loopCount 0 = forever
          _outName = 'video.gif';
          _outMime = 'image/gif';
        case VideoMode.mute:
          // Lossless remux without audio; fall back to re-encode.
          final outP = await _tempPath('mp4');
          try {
            await nativeCall('remux', {
              'path': _inPath,
              'outPath': outP,
              'includeAudio': false,
              'startMs': 0,
              'endMs': 0,
            });
          } catch (_) {
            await _transcode(outP, mute: true);
          }
          _out = await File(outP).readAsBytes();
          _outName = '${baseName(_input!.name)}-silent.mp4';
          _outMime = 'video/mp4';
        default:
          final ext = _outFormat == 1 && widget.mode == VideoMode.convert
              ? 'webm'
              : 'mp4';
          final outP = await _tempPath(ext);
          await _transcode(outP);
          _out = await File(outP).readAsBytes();
          _outName = '${baseName(_input!.name)}-${widget.mode.name}.$ext';
          _outMime = ext == 'webm' ? 'video/webm' : 'video/mp4';
      }
      if (mounted) setState(() {});
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _transcode(String outP, {bool mute = false}) async {
    var w = _vw, h = _vh;
    var bitrate = 0; // 0 = native default from size
    var crop = 0.0;
    var rotate = 0;
    var speed = 1.0;
    var startMs = 0, endMs = 0;
    switch (widget.mode) {
      case VideoMode.trim:
        startMs = (_start * 1000).round();
        endMs = (_end * 1000).round();
      case VideoMode.compress:
        w = (_vw * _scale).round();
        h = (_vh * _scale).round();
        bitrate = (_bitrateMbps * 1000000).round();
      case VideoMode.resize:
        w = (_vw * _scale).round();
        h = (_vh * _scale).round();
      case VideoMode.crop:
        crop = _cropRatio;
        // Output keeps the longer side, shrinks the other to the ratio.
        if (crop > 0 && _vw > 0 && _vh > 0) {
          if (_vw / _vh > crop) {
            w = (_vh * crop).round();
          } else {
            h = (_vw / crop).round();
          }
        }
      case VideoMode.rotateFlip:
        rotate = _rotate;
        if (_rotate == 90 || _rotate == 270) {
          final t = w;
          w = h;
          h = t;
        }
      case VideoMode.speed:
        speed = _speed;
      case VideoMode.convert:
        break;
      default:
        break;
    }
    // Encoders need even dimensions.
    w = math.max(16, w - w % 2);
    h = math.max(16, h - h % 2);
    await nativeCall('transcodeVideo', {
      'path': _inPath,
      'outPath': outP,
      'width': w,
      'height': h,
      'bitrate': bitrate,
      'startMs': startMs,
      'endMs': endMs,
      'cropRatio': crop,
      'rotate': rotate,
      'flipH': widget.mode == VideoMode.rotateFlip && _flipH,
      'flipV': widget.mode == VideoMode.rotateFlip && _flipV,
      'speed': speed,
      'mute': mute,
      'format': _outFormat == 1 && widget.mode == VideoMode.convert
          ? 'webm'
          : 'mp4',
    });
  }

  List<Widget> _controls() {
    final dur = _duration;
    switch (widget.mode) {
      case VideoMode.trim:
      case VideoMode.toGif:
        return [
          LabeledSlider(
            label: tr('البداية', 'Start'),
            value: _start.clamp(0, math.max(0.1, dur)),
            min: 0,
            max: math.max(0.1, dur),
            format: (v) => fmtDuration(v),
            onChanged: (v) => setState(() {
              _start = v;
              if (_end <= _start) _end = math.min(dur, _start + 0.5);
            }),
          ),
          if (widget.mode == VideoMode.trim)
            LabeledSlider(
              label: tr('النهاية', 'End'),
              value: _end.clamp(0, math.max(0.1, dur)),
              min: 0,
              max: math.max(0.1, dur),
              format: (v) => fmtDuration(v),
              onChanged: (v) => setState(() {
                _end = v;
                if (_start >= _end) _start = math.max(0, _end - 0.5);
              }),
            ),
          if (widget.mode == VideoMode.toGif) ...[
            LabeledSlider(
              label: tr('مدة المقطع', 'Clip length'),
              value: _gifSeconds.clamp(0.5, math.max(0.5, dur)),
              min: 0.5,
              max: math.max(0.5, math.min(30, dur)),
              format: (v) => '${v.toStringAsFixed(1)}s',
              onChanged: (v) => setState(() => _gifSeconds = v),
            ),
            LabeledSlider(
              label: tr('الإطارات بالثانية', 'Frames per second'),
              value: _gifFps,
              min: 2,
              max: 24,
              divisions: 22,
              format: (v) => '${v.round()} fps',
              onChanged: (v) => setState(() => _gifFps = v),
            ),
            LabeledSlider(
              label: tr('العرض (بكسل)', 'Width (px)'),
              value: _gifWidth,
              min: 160,
              max: 720,
              divisions: 14,
              format: (v) => '${v.round()} px',
              onChanged: (v) => setState(() => _gifWidth = v),
            ),
          ],
        ];
      case VideoMode.compress:
        return [
          LabeledSlider(
            label: tr('تصغير الأبعاد', 'Scale down'),
            value: _scale,
            min: 0.2,
            max: 1,
            divisions: 16,
            format: (v) =>
                '${(v * 100).round()}% (${(_vw * v).round()}×${(_vh * v).round()})',
            onChanged: (v) => setState(() => _scale = v),
          ),
          LabeledSlider(
            label: tr('معدل البت', 'Bitrate'),
            value: _bitrateMbps,
            min: 0.3,
            max: 12,
            divisions: 39,
            format: (v) => '${v.toStringAsFixed(1)} Mbps',
            onChanged: (v) => setState(() => _bitrateMbps = v),
          ),
        ];
      case VideoMode.resize:
        return [
          Wrap(
            spacing: 8,
            children: [
              for (final (label, targetW) in [
                ('1080p', 1920),
                ('720p', 1280),
                ('480p', 854),
                ('360p', 640),
                ('240p', 426),
              ])
                ChoiceChip(
                  label: Text(label),
                  selected: _vw > 0 && (_vw * _scale).round() == targetW,
                  onSelected: _vw == 0
                      ? null
                      : (_) =>
                            setState(() => _scale = math.min(1, targetW / _vw)),
                ),
            ],
          ),
          _sp(),
          LabeledSlider(
            label: tr('الحجم', 'Size'),
            value: _scale,
            min: 0.1,
            max: 1,
            divisions: 18,
            format: (v) => '${(_vw * v).round()}×${(_vh * v).round()}',
            onChanged: (v) => setState(() => _scale = v),
          ),
        ];
      case VideoMode.crop:
        return [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final (label, ratio) in [
                ('1:1', 1.0),
                ('4:5', 0.8),
                ('9:16', 9 / 16),
                ('16:9', 16 / 9),
                ('4:3', 4 / 3),
                ('3:4', 3 / 4),
                ('21:9', 21 / 9),
              ])
                ChoiceChip(
                  label: Text(label),
                  selected: (_cropRatio - ratio).abs() < 0.01,
                  onSelected: (_) => setState(() => _cropRatio = ratio),
                ),
            ],
          ),
          _sp(),
          _note(
            tr(
              'قصّ من المنتصف إلى النسبة المختارة مع إعادة ترميز.',
              'Center-crop to the chosen aspect ratio, re-encoded.',
            ),
          ),
        ];
      case VideoMode.rotateFlip:
        return [
          SegControl<int>(
            options: const [
              (0, '0°'),
              (90, '90°'),
              (180, '180°'),
              (270, '270°'),
            ],
            value: _rotate,
            onChanged: (v) => setState(() => _rotate = v),
          ),
          SwitchListTile(
            title: Text(tr('قلب أفقي (مرآة)', 'Flip horizontal (mirror)')),
            value: _flipH,
            onChanged: (v) => setState(() => _flipH = v),
          ),
          SwitchListTile(
            title: Text(tr('قلب رأسي', 'Flip vertical')),
            value: _flipV,
            onChanged: (v) => setState(() => _flipV = v),
          ),
        ];
      case VideoMode.speed:
        return [
          LabeledSlider(
            label: tr('السرعة', 'Speed'),
            value: _speed,
            min: 0.25,
            max: 4,
            divisions: 75,
            format: (v) => '${v.toStringAsFixed(2)}×',
            onChanged: (v) => setState(() => _speed = v),
          ),
          _note(
            tr(
              'يُمدَّد الصوت زمنيًا مع الحفاظ على حدّته قدر الإمكان. المدة الجديدة ≈ ${fmtDuration(dur / _speed)}',
              'Audio is time-stretched to keep its pitch. New duration ≈ ${fmtDuration(dur / _speed)}',
            ),
          ),
        ];
      case VideoMode.convert:
        return [
          SegControl<int>(
            options: const [(0, 'MP4 (H.264+AAC)'), (1, 'WebM (VP9+Opus)')],
            value: _outFormat,
            onChanged: (v) => setState(() => _outFormat = v),
          ),
          _sp(),
          _note(
            tr(
              'يُعاد الترميز بالكامل. ترميز WebM يعتمد على دعم الجهاز وقد يفشل على بعض الأجهزة.',
              'Fully re-encoded. WebM encoding depends on device codec support and may fail on some devices.',
            ),
          ),
        ];
      case VideoMode.frames:
      case VideoMode.thumbnails:
        return [
          LabeledSlider(
            label: tr('عدد الإطارات', 'Frame count'),
            value: _frameCount,
            min: 2,
            max: 60,
            divisions: 58,
            format: (v) => '${v.round()}',
            onChanged: (v) => setState(() => _frameCount = v),
          ),
        ];
      case VideoMode.mute:
        return [
          _note(
            tr(
              'تُنسخ الصورة كما هي دون صوت (دون إعادة ترميز إن أمكن).',
              'Video is copied without audio (no re-encode when possible).',
            ),
          ),
        ];
      case VideoMode.metadata:
        return [];
    }
  }

  @override
  Widget build(BuildContext context) {
    final isMeta = widget.mode == VideoMode.metadata;
    return ToolScaffold(
      title: widget.title,
      child: ToolBody(
        children: [
          PickFileCard(
            label: tr('اختر فيديو', 'Pick a video'),
            fileName: _input?.name,
            onPick: _pick,
          ),
          _sp(),
          if (_busy) ...[
            _busyRow(
              tr(
                'جارٍ العمل… قد يستغرق الفيديو الطويل وقتًا',
                'Working… long videos can take a while',
              ),
            ),
            _sp(),
          ],
          if (_error != null) ...[
            _note('${tr('خطأ', 'Error')}: $_error'),
            _sp(),
          ],
          if (_probe != null) ...[
            OutputBox(text: _probeText(), maxLines: 14),
            _sp(),
            ..._controls(),
            if (_controls().isNotEmpty) _sp(),
            if (!isMeta)
              PrimaryButton(
                label: tr('تنفيذ', 'Run'),
                icon: Icons.movie,
                onTap: _busy ? null : _run,
              ),
            if (isMeta)
              GhostButton(
                label: tr('نسخ المعلومات', 'Copy info'),
                icon: Icons.copy,
                onTap: () => copyText(context, _probeText()),
              ),
          ],
          if (_frameImages.isNotEmpty) ...[
            _sp(),
            GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                crossAxisSpacing: 8,
                mainAxisSpacing: 8,
              ),
              itemCount: _frameImages.length,
              itemBuilder: (_, i) => PressScale(
                onTap: () => saveBytes(
                  context,
                  _frameImages[i],
                  'frame-${i + 1}.jpg',
                  mimeType: 'image/jpeg',
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: Image.memory(_frameImages[i], fit: BoxFit.cover),
                ),
              ),
            ),
            _sp(),
            _note(
              tr(
                'اضغط أي إطار لحفظه. ${_frameImages.length} إطارًا.',
                'Tap a frame to save it. ${_frameImages.length} frames.',
              ),
            ),
          ],
          if (_out != null) ...[
            _sp(),
            if (_outMime.startsWith('image'))
              ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: Image.memory(_out!),
              ),
            _sp(),
            _note(
              tr(
                'الناتج: $_outName • ${fmtBytes(_out!.length)}',
                'Result: $_outName • ${fmtBytes(_out!.length)}',
              ),
            ),
            _sp(),
            _ResultBar(bytes: _out!, fileName: _outName, mime: _outMime),
          ],
        ],
      ),
    );
  }
}

// ===========================================================================
// Capture tools: camera photo/video, voice recorder, screen recorder
// ===========================================================================

enum CaptureMode { photo, video, voice, screen }

class CaptureTool extends StatefulWidget {
  final CaptureMode mode;
  final String title;
  const CaptureTool({super.key, required this.mode, required this.title});
  @override
  State<CaptureTool> createState() => _CaptureToolState();
}

class _CaptureToolState extends State<CaptureTool> {
  bool _busy = false;
  bool _recording = false;
  String? _error;
  Uint8List? _out;
  String _outName = 'capture.jpg';
  String _outMime = 'image/jpeg';
  int _countdown = 3;
  int _countLeft = -1;
  int _voiceFormat = 0; // 0 m4a, 1 wav
  bool _screenMic = false;
  int _elapsed = 0;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _startElapsed() {
    _elapsed = 0;
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _elapsed++);
    });
  }

  String get _elapsedText =>
      '${(_elapsed ~/ 60).toString().padLeft(2, '0')}:${(_elapsed % 60).toString().padLeft(2, '0')}';

  Future<void> _photo() async {
    for (var i = _countdown; i > 0; i--) {
      if (!mounted) return;
      setState(() => _countLeft = i);
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    setState(() {
      _countLeft = -1;
      _busy = true;
      _error = null;
    });
    try {
      final r = await nativeCall('capturePhoto');
      final path = r['path'] as String?;
      if (path == null) {
        throw Exception(tr('أُلغي الالتقاط', 'Capture cancelled'));
      }
      _out = await File(path).readAsBytes();
      _outName = 'photo-${DateTime.now().millisecondsSinceEpoch}.jpg';
      _outMime = 'image/jpeg';
    } catch (e) {
      _error = '$e';
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _video() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = await nativeCall('captureVideo');
      final path = r['path'] as String?;
      if (path == null) {
        throw Exception(tr('أُلغي التسجيل', 'Recording cancelled'));
      }
      _out = await File(path).readAsBytes();
      _outName = 'video-${DateTime.now().millisecondsSinceEpoch}.mp4';
      _outMime = 'video/mp4';
    } catch (e) {
      _error = '$e';
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _toggleVoice() async {
    setState(() => _error = null);
    try {
      if (!_recording) {
        await nativeCall('startVoiceRecord', {
          'format': _voiceFormat == 1 ? 'wav' : 'm4a',
        });
        setState(() => _recording = true);
        _startElapsed();
      } else {
        final r = await nativeCall('stopVoiceRecord');
        _timer?.cancel();
        final path = r['path'] as String?;
        if (path == null) throw Exception(tr('لا تسجيل', 'No recording'));
        _out = await File(path).readAsBytes();
        _outName =
            'voice-${DateTime.now().millisecondsSinceEpoch}.${_voiceFormat == 1 ? 'wav' : 'm4a'}';
        _outMime = _voiceFormat == 1 ? 'audio/wav' : 'audio/mp4';
        setState(() => _recording = false);
      }
    } catch (e) {
      _timer?.cancel();
      if (mounted) {
        setState(() {
          _error = '$e';
          _recording = false;
        });
      }
    }
  }

  Future<void> _toggleScreen() async {
    setState(() => _error = null);
    try {
      if (!_recording) {
        await nativeCall('startScreenRecord', {'withMic': _screenMic});
        setState(() => _recording = true);
        _startElapsed();
      } else {
        final r = await nativeCall('stopScreenRecord');
        _timer?.cancel();
        final path = r['path'] as String?;
        if (path == null) throw Exception(tr('لا تسجيل', 'No recording'));
        _out = await File(path).readAsBytes();
        _outName = 'screen-${DateTime.now().millisecondsSinceEpoch}.mp4';
        _outMime = 'video/mp4';
        setState(() => _recording = false);
      }
    } catch (e) {
      _timer?.cancel();
      if (mounted) {
        setState(() {
          _error = '$e';
          _recording = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return ToolScaffold(
      title: widget.title,
      child: ToolBody(
        children: [
          Glass(
            radius: 24,
            padding: const EdgeInsets.all(24),
            child: Column(
              children: [
                Icon(
                  switch (widget.mode) {
                    CaptureMode.photo => Icons.photo_camera,
                    CaptureMode.video => Icons.videocam,
                    CaptureMode.voice => Icons.mic,
                    CaptureMode.screen => Icons.screen_share,
                  },
                  size: 56,
                  color: _recording ? const Color(0xFFFF453A) : kAccent,
                ),
                _sp(10),
                Text(
                  _countLeft > 0
                      ? '$_countLeft'
                      : _recording
                      ? '${tr('جارٍ التسجيل', 'Recording')} $_elapsedText'
                      : switch (widget.mode) {
                          CaptureMode.photo => tr(
                            'التقط صورة بالكاميرا',
                            'Take a camera photo',
                          ),
                          CaptureMode.video => tr(
                            'سجّل فيديو بالكاميرا',
                            'Record camera video',
                          ),
                          CaptureMode.voice => tr(
                            'سجّل صوتك بالميكروفون',
                            'Record your voice',
                          ),
                          CaptureMode.screen => tr(
                            'سجّل شاشتك',
                            'Record your screen',
                          ),
                        },
                  style: TextStyle(
                    fontSize: _countLeft > 0 ? 48 : 17,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
          _sp(),
          if (widget.mode == CaptureMode.photo) ...[
            LabeledSlider(
              label: tr('العدّ التنازلي (ثوانٍ)', 'Countdown (seconds)'),
              value: _countdown.toDouble(),
              min: 0,
              max: 10,
              divisions: 10,
              format: (v) => '${v.round()}s',
              onChanged: (v) => setState(() => _countdown = v.round()),
            ),
            PrimaryButton(
              label: tr('التقاط', 'Capture'),
              icon: Icons.camera_alt,
              onTap: _busy || _countLeft > 0 ? null : _photo,
            ),
          ],
          if (widget.mode == CaptureMode.video)
            PrimaryButton(
              label: tr('فتح الكاميرا للتسجيل', 'Open camera to record'),
              icon: Icons.videocam,
              onTap: _busy ? null : _video,
            ),
          if (widget.mode == CaptureMode.voice) ...[
            SegControl<int>(
              options: const [(0, 'M4A (AAC)'), (1, 'WAV')],
              value: _voiceFormat,
              onChanged: _recording
                  ? (_) {}
                  : (v) => setState(() => _voiceFormat = v),
            ),
            _sp(),
            PrimaryButton(
              label: _recording
                  ? tr('إيقاف', 'Stop')
                  : tr('بدء التسجيل', 'Start recording'),
              icon: _recording ? Icons.stop : Icons.mic,
              onTap: _toggleVoice,
            ),
          ],
          if (widget.mode == CaptureMode.screen) ...[
            SwitchListTile(
              title: Text(
                tr('تسجيل صوت الميكروفون أيضًا', 'Also record microphone'),
              ),
              value: _screenMic,
              onChanged: _recording
                  ? null
                  : (v) => setState(() => _screenMic = v),
            ),
            PrimaryButton(
              label: _recording
                  ? tr('إيقاف التسجيل', 'Stop recording')
                  : tr('بدء تسجيل الشاشة', 'Start screen recording'),
              icon: _recording ? Icons.stop : Icons.screen_share,
              onTap: _toggleScreen,
            ),
            _sp(),
            _note(
              tr(
                'سيطلب النظام إذن تسجيل الشاشة. أثناء التسجيل يمكنك مغادرة التطبيق؛ عد هنا للإيقاف والحفظ.',
                'The system will ask for screen-capture permission. You can leave the app while recording; come back here to stop and save.',
              ),
            ),
          ],
          if (_busy) ...[
            _sp(),
            _busyRow(tr('بانتظار الكاميرا…', 'Waiting for camera…')),
          ],
          if (_error != null) ...[
            _sp(),
            _note('${tr('خطأ', 'Error')}: $_error'),
          ],
          if (_out != null) ...[
            _sp(),
            if (_outMime.startsWith('image'))
              ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: Image.memory(_out!),
              ),
            _sp(),
            _note('$_outName • ${fmtBytes(_out!.length)}'),
            _sp(),
            _ResultBar(
              bytes: _out!,
              fileName: _outName,
              mime: _outMime,
              playable: _outMime.startsWith('audio'),
            ),
          ],
        ],
      ),
    );
  }
}
