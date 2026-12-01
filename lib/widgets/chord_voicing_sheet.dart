import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/chord_shape.dart';
import '../services/instrument_setting.dart' show instrumentFeaturesProvider;
import '../services/providers.dart';
import 'chord_diagram.dart';

/// The voicing palette (plan.md §8, 2.4): every shape [chord] can be played
/// with on this instrument, to pick the one this piece shows. The choice is
/// kept per piece and per chord ([chordVoicingPrefProvider]).
Future<void> showChordVoicings(BuildContext context, String chord) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _ChordVoicingSheet(chord),
    );

class _ChordVoicingSheet extends ConsumerWidget {
  final String chord;
  const _ChordVoicingSheet(this.chord);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final shapes = ref.watch(chordVoicingsProvider(chord));
    final fiddle = ref.watch(instrumentFeaturesProvider).fiddleDiagrams;
    final key = voicingPrefKey(chord, fiddle: fiddle);
    final chosen = ref.watch(chordVoicingPrefProvider)[key];
    final current = shapes
            .where((s) => voicingKey(s) == chosen)
            .firstOrNull ??
        shapes.firstOrNull;

    void pick(ChordShape s) {
      final prefs = ref.read(chordVoicingPrefProvider.notifier);
      final next = {...prefs.state};
      // The first is the default: picking it again forgets the choice.
      if (identical(s, shapes.first)) {
        next.remove(key);
      } else {
        next[key] = voicingKey(s);
      }
      prefs.state = next;
      Navigator.pop(context);
    }

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Ways to play $chord', style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
              fiddle
                  ? 'Bow two or three neighbouring strings. Pick the one to '
                      'show in this piece.'
                  : 'Pick the shape to show in this piece.',
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                for (final (i, s) in shapes.indexed)
                  InkWell(
                    key: ValueKey('chord_voicing_$i'),
                    borderRadius: BorderRadius.circular(10),
                    onTap: () => pick(s),
                    child: Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: identical(s, current)
                              ? theme.colorScheme.primary
                              : theme.colorScheme.outlineVariant,
                          width: identical(s, current) ? 2.5 : 1,
                        ),
                      ),
                      child: ChordDiagram(s),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
