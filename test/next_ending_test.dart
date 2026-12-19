// Which ending comes next (plan §0.1): NextEnding over the timeline the
// cursor walks, as performanceOrder unfolds it, plans and passes included.

import 'package:flutter_test/flutter_test.dart';
import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:violin_practice_companion/services/next_ending.dart';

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

/// The timeline's bars (measure numbers, in the order played).
List<int> _slots(List<Measure> ms, {PlayingPlan? plan}) => [
      for (final i in ParsedPiece.performanceOrder(ms, plan: plan))
        ms[i].number,
    ];

/// Per slot: `bar:next-ending-bars`, or `bar:-` when none shows.
List<String> _walk(List<Measure> ms, {PlayingPlan? plan}) {
  final n = NextEnding.of(ms);
  final slots = _slots(ms, plan: plan);
  return [
    for (var s = 0; s < slots.length; s++)
      '${slots[s]}:${n.at(slots, s)?.next.join(',') ?? '-'}',
  ];
}

void main() {
  // 1 |: 2 3 [1 4 :| [2 5 | 6
  final simple = [
    _m(1),
    _m(2, repeatStart: true),
    _m(3),
    _m(4, endings: {1}, repeatEnd: true),
    _m(5, endings: {2}),
    _m(6),
  ];

  test('no endings: never anything to show', () {
    final ms = [_m(1), _m(2, repeatEnd: true), _m(3)];
    final n = NextEnding.of(ms);
    expect(n.isEmpty, isTrue);
    final slots = _slots(ms);
    for (var s = 0; s < slots.length; s++) {
      expect(n.at(slots, s), isNull);
    }
  });

  test('1st and 2nd endings: shows from the |:, switches at the jump back',
      () {
    expect(_walk(simple), [
      '1:-', // before the repeat
      '2:4', '3:4', '4:4', // first time: the 1st ending
      '2:5', '3:5', '5:5', // second time: the 2nd
      '6:-', // past it
    ]);
    final n = NextEnding.of(simple);
    final slots = _slots(simple);
    final first = n.at(slots, 1)!;
    expect(first.next, {4});
    expect(first.others, {5});
    final second = n.at(slots, 4)!;
    expect(second.next, {5});
    expect(second.others, {4});
  });

  test('three passes of the tune (a backing track) count each pass afresh',
      () {
    expect(_walk(simple, plan: const PlayingPlan(passes: 3)), [
      for (var p = 0; p < 3; p++) ...[
        '1:-', '2:4', '3:4', '4:4', '2:5', '3:5', '5:5', '6:-',
      ],
    ]);
  });

  test('no |: means the repeat runs from the start', () {
    final ms = [
      _m(1),
      _m(2),
      _m(3, endings: {1}, repeatEnd: true),
      _m(4, endings: {2}),
    ];
    expect(_walk(ms), ['1:3', '2:3', '3:3', '1:4', '2:4', '4:4']);
  });

  test('a repeat played three times by the plan takes the 1st ending twice',
      () {
    // The written order's 2nd time round would say the 2nd ending; the
    // timeline knows better.
    expect(_walk(simple, plan: const PlayingPlan(repeatTimes: {4: 3})), [
      '1:-',
      '2:4', '3:4', '4:4',
      '2:4', '3:4', '4:4',
      '2:5', '3:5', '5:5',
      '6:-',
    ]);
  });

  test('a repeat played once by the plan goes straight to the 2nd ending', () {
    expect(_walk(simple, plan: const PlayingPlan(repeatTimes: {4: 1})),
        ['1:-', '2:5', '3:5', '5:5', '6:-']);
  });

  test('1st, 2nd and 3rd endings, multi-bar brackets', () {
    // |: 1 [1 2 3 :| [2 4 :| [3 5 6
    final ms = [
      _m(1, repeatStart: true),
      _m(2, endings: {1}),
      _m(3, endings: {1}, repeatEnd: true),
      _m(4, endings: {2}, repeatEnd: true),
      _m(5, endings: {3}),
      _m(6, endings: {3}),
    ];
    expect(_walk(ms), [
      '1:2,3', '2:2,3', '3:2,3',
      '1:4', '4:4',
      '1:5,6', '5:5,6', '6:5,6',
    ]);
    final n = NextEnding.of(ms);
    final slots = _slots(ms);
    expect(n.at(slots, 3)!.others, {2, 3, 5, 6});
  });

  test('a shared bracket "1, 2" against a 3rd', () {
    // |: 1 [1,2 2 :| [3 3
    final ms = [
      _m(1, repeatStart: true),
      _m(2, endings: {1, 2}, repeatEnd: true),
      _m(3, endings: {3}),
    ];
    expect(_walk(ms), ['1:2', '2:2', '1:2', '2:2', '1:3', '3:3']);
  });

  test('two repeats with endings each show their own', () {
    // |: 1 [1 2 :| [2 3 |: 4 [1 5 :| [2 6
    final ms = [
      _m(1, repeatStart: true),
      _m(2, endings: {1}, repeatEnd: true),
      _m(3, endings: {2}),
      _m(4, repeatStart: true),
      _m(5, endings: {1}, repeatEnd: true),
      _m(6, endings: {2}),
    ];
    expect(_walk(ms), [
      '1:2', '2:2', '1:3', '3:3',
      '4:5', '5:5', '4:6', '6:6',
    ]);
  });

  test('after a D.C. the last ending is the one shown', () {
    // |: 1 [1 2 :| [2 3 | 4 D.C. al Fine (Fine at 3)
    final ms = [
      _m(1, repeatStart: true),
      _m(2, endings: {1}, repeatEnd: true),
      _m(3, endings: {2}, fine: true),
      _m(4, daCapo: true),
    ];
    expect(_walk(ms), ['1:2', '2:2', '1:3', '3:3', '4:-', '1:3', '3:3']);
  });

  test('out-of-range slots and unknown bars answer null', () {
    final n = NextEnding.of(simple);
    final slots = _slots(simple);
    expect(n.at(slots, -1), isNull);
    expect(n.at(slots, slots.length), isNull);
    expect(n.at([99], 0), isNull);
  });
}
