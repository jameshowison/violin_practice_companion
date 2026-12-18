import 'package:musicxml_tools/musicxml_tools.dart' show PlayingPlan;
import 'package:score_sync/score_sync.dart' show ScoreAudioAnchor;

import 'midi_generator.dart';

/// A play-along backing track timed from its session's melody track
/// (`PieceMedia.timingFrom`; docs/plan.md §0).
///
/// Teachers' play-along sets are studio stems: the melody track and the
/// backing track (the accompaniment, no melody, the tune played through two
/// or three times) were recorded to one clock and exported from one start.
/// So the melody's alignment IS the backing's first pass, with no offset,
/// and each later pass is the same shifted by one pass. Measured on three
/// such sets (2026-12-18; docs/plan.md §0): the passes start a whole
/// number of bars apart to within ~25 ms on average, the band wandering
/// up to ±60–90 ms inside a pass, which no stretch fixes and a cursor
/// doesn't show.
///
/// One pass lasts differently in the score and in the recording when the
/// tune has a pickup. The score's timeline plays the pickup again at each
/// pass's start, after the last bar (as `PlayingPlan.passes` lays passes end
/// to end); the band plays it inside the last bar, over its held note. So
/// in the score a pass is [MidiData.totalDurationSeconds], and in the
/// recording it is that less the pickup ([passPeriodScoreSeconds]), at the
/// melody's tempo. A tune whose last bar is written short, to make up the
/// pickup, already has a whole number of bars and loses nothing.

/// The share of a bar below which the first bar is a pickup and the last
/// bar is short. Generous, since a scanned bar is exactly full or not.
const double _fullBar = 0.98;

/// How long one pass of [onePass] (a timeline of one pass, as the melody
/// track was aligned with) lasts when the tune goes round again: its whole
/// length, less a pickup, plus whatever a short last bar leaves for the
/// pickup to fill. In [onePass]'s seconds. Null for a timeline of fewer than
/// two bars, which has no bar length to judge a pickup by.
double? passPeriodScoreSeconds(MidiData onePass) {
  final on = onePass.measureOnsetSeconds;
  final total = onePass.totalDurationSeconds;
  if (on.length < 2 || total <= 0) return null;
  final lengths = [
    for (var i = 0; i < on.length; i++)
      (i + 1 < on.length ? on[i + 1] : total) - on[i],
  ];
  final bar = ([...lengths]..sort())[lengths.length ~/ 2];
  if (bar <= 0) return null;
  final pickup = lengths.first < bar * _fullBar ? lengths.first : 0.0;
  final short = lengths.last < bar * _fullBar ? bar - lengths.last : 0.0;
  return total - pickup + short;
}

/// The recording's seconds per score second over [anchors]: the slope of
/// the least-squares line through them, the melody track's average tempo
/// against the timeline. Null for fewer than two anchors, or all at one
/// score time.
double? recordingSecondsPerScoreSecond(List<ScoreAudioAnchor> anchors) {
  if (anchors.length < 2) return null;
  final n = anchors.length.toDouble();
  var sx = 0.0, sy = 0.0;
  for (final a in anchors) {
    sx += a.scoreMs / 1000;
    sy += a.audioSec;
  }
  final mx = sx / n, my = sy / n;
  var sxx = 0.0, sxy = 0.0;
  for (final a in anchors) {
    final dx = a.scoreMs / 1000 - mx;
    sxx += dx * dx;
    sxy += dx * (a.audioSec - my);
  }
  if (sxx <= 0) return null;
  final b = sxy / sxx;
  return b > 0 ? b : null;
}

/// The backing track's anchors: [melody] (the melody track's, on
/// [onePass]'s timeline) for the first pass, then shifted by one pass of
/// the score and one pass of the recording for each of the [passes] after,
/// on the timeline of the melody's plan with that many passes. Null when
/// [melody] or [onePass] can't give a pass length.
List<ScoreAudioAnchor>? stemAnchors(
    List<ScoreAudioAnchor> melody, MidiData onePass, int passes) {
  final periodScore = passPeriodScoreSeconds(onePass);
  final rate = recordingSecondsPerScoreSecond(melody);
  if (periodScore == null || rate == null) return null;
  final scoreStepMs = onePass.totalDurationSeconds * 1000;
  final audioStep = periodScore * rate;
  return [
    for (var k = 0; k < passes; k++)
      for (final a in melody)
        ScoreAudioAnchor(a.scoreMs + k * scoreStepMs, a.audioSec + k * audioStep),
  ];
}

/// How many times a backing track of [backingSeconds] plays the tune, from
/// the melody track's [melodySeconds] (one pass, with the same count-in and
/// a held last note): the nearer whole number of their ratio, at least one.
/// A suggestion for a person to correct: the count-in and the ring at the
/// end count once in each file, so the ratio runs a little under (2.8 for
/// three passes of 64 s with a 4 s count-in).
int suggestedPasses(double backingSeconds, double melodySeconds) {
  if (melodySeconds <= 0 || backingSeconds <= 0) return 1;
  return (backingSeconds / melodySeconds).round().clamp(1, PlayingPlan.maxCount);
}
