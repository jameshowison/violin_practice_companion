import 'package:xml/xml.dart';

import '../models/note_event.dart';

/// Controls which lyrics (`<lyric>`) reach the engraver.
///
/// Lyrics are engraved by the renderer itself — Verovio maps MusicXML
/// `<lyric>` to `<verse>`/`<syl>` and lays out the syllables, hyphens and
/// extenders under the staff — so there is no
/// Flutter lane and no glyph stripping. Showing a verse is "leave that one in";
/// the rest is [selectVerse]. Mirrors `ChordXmlInjector.stripHarmony`.
class LyricXmlInjector {
  /// Keeps only verse [verse]'s `<lyric>`s, renumbered as verse 1 so the
  /// engraver draws a single line directly under the staff whichever verse it
  /// is. A null [verse] strips every lyric.
  ///
  /// Returns [musicXml] untouched when it has no lyrics at all, which is most
  /// pieces — no parse/serialise round trip for them.
  static String selectVerse(String musicXml, int? verse) {
    if (!musicXml.contains('<lyric')) return musicXml;
    final doc = XmlDocument.parse(musicXml);
    for (final l in doc.findAllElements('lyric').toList()) {
      final n = int.tryParse(l.getAttribute('number') ?? '1') ?? 1;
      if (verse != null && n == verse) {
        l.setAttribute('number', '1');
      } else {
        l.parent?.children.remove(l);
      }
    }
    return doc.toXmlString();
  }

  /// [musicXml] with verse [verse]'s lyrics replaced by [lyrics], keyed by
  /// (bar number, note index) as [ChordXmlInjector.setChords] is: the index
  /// into the parser's `Measure.notes`. Every `<lyric>` of that verse goes
  /// first (a `<lyric>` with no number is verse 1), so an empty [lyrics]
  /// deletes the verse. Other verses, and everything else in a note, are
  /// left as they are. A syllable on a stacked note goes on its stem note.
  static String setVerse(
      String musicXml, int verse, Map<(int, int), Lyric> lyrics) {
    final doc = XmlDocument.parse(musicXml);
    for (final l in doc.findAllElements('lyric').toList()) {
      final n = int.tryParse(l.getAttribute('number') ?? '1') ?? 1;
      if (n == verse) l.parent?.children.remove(l);
    }
    final part = doc.findAllElements('part').firstOrNull;
    if (part == null || lyrics.isEmpty) return doc.toXmlString();
    for (final measure in part.findElements('measure')) {
      final number = int.tryParse(measure.getAttribute('number') ?? '');
      if (number == null) continue;
      // The parser's Measure.notes: visible, timed notes, grace notes not.
      final timed = [
        for (final k in measure.findElements('note'))
          if (k.getAttribute('print-object') != 'no' &&
              k.findElements('grace').isEmpty)
            k,
      ];
      for (var i = 0; i < timed.length; i++) {
        final lyric = lyrics[(number, i)];
        if (lyric == null) continue;
        var stem = i;
        while (stem > 0 && timed[stem].findElements('chord').isNotEmpty) {
          stem--;
        }
        _insert(timed[stem], verse, lyric);
      }
    }
    return doc.toXmlString();
  }

  /// Puts [lyric] into [note] in MusicXML's order: after `<notations>` and
  /// any lower-numbered verse, before `<play>`, `<listen>` and higher verses.
  static void _insert(XmlElement note, int verse, Lyric lyric) {
    final el = XmlElement(XmlName.parts('lyric'), [
      XmlAttribute(XmlName.parts('number'), '$verse'),
    ], [
      XmlElement(XmlName.parts('syllabic'), [], [XmlText(lyric.syllabic)]),
      XmlElement(XmlName.parts('text'), [], [XmlText(lyric.text)]),
      if (lyric.extend) XmlElement(XmlName.parts('extend')),
    ]);
    final kids = note.children;
    var at = kids.length;
    for (var k = 0; k < kids.length; k++) {
      final c = kids[k];
      if (c is! XmlElement) continue;
      final name = c.name.local;
      final later = name == 'play' ||
          name == 'listen' ||
          (name == 'lyric' &&
              (int.tryParse(c.getAttribute('number') ?? '1') ?? 1) > verse);
      if (later) {
        at = k;
        break;
      }
    }
    kids.insert(at, el);
  }
}
