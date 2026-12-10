import 'dart:convert';

import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:score_sync/score_sync.dart' show ScoreAudioAnchor;

import 'midi_generator.dart' show MidiData;

/// One bar of an agent's reply: where it starts in the shared recording.
class ReplyBar {
  final int index;
  final int bar;
  final double startSeconds;

  /// False for a bar the agent couldn't place and spread evenly instead.
  final bool sure;

  const ReplyBar(this.index, this.bar, this.startSeconds, this.sure);
}

/// An agent's `.stringlings-align.json` (docs/plan.md §10.3, phase C; the
/// shape is in `assets/engine/alignment_briefing.md`): the bars the
/// recording plays, in order, and where each starts in the recording that
/// was shared, which is the original less its trim's start.
class AgentAlignmentReply {
  /// "pieceId/mediaId", copied from the briefing, when the agent kept it.
  final String? forId;
  final String? piece;
  final List<int> order;

  /// Empty from an agent that couldn't listen: the order alone.
  final List<ReplyBar> bars;
  final double? endSeconds;
  final int transposeSemitones;
  final String? intro;
  final String? notes;

  const AgentAlignmentReply({
    this.forId,
    this.piece,
    required this.order,
    required this.bars,
    this.endSeconds,
    this.transposeSemitones = 0,
    this.intro,
    this.notes,
  });

  String? get pieceId => forId?.split('/').first;
  String? get mediaId {
    final parts = forId?.split('/');
    return parts == null || parts.length < 2 ? null : parts.sublist(1).join('/');
  }

  int get guessed => bars.where((b) => !b.sure).length;

  /// Reads [text]: the JSON alone, or with a chat's code fence or words
  /// round it. Throws a [FormatException] whose message can be shown.
  static AgentAlignmentReply parse(String text) {
    final start = text.indexOf('{'), end = text.lastIndexOf('}');
    if (start < 0 || end <= start) {
      throw const FormatException("This file doesn't hold an alignment.");
    }
    final Object? json;
    try {
      json = jsonDecode(text.substring(start, end + 1));
    } on FormatException {
      throw const FormatException(
          "This file isn't a readable alignment: the JSON is broken.");
    }
    if (json is! Map || json['format'] != 'stringlings-alignment') {
      throw const FormatException(
          "This file isn't an alignment from an agent.");
    }
    final order = json['order'];
    if (order is! List || order.isEmpty || order.any((b) => b is! num)) {
      throw const FormatException(
          'The alignment has no "order": which bars it plays.');
    }
    final bars = <ReplyBar>[];
    final rawBars = json['bars'];
    if (rawBars is List) {
      for (final b in rawBars) {
        if (b is! Map || b['startSeconds'] is! num || b['bar'] is! num) {
          throw const FormatException(
              'A bar in the alignment has no start time.');
        }
        bars.add(ReplyBar(
          (b['index'] as num?)?.toInt() ?? bars.length,
          (b['bar'] as num).toInt(),
          (b['startSeconds'] as num).toDouble(),
          b['sure'] != false,
        ));
      }
    }
    final intro = json['intro'];
    final reply = AgentAlignmentReply(
      forId: json['for'] is String ? json['for'] as String : null,
      piece: json['piece'] is String ? json['piece'] as String : null,
      order: [for (final b in order) (b as num).toInt()],
      bars: bars,
      endSeconds: (json['endSeconds'] as num?)?.toDouble(),
      transposeSemitones: (json['transposeSemitones'] as num?)?.toInt() ?? 0,
      intro: intro is Map && intro['description'] is String
          ? intro['description'] as String
          : null,
      notes: json['notes'] is String ? json['notes'] as String : null,
    );
    reply._check();
    return reply;
  }

  void _check() {
    if (bars.isEmpty) return;
    if (bars.length != order.length) {
      throw FormatException('The alignment gives times for ${bars.length} '
          'of the ${order.length} bars in its order.');
    }
    for (var i = 0; i < bars.length; i++) {
      if (bars[i].index != i || bars[i].bar != order[i]) {
        throw FormatException('Bar ${i + 1} of the alignment is bar '
            '${bars[i].bar}, but its order says bar ${order[i]}.');
      }
      if (i > 0 && bars[i].startSeconds <= bars[i - 1].startSeconds) {
        throw FormatException('The alignment goes backwards at bar '
            '${bars[i].bar} (${bars[i].startSeconds} s).');
      }
    }
    final end = endSeconds;
    if (end != null && end <= bars.last.startSeconds) {
      throw const FormatException(
          'The alignment ends before its last bar starts.');
    }
  }

  /// The plan under which [piece] plays [order], or null when none does
  /// (another order, a part of the piece). [prefer] is tried first, then
  /// the score as written, then every count up to four of each repeat and
  /// of the whole piece.
  static PlayingPlan? planFor(ParsedPiece piece, List<int> order,
      {PlayingPlan? prefer}) {
    final measures = piece.measures;
    bool plays(PlayingPlan plan) {
      final o = ParsedPiece.performanceOrder(measures, plan: plan);
      if (o.length != order.length) return false;
      for (var i = 0; i < o.length; i++) {
        if (measures[o[i]].number != order[i]) return false;
      }
      return true;
    }

    for (final p in [?prefer?.recorded, PlayingPlan.asWritten]) {
      if (plays(p)) return p;
    }
    final repeats = ParsedPiece.repeatsOf(measures);
    // Every assignment of 1..4 to each repeat, up to four repeats.
    if (repeats.length > 4) return null;
    var counts = [for (final _ in repeats) 1];
    while (true) {
      for (var passes = 1; passes <= 4; passes++) {
        var plan = PlayingPlan.asWritten.withPasses(passes);
        for (var i = 0; i < repeats.length; i++) {
          final r = repeats[i];
          plan = plan.withRepeatTimes(r.measureNumber,
              counts[i] == r.writtenTimes ? null : counts[i]);
        }
        if (plays(plan)) return plan;
      }
      var i = 0;
      while (i < counts.length && counts[i] == 4) {
        counts[i] = 1;
        i++;
      }
      if (i == counts.length) return null;
      counts = [...counts];
      counts[i]++;
    }
  }

  /// The bars' starts as anchors on [timeline] (generated under the plan
  /// [planFor] found), in the original recording's seconds: [offsetSeconds]
  /// (the trim's start) added back. One per bar, and one at the end when the
  /// agent gave it.
  List<ScoreAudioAnchor> anchorsOn(MidiData timeline, double offsetSeconds) {
    final onsets = timeline.measureOnsetSeconds;
    assert(onsets.length == bars.length);
    return [
      for (var i = 0; i < bars.length; i++)
        ScoreAudioAnchor(
            onsets[i] * 1000, bars[i].startSeconds + offsetSeconds),
      if (endSeconds != null)
        ScoreAudioAnchor(timeline.totalDurationSeconds * 1000,
            endSeconds! + offsetSeconds),
    ];
  }
}
