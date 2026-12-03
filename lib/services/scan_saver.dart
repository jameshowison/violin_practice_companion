import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:musicxml_tools/musicxml_tools.dart' show ScannedLyrics;

import '../models/piece.dart';
import 'omr_service.dart';
import 'piece_repository.dart';
import 'scan_source_store.dart';

/// Saves a scan's [result] as a new piece, as every scan does: the lyrics
/// read off the page go into the score as far as they fit (plan.md §8,
/// Phase 4.7), and the pages it was recognised from ([sources], and any
/// [pdfs] they were rendered from) are kept for diagnosis. Returns the
/// piece and the score as saved. The scan screen and the debug
/// `scanFiles` extension both save through here.
Future<({Piece piece, String musicXml})> saveScan(
  PieceRepository repo,
  ScanSourceStore store,
  OmrScanResult result, {
  List<ScanSourcePage>? sources,
  required OmrImageSource source,
  List<Uint8List> pdfs = const [],
}) async {
  var musicXml = result.musicXml;
  if (result.lyrics.isNotEmpty) {
    try {
      musicXml = ScannedLyrics.writeInto(musicXml, result.lyrics).xml;
    } catch (e) {
      debugPrint('[lyrics] could not lay the scan\'s lyrics: $e');
    }
  }
  final piece = await repo.savePiece(result.title, musicXml);
  // Best-effort: losing the diagnostics must never lose the piece.
  if (sources != null) {
    try {
      await store.save(piece.id, sources, source: source, pdfs: pdfs);
    } catch (_) {}
  }
  return (piece: piece, musicXml: musicXml);
}
