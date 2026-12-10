import 'package:flutter/material.dart';
import 'package:musicxml_tools/musicxml_tools.dart';

/// "Bars 2–9", or "Bar 4" for a one-bar repeat; [capital] false for the
/// middle of a sentence.
String barsOf(RepeatSpan r, {bool capital = true}) {
  final s = r.backToNumber == r.measureNumber
      ? 'bar ${r.measureNumber}'
      : 'bars ${r.backToNumber}–${r.measureNumber}';
  return capital ? '${s[0].toUpperCase()}${s.substring(1)}' : s;
}

/// "once", "twice", "3 times".
String timesWord(int n) => switch (n) {
      1 => 'once',
      2 => 'twice',
      _ => '$n times',
    };

/// What a recording holds under [plan], in a line: "Bars 2–9 twice",
/// "Bars 2–9 once, the whole tune twice", "Once through".
String describeRecordedPlan(List<RepeatSpan> repeats, PlayingPlan plan) {
  final passes = plan.passes;
  if (repeats.isEmpty) {
    return passes == 1 ? 'Once through' : 'The whole tune ${timesWord(passes)}';
  }
  final parts = [
    for (final (i, r) in repeats.indexed)
      '${barsOf(r, capital: i == 0)} '
          '${timesWord(plan.repeatTimes[r.measureNumber] ?? r.writtenTimes)}',
    if (passes > 1) 'the whole tune ${timesWord(passes)}',
  ];
  return parts.join(', ');
}

/// A stepper per backward repeat of the score ([repeats], from
/// `ParsedPiece.repeatsOf`): how many times the recording plays it. A count
/// set back to the written one is stored as "as written", so a plan that
/// changes nothing is no plan. Under each, what the score has, so its own
/// count doesn't read as a setting. Part of the repeat structure screen.
///
/// Plain Material controls with 48-point targets, laid out to fit a 375-wide
/// phone; nothing here differs by platform.
class RepeatSteppers extends StatelessWidget {
  final List<RepeatSpan> repeats;
  final PlayingPlan plan;
  final ValueChanged<PlayingPlan> onChanged;

  const RepeatSteppers({
    super.key,
    required this.repeats,
    required this.plan,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final r in repeats)
          PlanStepper(
            id: 'repeat_${r.measureNumber}',
            label: barsOf(r),
            detail: '${r.hasEndings ? 'repeat with endings' : 'repeat'}: '
                '${plan.repeatTimes[r.measureNumber] == null ? 'as in the score' : 'the score has ${r.writtenTimes}×'}',
            value: plan.repeatTimes[r.measureNumber] ?? r.writtenTimes,
            onChanged: (v) => onChanged(plan.withRepeatTimes(
                r.measureNumber, v == r.writtenTimes ? null : v)),
          ),
      ],
    );
  }
}

/// How many times the recording plays the whole tune.
class PassesStepper extends StatelessWidget {
  final int passes;
  final String label;
  final ValueChanged<int> onChanged;

  const PassesStepper({
    super.key,
    required this.passes,
    required this.onChanged,
    this.label = 'Whole piece',
  });

  @override
  Widget build(BuildContext context) => PlanStepper(
        id: 'passes',
        label: label,
        detail: passes == 1 ? 'once, as in the score' : 'repeats included',
        value: passes,
        onChanged: onChanged,
      );
}

/// One count, with − and + either side of it.
class PlanStepper extends StatelessWidget {
  final String id;
  final String label;
  final String detail;
  final int value;
  final ValueChanged<int> onChanged;

  const PlanStepper({
    super.key,
    required this.id,
    required this.label,
    required this.detail,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        children: [
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: theme.textTheme.bodyLarge),
                Text(detail, style: theme.textTheme.bodySmall),
              ],
            ),
          ),
          IconButton(
            key: ValueKey('${id}_minus'),
            tooltip: 'Fewer times',
            icon: const Icon(Icons.remove_circle_outline),
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            onPressed: value > 1 ? () => onChanged(value - 1) : null,
          ),
          SizedBox(
            width: 32,
            child: Text(
              '$value×',
              key: ValueKey('${id}_times'),
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium,
            ),
          ),
          IconButton(
            key: ValueKey('${id}_plus'),
            tooltip: 'More times',
            icon: const Icon(Icons.add_circle_outline),
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            onPressed: value < PlayingPlan.maxCount
                ? () => onChanged(value + 1)
                : null,
          ),
        ],
      ),
    );
  }
}
