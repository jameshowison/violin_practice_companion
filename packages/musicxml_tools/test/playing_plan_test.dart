// A recording's PlayingPlan, and the score's own <repeat times>: the counts
// ParsedPiece.performanceOrder plays each repeat with.

import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:test/test.dart';

Measure _m(
  int number, {
  bool repeatStart = false,
  bool repeatEnd = false,
  bool daCapo = false,
  bool fine = false,
  Set<int> endings = const {},
  int? times,
}) =>
    Measure(
      number: number,
      notes: const [
        NoteEvent(
            pitch: 'A4',
            midiNumber: 69,
            octave: 4,
            noteValue: NoteValue.whole,
            dotted: false,
            isRest: false),
      ],
      repeatStart: repeatStart,
      repeatEnd: repeatEnd,
      daCapo: daCapo,
      fine: fine,
      endings: endings,
      repeatTimes: times,
    );

List<int> _played(List<Measure> ms, [PlayingPlan? plan]) =>
    [for (final i in ParsedPiece.performanceOrder(ms, plan: plan)) ms[i].number];

/// A 4-bar round with one :| at the end, as "I Love The Mountains" is
/// written (16 bars there).
List<Measure> _round() =>
    [_m(1), _m(2), _m(3), _m(4, repeatEnd: true)];

/// `|: 1 2 [1 3 :| [2 4` then 5.
List<Measure> _endings() => [
      _m(1, repeatStart: true),
      _m(2),
      _m(3, endings: {1}, repeatEnd: true),
      _m(4, endings: {2}),
      _m(5),
    ];

String _xml(String measures) => '''<?xml version="1.0"?>
<score-partwise><part-list><score-part id="P1"/></part-list><part id="P1">
$measures
</part></score-partwise>''';

String _bar(int n, [String right = '']) => '''<measure number="$n">
  ${n == 1 ? '<attributes><divisions>1</divisions><time><beats>4</beats><beat-type>4</beat-type></time></attributes>' : ''}
  <note><pitch><step>A</step><octave>4</octave></pitch><duration>4</duration><type>whole</type></note>
  ${right.isEmpty ? '' : '<barline location="right">$right</barline>'}
</measure>''';

void main() {
  group('repeat counts', () {
    test('as written, a :| plays twice', () {
      expect(_played(_round()), [1, 2, 3, 4, 1, 2, 3, 4]);
      expect(_played(_round(), PlayingPlan.asWritten),
          [1, 2, 3, 4, 1, 2, 3, 4]);
    });

    test('a plan can play the round six times', () {
      final order =
          _played(_round(), const PlayingPlan(repeatTimes: {4: 6}));
      expect(order.length, 24);
      expect(order, [for (var p = 0; p < 6; p++) ...[1, 2, 3, 4]]);
    });

    test('once skips the repeat', () {
      final ms = [
        _m(1, repeatStart: true),
        _m(2, repeatEnd: true),
        _m(3),
      ];
      expect(_played(ms, const PlayingPlan(repeatTimes: {2: 1})), [1, 2, 3]);
    });

    test('counts are per repeat', () {
      final ms = [
        _m(1, repeatStart: true),
        _m(2, repeatEnd: true),
        _m(3, repeatStart: true),
        _m(4, repeatEnd: true),
      ];
      expect(_played(ms, const PlayingPlan(repeatTimes: {2: 3, 4: 1})),
          [1, 2, 1, 2, 1, 2, 3, 4]);
    });

    test("the score's own times is the default, and a plan overrides it", () {
      final ms = [_m(1), _m(2, repeatEnd: true, times: 3)];
      expect(_played(ms), [1, 2, 1, 2, 1, 2]);
      expect(_played(ms, const PlayingPlan(repeatTimes: {2: 2})),
          [1, 2, 1, 2]);
    });

    test('passes play the whole order again, repeats included', () {
      expect(_played(_round(), const PlayingPlan(passes: 2)),
          [for (var p = 0; p < 4; p++) ...[1, 2, 3, 4]]);
      final noRepeat = [_m(1), _m(2)];
      expect(_played(noRepeat, const PlayingPlan(passes: 3)),
          [1, 2, 1, 2, 1, 2]);
    });
  });

  group('repeat counts with endings', () {
    test('as written: one pass per ending', () {
      expect(_played(_endings()), [1, 2, 3, 1, 2, 4, 5]);
    });

    test('three times: the first ending twice, then the last', () {
      expect(_played(_endings(), const PlayingPlan(repeatTimes: {3: 3})),
          [1, 2, 3, 1, 2, 3, 1, 2, 4, 5]);
    });

    test('once: straight to the last ending', () {
      expect(_played(_endings(), const PlayingPlan(repeatTimes: {3: 1})),
          [1, 2, 4, 5]);
    });

    test('three endings, four times: 1, 2, 2, 3', () {
      final ms = [
        _m(1, repeatStart: true),
        _m(2, endings: {1}, repeatEnd: true),
        _m(3, endings: {2}, repeatEnd: true),
        _m(4, endings: {3}),
      ];
      expect(_played(ms), [1, 2, 1, 3, 1, 4]);
      expect(_played(ms, const PlayingPlan(repeatTimes: {2: 4})),
          [1, 2, 1, 3, 1, 3, 1, 4]);
    });

    test('endings with no :| marked are keyed by the first ending', () {
      final ms = [
        _m(1),
        _m(2, endings: {1}),
        _m(3, endings: {2}),
      ];
      expect(_played(ms), [1, 2, 1, 3]);
      expect(ParsedPiece.repeatsOf(ms).single.measureNumber, 2);
      expect(_played(ms, const PlayingPlan(repeatTimes: {2: 3})),
          [1, 2, 1, 2, 1, 3]);
    });
  });

  group('D.C. is untouched by a count', () {
    // |: 1 :| 2 Fine 3 D.C. al Fine
    List<Measure> piece() => [
          _m(1, repeatStart: true, repeatEnd: true),
          _m(2, fine: true),
          _m(3, daCapo: true),
        ];

    test('the repeat is not taken again after the jump', () {
      expect(_played(piece()), [1, 1, 2, 3, 1, 2]);
      expect(_played(piece(), const PlayingPlan(repeatTimes: {1: 3})),
          [1, 1, 1, 2, 3, 1, 2]);
    });

    test('passes repeat the whole D.C. form', () {
      expect(_played(piece(), const PlayingPlan(passes: 2)),
          [1, 1, 2, 3, 1, 2, 1, 1, 2, 3, 1, 2]);
    });
  });

  group('repeatsOf', () {
    test('lists each :| with where it goes back to and its written count', () {
      final ms = [
        _m(1, repeatStart: true),
        _m(2, repeatEnd: true),
        _m(3, repeatStart: true),
        _m(4, endings: {1}, repeatEnd: true),
        _m(5, endings: {2}),
        _m(6, repeatEnd: true, times: 4),
      ];
      final r = ParsedPiece.repeatsOf(ms);
      expect([for (final s in r) s.measureNumber], [2, 4, 6]);
      expect([for (final s in r) s.backToNumber], [1, 3, 6]);
      expect([for (final s in r) s.writtenTimes], [2, 2, 4]);
      expect([for (final s in r) s.hasEndings], [false, true, false]);
    });
  });

  group('PlayingPlan JSON', () {
    test('round-trips', () {
      const plan = PlayingPlan(passes: 2, repeatTimes: {16: 6, 8: 1});
      final back = PlayingPlan.fromJson(plan.toJson());
      expect(back, plan);
      expect(back!.repeatTimes, {16: 6, 8: 1});
      expect(back.passes, 2);
      expect(plan.key, 'x2 r8=1 r16=6');
    });

    test('as written is no JSON at all, and absent reads as written', () {
      expect(PlayingPlan.asWritten.toJson(), isNull);
      expect(PlayingPlan.fromJson(null), isNull);
      expect(PlayingPlan.fromJson({'passes': 1}), isNull);
      expect(PlayingPlan.asWritten.key, '');
    });

    test('malformed entries are dropped and counts clamped', () {
      final p = PlayingPlan.fromJson({
        'passes': 99,
        'repeatTimes': {'x': 3, '4': 'two', '8': 0, '12': 3},
      })!;
      expect(p.passes, PlayingPlan.maxCount);
      expect(p.repeatTimes, {8: 1, 12: 3});
    });

    test('withRepeatTimes(null) goes back to as written', () {
      final p = PlayingPlan.asWritten.withRepeatTimes(16, 6);
      expect(p.repeatTimes, {16: 6});
      expect(p.withRepeatTimes(16, null).isAsWritten, isTrue);
    });
  });

  group('<repeat times>', () {
    final parser = MusicXmlParser();
    final xml = _xml([
      _bar(1),
      _bar(2,
          '<bar-style>light-heavy</bar-style><repeat direction="backward" times="3"/>'),
      _bar(3),
    ].join('\n'));

    test('is parsed onto the measure', () {
      final m = parser.parse(xml).measures;
      expect(m[1].repeatEnd, isTrue);
      expect(m[1].repeatTimes, 3);
      expect(m[0].repeatTimes, isNull);
    });

    test('survives editing the repeat barlines', () {
      final edited =
          MeasureXmlEditor.setMeasureRepeats(xml, 2, start: false, end: true);
      expect(parser.parse(edited).measures[1].repeatTimes, 3);
    });

    test('moves with the :| when its bar is deleted', () {
      final edited = MeasureXmlEditor.deleteMeasure(xml, 2);
      final m = parser.parse(edited).measures;
      expect(m[0].repeatEnd, isTrue);
      expect(m[0].repeatTimes, 3);
    });
  });
}
