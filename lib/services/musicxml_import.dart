import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:musicxml_tools/musicxml_tools.dart';

import '../models/piece.dart';
import 'piece_repository.dart';

/// A MusicXML file saved as a new piece, and what was left out of it.
class MusicXmlImportResult {
  final Piece piece;

  /// From [MusicXmlFile.notes]: parts, staves or voices left out.
  final List<String> notes;

  const MusicXmlImportResult(this.piece, this.notes);
}

/// Saves a `.musicxml`, `.xml` or `.mxl` file as a new piece. It goes
/// through [PieceRepository.savePiece], so it is repaired, rebeamed and
/// sectioned the way a scan or an ABC import is. Throws [FormatException]
/// (with a message for the player) when the file isn't a MusicXML score.
Future<MusicXmlImportResult> importMusicXml(
  PieceRepository repo,
  Uint8List bytes, {
  String? fileName,
}) async {
  final file = MusicXmlFileReader.read(bytes, fileName: fileName);
  final title = file.title ?? 'Imported piece';
  final piece = await repo.savePiece(title, file.xml);
  return MusicXmlImportResult(piece, file.notes);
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
