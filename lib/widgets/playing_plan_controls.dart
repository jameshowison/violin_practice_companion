import 'package:flutter/material.dart';
import 'package:musicxml_tools/musicxml_tools.dart';

/// "How many times does this recording play it": a stepper per backward
/// repeat of the score ([repeats], from `ParsedPiece.repeatsOf`), and one
/// for the whole piece, editing what a recording's [PlayingPlan] holds.
/// Part of the alignment screen (`RecordingAlignmentScreen`); a count set
/// back to the written one is stored as "as written", so a plan that
/// changes nothing is no plan.
///
/// Plain Material controls with 48-point targets, laid out to fit a 375-wide
/// phone; nothing here differs by platform.
class PlayingPlanControls extends StatelessWidget {
  final List<RepeatSpan> repeats;
  final PlayingPlan plan;
  final ValueChanged<PlayingPlan> onChanged;

  const PlayingPlanControls({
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
        const Text(
          'If the recording plays the tune more (or fewer) times than the '
          'score shows, say how many, so the score can follow it round.',
        ),
        for (final r in repeats)
          _Stepper(
            id: 'repeat_${r.measureNumber}',
            label: r.backToNumber == r.measureNumber
                ? 'Bar ${r.measureNumber}'
                : 'Bars ${r.backToNumber}–${r.measureNumber}',
            // Say what the score has, so its own count shown here doesn't
            // read as something someone set.
            detail: '${r.hasEndings ? 'repeat with endings' : 'repeat'}: '
                '${plan.repeatTimes[r.measureNumber] == null ? 'as in the score' : 'the score has ${r.writtenTimes}×'}',
            value: plan.repeatTimes[r.measureNumber] ?? r.writtenTimes,
            onChanged: (v) => onChanged(plan.withRepeatTimes(
                r.measureNumber, v == r.writtenTimes ? null : v)),
          ),
        _Stepper(
          id: 'passes',
          label: 'Whole piece',
          detail: plan.passes == 1
              ? 'played once, as in the score'
              : repeats.isEmpty
                  ? 'played ${plan.passes} times'
                  : 'played ${plan.passes} times, repeats included',
          value: plan.passes,
          onChanged: (v) => onChanged(plan.withPasses(v)),
        ),
      ],
    );
  }
}

class _Stepper extends StatelessWidget {
  final String id;
  final String label;
  final String detail;
  final int value;
  final ValueChanged<int> onChanged;

  const _Stepper({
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
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        children: [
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
