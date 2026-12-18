import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:toolbox/cat_media.dart';
import 'package:toolbox/tools_media.dart';

WavAudio sine({
  double freq = 440,
  double seconds = 1,
  int rate = 44100,
  int channels = 1,
  double amp = 0.5,
}) {
  final n = (seconds * rate).round();
  final s = Float64List(n * channels);
  for (var i = 0; i < n; i++) {
    final v = amp * math.sin(2 * math.pi * freq * i / rate);
    for (var c = 0; c < channels; c++) {
      s[i * channels + c] = v;
    }
  }
  return WavAudio(rate, channels, s);
}

void main() {
  group('catalogue', () {
    test('exactly 42 tools with unique slug ids', () {
      expect(catMedia.length, 42);
      expect(catMedia.map((t) => t.id).toSet().length, 42);
      for (final t in catMedia) {
        expect(t.nameEn, isNotEmpty);
        expect(t.nameAr, isNotEmpty);
        expect(t.descEn, isNotEmpty);
        expect(t.descAr, isNotEmpty);
        expect(t.keywords, isNotEmpty);
      }
    });
  });

  group('WAV codec', () {
    test('round-trips 16-bit stereo', () {
      final a = sine(channels: 2, seconds: 0.5);
      final bytes = encodeWav(a);
      expect(isWavBytes(bytes), isTrue);
      final b = decodeWav(bytes);
      expect(b.sampleRate, 44100);
      expect(b.channels, 2);
      expect(b.frames, a.frames);
      for (var i = 0; i < a.samples.length; i += 997) {
        expect(b.samples[i], closeTo(a.samples[i], 0.001));
      }
    });

    test('rejects non-WAV', () {
      expect(() => decodeWav(Uint8List(100)), throwsFormatException);
    });
  });

  group('DSP', () {
    test('trim', () {
      final r = trimAudio(sine(seconds: 2), 0.5, 1.5);
      expect(r.durationSec, closeTo(1.0, 0.01));
    });

    test('fade starts and ends near zero', () {
      final r = fadeAudio(sine(), fadeInSec: 0.2, fadeOutSec: 0.2);
      expect(r.samples.first.abs(), lessThan(0.01));
      expect(r.samples.last.abs(), lessThan(0.05));
      expect(r.peak, greaterThan(0.4));
    });

    test('gain +6dB roughly doubles amplitude', () {
      final r = gainAudio(sine(amp: 0.25), 6);
      expect(r.peak, closeTo(0.5, 0.03));
    });

    test('normalize to -1 dBFS and removes DC', () {
      final a = sine(amp: 0.1);
      for (var i = 0; i < a.samples.length; i++) {
        a.samples[i] += 0.05;
      }
      final r = normalizeAudio(a, targetDb: -1);
      expect(r.peak, closeTo(math.pow(10, -1 / 20), 0.02));
    });

    test('reverse', () {
      final a = WavAudio(8000, 1, Float64List.fromList([0.1, 0.2, 0.3]));
      expect(reverseAudio(a).samples, [0.3, 0.2, 0.1]);
    });

    test('remove silence cuts the gap', () {
      final loud = sine(seconds: 0.5, amp: 0.8);
      final silence = Float64List(44100); // 1s
      final joined = WavAudio(
        44100,
        1,
        Float64List.fromList([...loud.samples, ...silence, ...loud.samples]),
      );
      final r = removeSilence(joined, thresholdDb: -40, minSilenceMs: 300);
      expect(r.durationSec, lessThan(1.5));
      expect(r.durationSec, greaterThan(0.9));
    });

    test('speed 2x halves duration and doubles pitch', () {
      final r = resampleSpeed(sine(freq: 440, seconds: 1), 2);
      expect(r.durationSec, closeTo(0.5, 0.02));
      expect(dominantFrequency(r), closeTo(880, 30));
    });

    test('tempo 2x halves duration, keeps pitch', () {
      final r = tempoWsola(sine(freq: 440, seconds: 2), 2);
      expect(r.durationSec, closeTo(1.0, 0.05));
      expect(dominantFrequency(r), closeTo(440, 40));
    });

    test('tempo 0.5x doubles duration, keeps pitch', () {
      final r = tempoWsola(sine(freq: 330, seconds: 1), 0.5);
      expect(r.durationSec, closeTo(2.0, 0.08));
      expect(dominantFrequency(r), closeTo(330, 40));
    });

    test('pitch shift +12 semitones doubles frequency, same duration', () {
      final r = pitchShift(sine(freq: 440, seconds: 1), 12);
      expect(r.durationSec, closeTo(1.0, 0.08));
      expect(dominantFrequency(r), closeTo(880, 60));
    });

    test('channel modes', () {
      final stereo = WavAudio(8000, 2, Float64List.fromList([1, -1, 0.5, 0.5]));
      expect(channelMode(stereo, 0).samples, [0.0, 0.5]); // mono mix
      expect(channelMode(stereo, 2).samples, [-1, 1, 0.5, 0.5]); // swap
      expect(channelMode(stereo, 3).samples, [1, 0.5]); // left
      expect(channelMode(stereo, 4).samples, [-1, 0.5]); // right
      final dup = channelMode(channelMode(stereo, 3), 1);
      expect(dup.channels, 2);
      expect(dup.samples, [1, 1, 0.5, 0.5]);
    });

    test('join with gap and crossfade', () {
      final a = sine(seconds: 0.5);
      final withGap = joinAudio([a, a], gapMs: 500);
      expect(withGap.durationSec, closeTo(1.5, 0.02));
      final withXf = joinAudio([a, a], crossfadeMs: 200);
      expect(withXf.durationSec, closeTo(0.8, 0.02));
    });

    test('waveform peaks bounded', () {
      final peaks = waveformPeaks(sine(amp: 0.8), 50);
      expect(peaks.length, 50);
      for (final (lo, hi) in peaks) {
        expect(lo, greaterThanOrEqualTo(-0.81));
        expect(hi, lessThanOrEqualTo(0.81));
      }
    });

    test('FFT finds sine peak', () {
      expect(dominantFrequency(sine(freq: 1000)), closeTo(1000, 25));
      final spec = spectrogram(sine(seconds: 1));
      expect(spec, isNotEmpty);
      expect(spec.first.length, 512);
    });
  });

  group('generators', () {
    test('tone frequency and duration', () {
      final t = genTone(freq: 660, seconds: 1);
      expect(t.durationSec, closeTo(1, 0.01));
      expect(dominantFrequency(t), closeTo(660, 25));
    });

    test('noise kinds are bounded and non-silent', () {
      for (final kind in [0, 1, 2]) {
        final n = genNoise(kind: kind, seconds: 1, amp: 0.6);
        expect(n.channels, 2);
        expect(n.peak, closeTo(0.6, 0.05));
        expect(n.rms, greaterThan(0.05));
      }
    });

    test('sweep duration', () {
      expect(genSweep(seconds: 2).durationSec, closeTo(2, 0.01));
    });

    test('binaural is stereo with different channels', () {
      final b = genBinaural(baseHz: 200, beatHz: 10, seconds: 1);
      expect(b.channels, 2);
      var diff = 0.0;
      for (var i = 0; i < b.frames; i++) {
        diff += (b.samples[i * 2] - b.samples[i * 2 + 1]).abs();
      }
      expect(diff, greaterThan(1));
    });

    test('DTMF digits produce expected length and tones', () {
      final d = genDtmf('12', toneMs: 100, gapMs: 50);
      expect(d.durationSec, closeTo(0.3, 0.01));
      expect(d.peak, greaterThan(0.3));
      expect(dtmfFreqs['5'], (770.0, 1336.0));
    });

    test('metronome beats at BPM', () {
      final m = genMetronome(bpm: 120, beats: 8);
      expect(m.durationSec, closeTo(4, 0.02));
      expect(m.peak, greaterThan(0.5));
    });
  });
}
