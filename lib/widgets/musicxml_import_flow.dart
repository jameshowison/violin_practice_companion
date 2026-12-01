import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../screens/piece_detail_screen.dart';
import '../services/musicxml_import.dart';
import '../services/providers.dart';

/// Imports a MusicXML file as a new piece and opens it, from the piece
/// list's Add a piece ▸ Import MusicXML, or from a file another app opened
/// in this one (`incoming_share_handler.dart`).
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
  final MusicXmlImportResult result;
  try {
    result = await importMusicXml(ref.read(pieceRepositoryProvider), bytes,
        fileName: fileName);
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
  ref.invalidate(piecesProvider);
  messenger?.showSnackBar(SnackBar(
    content: Text(result.notes.isEmpty
        ? 'Added “${result.piece.title}”'
        : 'Added “${result.piece.title}”. ${result.notes.join(' ')}'),
  ));
  if (!nav.mounted) return;
  if (toRoot) nav.popUntil((r) => r.isFirst);
  ref.read(selectedPieceProvider.notifier).state = result.piece;
  ref.read(measureSelectionProvider.notifier).state = null;
  unawaited(nav.push(
    MaterialPageRoute<void>(builder: (_) => const PieceDetailScreen()),
  ));
}
