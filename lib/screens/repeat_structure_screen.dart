import 'package:flutter/material.dart';
import 'package:musicxml_tools/musicxml_tools.dart'
    show ParsedPiece, PlayingPlan, RepeatSpan;

import '../models/alignment_hints.dart';
import '../widgets/playing_plan_controls.dart';
import 'recording_alignment_screen.dart' show practiceChoices;

/// What the repeat structure screen edits, handed back on every change.
typedef RepeatStructure = ({
  PlayingPlan plan,
  bool reuse,
  AlignmentHints hints,
});

/// "Custom repeat structure…" on the alignment screen (docs/plan.md §10.3):
/// "What's different about this recording?", as choices that combine, each
/// opening only the question it needs. Ticking a choice that is about the
/// counts sets the plan; unticking it puts the score's counts back.
///
/// Every change goes to [onChanged] at once, so the alignment screen is up
/// to date however this one is left (Back, or a swipe), and its Realign
/// saves it; its Cancel throws it away.
class RepeatStructureScreen extends StatefulWidget {
  const RepeatStructureScreen({
    super.key,
    required this.piece,
    required this.repeats,
    required this.initial,
    required this.onChanged,
  });

  final ParsedPiece? piece;
  final List<RepeatSpan> repeats;
  final RepeatStructure initial;
  final ValueChanged<RepeatStructure> onChanged;

  /// The choices a [plan] already implies, for a plan stored before there
  /// were choices (or set on another device by an older build).
  static Set<RecordingDifference> impliedBy(
      PlayingPlan plan, List<RepeatSpan> repeats) {
    final counts = plan.recorded.repeatTimes;
    final skipsAll = repeats.isNotEmpty &&
        repeats.every((r) => (counts[r.measureNumber] ?? r.writtenTimes) == 1) &&
        repeats.any((r) => r.writtenTimes > 1);
    return {
      if (skipsAll)
        RecordingDifference.skipsRepeats
      else if (counts.isNotEmpty)
        RecordingDifference.partCount,
      if (plan.passes > 1) RecordingDifference.wholeMore,
    };
  }

  @override
  State<RepeatStructureScreen> createState() => _RepeatStructureScreenState();
}

class _RepeatStructureScreenState extends State<RepeatStructureScreen> {
  late PlayingPlan _plan = widget.initial.plan.recorded;
  late bool _reuse = widget.initial.reuse;
  late AlignmentHints _hints = widget.initial.hints.copyWith(differences: {
    ...widget.initial.hints.differences,
    ...RepeatStructureScreen.impliedBy(widget.initial.plan, widget.repeats),
  });

  late final _startBar =
      TextEditingController(text: _hints.startBar?.toString() ?? '');
  late final _endBar =
      TextEditingController(text: _hints.endBar?.toString() ?? '');
  late final _order = TextEditingController(text: _hints.order ?? '');
  late final _notes = TextEditingController(text: _hints.notes ?? '');

  @override
  void dispose() {
    for (final c in [_startBar, _endBar, _order, _notes]) {
      c.dispose();
    }
    super.dispose();
  }

  void _changed() {
    setState(() {});
    widget.onChanged((plan: _plan, reuse: _reuse, hints: _hints));
  }

  /// The choices this piece can offer: those about repeats need one.
  List<RecordingDifference> get _offered => [
        for (final d in RecordingDifference.values)
          if (widget.repeats.isNotEmpty ||
              (d != RecordingDifference.skipsRepeats &&
                  d != RecordingDifference.partCount))
            d,
      ];

  void _toggle(RecordingDifference d) {
    final on = !_hints.has(d);
    final wasSkipping = _hints.has(RecordingDifference.skipsRepeats);
    _hints = _hints.toggled(d, on);
    switch (d) {
      case RecordingDifference.skipsRepeats:
        _plan = _withRepeats(on ? (_) => 1 : (_) => null);
      case RecordingDifference.partCount:
        // Off, or on in place of skipping: back to the score's counts, to
        // be set with the steppers it opens.
        if (!on || wasSkipping) _plan = _withRepeats((_) => null);
      case RecordingDifference.wholeMore:
        _plan = _plan.withPasses(on ? 2 : 1);
      case RecordingDifference.partway ||
            RecordingDifference.order ||
            RecordingDifference.other:
        break;
    }
    _changed();
  }

  PlayingPlan _withRepeats(int? Function(RepeatSpan) times) {
    var p = _plan;
    for (final r in widget.repeats) {
      final t = times(r);
      p = p.withRepeatTimes(r.measureNumber, t == r.writtenTimes ? null : t);
    }
    return p;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final note = theme.textTheme.bodySmall
        ?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    return Scaffold(
      appBar: AppBar(title: const Text('Repeat structure'), centerTitle: true),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: SingleChildScrollView(
              key: const Key('repeats_scroll'),
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                Text("What's different about this recording?",
                    style: theme.textTheme.titleLarge),
                const SizedBox(height: 6),
                Text(
                  '${_scoreSays()} Pick everything that\'s different; each '
                  'opens just the question it needs.',
                  style: note,
                ),
                const SizedBox(height: 12),
                for (final d in _offered) _choice(d, theme),
                const SizedBox(height: 8),
                Card(
                  margin: EdgeInsets.zero,
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('The app will follow', style: note),
                        const SizedBox(height: 2),
                        Text(
                          describeRecordedPlan(widget.repeats, _plan),
                          key: const Key('repeats_follows'),
                          style: theme.textTheme.titleSmall,
                        ),
                      ],
                    ),
                  ),
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    key: const Key('repeats_reset'),
                    onPressed: _hints.differences.isEmpty && _plan.isAsWritten
                        ? null
                        : () {
                            _plan = PlayingPlan.asWritten;
                            _hints = _hints.copyWith(differences: {});
                            _changed();
                          },
                    child: const Text('Back to as the score is written'),
                  ),
                ),
              ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  String _scoreSays() {
    final reps = widget.repeats;
    if (reps.isEmpty) return 'The score plays straight through once.';
    final parts = [
      for (final r in reps)
        '${barsOf(r, capital: false)} ${timesWord(r.writtenTimes)}',
    ];
    return 'The score plays ${parts.join(' and ')}.';
  }

  Widget _choice(RecordingDifference d, ThemeData theme) {
    final on = _hints.has(d);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: on ? scheme.primaryContainer.withValues(alpha: 0.35) : scheme.surfaceContainerLowest,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(
              color: on ? scheme.primary : scheme.outlineVariant,
              width: on ? 2 : 1),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            CheckboxListTile(
              key: Key('diff_${d.name}'),
              value: on,
              onChanged: (_) => _toggle(d),
              controlAffinity: ListTileControlAffinity.leading,
              title: Text(d.label),
              subtitle: Text(d.example),
            ),
            if (on) _followUp(d, theme),
          ],
        ),
      ),
    );
  }

  Widget _followUp(RecordingDifference d, ThemeData theme) {
    const pad = EdgeInsets.fromLTRB(16, 0, 16, 14);
    switch (d) {
      case RecordingDifference.skipsRepeats:
        return Padding(
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Text(
                  '${widget.repeats.map((r) => barsOf(r)).join(', ')} will '
                  'be followed once.',
                ),
              ),
              ..._practice(theme),
            ],
          ),
        );
      case RecordingDifference.wholeMore:
        return Padding(
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
          child: PassesStepper(
            passes: _plan.passes,
            label: 'Times through the whole tune',
            onChanged: (v) {
              _plan = _plan.withPasses(v);
              _changed();
            },
          ),
        );
      case RecordingDifference.partCount:
        return Padding(
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              RepeatSteppers(
                repeats: widget.repeats,
                plan: _plan,
                onChanged: (p) {
                  _plan = p.recorded;
                  _changed();
                },
              ),
              ..._practice(theme),
            ],
          ),
        );
      case RecordingDifference.partway:
        return Padding(
          padding: pad,
          child: Row(children: [
            Expanded(
                child: _barField('partway_start', 'Starts at bar', _startBar,
                    (v) => _hints = _hints.copyWith(startBar: () => v))),
            const SizedBox(width: 12),
            Expanded(
                child: _barField('partway_end', 'Stops after bar', _endBar,
                    (v) => _hints = _hints.copyWith(endBar: () => v))),
          ]),
        );
      case RecordingDifference.order:
        return Padding(
          padding: pad,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                key: const Key('diff_order_text'),
                controller: _order,
                decoration: const InputDecoration(
                  labelText: 'The order it plays, by bars or sections',
                  hintText: 'e.g. A B A, or 1–9, 10–25, 1–9',
                  border: OutlineInputBorder(),
                ),
                onChanged: (v) {
                  _hints = _hints.copyWith(order: () => v);
                  widget.onChanged(
                      (plan: _plan, reuse: _reuse, hints: _hints));
                },
              ),
              const SizedBox(height: 6),
              Text(
                "Saved as a hint. The app can't follow another order yet; "
                'an agent can (Still not lining up?).',
                style: theme.textTheme.bodySmall,
              ),
            ],
          ),
        );
      case RecordingDifference.other:
        return Padding(
          padding: pad,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                key: const Key('diff_other_text'),
                controller: _notes,
                minLines: 2,
                maxLines: 5,
                decoration: const InputDecoration(
                  labelText: 'Tell us in your own words',
                  hintText: 'e.g. The piano plays 4 bars first, and there\'s '
                      'a pause before the repeat',
                  border: OutlineInputBorder(),
                ),
                onChanged: (v) {
                  _hints = _hints.copyWith(notes: () => v);
                  widget.onChanged(
                      (plan: _plan, reuse: _reuse, hints: _hints));
                },
              ),
              const SizedBox(height: 6),
              Text(
                'Kept with the recording and sent along if you ask an agent.',
                style: theme.textTheme.bodySmall,
              ),
            ],
          ),
        );
    }
  }

  Widget _barField(String key, String label, TextEditingController c,
      void Function(int?) set) {
    return TextField(
      key: Key(key),
      controller: c,
      keyboardType: TextInputType.number,
      decoration:
          InputDecoration(labelText: label, border: const OutlineInputBorder()),
      onChanged: (v) {
        set(int.tryParse(v.trim()));
        widget.onChanged((plan: _plan, reuse: _reuse, hints: _hints));
      },
    );
  }

  /// Under the steppers, when the recording shortens a repeat: how
  /// practice plays it, or why it can only play it as recorded.
  List<Widget> _practice(ThemeData theme) {
    final piece = widget.piece;
    if (piece == null) return const [];
    final c = practiceChoices(piece, widget.repeats, _plan);
    if (c.shortened.isEmpty) return const [];
    final refused = [
      for (final r in c.shortened)
        if (!c.reusable.contains(r)) r,
    ];
    String times(RepeatSpan r) =>
        '${barsOf(r, capital: false)} ${r.writtenTimes}×';
    final reusable = c.reusable;
    final once = reusable.length == 1 ? reusable.single : null;
    return [
      if (reusable.isNotEmpty) ...[
        const SizedBox(height: 12),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Text(
            'The score plays ${reusable.map(times).join(' and ')}. '
            'When practising:',
            key: const Key('align_reuse_line'),
          ),
        ),
        RadioGroup<bool>(
          groupValue: _reuse,
          onChanged: (v) {
            if (v == null) return;
            _reuse = v;
            _changed();
          },
          child: Column(children: [
            RadioListTile<bool>(
              key: const Key('align_reuse_score'),
              value: true,
              dense: true,
              title: Text(once == null
                  ? 'Play this recording as the score does'
                  : 'Play this recording ${once.writtenTimes}×, '
                      'as the score does'),
            ),
            RadioListTile<bool>(
              key: const Key('align_reuse_recorded'),
              value: false,
              dense: true,
              title: const Text('Play it as recorded'),
            ),
          ]),
        ),
      ],
      for (final r in refused) ...[
        const SizedBox(height: 12),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Text(
            r.hasEndings
                ? "This recording doesn't play the first ending of "
                    "${barsOf(r, capital: false)}, so it can't be repeated."
                : "This recording doesn't play every bar the score repeats "
                    "in ${barsOf(r, capital: false)}, so it can't be "
                    'repeated.',
            key: Key('align_reuse_refused_${r.measureNumber}'),
            style: theme.textTheme.bodyMedium,
          ),
        ),
      ],
    ];
  }
}
