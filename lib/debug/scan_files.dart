// Debug-only, like the rest of lib/debug: it reads the host's files, which
// a simulator can and shipped code never does.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:marionette_flutter/marionette_flutter.dart';
import 'package:musicxml_tools/musicxml_tools.dart';

import '../models/piece.dart';
import '../screens/piece_detail_screen.dart';
import '../services/omr_service.dart';
import '../services/providers.dart';
import '../services/piece_activity_store.dart';
import '../services/scan_saver.dart';
import '../widgets/incoming_share_handler.dart' show appNavigatorKey;

/// Debug-only Marionette extension `scanFiles`: scans files headlessly, with
/// the same recognition a scan runs ([OmrService.recognise]: title, notes,
/// chords, lyrics) and the same save ([saveScan]), but no picker and no crop
/// (the whole page, as Done on an untouched crop gives). Then it opens the
/// last piece, so the result is on screen.
///
/// Scan testing is this, not driving the scan UI: the picker and cropper are
/// native and no agent can tap them (CLAUDE.md, "Scan testing and UI
/// testing").
///
/// `paths`: the files, comma-separated, as host paths; a simulator reads the
/// Mac's disk. Each file is one piece (a PDF is all its pages). Returns at
/// once; progress is one `[scan-files]` log line per piece, then
/// `[scan-files] done`.
///
/// `originals` (optional): for each path in turn, the photo it was cropped
/// from, comma-separated, empty for none. The title is read from the
/// original around the crop, as on a device, where it is often above the
/// crop: a dev-library scan's `page_1_original.jpg` beside its
/// `page_1_crop.jpg`. Without one, the crop stands in for it.
///
/// `parts` (optional): `all` saves every part of joined staves as a piece,
/// as choosing so after a scan does; otherwise the top part alone is kept.
void registerScanFiles(ProviderContainer container) {
  var running = false;
  registerMarionetteExtension(
    name: 'scanFiles',
    description: 'Scan files headlessly (param paths: comma-separated host '
        'paths of PDFs or images, one piece each), save them as scans do, and '
        'open the last. Runs in the background; watch the [scan-files] log lines.',
    callback: (params) async {
      final paths = (params['paths'] ?? '')
          .split(',')
          .map((p) => p.trim())
          .where((p) => p.isNotEmpty)
          .toList();
      if (paths.isEmpty) return const MarionetteExtensionResult.error(0, 'no paths');
      final originals = (params['originals'] ?? '').split(',').map((p) => p.trim()).toList();
      final allParts = params['parts'] == 'all';
      if (running) return const MarionetteExtensionResult.error(0, 'already running');
      running = true;
      _scanFiles(container, paths, originals, allParts: allParts)
          .whenComplete(() => running = false);
      return MarionetteExtensionResult.success({'started': paths.length});
    },
  );
  // The cleanup after a scan test: the app's own full delete
  // (LibraryActions.deletePiece: score, media, scan sources, library row).
  registerMarionetteExtension(
    name: 'deletePieces',
    description: 'Delete pieces by id (param ids: comma-separated), as the '
        "library's Delete does. Ids are in the [scan-files] log lines.",
    callback: (params) async {
      final ids = (params['ids'] ?? '')
          .split(',')
          .map((p) => p.trim())
          .where((p) => p.isNotEmpty)
          .toList();
      if (ids.isEmpty) return const MarionetteExtensionResult.error(0, 'no ids');
      final actions = container.read(libraryActionsProvider);
      // Deleting the piece on screen (scanFiles opens what it scanned) would
      // leave its screen up with nothing in it and no way back, so go back
      // to the list first, as the library's Delete is always made from there.
      if (ids.contains(container.read(selectedPieceProvider)?.id)) {
        appNavigatorKey.currentState?.popUntil((r) => r.isFirst);
      }
      final deleted = <String>[];
      for (final id in ids) {
        try {
          await actions.deletePiece(id);
          deleted.add(id);
        } catch (e) {
          return MarionetteExtensionResult.error(0, '$id: $e (deleted: $deleted)');
        }
      }
      return MarionetteExtensionResult.success({'deleted': deleted});
    },
  );
}

Future<void> _scanFiles(ProviderContainer c, List<String> paths, List<String> originals,
    {bool allParts = false}) async {
  final omr = OmrService();
  final sw = Stopwatch()..start();
  for (final (i, path) in paths.indexed) {
    try {
      final bytes = await File(path).readAsBytes();
      final isPdf = path.toLowerCase().endsWith('.pdf');
      final pages = await omr.pagesOf(bytes);
      final originalPath = i < originals.length ? originals[i] : '';
      final original =
          originalPath.isEmpty ? null : await File(originalPath).readAsBytes();
      final result = await omr.recognise(pages, firstOriginal: original);
      final (:piece, :musicXml, :others) = await saveScan(
        c.read(pieceRepositoryProvider),
        c.read(scanSourceStoreProvider),
        result,
        sources: [
          for (final (j, p) in pages.indexed)
            ScanSourcePage(original: j == 0 ? original ?? p : p, cropped: p),
        ],
        source: OmrImageSource.file,
        pdfs: isPdf ? [bytes] : const [],
        keepOtherParts: allParts,
      );
      c.invalidate(piecesProvider);
      markScannedPartsOpened(c.read(pieceActivityProvider.notifier), others);
      final parsed = MusicXmlParser().parse(musicXml);
      final chords = [
        for (final m in parsed.measures)
          for (var i = 0; i < m.notes.length; i++)
            if (m.notes[i].chordSymbol case final s?) '${m.number}:$s@$i',
      ];
      debugPrint('[scan-files] ${path.split('/').last} → "${piece.title}" (${piece.id}): '
          '${parsed.measures.length} bars, ${chords.length} chords ${chords.join(' ')}'
          '${result.otherParts.isEmpty ? '' : ', ${result.otherParts.length + 1} parts'}'
          '${others.isEmpty ? '' : ', also saved ${[for (final o in others) '"${o.title}" (${o.id})'].join(', ')}'}');
      _open(c, piece);
    } catch (e) {
      debugPrint('[scan-files] ${path.split('/').last} FAILED: $e');
    }
  }
  debugPrint('[scan-files] done, ${paths.length} files, ${sw.elapsed.inSeconds} s');
}

/// Shows [piece] as a finished scan does: its screen, on top of the list.
void _open(ProviderContainer c, Piece piece) {
  final nav = appNavigatorKey.currentState;
  if (nav == null) return;
  c.read(selectedPieceProvider.notifier).state = piece;
  c.read(measureSelectionProvider.notifier).state = null;
  nav.popUntil((r) => r.isFirst);
  nav.push(MaterialPageRoute(builder: (_) => const PieceDetailScreen()));
}
