// Practice reusing a recording's passes (PlayingPlan.practiceTimes): which
// recorded bar each practised bar is heard in, and when that can't be done.

import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:test/test.dart';

Measure _m(
  int number, {
  bool repeatStart = false,
  bool repeatEnd = false,
  bool daCapo = false,
  bool fine = false,
  Set<int> endings = const {},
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
    );

/// A 4-bar round with one :| at the end, as "I Love The Mountains" is
/// written (16 bars there).
List<Measure> _round() => [_m(1), _m(2), _m(3), _m(4, repeatEnd: true)];

/// Recorded once, practised twice as the score writes it.
const _onceTwice = PlayingPlan(repeatTimes: {4: 1}, practiceTimes: {4: 2});

void main() {
  group('PlayingPlan.mapOrders', () {
    test('the k-th time is the k-th recorded, else the last', () {
      expect(PlayingPlan.mapOrders([0, 1, 0, 1, 0], [0, 1, 0, 1]),
          [0, 1, 2, 3, 2]);
    });

    test('a bar the recording never plays refuses', () {
      expect(PlayingPlan.mapOrders([0, 1, 2], [0, 2]), isNull);
    });
  });

  group('practiceMap', () {
    test('one pass played twice', () {
      final ms = _round();
      expect(ParsedPiece.practiceMap(ms, _onceTwice),
          [0, 1, 2, 3, 0, 1, 2, 3]);
      // Practised as the score does: the practice order is the score's own.
      expect(ParsedPiece.practicePlanOf(ms, _onceTwice).isAsWritten, isTrue);
    });

    test('a skipped repeat in a piece with two', () {
      // |: 1 2 :| |: 3 4 :|, the second repeat skipped by the recording.
      final ms = [
        _m(1, repeatStart: true),
        _m(2, repeatEnd: true),
        _m(3, repeatStart: true),
        _m(4, repeatEnd: true),
      ];
      const plan = PlayingPlan(repeatTimes: {4: 1}, practiceTimes: {4: 2});
      // Recorded 1 2 1 2 3 4; practice 1 2 1 2 3 4 3 4.
      expect(ParsedPiece.practiceMap(ms, plan), [0, 1, 2, 3, 4, 5, 4, 5]);
    });

    test('endings recorded once are refused: no first ending to replay', () {
      // |: 1 2 [1 3 :| [2 4 then 5, recorded straight to the last ending.
      final ms = [
        _m(1, repeatStart: true),
        _m(2),
        _m(3, endings: {1}, repeatEnd: true),
        _m(4, endings: {2}),
        _m(5),
      ];
      const plan = PlayingPlan(repeatTimes: {3: 1}, practiceTimes: {3: 2});
      expect(ParsedPiece.practiceMap(ms, plan), isNull);
    });

    test('six recorded against two written: practice follows the recording',
        () {
      const plan = PlayingPlan(repeatTimes: {4: 6});
      expect(plan.reusesPasses, isFalse);
      expect(ParsedPiece.practicePlanOf(_round(), plan), plan);
      expect(ParsedPiece.practiceMap(_round(), plan),
          [for (var i = 0; i < 24; i++) i]);
    });

    test('D.C.: the repeat is heard from the pass after the jump', () {
      // |: 1 :| 2 Fine 3 D.C. al Fine, recorded without the repeat:
      // 1 2 3 1 2. Practice plays 1 1 2 3 1 2; its second bar 1 is the
      // recording's second time through bar 1 (after the D.C.).
      final ms = [
        _m(1, repeatStart: true, repeatEnd: true),
        _m(2, fine: true),
        _m(3, daCapo: true),
      ];
      const plan = PlayingPlan(repeatTimes: {1: 1}, practiceTimes: {1: 2});
      expect(ParsedPiece.practiceMap(ms, plan), [0, 3, 1, 2, 3, 4]);
    });

    test('D.C. with endings recorded once is refused', () {
      // |: 1 [1 2 :| [2 3 | 4 D.C.: the recording holds 1 3 4 1 3.
      final ms = [
        _m(1, repeatStart: true),
        _m(2, endings: {1}, repeatEnd: true),
        _m(3, endings: {2}),
        _m(4, daCapo: true),
      ];
      const plan = PlayingPlan(repeatTimes: {2: 1}, practiceTimes: {2: 2});
      expect(ParsedPiece.practiceMap(ms, plan), isNull);
    });
  });

  group('practice counts in the plan', () {
    test('round-trip through JSON; the alignment key ignores them', () {
      final back = PlayingPlan.fromJson(_onceTwice.toJson())!;
      expect(_onceTwice.toJson(), {
        'repeatTimes': {'4': 1},
        'practiceTimes': {'4': 2},
      });
      expect(back, _onceTwice);
      expect(back.practiceTimes, {4: 2});
      expect(back.key, 'r4=1');
      expect(back.key, back.recorded.key);
      expect(back == back.recorded, isFalse);
    });

    test("JSON from before practice counts reads as following the recording",
        () {
      final old = PlayingPlan.fromJson({
        'repeatTimes': {'4': 1},
      })!;
      expect(old.reusesPasses, isFalse);
      expect(old, const PlayingPlan(repeatTimes: {4: 1}));
      expect(old.toJson()!.containsKey('practiceTimes'), isFalse);
    });

    test('a practice count with nothing to reuse is dropped', () {
      // No recorded count for bar 8; and bar 4 equal to what is recorded.
      final p = PlayingPlan.fromJson({
        'repeatTimes': {'4': 2},
        'practiceTimes': {'8': 2, '4': 2},
      })!;
      expect(p.practiceTimes, isEmpty);
      expect(
          const PlayingPlan(repeatTimes: {4: 1})
              .withPracticeTimes(4, 2)
              .withRepeatTimes(4, null)
              .isAsWritten,
          isTrue);
    });

    test('practice is the recording with its counts in place', () {
      expect(_onceTwice.practice, const PlayingPlan(repeatTimes: {4: 2}));
      expect(_onceTwice.recorded, const PlayingPlan(repeatTimes: {4: 1}));
    });
  });
}
