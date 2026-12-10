import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:violin_practice_companion/services/agent_alignment_reply.dart';
import 'package:violin_practice_companion/services/incoming_share.dart';
import 'package:violin_practice_companion/services/midi_generator.dart';

NoteEvent _quarter() => const NoteEvent(
      pitch: 'A4',
      midiNumber: 69,
      octave: 4,
      noteValue: NoteValue.quarter,
      dotted: false,
      isRest: false,
    );

/// Bar 1 a pickup, then |: 2 3 :| 4, as Galopede's shape.
ParsedPiece _piece() => ParsedPiece(
      keySignature: 'G',
      keyFifths: 1,
      keyMode: KeyMode.major,
      beatsPerMeasure: 1,
      measures: [
        Measure(number: 1, notes: [_quarter()]),
        Measure(number: 2, notes: [_quarter()], repeatStart: true),
        Measure(number: 3, notes: [_quarter()], repeatEnd: true),
        Measure(number: 4, notes: [_quarter()]),
      ],
    );

String _reply(List<int> order, {List<double>? starts, double? end}) =>
    jsonEncode({
      'format': 'stringlings-alignment',
      'version': 1,
      'for': 'galopede/teacher_demo',
      'piece': 'Galopede',
      'order': order,
      'bars': [
        if (starts != null)
          for (var i = 0; i < order.length; i++)
            {
              'index': i,
              'bar': order[i],
              'startSeconds': starts[i],
              'sure': i != 2,
            },
      ],
      'endSeconds': ?end,
      'notes': 'Bar 3 under the strings.',
    });

void main() {
  test('a .stringlings-align.json is routed as an alignment', () {
    expect(IncomingFileKind.of('/x/Galopede.stringlings-align.json'),
        IncomingFileKind.alignment);
  });

  test('reads a reply, fenced in chat words', () {
    final r = AgentAlignmentReply.parse('Here it is:\n```json\n'
        '${_reply([1, 2, 3, 4], starts: [1, 2, 3, 4], end: 5)}\n```\nDone.');
    expect(r.pieceId, 'galopede');
    expect(r.mediaId, 'teacher_demo');
    expect(r.order, [1, 2, 3, 4]);
    expect(r.guessed, 1);
    expect(r.endSeconds, 5);
    expect(r.notes, 'Bar 3 under the strings.');
  });

  test('refuses what it cannot use, saying why', () {
    String? why(String text) {
      try {
        AgentAlignmentReply.parse(text);
        return null;
      } on FormatException catch (e) {
        return e.message;
      }
    }

    expect(why('no json here'), contains("doesn't hold"));
    expect(why('{"format": "other"}'), contains("isn't an alignment"));
    expect(
        why(jsonEncode({
          'format': 'stringlings-alignment',
          'order': [1, 2, 3],
          'bars': [
            {'index': 0, 'bar': 1, 'startSeconds': 1},
          ],
        })),
        contains('times for 1 of the 3 bars'));
    expect(why(_reply([1, 2, 3], starts: [1, 3, 2])),
        contains('goes backwards at bar 3'));
    expect(why(_reply([1, 2], starts: [1, 2], end: 1.5)),
        contains('ends before'));
    // The order alone is fine: an agent that couldn't listen.
    expect(why(_reply([1, 2, 3, 4])), isNull);
  });

  test('finds the plan the order fits', () {
    final p = _piece();
    expect(AgentAlignmentReply.planFor(p, [1, 2, 3, 2, 3, 4]),
        PlayingPlan.asWritten);
    expect(AgentAlignmentReply.planFor(p, [1, 2, 3, 4]),
        const PlayingPlan(repeatTimes: {3: 1}));
    expect(AgentAlignmentReply.planFor(p, [1, 2, 3, 2, 3, 2, 3, 4]),
        const PlayingPlan(repeatTimes: {3: 3}));
    expect(
        AgentAlignmentReply.planFor(p, [1, 2, 3, 4, 1, 2, 3, 4]),
        const PlayingPlan(repeatTimes: {3: 1}, passes: 2));
    // Part of the piece, or another order: no plan says it.
    expect(AgentAlignmentReply.planFor(p, [2, 3, 4]), isNull);
    expect(AgentAlignmentReply.planFor(p, [4, 3, 2, 1]), isNull);
  });

  test('the bars become anchors in the original file, trim added back', () {
    final r = AgentAlignmentReply.parse(
        _reply([1, 2, 3, 4], starts: [1, 2, 3, 4], end: 5));
    final timeline = MidiGenerator.forTest().generate(_piece(), 60,
        plan: const PlayingPlan(repeatTimes: {3: 1}));
    final anchors = r.anchorsOn(timeline, 1.2);
    expect([for (final a in anchors) a.scoreMs], [0, 1000, 2000, 3000, 4000]);
    expect([for (final a in anchors) a.audioSec],
        [for (final s in [1, 2, 3, 4, 5]) closeTo(s + 1.2, 1e-9)]);
  });
}
