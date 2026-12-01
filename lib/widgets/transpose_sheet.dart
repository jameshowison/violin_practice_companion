import 'package:flutter/material.dart' hide Interval;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musicxml_tools/musicxml_tools.dart';

import '../models/instrument_profile.dart';
import '../services/instrument_view.dart';
import '../services/providers.dart';

/// Transpose the piece to another key (plan.md §8, Phase 3): an easier key to learn in,
/// or the key a recording or teacher plays in. Kept per piece and per player
/// ([pieceKeyShiftProvider]); the score itself is never rewritten, so the
/// original key is always one tap away.
Future<void> showTranspose(BuildContext context, WidgetRef ref) async {
  final parsed = ref.read(parsedPieceProvider).valueOrNull;
  if (parsed == null) return;
  final shift = ref.read(pieceKeyShiftProvider);
  final picked = await showModalBottomSheet<Interval>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => _TransposeSheet(
      parsed: parsed,
      shift: shift,
      profile: ref.read(instrumentProfileProvider),
    ),
  );
  if (picked == null || !context.mounted) return;
  ref.read(pieceKeyShiftProvider.notifier).state = picked;
}

/// [fifths] in [mode], by name: `D major`, `A mixolydian`, `B♭ minor`.
String keyName(int fifths, KeyMode mode) {
  final tonic = ChordSymbol.keyScale(fifths, mode).first;
  final sign = switch (tonic.alter) { 1 => '♯', -1 => '♭', 2 => '𝄪', -2 => '𝄫', _ => '' };
  return '${tonic.step}$sign ${mode.name}';
}

/// How [i] reads: `up a fourth`, `down a fifth`, `up an octave`.
String intervalName(Interval i) {
  if (i.semitones == 0) return 'as written';
  final steps = i.steps.abs();
  const names = ['', 'a second', 'a third', 'a fourth', 'a fifth', 'a sixth',
      'a seventh', 'an octave'];
  final name = steps < names.length ? names[steps] : '${i.semitones.abs()} semitones';
  return '${i.semitones > 0 ? 'up' : 'down'} $name';
}

/// How many of [midis], moved by [semitones], fall outside [profile]'s
/// first-position range: (below, above).
(int, int) outOfRange(
    Iterable<int> midis, int semitones, InstrumentProfile profile) {
  var below = 0, above = 0;
  for (final m in midis) {
    if (m + semitones < profile.lowestMidi) below++;
    if (m + semitones > profile.highestMidi) above++;
  }
  return (below, above);
}

/// The way to [fifthsDelta] that keeps the most notes in [profile]'s range,
/// the nearer of up and down when they keep as many.
Interval bestKeyShift(
    int fifthsDelta, Iterable<int> midis, InstrumentProfile profile) {
  final up = keyShift(fifthsDelta), down = keyShift(fifthsDelta, down: true);
  int out(Interval i) {
    final (b, a) = outOfRange(midis, i.semitones, profile);
    return b + a;
  }

  final (u, d) = (out(up), out(down));
  if (u != d) return u < d ? up : down;
  return up.semitones.abs() <= down.semitones.abs() ? up : down;
}

class _TransposeSheet extends StatefulWidget {
  final ParsedPiece parsed;
  final Interval shift;
  final InstrumentProfile profile;

  const _TransposeSheet(
      {required this.parsed, required this.shift, required this.profile});

  @override
  State<_TransposeSheet> createState() => _TransposeSheetState();
}

class _TransposeSheetState extends State<_TransposeSheet> {
  /// The piece's notes before any key change, as the instrument reads them.
  late final List<int> _midis;

  /// The key signature before any key change.
  late final int _baseFifths;

  late Interval _picked;

  @override
  void initState() {
    super.initState();
    _midis = [
      for (final m in widget.parsed.measures)
        for (final n in m.notes)
          if (!n.isRest) n.midiNumber - widget.shift.semitones,
    ];
    _baseFifths = widget.parsed.keyFifths - _fifthsOf(widget.shift);
    _picked = widget.shift;
  }

  static int _fifthsOf(Interval i) {
    final d = ((i.semitones * 7) % 12 + 12) % 12;
    return d > 6 ? d - 12 : d;
  }

  String? _rangeNote(Interval i) {
    final (below, above) = outOfRange(_midis, i.semitones, widget.profile);
    final low = widget.profile.strings.firstOrNull;
    final parts = [
      if (below > 0)
        low == null
            ? '$below too low'
            : '$below below the $low string',
      if (above > 0) '$above above first position',
    ];
    return parts.isEmpty ? null : '${parts.join(', ')} '
        '(${below + above == 1 ? 'note' : 'notes'})';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final mode = widget.parsed.keyMode;
    final pickedFifths = _fifthsOf(_picked);
    // Every key once, five flats to six sharps, as moves from the written one.
    final keys = [
      for (var t = -5; t <= 6; t++) t - _baseFifths,
      // A score written in seven sharps or flats keeps its own row.
      if (_baseFifths < -5 || _baseFifths > 6) 0,
    ];
    final up = keyShift(pickedFifths), down = keyShift(pickedFifths, down: true);
    final rangeNote = _rangeNote(_picked);
    return SafeArea(
      child: ConstrainedBox(
        constraints:
            BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.85),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
              child: Text('Transpose', style: theme.textTheme.titleMedium),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text(
                'Notes, fingering and chords move to the new key. The score '
                'keeps its own, written in ${keyName(_baseFifths, mode)}.',
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            ),
            const SizedBox(height: 8),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final f in keys)
                      ListTile(
                        key: ValueKey('transpose_${_baseFifths + f}'),
                        dense: true,
                        selected: f == pickedFifths,
                        leading: Icon(f == pickedFifths
                            ? Icons.radio_button_checked
                            : Icons.radio_button_unchecked),
                        title: Text(keyName(_baseFifths + f, mode) +
                            (f == 0 ? ' (as written)' : '')),
                        trailing: Text(_signature(_baseFifths + f),
                            style: theme.textTheme.bodySmall),
                        onTap: () => setState(() => _picked = f == 0
                            ? unison
                            : bestKeyShift(f, _midis, widget.profile)),
                      ),
                ],
              ),
            ),
            if (pickedFifths != 0)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: SegmentedButton<Interval>(
                  key: const ValueKey('transpose_direction'),
                  showSelectedIcon: false,
                  segments: [
                    for (final i in [up, down])
                      ButtonSegment(
                        value: i,
                        label: Text(intervalName(i)),
                        icon: Icon(i.semitones > 0
                            ? Icons.arrow_upward
                            : Icons.arrow_downward),
                      ),
                  ],
                  selected: {_picked},
                  onSelectionChanged: (s) => setState(() => _picked = s.first),
                ),
              ),
            if (rangeNote != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
                child: Text(rangeNote,
                    key: const ValueKey('transpose_range'),
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: theme.colorScheme.error)),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: Row(
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Cancel'),
                  ),
                  const Spacer(),
                  FilledButton(
                    key: const ValueKey('transpose_apply'),
                    onPressed: _picked == widget.shift
                        ? null
                        : () => Navigator.pop(context, _picked),
                    child: Text(pickedFifths == 0 && _picked == unison
                        ? 'Back to ${keyName(_baseFifths, mode)}'
                        : 'Use ${keyName(_baseFifths + pickedFifths, mode)}'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  static String _signature(int fifths) => switch (fifths) {
        0 => 'no sharps or flats',
        > 0 => '$fifths♯',
        _ => '${-fifths}♭',
      };
}
