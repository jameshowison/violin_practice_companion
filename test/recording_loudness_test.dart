import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:violin_practice_companion/services/recording_loudness.dart';
import 'package:violin_practice_companion/services/trim_window.dart';

/// [seconds] of mono audio at [rate]: a 440 Hz tone wherever [loud] says,
/// near-silence elsewhere.
Float64List _tone(double seconds, bool Function(double t) loud,
    {double rate = 8000}) {
  final n = (seconds * rate).round();
  final out = Float64List(n);
  for (var i = 0; i < n; i++) {
    final t = i / rate;
    out[i] = loud(t) ? 0.5 * math.sin(2 * math.pi * 440 * t) : 0.0005;
  }
  return out;
}

void main() {
  group('LoudnessEnvelope', () {
    test('levels are 0–1, loud where the tone is and low in the silence', () {
      final env = LoudnessEnvelope.fromSamples(
          _tone(4, (t) => t >= 1 && t < 3), 8000);
      expect(env.durationSeconds, closeTo(4, 1e-9));
      expect(env.levels.length, closeTo(200, 1));
      expect(env.peakBetween(1.5, 2.5), greaterThan(0.9));
      expect(env.peakBetween(0.1, 0.8), lessThan(0.1));
      expect(env.meanBetween(0.5, 1.5), closeTo(0.5, 0.1));
      expect(env.levels.every((v) => v >= 0 && v <= 1), isTrue);
    });

    test('snaps to where the sound starts and where it stops', () {
      final env = LoudnessEnvelope.fromSamples(
          _tone(5, (t) => t >= 1 && t < 3), 8000);
      expect(env.snapPoints.any((p) => (p - 1).abs() < 0.05), isTrue,
          reason: 'start of sound: ${env.snapPoints}');
      expect(env.snapPoints.any((p) => (p - 3).abs() < 0.05), isTrue,
          reason: 'start of silence: ${env.snapPoints}');
      expect(env.snapPoints, orderedEquals([...env.snapPoints]..sort()));
    });

    test('a silent file is flat and has nothing to snap to', () {
      final env = LoudnessEnvelope.fromSamples(Float64List(8000), 8000);
      expect(env.levels.every((v) => v == 0), isTrue);
      expect(env.snapPoints, isEmpty);
    });

    test('peakBetween of an empty envelope is 0', () {
      final env = LoudnessEnvelope.fromSamples(Float64List(0), 8000);
      expect(env.peakBetween(0, 1), 0);
    });
  });

  test('levelsFromRms is relative to the loud level, not one click', () {
    final rms = Float64List.fromList([...List.filled(99, 0.1), 10.0]);
    final levels = levelsFromRms(rms);
    // The 98th percentile is 0.1, so the ordinary frames are full height
    // and the click can't be louder than that.
    expect(levels.first, closeTo(1, 1e-6));
    expect(levels.last, 1);
  });

  test('silenceEdges ignores a gap shorter than the minimum', () {
    final levels = Float32List.fromList(
        [1, 1, 0, 1, 1, 0, 0, 0, 0, 0, 1, 1].map((v) => v.toDouble()).toList());
    expect(silenceEdges(levels, 0.1), [closeTo(0.5, 1e-9), closeTo(1.0, 1e-9)]);
  });

  group('snapTarget', () {
    const points = [1.0, 2.0, 5.0];
    test('the nearest point within tolerance', () {
      expect(snapTarget(1.9, points, 0.2), 2.0);
      expect(snapTarget(2.15, points, 0.2), 2.0);
      expect(snapTarget(1.45, points, 0.6), 1.0);
    });
    test('nothing out of reach', () {
      expect(snapTarget(3.5, points, 0.2), isNull);
      expect(snapTarget(1, const [], 1), isNull);
      expect(snapTarget(1, points, 0), isNull);
    });
  });

  group('TrimWindow', () {
    test('starts from the stored window, or the whole recording', () {
      final w = TrimWindow.initial(duration: 60);
      expect((w.start, w.end), (0, 60));
      final s = TrimWindow.initial(start: 5, end: 50, duration: 60);
      expect((s.start, s.end), (5, 50));
      final bad = TrimWindow.initial(start: 70, end: 90, duration: 60);
      expect(bad.end, 60);
      expect(bad.start, 60 - TrimWindow.minGap);
    });

    test('edges clamp to the recording and keep the minimum gap', () {
      var w = TrimWindow.initial(duration: 60);
      w = w.withEdge(TrimEdge.start, -3);
      expect(w.start, 0);
      w = w.withEdge(TrimEdge.end, 99);
      expect(w.end, 60);
      w = w.withEdge(TrimEdge.end, 10).withEdge(TrimEdge.start, 20);
      expect(w.start, 10 - TrimWindow.minGap);
      w = w.withEdge(TrimEdge.end, 0);
      expect(w.end, w.start + TrimWindow.minGap);
    });

    test('stores null for an end left at the recording\'s own end', () {
      final w = TrimWindow.initial(duration: 60);
      expect(w.stored, (start: null, end: null));
      final t = w.withEdge(TrimEdge.start, 4.567).withEdge(TrimEdge.end, 59.99);
      expect(t.stored, (start: 4.57, end: null));
      expect(t.whole.stored, (start: null, end: null));
    });
  });

  group('ThrottledSeeker', () {
    test('one seek in flight; of the requests meanwhile only the latest',
        () async {
      final sent = <int>[];
      final gates = <Completer<void>>[];
      final seeker = ThrottledSeeker((d) {
        sent.add(d.inMilliseconds);
        final c = Completer<void>();
        gates.add(c);
        return c.future;
      });
      final first = seeker.request(const Duration(milliseconds: 100));
      unawaited(seeker.request(const Duration(milliseconds: 200)));
      final last = seeker.request(const Duration(milliseconds: 300));
      expect(sent, [100]);
      gates[0].complete();
      await pumpEventQueue();
      expect(sent, [100, 300]);
      expect(seeker.busy, isTrue);
      gates[1].complete();
      await first;
      await last;
      expect(sent, [100, 300]);
      expect(seeker.busy, isFalse);
    });
  });
}
