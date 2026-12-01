import 'package:flutter/material.dart' hide Interval;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musicxml_tools/musicxml_tools.dart' hide Clef;

import '../models/instrument_profile.dart';
import '../services/instrument_setting.dart' show otherClefShiftProvider;
import '../services/instrument_view.dart';
import '../services/providers.dart';

/// Transpose the piece to another key (plan.md §8, Phase 3): an easier key
/// to learn in, or the key a recording or teacher plays in. Kept per piece
/// and per player ([pieceKeyShiftProvider]); the score itself is never
/// rewritten, so the written key is always one tap away.
///
/// Everything here starts from the score's own key. On a viola or cello
/// reading violin music, the player's default for such music is one of the
/// keys, marked, and a piece's own key replaces it.
Future<void> showTranspose(BuildContext context, WidgetRef ref) async {
  final xml = ref.read(pieceMusicXmlProvider).valueOrNull;
  if (xml == null) return;
  final source = InstrumentView.read(xml);
  if (source == null) return;
  final written = MusicXmlParser().parse(xml);
  final picked = await showModalBottomSheet<({Interval? shift})>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => _TransposeSheet(
      source: source,
      writtenFifths: written.keyFifths,
      mode: written.keyMode,
      shift: ref.read(pieceKeyShiftProvider),
      otherClefShift: ref.read(otherClefShiftProvider),
      profile: ref.read(instrumentProfileProvider),
    ),
  );
  if (picked == null || !context.mounted) return;
  ref.read(pieceKeyShiftProvider.notifier).state = picked.shift;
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

/// What the drawer says under "Transpose…" for [view]: null when the piece
/// is read in its written key.
String? transposeSummary(InstrumentView? view) {
  if (view == null || view.keyMove == unison) return null;
  return 'Moved ${intervalName(view.keyMove)}'
      '${view.fromDefault ? ', as set for violin music' : ''}';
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

/// The way to [fifthsDelta] that leaves the fewest notes [outside] the
/// range, the nearer of up and down when they leave as many.
Interval bestKeyShift(int fifthsDelta, int Function(Interval) outside) {
  final up = keyShift(fifthsDelta), down = keyShift(fifthsDelta, down: true);
  final (u, d) = (outside(up), outside(down));
  if (u != d) return u < d ? up : down;
  return up.semitones.abs() <= down.semitones.abs() ? up : down;
}

class _TransposeSheet extends StatefulWidget {
  final SourceNotes source;
  final int writtenFifths;
  final KeyMode mode;
  final Interval? shift;
  final Interval otherClefShift;
  final InstrumentProfile profile;

  const _TransposeSheet({
    required this.source,
    required this.writtenFifths,
    required this.mode,
    required this.shift,
    required this.otherClefShift,
    required this.profile,
  });

  @override
  State<_TransposeSheet> createState() => _TransposeSheetState();
}

class _TransposeSheetState extends State<_TransposeSheet> {
  /// The key move the piece gets with no key of its own.
  late final Interval _default;

  /// Whether the octave is chosen for the instrument, so up or down is not
  /// a choice ([InstrumentView.choosesOctave]).
  late final bool _choosesOctave;

  /// The key move picked: what the piece will be read in.
  late Interval _move;

  InstrumentView _fit(Interval? shift) => InstrumentView.fit(
      widget.profile, widget.source,
      shift: shift, otherClefShift: widget.otherClefShift);

  @override
  void initState() {
    super.initState();
    final standing = _fit(null);
    _default = standing.keyMove;
    _choosesOctave = standing.choosesOctave;
    _move = _fit(widget.shift).keyMove;
  }

  /// The notes outside the range with [move], as the view will show them:
  /// after the octave is chosen, where it is.
  (int, int) _outside(Interval move) => outOfRange(
      widget.source.midis, _fit(move).interval.semitones, widget.profile);

  int _outsideCount(Interval move) {
    final (below, above) = _outside(move);
    return below + above;
  }

  /// The move [delta] fifths from the written key: the default's own when
  /// it is that key, else up, or (in the instrument's own clef) whichever
  /// way keeps more of the tune in range.
  Interval _moveFor(int delta) {
    if (delta == fifthsOf(_default)) return _default;
    if (_choosesOctave) return keyShift(delta);
    return bestKeyShift(delta, _outsideCount);
  }

  /// What is stored: null when the pick is what the piece gets anyway.
  Interval? get _result => _move == _default ? null : _move;

  String? _rangeNote() {
    final (below, above) = _outside(_move);
    final low = widget.profile.strings.firstOrNull;
    final parts = [
      if (below > 0)
        low == null ? '$below too low' : '$below below the $low string',
      if (above > 0) '$above above first position',
    ];
    return parts.isEmpty
        ? null
        : '${parts.join(', ')} (${below + above == 1 ? 'note' : 'notes'})';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final mode = widget.mode;
    final written = widget.writtenFifths;
    final pickedDelta = fifthsOf(_move);
    final defaultDelta = _default == unison ? null : fifthsOf(_default);
    // Every key once, five flats to six sharps, as moves from the written one.
    final keys = [
      for (var t = -5; t <= 6; t++) t - written,
      // A score written in seven sharps or flats keeps its own row.
      if (written < -5 || written > 6) 0,
    ];
    final rangeNote = _rangeNote();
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
                'is written in ${keyName(written, mode)}.'
                '${_choosesOctave ? ' The octave is chosen to suit the '
                    '${widget.profile.displayName.toLowerCase()}.' : ''}',
                key: const ValueKey('transpose_intro'),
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
                      key: ValueKey('transpose_${written + f}'),
                      dense: true,
                      selected: f == pickedDelta,
                      leading: Icon(f == pickedDelta
                          ? Icons.radio_button_checked
                          : Icons.radio_button_unchecked),
                      title: Text(keyName(written + f, mode) +
                          (f == 0
                              ? ' (as written)'
                              : f == defaultDelta
                                  ? ' (your setting for violin music)'
                                  : '')),
                      trailing: Text(_signature(written + f),
                          style: theme.textTheme.bodySmall),
                      onTap: () => setState(() => _move = _moveFor(f)),
                    ),
                ],
              ),
            ),
            // Up or down matters only where the move is taken as asked.
            if (pickedDelta != 0 && !_choosesOctave)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: SegmentedButton<Interval>(
                  key: const ValueKey('transpose_direction'),
                  showSelectedIcon: false,
                  segments: [
                    for (final i in [
                      keyShift(pickedDelta),
                      keyShift(pickedDelta, down: true),
                    ])
                      ButtonSegment(
                        value: i,
                        label: Text(intervalName(i)),
                        icon: Icon(i.semitones > 0
                            ? Icons.arrow_upward
                            : Icons.arrow_downward),
                      ),
                  ],
                  selected: {_move},
                  onSelectionChanged: (s) => setState(() => _move = s.first),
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
                    onPressed: _result == widget.shift
                        ? null
                        : () => Navigator.pop(context, (shift: _result)),
                    child: Text('Use ${keyName(written + pickedDelta, mode)}'),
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
