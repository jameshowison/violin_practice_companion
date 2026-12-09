/// How one recording plays a score, where it differs from what is written:
/// how many times each backward repeat's section is played, and how many
/// times the whole piece is played through.
///
/// It belongs to a recording, not to the score: one score serves several
/// recordings, and a round that one teacher sings twice another plays six
/// times. `ParsedPiece.performanceOrder` takes it, so the aligner's
/// reference and the playback cursor walk the same order.
///
/// Two knobs, because players think in two ways:
///  * [repeatTimes] is "the A strain three times" or "round the tune six
///    times": the count for one `:|`, in total, so 2 is as written, 1 skips
///    the repeat and 3 or more adds passes. For a round written as one
///    16-bar tune with a `:|` at bar 16, a recording that sings it six times
///    is `repeatTimes: {16: 6}`. With first and second endings, every pass
///    but the last takes the first ending (the second, third... in turn
///    when there are more) and the last pass takes the last one.
///  * [passes] plays the whole order, repeats included, that many times in
///    a row: the only way to say "twice through" for a score that has no
///    repeat to count, or for a form with a D.C.
///
/// A count can't go in the score's own `<repeat times>` (also honoured, as
/// the score's default) because it is a fact about one recording.
class PlayingPlan {
  /// Times the whole playing order (with [repeatTimes] applied) is played,
  /// back to back. At least 1.
  final int passes;

  /// For a backward repeat, by the measure number of the bar that carries
  /// the `:|` (for first/second endings with no `:|` marked, the last bar
  /// of the first ending): the times its section is played in total.
  /// Absent means as written: the score's `times`, else 2, or one pass per
  /// ending.
  final Map<int, int> repeatTimes;

  const PlayingPlan({this.passes = 1, this.repeatTimes = const {}});

  /// The score as written: what a null plan means too.
  static const asWritten = PlayingPlan();

  /// Largest count either knob takes: more than any recording plays, and a
  /// bound on how long a malformed plan can make the timeline.
  static const maxCount = 9;

  bool get isAsWritten => passes <= 1 && repeatTimes.isEmpty;

  /// This plan with the repeat at bar [measureNumber] played [times] times,
  /// or back to as written when [times] is null.
  PlayingPlan withRepeatTimes(int measureNumber, int? times) {
    final next = Map<int, int>.of(repeatTimes);
    if (times == null) {
      next.remove(measureNumber);
    } else {
      next[measureNumber] = times.clamp(1, maxCount);
    }
    return PlayingPlan(passes: passes, repeatTimes: next);
  }

  PlayingPlan withPasses(int passes) =>
      PlayingPlan(passes: passes.clamp(1, maxCount), repeatTimes: repeatTimes);

  /// A short, stable identity for this plan: `''` as written, otherwise
  /// e.g. `x3 r16=6`. Stored with an alignment, so an alignment made for
  /// another plan is known to be stale (it describes another timeline).
  String get key {
    if (isAsWritten) return '';
    final bars = repeatTimes.keys.toList()..sort();
    return [
      if (passes > 1) 'x$passes',
      for (final b in bars) 'r$b=${repeatTimes[b]}',
    ].join(' ');
  }

  /// Null for as written, so a recording with no plan stores no field and
  /// its row is the same bytes as one written before plans existed.
  Map<String, dynamic>? toJson() => isAsWritten
      ? null
      : {
          if (passes > 1) 'passes': passes,
          if (repeatTimes.isNotEmpty)
            'repeatTimes': {
              for (final e in repeatTimes.entries) '${e.key}': e.value,
            },
        };

  /// Null for anything absent or malformed (read as as written); bad
  /// entries are dropped one by one.
  static PlayingPlan? fromJson(Object? json) {
    if (json is! Map) return null;
    final p = json['passes'];
    final passes = p is num ? p.toInt().clamp(1, maxCount) : 1;
    final times = <int, int>{};
    final raw = json['repeatTimes'];
    if (raw is Map) {
      for (final e in raw.entries) {
        final bar = int.tryParse('${e.key}');
        final v = e.value;
        if (bar != null && v is num) times[bar] = v.toInt().clamp(1, maxCount);
      }
    }
    final plan = PlayingPlan(passes: passes, repeatTimes: times);
    return plan.isAsWritten ? null : plan;
  }

  @override
  bool operator ==(Object other) =>
      other is PlayingPlan && other.key == key;

  @override
  int get hashCode => key.hashCode;

  @override
  String toString() => 'PlayingPlan(${isAsWritten ? 'as written' : key})';
}

/// One backward repeat a [PlayingPlan] can count: what the plan's editor
/// lists. See `ParsedPiece.repeatsOf`.
class RepeatSpan {
  /// The [PlayingPlan.repeatTimes] key: the `:|` bar's measure number.
  final int measureNumber;

  /// The measure number playing goes back to.
  final int backToNumber;

  /// Times the section plays as written (the score's `times`, 2, or the
  /// number of endings).
  final int writtenTimes;

  /// Whether it has first/second endings.
  final bool hasEndings;

  const RepeatSpan({
    required this.measureNumber,
    required this.backToNumber,
    required this.writtenTimes,
    this.hasEndings = false,
  });

  @override
  String toString() =>
      'RepeatSpan($backToNumber–$measureNumber ×$writtenTimes'
      '${hasEndings ? ', endings' : ''})';
}
