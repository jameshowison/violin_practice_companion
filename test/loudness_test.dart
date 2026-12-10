import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:violin_practice_companion/services/loudness.dart';

Float64List sine(double hz, double amplitude, double seconds, double rate) {
  final n = (seconds * rate).round();
  return Float64List.fromList(List.generate(
      n, (i) => amplitude * math.sin(2 * math.pi * hz * i / rate)));
}

void main() {
  group('Loudness.measure', () {
    // BS.1770's own reference: a full-scale 997 Hz sine in one channel reads
    // −3.01 LKFS. The figures were also checked against ffmpeg's ebur128 on
    // real recordings (agreeing to 0.1 LU at 44.1 and 48 kHz).
    for (final rate in [22050.0, 44100.0, 48000.0]) {
      test('full-scale 997 Hz sine at $rate Hz is −3.01 LUFS', () {
        final l = Loudness.measure(sine(997, 1, 5, rate), rate);
        expect(l.lufs, closeTo(-3.01, 0.05));
        expect(l.peakDb, closeTo(0, 0.01));
      });
    }

    test('20 dB down reads 20 LU down', () {
      final l = Loudness.measure(sine(997, 0.1, 5, 48000), 48000);
      expect(l.lufs, closeTo(-23.01, 0.05));
      expect(l.peakDb, closeTo(-20, 0.01));
    });

    test('the relative gate ignores long silences', () {
      final tone = sine(997, 0.1, 5, 48000);
      final padded = Float64List(tone.length * 3)..setAll(tone.length, tone);
      // Not exactly −23.01: the blocks straddling each edge are part tone,
      // and pass the gate (−23.26, as the standard has it).
      expect(Loudness.measure(padded, 48000).lufs, closeTo(-23.01, 0.3));
    });

    test('silence and too-short audio have no loudness', () {
      expect(Loudness.measure(Float64List(48000), 48000).lufs,
          double.negativeInfinity);
      expect(Loudness.measure(sine(997, 1, 0.3, 48000), 48000).lufs,
          double.negativeInfinity);
    });
  });

  group('gainToTarget', () {
    test('brings a quiet source up to the target', () {
      expect(const Loudness(-39.9, -23.3).gainToTarget(), closeTo(19.9, 1e-9));
    });

    test('brings a loud source down', () {
      expect(const Loudness(-15, -1).gainToTarget(), closeTo(-5, 1e-9));
    });

    test('leans on the limiter for a peak, up to maxLimitDb', () {
      // Wants +10, taking the peak 5.5 dB past the ceiling: the limiter
      // takes that, so the whole gain goes through.
      expect(const Loudness(-30, -6).gainToTarget(), closeTo(10, 1e-9));
      // Galopede's in-app demo: wants +27, but that would need 9.4 dB of
      // limiting, so it stops at 6.
      expect(const Loudness(-47, -19.1).gainToTarget(), closeTo(23.6, 1e-9));
    });

    test('never turns a quiet source down for its peak', () {
      // Perpetual Motion's teacher video: under the target, peak over the
      // ceiling. It was once turned down 2.1 dB, away from the target; with
      // the limiter it comes up instead.
      expect(const Loudness(-21.5, 0.6).gainToTarget(), closeTo(1.5, 1e-9));
      // A peak already past what the limiter may take: left as it is.
      expect(const Loudness(-25, 4.5).gainToTarget(), 0);
      expect(const Loudness(-25, 6).gainToTarget(), 0);
    });

    test('a loud source is turned down whatever its peak', () {
      expect(const Loudness(-15, 2).gainToTarget(), closeTo(-5, 1e-9));
    });

    test('leaves a source within the tolerance alone', () {
      expect(const Loudness(-19, -6).gainToTarget(), 0);
      expect(const Loudness(-21.4, -6).gainToTarget(), 0);
    });

    test('leaves silence alone', () {
      expect(const Loudness(double.negativeInfinity, double.negativeInfinity)
          .gainToTarget(), 0);
    });
  });
}
