import 'package:musicxml_tools/musicxml_tools.dart' show Section;

import '../models/piece.dart';
import 'piece_repository.dart';

/// A piece's music as it was before something replaced it whole (an
/// agent's edit coming back, or a shared copy), so the replacement can be
/// undone. Only the score and the sections: recordings, practice data and
/// the pages it was scanned from are never touched by a replacement.
class ScoreUndo {
  final Piece piece;
  final String musicXml;
  final List<Section> sections;

  const ScoreUndo(this.piece, this.musicXml, this.sections);

  /// Puts the music back, and returns the piece to select.
  Future<Piece> restore(PieceRepository repo) async {
    final restored = await repo.writeEditedMusicXml(piece, musicXml);
    await repo.saveSections(piece.id, sections);
    return restored.copyWith(sections: sections);
  }
}
