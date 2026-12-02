import 'lyric_aligner.dart';
import 'lyric_xml_injector.dart';
import 'musicxml_parser.dart';

/// Lays the verses a scan read into its MusicXML (plan.md §8, Phase 4.7).
class ScannedLyrics {
  /// [musicXml] with [verses] laid on its notes, verse 1 first. Each verse
  /// is text in the editor's form with one line per printed system, as the
  /// scan read it: while the line count matches the piece's systems each
  /// line goes on its own system ([LyricAligner.alignBySystem]), otherwise
  /// on the whole piece. A verse with more syllables than the piece has
  /// notes is left out, for the editor to show as text. Returns the XML and
  /// the verses written (1-based).
  static ({String xml, List<int> written}) writeInto(
      String musicXml, List<String> verses) {
    final slots = LyricAligner.slots(MusicXmlParser().parse(musicXml));
    var xml = musicXml;
    final written = <int>[];
    for (var v = 0; v < verses.length; v++) {
      final lines = LyricText.parseLines(verses[v]);
      final tokens = [for (final l in lines) ...l];
      if (tokens.isEmpty) continue;
      final at = LyricAligner.alignBySystem(lines, slots) ??
          LyricAligner.align(tokens, slots);
      if (at == null) continue;
      xml = LyricXmlInjector.setVerse(
          xml, v + 1, LyricAligner.lyricsAt(tokens, at, slots));
      written.add(v + 1);
    }
    return (xml: xml, written: written);
  }
}
