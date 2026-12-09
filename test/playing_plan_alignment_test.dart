// A recording that plays a repeated tune more times than the score writes,
// aligned with and without the recording's PlayingPlan. Synthesized from the
// score itself (as synthetic_alignment_robustness_test does), so it always
// runs and its ground truth is exact.
//
// The failure it guards: the aligner's first tempo is the score's beat count
// over the recording's length, so a tune written twice and played six times
// starts at a third of the real tempo, and DTW stretches two passes over six.
// With the plan the reference has six passes and the tempo is right by
// construction.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:violin_practice_companion/services/midi_generator.dart';
import 'package:violin_practice_companion/services/piece_aligner.dart';
import 'package:wav/wav.dart';

const _rate = 22050;

NoteEvent _q(int midi) => NoteEvent(
      pitch: 'X',
      midiNumber: midi,
      octave: 4,
      noteValue: NoteValue.quarter,
      dotted: false,
      isRest: false,
    );

/// Four bars of four quarters, a different figure in each, with a `:|` at
/// bar 4 (written to play twice).
ParsedPiece _tune() {
  const bars = [
    [67, 69, 71, 72],
    [74, 72, 71, 69],
    [76, 74, 72, 71],
    [69, 71, 67, 67],
  ];
  return ParsedPiece(
    keySignature: 'G',
    keyFifths: 1,
    keyMode: KeyMode.major,
    measures: [
      for (var b = 0; b < 4; b++)
        Measure(
          number: b + 1,
          notes: [for (final m in bars[b]) _q(m)],
          repeatEnd: b == 3,
        ),
    ],
  );
}

/// [data]'s notes as a string-like tone (decaying partials), after [lead]
/// seconds of silence, with a second of silence at the end.
Uint8List _render(MidiData data, double lead) {
  final total = data.totalDurationSeconds + lead + 1.0;
  final out = Float64List((total * _rate).round());
  for (final note in data.notes) {
    final f0 = 440.0 * math.pow(2, (note.midiNote - 69) / 12.0);
    final start = ((note.onsetSeconds + lead) * _rate).round();
    final end = math.min(out.length, ((note.offsetSeconds + lead) * _rate).round());
    for (var i = start; i < end; i++) {
      final t = (i - start) / _rate;
      final env = math.exp(-2.0 * t) * (1 - math.exp(-t * 400));
      var v = 0.0;
      for (var h = 1; h <= 4; h++) {
        v += math.sin(2 * math.pi * f0 * h * i / _rate) / h;
      }
      out[i] += 0.3 * env * v;
    }
  }
  return Wav([out], _rate).write();
}

void main() {
  test('six passes of a twice-written tune align all the way with the plan',
      () {
    final gen = MidiGenerator.forTest();
    final piece = _tune();
    const plan = PlayingPlan(repeatTimes: {4: 6});
    const bpm = 96, lead = 2.0;
    final played = gen.generate(piece, bpm, plan: plan);
    expect(played.measureNumbers.length, 24);
    final wav = _render(played, lead);
    final truth = [for (final s in played.measureOnsetSeconds) s + lead];

    final withPlan =
        AudioScoreAutoAligner(midiGenerator: gen, plan: plan).align(piece, wav);
    final asWritten = AudioScoreAutoAligner(midiGenerator: gen).align(piece, wav);

    // The reference is six passes long, so the tempo comes out right.
    expect(withPlan.generationBpm, closeTo(bpm, bpm * 0.1));
    // An anchor per played bar, each on its bar, spanning the whole recording.
    expect(withPlan.anchors.length, greaterThanOrEqualTo(24));
    final timeline = gen.generate(piece, withPlan.generationBpm, plan: plan);
    var worst = 0.0;
    for (final a in withPlan.anchors) {
      final i = timeline.measureOnsetSeconds
          .indexWhere((s) => (s * 1000 - a.scoreMs).abs() < 1);
      if (i < 0) continue; // a pause anchor inside a bar
      worst = math.max(worst, (a.audioSec - truth[i]).abs());
    }
    expect(worst, lessThan(0.3));
    expect(withPlan.anchors.first.audioSec, closeTo(truth.first, 0.3));
    expect(withPlan.anchors.last.audioSec, closeTo(truth.last, 0.3));

    // As written, the reference is two passes and the first estimate a third
    // of the tempo: whatever the aligner makes of that, its anchors describe
    // eight bars, not 24.
    final writtenBars = gen.generate(piece, 60).measureNumbers.length;
    expect(writtenBars, 8);
    expect(asWritten.anchors.length, lessThan(24));
    // Measured: 45 bpm, and anchors over 11–40 s of a 2–62 s recording.
    expect(asWritten.generationBpm, lessThan(bpm * 0.6));
    expect(asWritten.anchors.last.audioSec - asWritten.anchors.first.audioSec,
        lessThan((truth.last - truth.first) * 0.75));
  }, timeout: const Timeout(Duration(minutes: 5)));
}
