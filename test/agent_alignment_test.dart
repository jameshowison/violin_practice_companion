import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:score_sync/score_sync.dart' show ScoreAudioAnchor;
import 'package:violin_practice_companion/models/alignment_hints.dart';
import 'package:violin_practice_companion/services/agent_alignment.dart';
import 'package:violin_practice_companion/services/midi_generator.dart';

NoteEvent _quarter(int midi) => NoteEvent(
      pitch: 'X',
      midiNumber: midi,
      octave: 4,
      noteValue: NoteValue.quarter,
      dotted: false,
      isRest: false,
    );

/// Bar 1 a one-beat pickup, then |: 2 3 :| 4, in 3/4.
ParsedPiece _piece() => ParsedPiece(
      keySignature: 'G',
      keyFifths: 1,
      keyMode: KeyMode.major,
      beatsPerMeasure: 3,
      measures: [
        Measure(number: 1, notes: [_quarter(62)]),
        Measure(
            number: 2,
            notes: [_quarter(67), _quarter(69), _quarter(71)],
            repeatStart: true),
        Measure(
            number: 3,
            notes: [_quarter(72), _quarter(71), _quarter(69)],
            repeatEnd: true),
        Measure(number: 4, notes: [_quarter(67), _quarter(67), _quarter(67)]),
      ],
    );

void main() {
  final gen = MidiGenerator.forTest();
  final piece = _piece();
  final repeats = ParsedPiece.repeatsOf(piece.measures);

  test('the timeline lists every bar as played, in quarter notes', () {
    final csv = AgentAlignment.timelineCsv(gen.generate(piece, 60));
    expect(csv.trim().split('\n'), [
      'play_index,bar,quarter_notes,start_quarter_notes',
      '0,1,1,0',
      '1,2,3,1',
      '2,3,3,4',
      '3,2,3,7',
      '4,3,3,10',
      '5,4,3,13',
    ]);
  });

  test('a skipped repeat leaves it out of the timeline', () {
    final csv = AgentAlignment.timelineCsv(gen.generate(piece, 60,
        plan: const PlayingPlan(repeatTimes: {3: 1})));
    expect(csv.trim().split('\n').skip(1).map((l) => l.split(',')[1]),
        ['1', '2', '3', '4']);
  });

  test("the app's bar times are in the trimmed file's seconds", () {
    // Generated at 120 bpm: a quarter is 0.5 s. The recording plays it at
    // twice that, starting at 3 s.
    final at = gen.generate(piece, 120);
    final anchors = [
      const ScoreAudioAnchor(0, 3.0),
      ScoreAudioAnchor(at.totalDurationSeconds * 1000,
          3.0 + at.totalDurationSeconds * 2),
    ];
    final csv = AgentAlignment.appAlignmentCsv(at, anchors, 1.0);
    final rows = csv.trim().split('\n');
    expect(rows.first, 'play_index,bar,start_seconds');
    expect(rows[1], '0,1,2.00');
    expect(rows[2], '1,2,3.00'); // 1 quarter = 0.5 s → 1 s recorded
    expect(rows.length, 7);
  });

  test('the hints read as the person said them', () {
    expect(AgentAlignment.describeHints(repeats, null, null),
        '- It plays the score as written (Bars 2–3 twice).');
    final text = AgentAlignment.describeHints(
      repeats,
      const PlayingPlan(repeatTimes: {3: 1}),
      const AlignmentHints(
        differences: {
          RecordingDifference.skipsRepeats,
          RecordingDifference.other,
        },
        notes: 'The piano plays 4 bars first',
        sound: {'players': 'The tune with piano', 'wrong': 'bars 14–20'},
      ),
    );
    expect(text.split('\n'), [
      '- It plays: Bars 2–3 once.',
      '- In my words: "The piano plays 4 bars first"',
      "- Who's playing? The tune with piano",
      '- Where does it go wrong? bars 14–20',
    ]);
  });

  test('the briefing fills every slot', () {
    final template =
        File('assets/engine/alignment_briefing.md').readAsStringSync();
    final filled = AgentAlignment.fillBriefing(
      template,
      title: 'Galopede',
      fileBase: 'Galopede',
      audioFile: 'Galopede.m4a',
      forId: 'galopede/teacher_demo',
      instrument: 'Violin',
      parsed: piece,
      hints: '- It plays the score as written.',
      durationSeconds: 106.8,
      withAppAlignment: true,
      trimStart: 1.2,
    );
    expect(filled, isNot(contains('{{')));
    expect(filled, contains('0:00 in this file is 0:01.2 in the original'));
    expect(filled, contains('app_alignment.csv'));
    expect(filled, contains('"durationSeconds": 106.8'));
    expect(filled, contains('"for": "galopede/teacher_demo"'));
    expect(filled, contains('Galopede.stringlings-align.json'));
  });
}
