import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:musicxml_tools/musicxml_tools.dart';

import '../models/piece.dart';
import 'piece_repository.dart';
import 'section_detector.dart';
import 'piece_share_bundle.dart' show sameScore;
import 'score_undo.dart';

export 'score_undo.dart';

/// What an import did with the file.
enum MusicXmlImportAction {
  /// Saved as a new piece.
  added,

  /// Replaced the music of the piece it was sent out as ([PieceIdTag]).
  updated,

  /// It was that piece, with nothing changed.
  unchanged,
}

/// The player's answer when a file comes back as a piece they have
/// ([MusicXmlFile.pieceId]) with different music.
enum MusicXmlUpdateChoice { update, addAsNew }

/// A MusicXML file saved, and what was left out of it.
class MusicXmlImportResult {
  final Piece piece;

  /// From [MusicXmlFile.notes]: parts, staves or voices left out.
  final List<String> notes;

  final MusicXmlImportAction action;

  /// For [MusicXmlImportAction.updated]: the music as it was, to undo it.
  final ScoreUndo? undo;

  const MusicXmlImportResult(this.piece, this.notes,
      {this.action = MusicXmlImportAction.added, this.undo});
}

/// Saves a `.musicxml`, `.xml` or `.mxl` file. It goes through
/// [PieceRepository.savePiece] (or, for an update,
/// [PieceRepository.writeEditedMusicXml]), so it is repaired and rebeamed
/// the way a scan or an ABC import is. Throws [FormatException] (with a
/// message for the player) when the file isn't a MusicXML score.
///
/// A file the app sent out (to a chat app, for an agent) carries the
/// piece's id. When that piece is among [pieces] with different music,
/// [onUpdate] asks whether to update it or add the file as a new piece; null
/// from it cancels, and so does this (returning null). An update keeps the
/// piece's title, recordings, practice data and scanned pages, and its
/// sections unless the new music no longer has the bars they start on.
Future<MusicXmlImportResult?> importMusicXml(
  PieceRepository repo,
  Uint8List bytes, {
  String? fileName,
  List<Piece> pieces = const [],
  Future<MusicXmlUpdateChoice?> Function(Piece existing)? onUpdate,
}) async {
  final file = MusicXmlFileReader.read(bytes, fileName: fileName);
  final existing = file.pieceId == null
      ? null
      : pieces.where((p) => p.id == file.pieceId).firstOrNull;
  if (existing != null) {
    final current = await repo.loadMusicXml(existing);
    final incoming = PieceRepository.repair(file.xml);
    if (sameScore(current, incoming)) {
      return MusicXmlImportResult(existing, file.notes,
          action: MusicXmlImportAction.unchanged);
    }
    final choice = onUpdate == null
        ? MusicXmlUpdateChoice.addAsNew
        : await onUpdate(existing);
    if (choice == null) return null;
    if (choice == MusicXmlUpdateChoice.update) {
      final undo = ScoreUndo(existing, current, existing.sections);
      final updated = await repo.writeEditedMusicXml(existing, incoming);
      final sections = _sectionsFor(existing.sections, incoming);
      if (!identical(sections, existing.sections)) {
        await repo.saveSections(existing.id, sections);
      }
      return MusicXmlImportResult(
          updated.copyWith(sections: sections), file.notes,
          action: MusicXmlImportAction.updated, undo: undo);
    }
  }
  final title = file.title ?? 'Imported piece';
  final piece = await repo.savePiece(title, file.xml);
  return MusicXmlImportResult(piece, file.notes);
}

/// [kept] if every section still starts on a bar [xml] has, else the
/// sections detection finds in it (none, if it finds none or fails).
List<Section> _sectionsFor(List<Section> kept, String xml) {
  try {
    final measures = MusicXmlParser().parse(xml).measures;
    final bars = {for (final m in measures) m.number};
    if (kept.every((s) => bars.contains(s.startMeasure))) return kept;
    return SectionDetector.detect(measures);
  } catch (_) {
    return kept;
  }
}

/// Lets the player pick one MusicXML file. Null when they cancel.
///
/// Any file can be picked: Android knows no MIME type for `.musicxml` or
/// `.mxl`, so filtering by extension there greys out every file. The
/// reader refuses what isn't MusicXML, with a message.
Future<({Uint8List bytes, String name})?> pickMusicXmlFile() async {
  final result = await FilePicker.platform.pickFiles(
    type: FileType.any,
    withData: true,
  );
  final file = result?.files.firstOrNull;
  final bytes = file?.bytes;
  if (file == null || bytes == null) return null;
  return (bytes: bytes, name: file.name);
}
