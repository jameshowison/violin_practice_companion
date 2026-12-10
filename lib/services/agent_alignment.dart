import 'dart:math' as math;

import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:score_sync/score_sync.dart' show ScoreAudioAnchor;

import '../models/alignment_hints.dart';
import '../models/piece_media.dart';
import '../widgets/playing_plan_controls.dart';
import 'media_playback_service.dart' show MediaPlaybackService;
import 'midi_generator.dart' show MidiData;

export 'agent_alignment_io.dart';

/// "Ask an agent to align it" (docs/plan.md §10.3, phase B): what goes to a
/// chat app with a recording the app can't align by itself. The briefing is
/// a maintained asset ([asset]); this fills it and writes the two tables
/// that go with it. Writing the files and the audio is
/// `agent_alignment_io.dart`'s.
class AgentAlignment {
  AgentAlignment._();

  static const asset = 'assets/engine/alignment_briefing.md';

  /// [template] with the recording's facts in its `{{…}}` slots.
  /// [trimStart] and [trimEnd] are the window the audio was cut to (null:
  /// the file's own ends); [durationSeconds] is the attached audio's length.
  static String fillBriefing(
    String template, {
    required String title,
    required String fileBase,
    required String audioFile,
    required String forId,
    required String instrument,
    required ParsedPiece parsed,
    required String hints,
    required double durationSeconds,
    required bool withAppAlignment,
    double? trimStart,
    double? trimEnd,
  }) {
    String clock(double s) {
      final tenths = (s * 10).round();
      return '${tenths ~/ 600}:${((tenths % 600) / 10).toStringAsFixed(1).padLeft(4, '0')}';
    }

    final trimmed = (trimStart ?? 0) > 0 || trimEnd != null;
    final values = {
      'title': title,
      'file': fileBase,
      'audioFile': audioFile,
      'forId': forId,
      'instrument': instrument,
      'key': '${parsed.keySignature} ${parsed.keyMode.name}',
      'time': '${parsed.beatsPerMeasure}/${parsed.beatType}',
      'tempo': parsed.markedBpm == null
          ? 'none'
          : '${parsed.markedBpm!.round()} quarter notes a minute',
      'duration': clock(durationSeconds),
      'durationSeconds': durationSeconds.toStringAsFixed(1),
      'trimNote': trimmed
          ? 'I trimmed it to the tune, so 0:00 in this file is '
              '${clock(trimStart ?? 0)} in the original.'
          : 'It is the whole recording, untrimmed.',
      'appAlignmentNote': withAppAlignment
          ? "- app_alignment.csv: where the app's own matching put each bar "
              '(play_index, bar, start_seconds, in the attached file). It may '
              'be wrong; correct it rather than start over if it helps.'
          : '',
      'hints': hints,
    };
    return template.replaceAllMapped(
        RegExp(r'\{\{(\w+)\}\}'), (m) => values[m.group(1)] ?? m.group(0)!);
  }

  /// What the person said, as lines for the briefing: the plan, the
  /// choices' words, and the sound answers.
  static String describeHints(List<RepeatSpan> repeats, PlayingPlan? plan,
      AlignmentHints? hints) {
    final p = (plan ?? PlayingPlan.asWritten).recorded;
    final h = hints ?? AlignmentHints.none;
    final lines = <String>[
      if (p.isAsWritten && h.differences.isEmpty)
        'It plays the score as written (${describeRecordedPlan(repeats, p)}).'
      else
        'It plays: ${describeRecordedPlan(repeats, p)}.',
      if (h.has(RecordingDifference.partway))
        'It starts or stops partway'
            '${h.startBar != null ? ', from bar ${h.startBar}' : ''}'
            '${h.endBar != null ? ', to bar ${h.endBar}' : ''}.',
      if (h.has(RecordingDifference.order))
        'It plays the parts in another order'
            '${h.order != null ? ': "${h.order}"' : ''}.',
      if (h.notes != null) 'In my words: "${h.notes}"',
      for (final q in SoundQuestion.all)
        if (h.sound[q.id] != null) '${q.question} ${h.sound[q.id]}',
    ];
    return lines.map((l) => '- $l').join('\n');
  }

  /// Every bar in playing order, from a timeline generated at 60 bpm (so
  /// its seconds are quarter notes).
  static String timelineCsv(MidiData at60) {
    final b = StringBuffer(
        'play_index,bar,quarter_notes,start_quarter_notes\n');
    final onsets = at60.measureOnsetSeconds;
    for (var i = 0; i < onsets.length; i++) {
      final end =
          i + 1 < onsets.length ? onsets[i + 1] : at60.totalDurationSeconds;
      b.writeln('$i,${at60.measureNumbers[i]},'
          '${_n(end - onsets[i])},${_n(onsets[i])}');
    }
    return b.toString();
  }

  /// Where the app's alignment puts each bar, in seconds of the attached
  /// file (the original's, less [offsetSeconds], the trim's start), from
  /// [anchors] on [atGeneration], the timeline they were made on. Bars
  /// before the file's start are left out.
  static String appAlignmentCsv(MidiData atGeneration,
      List<ScoreAudioAnchor> anchors, double offsetSeconds) {
    final b = StringBuffer('play_index,bar,start_seconds\n');
    final onsets = atGeneration.measureOnsetSeconds;
    for (var i = 0; i < onsets.length; i++) {
      final t = MediaPlaybackService.audioSecForScoreSec(anchors, onsets[i]) -
          offsetSeconds;
      if (t < 0) continue;
      b.writeln('$i,${atGeneration.measureNumbers[i]},${t.toStringAsFixed(2)}');
    }
    return b.toString();
  }

  static String _n(double v) {
    final r = (v * 1000).round() / 1000;
    return r == r.roundToDouble() ? '${r.round()}' : '$r';
  }

  /// The window to send: the trim, within the file.
  static ({double start, double end}) windowOf(
      PieceMedia media, double fileSeconds) {
    final start = (media.contentStartSeconds ?? 0).clamp(0.0, fileSeconds);
    final end = math.max(start,
        (media.contentEndSeconds ?? fileSeconds).clamp(0.0, fileSeconds));
    return (start: start.toDouble(), end: end.toDouble());
  }
}
