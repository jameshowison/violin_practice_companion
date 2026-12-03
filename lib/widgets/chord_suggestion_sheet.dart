import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musicxml_tools/musicxml_tools.dart';

import '../models/chord_palette.dart';
import '../services/chord_analysis.dart';
import '../services/providers.dart';

/// Suggested chords for the whole piece (plan.md §8, 2.2), to accept bar by
/// bar: one row per bar with the suggestion and what is heard there now.
/// Bars with no chord of their own start ticked, unless the chord held into
/// them already is the suggestion. Accepting writes
/// `<harmony>`s only ([ChordXmlInjector.setChords]); the chord editor in
/// the measure panel corrects the rest.
Future<void> showChordSuggestions(BuildContext context, WidgetRef ref) async {
  final parsed = ref.read(parsedPieceProvider).valueOrNull;
  if (parsed == null) return;
  final suggestions = ChordSuggester.suggest(parsed);
  if (suggestions.isEmpty) return;
  final accepted = await showModalBottomSheet<Set<int>>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) =>
        _ChordSuggestionSheet(parsed: parsed, suggestions: suggestions),
  );
  if (accepted == null || accepted.isEmpty || !context.mounted) return;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final piece = ref.read(selectedPieceProvider);
  if (piece == null) return;
  try {
    final repo = ref.read(pieceRepositoryProvider);
    // Suggested on the view, so in its key: the source keeps its own.
    final view = ref.read(instrumentViewProvider).valueOrNull;
    final edits = {
      for (final e
          in ChordSuggester.edits(parsed, suggestions, accepted).entries)
        e.key: switch (e.value) {
          final label? => view?.chordToSource(label) ?? label,
          null => null,
        },
    };
    final xml =
        ChordXmlInjector.setChords(await repo.loadMusicXml(piece), edits);
    final updated = await repo.writeEditedMusicXml(piece, xml);
    ref.read(selectedPieceProvider.notifier).state =
        updated.copyWith(sections: piece.sections);
    ref.invalidate(piecesProvider);
    ref.invalidate(pieceMusicXmlProvider);
    messenger?.showSnackBar(SnackBar(
        content: Text(accepted.length == 1
            ? 'Chords added to 1 bar.'
            : 'Chords added to ${accepted.length} bars.')));
  } catch (e) {
    messenger?.showSnackBar(SnackBar(content: Text('Could not add chords: $e')));
  }
}

class _ChordSuggestionSheet extends StatefulWidget {
  final ParsedPiece parsed;
  final List<ChordSuggestion> suggestions;

  const _ChordSuggestionSheet({required this.parsed, required this.suggestions});

  @override
  State<_ChordSuggestionSheet> createState() => _ChordSuggestionSheetState();
}

class _ChordSuggestionSheetState extends State<_ChordSuggestionSheet> {
  late final Map<int, List<ChordSuggestion>> _byBar;
  late final Map<int, List<String>> _written;

  /// The chord heard at each bar's start: the last one written before it.
  late final Map<int, String?> _heldInto;
  late final Set<int> _ticked;

  @override
  void initState() {
    super.initState();
    _byBar = {};
    for (final s in widget.suggestions) {
      (_byBar[s.measureNumber] ??= []).add(s);
    }
    _written = {
      for (final m in widget.parsed.measures)
        m.number: [for (final n in m.notes) ?n.chordSymbol],
    };
    _heldInto = {};
    String? sounding;
    for (final m in widget.parsed.measures) {
      _heldInto[m.number] = sounding;
      for (final c in _written[m.number]!) {
        sounding = c;
      }
    }
    // Ticked: bars that state no chord of their own and would sound
    // different with the suggestion. A bar whose held chord already is
    // the suggestion has nothing to add.
    _ticked = {
      for (final bar in _byBar.keys)
        if ((_written[bar]?.isEmpty ?? true) && !_sameAsNow(bar)) bar,
    };
  }

  /// Whether [bar] already sounds the suggested chords, written or held.
  bool _sameAsNow(int bar) {
    final suggested = [for (final s in _byBar[bar]!) s.chord.label];
    final written = _written[bar] ?? const [];
    final now = written.isEmpty ? [?_heldInto[bar]] : written;
    return now.length == suggested.length &&
        [for (var i = 0; i < now.length; i++) now[i] == suggested[i]]
            .every((b) => b);
  }

  String? _now(int bar) {
    final written = _written[bar] ?? const [];
    if (_sameAsNow(bar)) return 'Already so';
    if (written.isNotEmpty) return 'Written now: ${written.join(', ')}';
    if (_heldInto[bar] case final held?) return 'Now: $held, held';
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bars = _byBar.keys.toList()..sort();
    final all = _ticked.length == bars.length;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.85),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
              child: Text('Suggested chords', style: theme.textTheme.titleMedium),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text(
                'From the melody and the key: I, IV and V where they fit. '
                'Tick the bars to add them to; change any chord afterwards '
                'in the measure editor.',
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                key: const ValueKey('chord_suggest_all'),
                onPressed: () => setState(() {
                  _ticked.clear();
                  if (!all) _ticked.addAll(bars);
                }),
                child: Text(all ? 'Tick none' : 'Tick all'),
              ),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final bar in bars)
                    CheckboxListTile(
                      key: ValueKey('chord_suggest_bar_$bar'),
                      dense: true,
                      controlAffinity: ListTileControlAffinity.leading,
                      value: _ticked.contains(bar),
                      onChanged: (v) => setState(() =>
                          v == true ? _ticked.add(bar) : _ticked.remove(bar)),
                      title: Row(
                        children: [
                          SizedBox(width: 52, child: Text('Bar $bar')),
                          for (final s in _byBar[bar]!) ...[
                            _Pill(s.chord.label, parsed: widget.parsed),
                            const SizedBox(width: 4),
                          ],
                        ],
                      ),
                      subtitle: switch (_now(bar)) {
                        final t? => Text(t),
                        null => null,
                      },
                    ),
                ],
              ),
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
                    key: const ValueKey('chord_suggest_apply'),
                    onPressed: _ticked.isEmpty
                        ? null
                        : () => Navigator.pop(context, {..._ticked}),
                    child: Text(_ticked.length == 1
                        ? 'Add to 1 bar'
                        : 'Add to ${_ticked.length} bars'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A chord name on its degree's colour, as the chord lane draws it.
class _Pill extends StatelessWidget {
  final String label;
  final ParsedPiece parsed;

  const _Pill(this.label, {required this.parsed});

  @override
  Widget build(BuildContext context) {
    final a = ChordAnalysis.analyze(
        keyFifths: parsed.keyFifths, keyMode: ChordSuggester.melodyMode(parsed), chordName: label);
    final fill = ChordPalette.of(a?.degreeIndex, minor: a?.minorQuality ?? false);
    final ink = ChordPalette.inkOn(fill);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: ink.withValues(alpha: 0.25)),
      ),
      child: Text(a == null ? label : '${a.roman} ($label)',
          style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: ink)),
    );
  }
}
