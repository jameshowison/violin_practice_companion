import 'dart:math' as math;
import 'dart:typed_data';

import 'alignment_profile.dart';
import 'audio_chroma_features.dart';
import 'dtw_align.dart';
import 'score_chroma_reference.dart';
import 'score_timing.dart';

/// One (score-timeline-millisecond, real-audio-second) calibration point.
/// [scoreMs] is in the timeline generated at [AutoAlignmentResult.generationBpm]
/// — a caller must lay the score out again at that same BPM to get a
/// highlight-event timeline these anchors are consistent with.
class ScoreAudioAnchor {
  final double scoreMs;
  final double audioSec;

  const ScoreAudioAnchor(this.scoreMs, this.audioSec);
}

class AutoAlignmentResult {
  /// One anchor per performed measure, plus those
  /// [ScoreAligner.restsAbsorbPauses] adds inside a paused run where
  /// the music starts and stops sounding; sorted by
  /// [ScoreAudioAnchor.audioSec].
  final List<ScoreAudioAnchor> anchors;

  /// The arbitrary tempo the reference timeline (and hence [anchors]'
  /// `scoreMs`) was generated at — must be reused by playback so its
  /// highlight-event timeline lines up with these anchors.
  final int generationBpm;

  /// Mean per-frame DTW cost (cosine distance) along the alignment path —
  /// see [DtwResult.averageCost]. No fixed pass/fail threshold; useful for
  /// logging/diagnostics, not as a hard gate.
  final double averageDtwCost;

  /// True if [anchors] shows the anchor-compression signature described in
  /// docs/audio-sync-dtw-anchor-compression.md — see
  /// [ScoreAligner.hasCompressedRun]. The confirmed case of this
  /// (Salt Creek) turned out to be a genuinely wrong score, not a DTW quirk —
  /// a missing first/second-ending distinction had produced extra, duplicate
  /// measures — so this is surfaced to the user to review rather than
  /// silently "fixed" by discarding anchors.
  final bool hasCompressedAnchors;

  const AutoAlignmentResult(
    this.anchors,
    this.generationBpm,
    this.averageDtwCost, {
    this.hasCompressedAnchors = false,
  });
}

/// Aligns a piece's score to a real recording of it, fully on-device: builds
/// a symbolic reference chroma curve directly from the score's own notes (no
/// audio synthesis), extracts real chroma from the recording, runs DTW
/// between them, and reads each measure's real-audio timestamp off the warp
/// path. Only measure-level granularity is needed — not per-note alignment.
///
/// [S] is the caller's score type; [ScoreTiming] lays one out in time at a
/// tempo, which is all the aligner needs to know about it.
class ScoreAligner<S> {
  final ScoreTiming<S> _timing;
  final AudioChromaExtractor _extractor;
  final DtwAligner _dtw;

  /// The instrument's parameters: the chroma band, how long notes ring
  /// into rests, and the onset weight (see [AlignmentProfile]).
  ///
  /// An [extractor] or [dtw] given explicitly is used as it is, and the
  /// profile's values for that stage are ignored: the parts are for tests
  /// that vary one of their other parameters. The reference's ring always
  /// comes from the profile.
  final AlignmentProfile profile;

  ScoreAligner({
    required ScoreTiming<S> timing,
    this.profile = AlignmentProfile.bowedStrings,
    AudioChromaExtractor? extractor,
    DtwAligner? dtw,
  })  : _timing = timing,
        _extractor = extractor ?? profile.extractor(),
        _dtw = dtw ?? profile.dtw();

  /// [wavBytes] is a whole WAV file's bytes for the recording to align
  /// against [piece].
  ///
  /// The WAV-shaped entry point, kept for media that are still WAV (teacher
  /// demos recorded before the capture became one video with sound) and
  /// because it is what the alignment regression tests drive. Everything else
  /// — the bundled tracks' `melody.mp3`, today's captures, imports — arrives
  /// through [alignSamples] instead, already decoded.
  AutoAlignmentResult align(
    S piece,
    Uint8List wavBytes, {
    double? contentStartSeconds,
    double? contentEndSeconds,
  }) =>
      alignChroma(
        piece,
        _extractor.extractFromWavBytes(wavBytes),
        contentStartSeconds: contentStartSeconds,
        contentEndSeconds: contentEndSeconds,
      );

  /// Aligns against already-decoded mono PCM — an imported mp3/m4a/mp4 that
  /// a decoder has read — at [sampleRate] samples per second. Identical from
  /// here on: the extractor's two entry points converge on the same chroma
  /// sequence.
  AutoAlignmentResult alignSamples(
    S piece,
    Float64List samples,
    double sampleRate, {
    double? contentStartSeconds,
    double? contentEndSeconds,
  }) =>
      alignChroma(
        piece,
        _extractor.extractFromSamples(samples, sampleRate),
        contentStartSeconds: contentStartSeconds,
        contentEndSeconds: contentEndSeconds,
      );

  /// Aligned with open begin/end boundaries (see [DtwAligner.align]) since
  /// real recordings commonly have a lead-in (spoken/instrumental intro,
  /// count-in) or trail-out the score has no counterpart for — forcing those
  /// onto the score's first/last notes is what produced visibly wrong
  /// early-measure anchors before this was open.
  ///
  /// [contentStartSeconds] and [contentEndSeconds] are the user's answer to
  /// "where in this recording is the tune", and both are optional: absent, this
  /// behaves exactly as it always has and the open boundaries work the span out
  /// from the audio alone. That inference is genuinely ambiguous — it is one
  /// constant, [DtwAligner.skipPenaltyPerFrame], deciding whether a lead-in is
  /// unmatched content or the first notes of the piece, and two real recordings
  /// pin opposite edges of its usable window (see
  /// docs/audio-sync-next-steps.md). Being told dissolves the ambiguity instead
  /// of tuning around it.
  ///
  /// The window is a HINT, not a hard edge. The boundaries stay open inside it,
  /// so a second or two of error in either figure is absorbed, and the end
  /// still has to discard things the score has no counterpart for (Galopede's
  /// recording loops back to the top of the tune after it finishes).
  ///
  /// It also fixes the tempo estimate below, which divides the piece's beat
  /// count by the recording's duration: counting seconds that are not the tune
  /// makes the estimate too slow (143 against a true ~168 on Galopede, whose
  /// 54s hold 46s of music).
  AutoAlignmentResult alignChroma(
    S piece,
    ChromaSequence realChroma, {
    double? contentStartSeconds,
    double? contentEndSeconds,
  }) {
    final window = _ContentWindow.of(
        realChroma, contentStartSeconds, contentEndSeconds);
    final realDurationSeconds = window.frames.length * realChroma.hopSeconds;

    // Estimate a starting tempo so the reference's frame count is roughly
    // comparable to the real recording's, which keeps the DTW search band
    // meaningful. At 60 BPM one quarter note lasts exactly one second, so
    // totalDurationSeconds generated at 60 BPM IS the piece's total
    // quarter-note-beat count — scale that to fit the real duration.
    final quarterBeatCount =
        _timing(piece, 60).totalDurationSeconds;
    var estimatedBpm =
        (60 * quarterBeatCount / realDurationSeconds).round().clamp(20, 400);

    var reference = profile.referenceBuilder()
        .build(_timing(piece, estimatedBpm), realChroma.hopSeconds);

    var dtwResult = _dtw.align(reference.frames, window.frames,
        openBegin: true,
        openEnd: true,
        referenceOnsets: reference.onsets,
        targetOnsets: window.onsets,
        onsetSpreadFrames: _onsetSpreadFrames(realChroma.hopSeconds));

    // The tempo above counts every second of the window as the tune, so a
    // spoken intro makes it too slow (61 for a true 85 on a teacher video
    // that talks for 27 s first). Where the audio gives no evidence — rests,
    // a run of repeated notes — the path keeps the reference's pace (see
    // [DtwAligner.stepPenalty]), so that pace has to be the performer's: read
    // it off the first pass and, if it is clearly different, align again.
    final foundBpm = _pathTempo(reference, dtwResult.path, estimatedBpm,
        realChroma.hopSeconds);
    if (foundBpm != null &&
        (foundBpm - estimatedBpm).abs() > 0.05 * estimatedBpm) {
      estimatedBpm = foundBpm;
      reference = profile.referenceBuilder()
          .build(_timing(piece, estimatedBpm), realChroma.hopSeconds);
      dtwResult = _dtw.align(reference.frames, window.frames,
          openBegin: true,
          openEnd: true,
          referenceOnsets: reference.onsets,
          targetOnsets: window.onsets,
        onsetSpreadFrames: _onsetSpreadFrames(realChroma.hopSeconds));
    }

    final anchors = <ScoreAudioAnchor>[];
    final referenceFrames = <int>[];
    for (var i = 0; i < reference.measureOnsetSeconds.length; i++) {
      final referenceFrame =
          (reference.measureOnsetSeconds[i] / reference.hopSeconds).round();
      final targetFrame = _targetFrameFor(dtwResult.path, referenceFrame);
      if (targetFrame == null) continue;
      referenceFrames.add(referenceFrame);
      anchors.add(ScoreAudioAnchor(
        reference.measureOnsetSeconds[i] * 1000,
        // DTW saw only the window, so its frame indices are relative to it —
        // the window's own start goes back on here, and anchors stay in real
        // audio time, which is the one timeline playback understands.
        (window.startFrame + targetFrame) * realChroma.hopSeconds,
      ));
    }

    final held = heldBarlines(
        _timing(piece, estimatedBpm), anchors);
    final refined = refineAtNoteChanges(
      interpolateHeld(anchors, held),
      held,
      referenceFrames,
      reference.frames,
      window.frames,
      window.startFrame,
      realChroma.hopSeconds,
    );
    // After the note-change pass, so the tempo it extrapolates from is the
    // refined bars' — not DTW's raw bar 1, which on Happy Farmer is 0.6s late.
    // Told where the tune starts, the first anchor is the user's, not DTW's.
    final placed =
        contentStartSeconds != null ? refined : refineFirstAnchor(refined);

    final timed = _timing(piece, estimatedBpm);
    return AutoAlignmentResult(
      restsAbsorbPauses(placed, timed),
      estimatedBpm,
      dtwResult.averageCost,
      hasCompressedAnchors: looksCompressed(placed, timed),
    );
  }

  /// [AutoAlignmentResult.hasCompressedAnchors] for [anchors] on [midi]'s
  /// timeline: [hasCompressedRun] on the barline anchors, excusing the
  /// segments where [restsAbsorbPauses] put a pause into the rests.
  ///
  /// A performer who stops in a rest (Sounds of Hanukkah's teacher video
  /// stops for ~12 s across a barline) makes the bars either side many times
  /// slower than their neighbours. That is a real pause, correctly placed,
  /// not the squeezed run the check exists for, and flagging it told the user
  /// a correct alignment "may be off". A run that is too fast is still
  /// flagged wherever it is, and so is a slow run with no rest to take the
  /// pause, which DTW couldn't place.
  ///
  /// Judged on barlines only: [restsAbsorbPauses] adds anchors inside bars,
  /// whose short segments would read as outliers. So this gives the same
  /// answer for the anchors before that pass (as [alignChroma] has them) and
  /// after it (as stored), which lets playback recompute the flag on load
  /// rather than trust one stored by an older rule.
  static bool looksCompressed(List<ScoreAudioAnchor> anchors, TimedScore midi) {
    final onsets = [for (final s in midi.measureOnsetSeconds) s * 1000];
    bool onBarline(double ms) {
      var lo = 0, hi = onsets.length;
      while (lo < hi) {
        final mid = (lo + hi) >> 1;
        if (onsets[mid] < ms) {
          lo = mid + 1;
        } else {
          hi = mid;
        }
      }
      bool near(int k) =>
          k >= 0 && k < onsets.length && (onsets[k] - ms).abs() < 0.5;
      return near(lo) || near(lo - 1);
    }

    final barlines = [
      for (final a in anchors)
        if (onBarline(a.scoreMs)) a,
    ]..sort((a, b) => a.scoreMs.compareTo(b.scoreMs));
    final absorbed = <(int, int)>[];
    restsAbsorbPauses(barlines, midi, absorbed: absorbed);
    return hasCompressedRun(barlines, excusedSegments: {
      // Segment k runs from barlines[k - 1] to barlines[k].
      for (final (from, to) in absorbed)
        for (var k = from + 1; k <= to; k++) k,
    });
  }

  /// How many times slower than the piece's median pace a stretch between
  /// anchors must run before [restsAbsorbPauses] treats it as a pause.
  static const double pauseSlowdown = 2.0;

  /// [anchors] with each pause put in the rests where it happened.
  ///
  /// A performer stops in a rest: to turn a page, or to talk, as a teacher
  /// video does. DTW finds the bars either side, but anchors are barlines,
  /// and between two of them playback interpolates at an even pace, so the
  /// notes in a paused bar are spread through the pause. On a teacher video
  /// that stopped for 12 s across `A3 rest | rest F4`, the F4 lit ~3 s before
  /// it was played.
  ///
  /// So within each run of segments slower than [pauseSlowdown] times the
  /// median, sounding score time keeps the median pace and the rests share
  /// the rest of the audio in proportion to their written length. Anchors
  /// are added where the music starts and stops sounding, and barlines inside
  /// the run are moved onto the new curve. A run with no rest in it, a
  /// fermata or a real ritardando, is left alone.
  ///
  /// [absorbed], when given, receives each run this did warp, as the indices
  /// into [anchors] of its first and last anchor.
  static List<ScoreAudioAnchor> restsAbsorbPauses(
      List<ScoreAudioAnchor> anchors, TimedScore midi,
      {List<(int, int)>? absorbed}) {
    if (anchors.length < 3) return anchors;
    double paceOf(int i) =>
        (anchors[i + 1].audioSec - anchors[i].audioSec) /
        (anchors[i + 1].scoreMs - anchors[i].scoreMs);
    final paces = [
      for (var i = 0; i + 1 < anchors.length; i++)
        if (anchors[i + 1].scoreMs > anchors[i].scoreMs) paceOf(i),
    ]..sort();
    if (paces.isEmpty) return anchors;
    final median = paces[paces.length ~/ 2];
    if (median <= 0) return anchors;
    bool slow(int i) =>
        anchors[i + 1].scoreMs > anchors[i].scoreMs &&
        paceOf(i) > pauseSlowdown * median;

    // Sounding intervals in score ms, merged.
    final sounding = [
      for (final n in midi.notes)
        (n.onsetSeconds * 1000, n.offsetSeconds * 1000),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    final merged = <(double, double)>[];
    for (final iv in sounding) {
      if (merged.isNotEmpty && iv.$1 <= merged.last.$2) {
        if (iv.$2 > merged.last.$2) merged.last = (merged.last.$1, iv.$2);
      } else {
        merged.add(iv);
      }
    }

    final out = <ScoreAudioAnchor>[];
    var i = 0;
    while (i < anchors.length) {
      if (i + 1 >= anchors.length || !slow(i)) {
        out.add(anchors[i]);
        i++;
        continue;
      }
      var hi = i + 1;
      while (hi + 1 < anchors.length && slow(hi)) {
        hi++;
      }
      final from = anchors[i], to = anchors[hi];
      // The run's score time, cut at every start and end of sound.
      final cuts = <double>{from.scoreMs, to.scoreMs};
      for (final (a, b) in merged) {
        if (a > from.scoreMs && a < to.scoreMs) cuts.add(a);
        if (b > from.scoreMs && b < to.scoreMs) cuts.add(b);
      }
      final edges = cuts.toList()..sort();
      bool isRest(double a, double b) {
        final mid = (a + b) / 2;
        return !merged.any((iv) => iv.$1 <= mid && mid < iv.$2);
      }
      var restMs = 0.0;
      for (var k = 0; k + 1 < edges.length; k++) {
        if (isRest(edges[k], edges[k + 1])) restMs += edges[k + 1] - edges[k];
      }
      final spare = (to.audioSec - from.audioSec) -
          median * (to.scoreMs - from.scoreMs);
      if (restMs <= 0 || spare <= 0) {
        for (var k = i; k < hi; k++) {
          out.add(anchors[k]);
        }
        i = hi;
        continue;
      }
      absorbed?.add((i, hi));
      final restPace = median + spare / restMs;
      // The warped curve at the cuts, then the run's barlines placed on it.
      final curve = <ScoreAudioAnchor>[from];
      for (var k = 0; k + 1 < edges.length; k++) {
        final pace = isRest(edges[k], edges[k + 1]) ? restPace : median;
        curve.add(ScoreAudioAnchor(edges[k + 1],
            curve.last.audioSec + pace * (edges[k + 1] - edges[k])));
      }
      double onCurve(double ms) {
        var k = 0;
        while (k + 2 < curve.length && curve[k + 1].scoreMs <= ms) {
          k++;
        }
        final a = curve[k], b = curve[k + 1];
        return a.audioSec +
            (b.audioSec - a.audioSec) *
                (ms - a.scoreMs) /
                (b.scoreMs - a.scoreMs);
      }
      final points = <double, ScoreAudioAnchor>{
        for (final c in curve) c.scoreMs: c,
        for (var k = i + 1; k < hi; k++)
          anchors[k].scoreMs: ScoreAudioAnchor(
              anchors[k].scoreMs, onCurve(anchors[k].scoreMs)),
      };
      final keys = points.keys.toList()..sort();
      // `to` is emitted as the next run's (or the loop's) first anchor.
      for (final ms in keys) {
        if (ms < to.scoreMs) out.add(points[ms]!);
      }
      i = hi;
    }
    return out;
  }

  /// Which of [anchors] fall on a barline that a note is HELD across — a tie
  /// into the bar, or any note sounding over it — with nothing struck there.
  ///
  /// Such a barline can't be seen in the recording. Chroma is the same on
  /// either side of it (the same pitch, still sounding), so every placement
  /// within the held note costs DTW the same and the path puts it wherever:
  /// on Gundagai, the bar held through by `G2-|G8-|G4` came out 0.16 s long
  /// against its neighbours' 1.4 s, with the time it lost added to the bars
  /// either side. Known from the score alone, before any audio is involved —
  /// which is the difference from [hasCompressedRun]'s after-the-fact
  /// guessing, and why this one can safely act rather than only flag.
  static List<bool> heldBarlines(
      TimedScore midi, List<ScoreAudioAnchor> anchors) {
    const eps = 1e-6;
    return [
      for (final a in anchors)
        () {
          final t = a.scoreMs / 1000;
          final struck =
              midi.notes.any((n) => (n.onsetSeconds - t).abs() < eps);
          final sounding = midi.notes.any(
              (n) => n.onsetSeconds < t - eps && n.offsetSeconds > t + eps);
          return sounding && !struck;
        }(),
    ];
  }

  /// [anchors] with each [held] one moved onto the straight line between the
  /// nearest unheld anchors either side, by score time — the steady-tempo
  /// guess, which for a bar the recording gives no evidence about is the
  /// honest one. A held anchor with no unheld neighbour on one side (the very
  /// start or end of the tune) is left where DTW put it.
  static List<ScoreAudioAnchor> interpolateHeld(
      List<ScoreAudioAnchor> anchors, List<bool> held) {
    final out = [...anchors];
    for (var i = 0; i < anchors.length; i++) {
      if (!held[i]) continue;
      var lo = i - 1, hi = i + 1;
      while (lo >= 0 && held[lo]) {
        lo--;
      }
      while (hi < anchors.length && held[hi]) {
        hi++;
      }
      if (lo < 0 || hi >= anchors.length) continue;
      final a = anchors[lo], b = anchors[hi];
      final f = (anchors[i].scoreMs - a.scoreMs) / (b.scoreMs - a.scoreMs);
      out[i] = ScoreAudioAnchor(
          anchors[i].scoreMs, a.audioSec + f * (b.audioSec - a.audioSec));
    }
    return out;
  }

  /// How far (seconds of recording) [refineAtNoteChanges] will move an anchor.
  static const double refineWindowSeconds = 0.75;

  /// Frames of recording either side of a candidate barline that
  /// [refineAtNoteChanges] compares with the outgoing and incoming notes.
  static const int refineSideFrames = 5;

  /// Reference frames stepped back from / forward of the barline to read the
  /// outgoing and incoming notes. The reference builder gives a note frames
  /// `floor(onset)..ceil(offset)`, so the one or two frames at a note change
  /// hold both notes; three frames clears that blend.
  static const int _refineReferenceOffset = 3;

  /// [anchors] with each one at a struck note change moved to where the
  /// recording actually changes from the bar's outgoing note to its incoming
  /// one, within [refineWindowSeconds] of where DTW put it.
  ///
  /// DTW places a barline wherever the whole path is cheapest, which an
  /// accompaniment can pull a long way off. On Happy Farmer's violin + piano
  /// track the bar-1 downbeat arrives at 7.45 s with a piano chord heavy in
  /// the pickup's own D, so DTW held the pickup until the audio turned clearly
  /// G at 8.08 s, lighting the pickup for 1.4 s instead of 0.4 s. Snapping to
  /// the nearest attack doesn't help: the piano strikes every beat and the
  /// error was larger than a beat. What does locate it is the note change
  /// itself. Each candidate frame is scored by how well the frames just before
  /// it match the outgoing note plus how well the frames just after it match
  /// the incoming one, and the anchor goes to the best.
  ///
  /// That score alone is not enough. In a melody-only recording the same
  /// pair of notes can recur within the window, and on Gundagai it moved six
  /// good anchors by up to 0.7 s. So a candidate must also leave the bars
  /// either side at least as evenly paced as DTW's placement did. Happy
  /// Farmer's misplaced downbeat was obviously uneven (a 0.9-beat pickup that
  /// took 1.4 s against a 3.5-beat bar in 2.35 s), and the spurious Gundagai
  /// moves all made the tempo less even.
  ///
  /// Left where DTW put them: [held] anchors (no change to see), anchors whose
  /// outgoing or incoming reference frame is silent (a lead rest, the end),
  /// anchors whose two notes look alike in chroma (a repeated pitch), and the
  /// first and last anchors (no tempo on one side to judge by — the first has
  /// [refineFirstAnchor] instead). Each anchor
  /// stays strictly between its neighbours, the previous one as already
  /// refined.
  static List<ScoreAudioAnchor> refineAtNoteChanges(
    List<ScoreAudioAnchor> anchors,
    List<bool> held,
    List<int> referenceFrames,
    List<Float64List> reference,
    List<Float64List> target,
    int targetStartFrame,
    double hopSeconds,
  ) {
    const side = refineSideFrames;
    const off = _refineReferenceOffset;
    final window = (refineWindowSeconds / hopSeconds).round();
    final out = [...anchors];
    int frameOf(ScoreAudioAnchor a) =>
        (a.audioSec / hopSeconds).round() - targetStartFrame;

    for (var i = 0; i < anchors.length; i++) {
      if (held[i]) continue;
      final r = referenceFrames[i];
      if (r - off < 0 || r + off >= reference.length) continue;
      final outgoing = reference[r - off], incoming = reference[r + off];
      if (_isSilent(outgoing) || _isSilent(incoming)) continue;
      if (_dot(outgoing, incoming) > 0.9) continue;

      // Both neighbours are needed to judge the tempo either side.
      if (i == 0 || i + 1 >= anchors.length) continue;
      final at = frameOf(out[i]);
      final prev = frameOf(out[i - 1]), next = frameOf(anchors[i + 1]);
      final lo = _max(_max(at - window, prev + side), side);
      final hi = _min(_min(at + window, next - side), target.length - side);
      if (lo > hi) continue;

      // How unevenly placing the barline at t paces the bars either side:
      // |log| of the ratio of their audio-per-score rates, 0 when steady.
      final scoreBefore = anchors[i].scoreMs - anchors[i - 1].scoreMs;
      final scoreAfter = anchors[i + 1].scoreMs - anchors[i].scoreMs;
      if (scoreBefore <= 0 || scoreAfter <= 0) continue;
      double unevenness(int t) => math
          .log(((t - prev) / scoreBefore) / ((next - t) / scoreAfter))
          .abs();
      final allowed = unevenness(at.clamp(lo, hi));

      double score(int t) {
        var s = 0.0;
        for (var k = 1; k <= side; k++) {
          s += _dot(target[t - k], outgoing) + _dot(target[t + k - 1], incoming);
        }
        return s;
      }

      var best = at.clamp(lo, hi);
      var bestScore = score(best);
      for (var t = lo; t <= hi; t++) {
        if (unevenness(t) > allowed) continue;
        final s = score(t);
        if (s > bestScore) {
          best = t;
          bestScore = s;
        }
      }
      out[i] = ScoreAudioAnchor(
          anchors[i].scoreMs, (targetStartFrame + best) * hopSeconds);
    }
    return out;
  }

  /// How unevenly (|log| of the pace ratio) the first bar may run against
  /// the two after it before [refineFirstAnchor] re-places its start.
  static const double firstBarUnevenness = 0.12;

  /// [anchors] with the first one — the tune's opening barline — moved back
  /// onto the tempo of the bars after it, when DTW's placement makes the
  /// first bar pace unlike them.
  ///
  /// [refineAtNoteChanges] can't judge the first anchor: there is no bar
  /// before it to compare tempos with. And it is the one DTW gets wrong most:
  /// its open beginning will start the tune inside an intro whose piano
  /// shares the tune's harmony. On the method-book violin + piano tracks it came
  /// in 0.4s early on Song of the Wind and May Song, and 3.6s early on Long
  /// Long Ago, whose first bar then lasted twice as long as any other. The
  /// count-in aims its last beat at this anchor, so that error is heard.
  ///
  /// The bars after it supply the tempo instead: one bar's worth, at their
  /// pace, before the second anchor. That came within 0.1s of the attack on
  /// all three (7.13 for 7.1, 5.57 for 5.6, 8.29 for 8.4). Looking near it
  /// for where the chroma turns into the first note did worse — a beat late on
  /// Song of the Wind, whose intro ends on the tune's own notes — so this
  /// doesn't. Lead rests need no special case: the barline is what is placed.
  static List<ScoreAudioAnchor> refineFirstAnchor(
      List<ScoreAudioAnchor> anchors) {
    if (anchors.length < 4) return anchors;
    final a0 = anchors[0], a1 = anchors[1], a3 = anchors[3];
    final pace = (a3.audioSec - a1.audioSec) / (a3.scoreMs - a1.scoreMs);
    final firstScore = a1.scoreMs - a0.scoreMs;
    if (!(pace > 0) || !(firstScore > 0)) return anchors;
    final pace0 = (a1.audioSec - a0.audioSec) / firstScore;
    if (pace0 > 0 && math.log(pace0 / pace).abs() <= firstBarUnevenness) {
      return anchors;
    }
    final placed = a1.audioSec - firstScore * pace;
    if (placed < 0) return anchors;
    return [ScoreAudioAnchor(a0.scoreMs, placed), ...anchors.skip(1)];
  }

  /// The tempo the performer took, read off a first-pass [path]: the median,
  /// over bars, of how long the recording took per second of [reference] —
  /// a median so that the bars the path got wrong don't move it. Null when
  /// there are too few bars to judge.
  ///
  /// Only bars whose barlines can be heard count, when there are enough of
  /// them: a barline where the music changes pitch (see [_visibleBarline]).
  /// Elsewhere — a rest, a run of one repeated note — the path holds the
  /// reference's own pace, so counting those bars only reports back the tempo
  /// it was given. Trepak's 13 closing bars of repeated D did exactly that,
  /// and held the found tempo at 81 where the teacher played 85.
  int? _pathTempo(ScoreChromaReference reference, List<(int, int)> path,
      int referenceBpm, double hopSeconds) {
    final onsets = reference.measureOnsetSeconds;
    final frameOf = [for (final t in onsets) (t / hopSeconds).round()];
    double? paceOf(int i) {
      final a = _targetFrameFor(path, frameOf[i]);
      final b = _targetFrameFor(path, frameOf[i + 1]);
      final scoreSeconds = onsets[i + 1] - onsets[i];
      if (a == null || b == null || scoreSeconds <= 0) return null;
      return (b - a) * hopSeconds / scoreSeconds;
    }

    final all = <double>[], heard = <double>[];
    for (var i = 0; i + 1 < onsets.length; i++) {
      final pace = paceOf(i);
      if (pace == null) continue;
      all.add(pace);
      if (_visibleBarline(reference.frames, frameOf[i]) &&
          _visibleBarline(reference.frames, frameOf[i + 1])) {
        heard.add(pace);
      }
    }
    final paces = heard.length >= 4 ? heard : all;
    if (paces.length < 4) return null;
    paces.sort();
    final median = paces[paces.length ~/ 2];
    if (!(median > 0)) return null;
    return (referenceBpm / median).round().clamp(20, 400);
  }

  /// Whether the barline at reference frame [r] is one the recording can show:
  /// sound on both sides, and a change of pitch across it — the same test
  /// [refineAtNoteChanges] uses before it trusts a note change.
  static bool _visibleBarline(List<Float64List> reference, int r) {
    const off = _refineReferenceOffset;
    if (r - off < 0 || r + off >= reference.length) return false;
    final outgoing = reference[r - off], incoming = reference[r + off];
    if (_isSilent(outgoing) || _isSilent(incoming)) return false;
    return _dot(outgoing, incoming) <= 0.9;
  }

  /// How far either side an attack is spread before attacks are compared
  /// (see [DtwAligner.onsetWeight]): a fixed ~46 ms, whatever the frame rate.
  /// In frames it would depend on the sample rate — the hop is a sample
  /// count — and at 44.1 kHz, half the frame length of 22.05, each attack
  /// then counted for half as much: tuned on a 22 kHz conversion of Trepak,
  /// the attack term all but fixed its closing bars, and on the iPad, which
  /// decodes the video at 44.1, it left them a second late.
  static int _onsetSpreadFrames(double hopSeconds) =>
      math.max(1, (0.046 / hopSeconds).round());

  static bool _isSilent(Float64List v) => !v.any((x) => x > 0);

  static double _dot(Float64List a, Float64List b) {
    var d = 0.0;
    for (var k = 0; k < a.length; k++) {
      d += a[k] * b[k];
    }
    return d;
  }

  static int _max(int a, int b) => a > b ? a : b;
  static int _min(int a, int b) => a < b ? a : b;

  /// Anchor count below which [hasCompressedRun] won't attempt outlier
  /// detection — too few segments for a rolling-median comparison to mean
  /// anything.
  static const _minAnchorsForDetection = 6;

  /// True if the raw DTW path squeezed two or more consecutive anchors
  /// together rather than genuinely tracking the audio — see
  /// docs/audio-sync-dtw-anchor-compression.md. [anchors] must be in
  /// performance order (as built by [align], strictly increasing in
  /// [ScoreAudioAnchor.scoreMs]).
  ///
  /// When the score paces evenly but the DTW cost matrix has little to
  /// discriminate on for a couple of consecutive measures (e.g. a repeated
  /// melodic cell), the path can advance many reference frames while barely
  /// advancing through the target audio, so two or more consecutive segments'
  /// audio-per-score pace collapses to a fraction of the surrounding pace.
  ///
  /// This used to make [align] discard the anchor(s) sandwiched between such
  /// a run and silently re-interpolate across the gap. The one confirmed
  /// occurrence of this pattern turned out to be a genuinely wrong score (an
  /// unsupported first/second ending had produced extra, duplicate measures),
  /// not a DTW quirk — discarding anchors was masking a score bug rather than
  /// fixing an alignment one. So this now only flags the pattern; nothing is
  /// discarded, and the caller is expected to surface [alignmentReviewMessage]
  /// to the user instead.
  ///
  /// An isolated single flagged segment (not part of a run of 2+) doesn't
  /// count: with only one bad segment there's no way to tell which of its two
  /// endpoint anchors is at fault.
  ///
  /// [excusedSegments] are segments known to be slow for a good reason (a
  /// pause in the rests, see [looksCompressed]), numbered as `pace` is below:
  /// segment `i` runs from `anchors[i - 1]` to `anchors[i]`. They are never
  /// flagged and never count as a neighbour's pace.
  static bool hasCompressedRun(
    List<ScoreAudioAnchor> anchors, {
    double outlierRatio = 0.6,
    int medianWindowRadius = 3,
    Set<int> excusedSegments = const {},
  }) {
    final n = anchors.length;
    if (n < _minAnchorsForDetection) return false;

    // pace[i] (i in 1..n-1) is the local audio-seconds-per-score-millisecond
    // rate across segment (anchors[i-1], anchors[i]).
    final pace = List<double>.filled(n, double.nan);
    for (var i = 1; i < n; i++) {
      final scoreDelta = anchors[i].scoreMs - anchors[i - 1].scoreMs;
      final audioDelta = anchors[i].audioSec - anchors[i - 1].audioSec;
      if (scoreDelta > 0 && !excusedSegments.contains(i)) {
        pace[i] = audioDelta / scoreDelta;
      }
    }

    final flagged = List<bool>.filled(n, false);
    for (var i = 1; i < n; i++) {
      if (pace[i].isNaN) continue;
      final neighbors = <double>[];
      for (var j = i - medianWindowRadius; j <= i + medianWindowRadius; j++) {
        if (j == i || j < 1 || j >= n || pace[j].isNaN) continue;
        neighbors.add(pace[j]);
      }
      if (neighbors.length < 2) continue;
      neighbors.sort();
      final median = neighbors[neighbors.length ~/ 2];
      if (median <= 0) continue;
      final ratio = pace[i] / median;
      if (ratio < outlierRatio || ratio > 1 / outlierRatio) {
        flagged[i] = true;
      }
    }

    for (var i = 1; i < n - 1; i++) {
      if (flagged[i] && flagged[i + 1]) return true;
    }
    return false;
  }

  /// Shortest window [ScoreAligner.alignChroma] will honour. Anything
  /// shorter cannot hold a performance, so it is far likelier to be a typo (or
  /// a figure measured against a different file) than an instruction, and the
  /// answer that loses least is to fall back to inference over the whole
  /// recording rather than to align a piece against half a second of audio.
  static const double minContentWindowSeconds = 1.0;

  /// [path] is sorted by reference-frame index (component `$1`); returns the
  /// target-frame index of the first entry at or after [frameIndex].
  int? _targetFrameFor(List<(int, int)> path, int frameIndex) {
    if (path.isEmpty) return null;
    var lo = 0, hi = path.length - 1;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (path[mid].$1 < frameIndex) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return path[lo].$2;
  }
}

/// The slice of a [ChromaSequence] the user says the performance occupies,
/// plus the frame index it starts at so anchors can be put back into real
/// audio time.
///
/// Trimming happens at the chroma level rather than on the samples so that the
/// extractor still sees the whole recording: its stationary-noise profile (see
/// [AudioChromaExtractor.noiseSubtractionFactor]) is a percentile over every
/// frame, and estimating a hum from a few seconds of music is worse than
/// estimating it from the lead-in that was cut.
class _ContentWindow {
  final int startFrame;
  final List<Float64List> frames;
  final Float64List? onsets;

  const _ContentWindow(this.startFrame, this.frames, this.onsets);

  /// The whole sequence when neither bound is given, or when what was given
  /// doesn't describe a usable span of this particular recording — see
  /// [ScoreAligner.minContentWindowSeconds].
  factory _ContentWindow.of(
      ChromaSequence chroma, double? startSeconds, double? endSeconds) {
    final whole = _ContentWindow(0, chroma.frames, chroma.onsets);
    if (startSeconds == null && endSeconds == null) return whole;

    final total = chroma.frames.length;
    final first = startSeconds == null
        ? 0
        : (startSeconds / chroma.hopSeconds).floor().clamp(0, total);
    final last = endSeconds == null
        ? total
        : (endSeconds / chroma.hopSeconds).ceil().clamp(0, total);

    final minFrames =
        ScoreAligner.minContentWindowSeconds ~/ chroma.hopSeconds;
    if (last - first < minFrames) return whole;

    return _ContentWindow(first, chroma.frames.sublist(first, last),
        chroma.onsets == null
            ? null
            : Float64List.sublistView(chroma.onsets!, first, last));
  }
}
