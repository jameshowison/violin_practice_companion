import 'package:xml/xml.dart';

import '../models/chord_symbol.dart';

/// Controls whether MusicXML `<harmony>` (chord symbols) reach Verovio.
///
/// The source MusicXML carries `<harmony>` elements, which Verovio's importer
/// maps to `<harm>` and engraves as chord symbols above the staff — no MEI or
/// overlay needed (verified: `verovio_flutter` bundles Verovio 6.2). Showing
/// chords is therefore just "leave the harmony in"; hiding them is
/// [stripHarmony]. Mirrors `FingeringXmlInjector.stripFingerings`.
class ChordXmlInjector {
  /// Removes every `<harmony>` element so no chord symbols are engraved.
  static String stripHarmony(String musicXml) {
    final doc = XmlDocument.parse(musicXml);
    for (final h in doc.findAllElements('harmony').toList()) {
      h.parent?.children.remove(h);
    }
    return doc.toXmlString();
  }

  /// Sets the chord starting at notes of [musicXml]: [chords] maps (bar
  /// number, note index) to a chord name, or null to remove the chord there.
  /// The index is into the parser's `Measure.notes`: the bar's visible timed
  /// notes, stacked notes included, grace and hidden notes not. A chord on a
  /// stacked note goes before its stem. Only `<harmony>` elements change;
  /// a bar's notes are left exactly as they are.
  static String setChords(String musicXml, Map<(int, int), String?> chords) {
    if (chords.isEmpty) return musicXml;
    final doc = XmlDocument.parse(musicXml);
    final part = doc.findAllElements('part').firstOrNull;
    if (part == null) return musicXml;
    for (final measure in part.findElements('measure')) {
      final number = int.tryParse(measure.getAttribute('number') ?? '');
      if (number == null) continue;
      final here = {
        for (final e in chords.entries)
          if (e.key.$1 == number) e.key.$2: e.value,
      };
      if (here.isEmpty) continue;
      // The bar's timed notes, in the parser's order, each with the
      // `<harmony>`s (and grace notes) standing in front of it.
      final kids = measure.children;
      final timed = <XmlElement>[];
      final leading = <XmlElement, List<XmlNode>>{};
      var pending = <XmlNode>[];
      for (final k in kids) {
        if (k is! XmlElement) continue;
        final name = k.name.local;
        if (name == 'harmony' ||
            (name == 'note' && k.findElements('grace').isNotEmpty)) {
          pending.add(k);
        } else if (name == 'note' && k.getAttribute('print-object') != 'no') {
          timed.add(k);
          leading[k] = pending;
          pending = [];
        }
      }
      for (final MapEntry(key: index, value: label) in here.entries) {
        if (index < 0 || index >= timed.length) continue;
        var stem = index;
        while (stem > 0 && timed[stem].findElements('chord').isNotEmpty) {
          stem--;
        }
        final note = timed[stem];
        for (final h in leading[note]!.whereType<XmlElement>()
            .where((e) => e.name.local == 'harmony')
            .toList()) {
          h.parent?.children.remove(h);
          leading[note]!.remove(h);
        }
        final chord = label == null ? null : ChordSymbol.parse(label);
        if (chord == null) continue;
        // Before the grace notes that ornament the note, as Save writes it.
        final first = leading[note]!.firstOrNull ?? note;
        final at = kids.indexOf(first);
        final h = chord.toHarmony();
        kids.insert(at, h);
        leading[note]!.insert(0, h);
      }
    }
    return doc.toXmlString();
  }
}
