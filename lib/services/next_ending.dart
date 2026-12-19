import 'package:musicxml_tools/musicxml_tools.dart';

/// Which of a repeat's endings (first/second... volta brackets) the player
/// is heading for, so the score can say so while it plays (plan §0.1): with
/// three passes of a tune with 1st and 2nd endings, nobody should have to
/// keep count.
///
/// Built once per piece from its measures; [at] then answers for one
/// performed slot of a timeline (`MidiData.measureNumbers`, the order the
/// cursor actually walks, plan and passes included). The timeline decides,
/// not the written order, because a recording's [PlayingPlan] can play a
/// group of endings any number of times.
class NextEnding {
  NextEnding._(this._groups, this._indexOfNumber);

  final List<_VoltaGroup> _groups;
  final Map<int, int> _indexOfNumber;

  /// No groups of endings at all: [at] always answers null.
  bool get isEmpty => _groups.isEmpty;

  factory NextEnding.of(List<Measure> measures) {
    final groups = <_VoltaGroup>[];
    final indexOf = <int, int>{};
    var back = 0; // document index a :| returns to, as performanceOrder has it
    var i = 0;
    while (i < measures.length) {
      final m = measures[i];
      indexOf.putIfAbsent(m.number, () => i);
      if (m.repeatStart) back = i;
      if (m.endings.isEmpty) {
        i++;
        continue;
      }
      // The run of volta bars from here, split into its brackets: a new
      // bracket wherever the passes named change.
      final lo = i;
      final endings = <Set<int>>[];
      Set<int>? passes;
      while (i < measures.length && measures[i].endings.isNotEmpty) {
        final b = measures[i];
        indexOf.putIfAbsent(b.number, () => i);
        if (b.repeatStart && i > lo) break; // a new repeat opens: a new group
        if (passes == null ||
            passes.length != b.endings.length ||
            !passes.containsAll(b.endings)) {
          passes = b.endings;
          endings.add(<int>{});
        }
        endings.last.add(b.number);
        i++;
      }
      groups.add(_VoltaGroup(bodyFrom: back, lo: lo, hi: i - 1, endings: [
        for (final e in endings) Set.unmodifiable(e),
      ]));
      back = i; // a later bare :| returns to the bar after the group
    }
    return NextEnding._(groups, indexOf);
  }

  /// For the bar at [slot] of [slotMeasures] (measure numbers in the order
  /// played): the ending the player will take next and the group's other
  /// endings, as measure numbers. Null when the cursor isn't inside a
  /// repeat that has endings, that is, before it reaches the repeat's first
  /// bar or after it has left the last ending; and when the timeline never
  /// reaches one of the group's endings from here.
  ///
  /// It switches as the cursor enters the repeat: from the repeat's first
  /// bar (or the jump back to it) through the end of the ending taken.
  ({Set<int> next, Set<int> others})? at(List<int> slotMeasures, int slot) {
    if (_groups.isEmpty || slot < 0 || slot >= slotMeasures.length) {
      return null;
    }
    final here = _indexOfNumber[slotMeasures[slot]];
    if (here == null) return null;
    final g = _groupAround(here);
    if (g == null) return null;
    for (var t = slot; t < slotMeasures.length; t++) {
      final d = _indexOfNumber[slotMeasures[t]];
      if (d == null) return null;
      if (d >= g.lo && d <= g.hi) {
        final number = slotMeasures[t];
        final next = g.endings.firstWhere((e) => e.contains(number));
        return (
          next: next,
          others: {
            for (final e in g.endings)
              if (!identical(e, next)) ...e,
          },
        );
      }
      // Left the repeat's body (a jump elsewhere, or past it) first.
      if (d < g.bodyFrom || d > g.hi) return null;
    }
    return null;
  }

  /// The group whose body or endings hold document index [d].
  _VoltaGroup? _groupAround(int d) {
    for (final g in _groups) {
      if (d >= g.bodyFrom && d <= g.hi) return g;
    }
    return null;
  }
}

class _VoltaGroup {
  const _VoltaGroup({
    required this.bodyFrom,
    required this.lo,
    required this.hi,
    required this.endings,
  });

  /// First document index of the repeated stretch (its `|:`, the bar after
  /// the previous group, or the piece's start).
  final int bodyFrom;

  /// Document indices of the group's first and last volta bar.
  final int lo, hi;

  /// The group's brackets in score order, as measure numbers.
  final List<Set<int>> endings;
}
