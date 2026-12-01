import 'package:flutter/material.dart';
import 'package:musicxml_tools/musicxml_tools.dart';

import '../models/chord_palette.dart';
import '../services/chord_analysis.dart';

/// What the chord picker returned: a chord name, or [label] null to remove
/// the chord there. The sheet itself returns null when dismissed.
class ChordPick {
  final String? label;
  const ChordPick(this.label);
}

/// Picks the chord that starts at a note (plan.md §8, 2.1): the key's own
/// chords first, one tap each, in the colours the score's chord bars use;
/// then any chord, by root and quality.
Future<ChordPick?> showChordPicker(
  BuildContext context, {
  required int keyFifths,
  required KeyMode keyMode,
  String? current,
}) =>
    showModalBottomSheet<ChordPick>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _ChordPickerSheet(
          keyFifths: keyFifths, keyMode: keyMode, current: current),
    );

/// The key's chords in the order a learner meets them: I, IV, V, then V7,
/// then the other major and minor triads (vi, ii, iii, and the ♭VII of a
/// mixolydian or minor tune). Diminished triads are left to "Any chord".
List<ChordSymbol> keyChords(int keyFifths, KeyMode mode) {
  ChordSymbol triad(int d) => ChordSymbol.diatonicTriad(keyFifths, mode, d);
  // V7 shares V's root; in a mode whose v is minor it is still the
  // major-third dominant (E7 in A minor or A mixolydian).
  final five = triad(4);
  return [
    for (final d in const [0, 3, 4]) triad(d),
    ChordSymbol(five.rootStep,
        rootAlter: five.rootAlter, quality: ChordQuality.dominant),
    for (final d in const [6, 5, 1, 2])
      if (triad(d).quality != ChordQuality.diminished) triad(d),
  ];
}

class _ChordPickerSheet extends StatefulWidget {
  final int keyFifths;
  final KeyMode keyMode;
  final String? current;

  const _ChordPickerSheet(
      {required this.keyFifths, required this.keyMode, this.current});

  @override
  State<_ChordPickerSheet> createState() => _ChordPickerSheetState();
}

class _ChordPickerSheetState extends State<_ChordPickerSheet> {
  static const _steps = ['C', 'D', 'E', 'F', 'G', 'A', 'B'];
  static const _qualities = [
    ChordQuality.major,
    ChordQuality.minor,
    ChordQuality.dominant,
    ChordQuality.minorSeventh,
    ChordQuality.majorSeventh,
    ChordQuality.sus4,
    ChordQuality.sus2,
    ChordQuality.diminished,
    ChordQuality.augmented,
    ChordQuality.majorSixth,
    ChordQuality.minorSixth,
    ChordQuality.dominantNinth,
  ];

  static const _glyph = TextStyle(fontSize: 20);

  late String _step;
  late int _alter;
  late ChordQuality _quality;

  @override
  void initState() {
    super.initState();
    final c = widget.current == null ? null : ChordSymbol.parse(widget.current!);
    final tonic = ChordSymbol.diatonicTriad(widget.keyFifths, widget.keyMode, 0);
    _step = c?.rootStep ?? tonic.rootStep;
    _alter = (c?.rootAlter ?? tonic.rootAlter).clamp(-1, 1);
    _quality = c?.quality ?? ChordQuality.major;
  }

  ChordSymbol get _built =>
      ChordSymbol(_step, rootAlter: _alter, quality: _quality);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final caption = theme.textTheme.labelMedium
        ?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(widget.current == null ? 'Add a chord here' : 'Change the chord',
                style: theme.textTheme.titleMedium),
            const SizedBox(height: 12),
            Text('In this key', style: caption),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final c in keyChords(widget.keyFifths, widget.keyMode))
                  _KeyChordChip(
                    key: ValueKey('chord_pick_key_${c.label}'),
                    chord: c,
                    keyFifths: widget.keyFifths,
                    keyMode: widget.keyMode,
                    selected: c.label == widget.current,
                    onTap: () => Navigator.pop(context, ChordPick(c.label)),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            Text('Any chord', style: caption),
            const SizedBox(height: 6),
            SegmentedButton<String>(
              key: const ValueKey('chord_pick_root'),
              showSelectedIcon: false,
              style: const ButtonStyle(
                  visualDensity: VisualDensity.compact,
                  padding: WidgetStatePropertyAll(EdgeInsets.zero)),
              segments: [
                for (final s in _steps)
                  ButtonSegment(
                      value: s,
                      label: Text(s, key: ValueKey('chord_pick_root_$s'))),
              ],
              selected: {_step},
              onSelectionChanged: (v) => setState(() => _step = v.first),
            ),
            const SizedBox(height: 6),
            SegmentedButton<int>(
              key: const ValueKey('chord_pick_alter'),
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: -1, label: Text('♭', style: _glyph)),
                ButtonSegment(value: 0, label: Text('♮', style: _glyph)),
                ButtonSegment(value: 1, label: Text('♯', style: _glyph)),
              ],
              selected: {_alter},
              onSelectionChanged: (v) => setState(() => _alter = v.first),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final q in _qualities)
                  ChoiceChip(
                    key: ValueKey('chord_pick_quality_${q.name}'),
                    showCheckmark: false,
                    label: Text(q.suffix.isEmpty ? 'major' : q.suffix),
                    selected: _quality == q,
                    onSelected: (_) => setState(() => _quality = q),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                if (widget.current != null)
                  TextButton.icon(
                    key: const ValueKey('chord_pick_remove'),
                    icon: const Icon(Icons.delete_outline),
                    label: const Text('Remove'),
                    onPressed: () => Navigator.pop(context, const ChordPick(null)),
                  ),
                const Spacer(),
                FilledButton(
                  key: const ValueKey('chord_pick_use'),
                  onPressed: () =>
                      Navigator.pop(context, ChordPick(_built.label)),
                  child: Text('Use ${_built.label}'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// One of the key's chords: its name on its degree's colour, with the
/// numeral beside it, as the chord lane draws it.
class _KeyChordChip extends StatelessWidget {
  final ChordSymbol chord;
  final int keyFifths;
  final KeyMode keyMode;
  final bool selected;
  final VoidCallback onTap;

  const _KeyChordChip({
    super.key,
    required this.chord,
    required this.keyFifths,
    required this.keyMode,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final a = ChordAnalysis.analyze(
        keyFifths: keyFifths, keyMode: keyMode, chordName: chord.label);
    final fill = ChordPalette.of(a?.degreeIndex, minor: a?.minorQuality ?? false);
    final ink = ChordPalette.inkOn(fill);
    return Material(
      color: fill,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(
          color: selected
              ? Theme.of(context).colorScheme.primary
              : ink.withValues(alpha: 0.25),
          width: selected ? 2.5 : 1,
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(chord.label,
                  style: TextStyle(
                      fontSize: 16, fontWeight: FontWeight.w700, color: ink)),
              if (a != null) ...[
                const SizedBox(width: 6),
                Text(a.roman,
                    style: TextStyle(fontSize: 12, color: ink.withValues(alpha: 0.8))),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
