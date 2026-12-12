import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../screens/piece_detail_screen.dart';
import '../services/musicxml_import.dart';
import '../services/providers.dart';

/// Imports a MusicXML file and opens the piece, from the piece list's Add a
/// piece ▸ Import MusicXML, or from a file another app opened in this one
/// (`incoming_share_handler.dart`). A file the app sent to a chat app comes
/// back as the piece it was: the player is asked to update that piece or
/// add a new one, and an update can be undone from the snack bar.
///
/// [nav] is the Navigator to open the piece on; with [toRoot] it first pops
/// back to the piece list, for a file that arrives over any screen. Shows a
/// dialog when the file can't be read, and a snack bar naming anything
/// left out of it.
Future<void> runMusicXmlImport(
  WidgetRef ref,
  NavigatorState nav, {
  required Uint8List bytes,
  String? fileName,
  bool toRoot = false,
}) async {
  final messenger = ScaffoldMessenger.maybeOf(nav.context);
  final repo = ref.read(pieceRepositoryProvider);
  final MusicXmlImportResult? result;
  try {
    result = await importMusicXml(repo, bytes,
        fileName: fileName,
        pieces: await ref.read(piecesProvider.future),
        onUpdate: (existing) => askUpdateOrAdd(nav.context, existing.title));
  } catch (e) {
    if (!nav.mounted) return;
    await showDialog<void>(
      context: nav.context,
      builder: (ctx) => AlertDialog(
        title: const Text('Couldn’t import the music'),
        content: Text(e is FormatException ? e.message : '$e'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('OK'),
          ),
        ],
      ),
    );
    return;
  }
  if (result == null) return; // cancelled at the update question
  ref.invalidate(piecesProvider);
  ref.invalidate(pieceMusicXmlProvider);
  final title = '“${result.piece.title}”';
  final said = switch (result.action) {
    MusicXmlImportAction.added => 'Added $title',
    MusicXmlImportAction.updated => 'Updated the music for $title',
    MusicXmlImportAction.unchanged => 'No changes to $title',
  };
  final undo = result.undo;
  messenger?.showSnackBar(SnackBar(
    content: Text(result.notes.isEmpty ? said : '$said. ${result.notes.join(' ')}'),
    // An action keeps a snack bar up until it's tapped unless told not to.
    persist: false,
    action: undo == null
        ? null
        : SnackBarAction(
            label: 'Undo',
            onPressed: () => unawaited(undoScoreReplacement(ref, undo)),
          ),
  ));
  if (!nav.mounted) return;
  if (toRoot) nav.popUntil((r) => r.isFirst);
  ref.read(selectedPieceProvider.notifier).state = result.piece;
  ref.read(measureSelectionProvider.notifier).state = null;
  unawaited(nav.push(
    MaterialPageRoute<void>(builder: (_) => const PieceDetailScreen()),
  ));
}

/// Puts back the music [undo] saved, and shows the piece as it was.
Future<void> undoScoreReplacement(WidgetRef ref, ScoreUndo undo) async {
  final restored = await undo.restore(ref.read(pieceRepositoryProvider));
  ref.invalidate(piecesProvider);
  ref.invalidate(pieceMusicXmlProvider);
  if (ref.read(selectedPieceProvider)?.id == restored.id) {
    ref.read(selectedPieceProvider.notifier).state = restored;
  }
}

/// Asks whether a file that came back as the player's own [title] (sent
/// to a chat app, and edited there) should update that piece or be added as
/// a new one. Null when they cancel.
Future<MusicXmlUpdateChoice?> askUpdateOrAdd(
        BuildContext context, String title) =>
    showDialog<MusicXmlUpdateChoice>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Update “$title”?'),
        content: const Text('This file is a changed copy of a piece you '
            'have. Update the piece with it, keeping its recordings, '
            'practice and scanned pages, or add it as a new piece?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          TextButton(
            key: const ValueKey('musicxml_add_as_new'),
            onPressed: () => Navigator.of(ctx).pop(MusicXmlUpdateChoice.addAsNew),
            child: const Text('Add as new'),
          ),
          TextButton(
            key: const ValueKey('musicxml_update'),
            onPressed: () => Navigator.of(ctx).pop(MusicXmlUpdateChoice.update),
            child: const Text('Update'),
          ),
        ],
      ),
    );
