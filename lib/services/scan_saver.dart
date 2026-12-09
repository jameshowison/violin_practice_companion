import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:musicxml_tools/musicxml_tools.dart' show ScannedLyrics;
import 'package:xml/xml.dart';

import '../models/piece.dart';
import 'omr_service.dart';
import 'piece_activity_store.dart';
import 'piece_repository.dart';
import 'scan_source_store.dart';

/// Saves a scan's [result] as a new piece, as every scan does: the lyrics
/// read off the page go into the score as far as they fit (plan.md §8,
/// Phase 4.7), and the pages it was recognised from ([sources], and any
/// [pdfs] they were rendered from) are kept for diagnosis. Returns the
/// piece and the score as saved. The scan screen and the debug
/// `scanFiles` extension both save through here.
///
/// With [keepOtherParts], each of the result's [OmrScanResult.otherParts] is
/// saved too, as a piece of its own with the same scan sources; they are
/// [others]. Every part is then titled by [partTitle]. Lyrics go with the
/// first only.
Future<({Piece piece, String musicXml, List<Piece> others})> saveScan(
  PieceRepository repo,
  ScanSourceStore store,
  OmrScanResult result, {
  List<ScanSourcePage>? sources,
  required OmrImageSource source,
  List<Uint8List> pdfs = const [],
  bool keepOtherParts = false,
}) async {
  var musicXml = result.musicXml;
  if (result.lyrics.isNotEmpty) {
    try {
      musicXml = ScannedLyrics.writeInto(musicXml, result.lyrics).xml;
    } catch (e) {
      debugPrint('[lyrics] could not lay the scan\'s lyrics: $e');
    }
  }
  final named = keepOtherParts && result.otherParts.isNotEmpty;
  final piece = named
      ? await _savePart(repo, partTitle(result, 0), musicXml)
      : await repo.savePiece(result.title, musicXml);
  final others = [
    if (named)
      for (final (i, part) in result.otherParts.indexed)
        await _savePart(repo, partTitle(result, i + 1), part),
  ];
  // Best-effort: losing the diagnostics must never lose the piece.
  if (sources != null) {
    for (final p in [piece, ...others]) {
      try {
        await store.save(p.id, sources, source: source, pdfs: pdfs);
      } catch (_) {}
    }
  }
  return (piece: piece, musicXml: musicXml, others: others);
}

/// The title of part [index] of [result] saved as a piece: the scan's
/// title followed by the name printed beside that part's staff, "I Love
/// The Mountains (Violin 1-4)". "Part 2" stands in where no name was read,
/// or where two parts would share one.
String partTitle(OmrScanResult result, int index) {
  final names = result.partNames;
  final name = index < names.length ? names[index] : null;
  final unique = name != null &&
      names.where((n) => n?.toLowerCase() == name.toLowerCase()).length == 1;
  return '${result.title} (${unique ? name : 'Part ${index + 1}'})';
}

/// Saves [xml] as a piece titled [title], its own `<work-title>` (which the
/// library falls back on for a lost title) renamed to match.
Future<Piece> _savePart(PieceRepository repo, String title, String xml) {
  try {
    final doc = XmlDocument.parse(xml);
    final workTitle = doc.findAllElements('work-title').firstOrNull;
    if (workTitle != null) {
      workTitle.innerText = title;
      xml = doc.toXmlString();
    }
  } on XmlException {
    // Saved as it is: the title index still names it.
  }
  return repo.savePiece(title, xml);
}

/// Puts a scan's [others] (its other parts, saved as pieces) on Recents, as
/// if opened a moment before the piece the scan opens.
void markScannedPartsOpened(PieceActivityNotifier activity, List<Piece> others) {
  final before = DateTime.now().subtract(const Duration(seconds: 1));
  for (final p in others) {
    activity.opened(p.id, before);
  }
}
