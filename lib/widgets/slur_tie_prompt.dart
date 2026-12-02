import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musicxml_tools/musicxml_tools.dart';

import '../services/providers.dart';

/// Pieces asked about this session and let go without an answer (the dialog
/// dismissed): not asked again until the next launch.
final Set<String> _askedThisSession = {};

/// "Ties or slurs?": asks once whether the slurs in the selected piece that
/// join two notes of the same pitch are really ties.
///
/// A scan reads every tie as a slur (`MusicXmlNormalizer.slursToTies`), so
/// such a slur is usually a tie, and a slur plays the held note twice. But
/// it can be meant: a bow's pulse, a fiddle shuffle. So the app no longer
/// changes them on its own. The answer is written into the score: ties, or
/// the slurs kept and marked ([MusicXmlNormalizer.keepSlurs]) so it isn't
/// asked again. Exercises are generated already marked.
///
/// Call with the selected piece's score as loaded; does nothing when there
/// is nothing to ask, a measure edit is in progress, or it was asked already.
Future<void> maybeAskSlursOrTies(
    BuildContext context, WidgetRef ref, String? xml) async {
  final piece = ref.read(selectedPieceProvider);
  if (xml == null || piece == null) return;
  if (_askedThisSession.contains(piece.id)) return;
  if (ref.read(measureDraftProvider) != null) return;
  final count = MusicXmlNormalizer.slurTieCount(xml);
  if (count == 0) return;
  _askedThisSession.add(piece.id);

  final makeTies = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      key: const ValueKey('slur_tie_dialog'),
      title: const Text('Ties or slurs?'),
      content: Text(
        count == 1
            ? 'One slur joins two notes of the same pitch. A scan often reads '
                'a tie (one note held on) as a slur, which plays the note '
                'twice. Make it a tie?'
            : '$count slurs join two notes of the same pitch. A scan often '
                'reads a tie (one note held on) as a slur, which plays the '
                'note twice. Make them ties?',
      ),
      actions: [
        TextButton(
          key: const ValueKey('slur_tie_keep_button'),
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Keep slurs'),
        ),
        FilledButton(
          key: const ValueKey('slur_tie_convert_button'),
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(count == 1 ? 'Make it a tie' : 'Make them ties'),
        ),
      ],
    ),
  );
  if (makeTies == null) return; // dismissed: ask again next launch

  final repo = ref.read(pieceRepositoryProvider);
  final source = await repo.loadMusicXml(piece);
  final answered = makeTies
      ? MusicXmlNormalizer.slursToTies(source)
      : MusicXmlNormalizer.keepSlurs(source);
  final updated = await repo.writeEditedMusicXml(piece, answered);
  // Only if the player is still on this piece.
  if (ref.read(selectedPieceProvider)?.id == piece.id) {
    ref.read(selectedPieceProvider.notifier).state =
        updated.copyWith(sections: piece.sections);
  }
  ref.invalidate(piecesProvider);
  ref.invalidate(pieceMusicXmlProvider);
}
