import 'midi_generator.dart';

/// One stretch of the practice timeline that the recording plays straight
/// through: practice seconds [practiceStart]..[practiceEnd] are heard at
/// the recording's score-seconds from [recordedStart] on (both timelines at
/// the same tempo, so a second is a second).
typedef PracticeSegment = ({
  double practiceStart,
  double practiceEnd,
  double recordedStart,
});

/// How a practice timeline that reuses a recording's passes
/// (`PlayingPlan.practiceTimes`) is heard: as stretches of the recorded
/// timeline, with a jump back at each seam (docs/plan.md §10.1).
///
/// Score-seconds on two timelines. The PRACTICE timeline is what playback
/// lays out and the cursor, selections and loops walk; the RECORDED one is
/// what the recording's anchors were aligned on. Within a segment one is
/// the other shifted; where consecutive practice bars are not consecutive
/// in the recording (the `:|` going back), a new segment starts, and the
/// player seeks there.
class PracticeSeams {
  final List<PracticeSegment> segments;

  const PracticeSeams(this.segments);

  /// From the practice timeline [practice], the recorded timeline
  /// [recorded], and for each practice slot the recorded slot it is heard
  /// in ([map], from `ParsedPiece.practiceMap`). Null when that is no
  /// reuse at all: one segment, on the recording's own times.
  static PracticeSeams? build(
      MidiData practice, MidiData recorded, List<int> map) {
    final p = practice.measureOnsetSeconds, r = recorded.measureOnsetSeconds;
    if (p.isEmpty || map.length != p.length) return null;
    double pEnd(int slot) =>
        slot + 1 < p.length ? p[slot + 1] : practice.totalDurationSeconds;
    final segments = <PracticeSegment>[];
    var first = 0;
    for (var i = 1; i <= p.length; i++) {
      if (i < p.length && map[i] == map[i - 1] + 1) continue;
      final at = map[first];
      if (at < 0 || at >= r.length) return null;
      segments.add((
        practiceStart: p[first],
        practiceEnd: pEnd(i - 1),
        recordedStart: r[at],
      ));
      first = i;
    }
    if (segments.length == 1 &&
        (segments.single.recordedStart - segments.single.practiceStart).abs() <
            1e-9) {
      return null;
    }
    return PracticeSeams(segments);
  }

  /// The segment practice second [t] is in: the last starting at or before
  /// it (the first, before the start). With [end], a [t] on a seam belongs
  /// to the segment it ends, as a selection's end does.
  int indexAt(double t, {bool end = false}) {
    var i = 0;
    for (var k = 1; k < segments.length; k++) {
      final s = segments[k].practiceStart;
      if (end ? s < t - 1e-9 : s <= t + 1e-9) i = k;
    }
    return i;
  }

  /// Practice second [t] as heard in segment [i], on the recorded timeline.
  double toRecorded(double t, int i) =>
      segments[i].recordedStart + (t - segments[i].practiceStart);

  /// Recorded second [r], heard in segment [i], on the practice timeline.
  double toPractice(double r, int i) =>
      segments[i].practiceStart + (r - segments[i].recordedStart);

  /// Where segment [i] ends on the recorded timeline: its seam.
  double recordedEnd(int i) => toRecorded(segments[i].practiceEnd, i);

  bool isLast(int i) => i >= segments.length - 1;
}
