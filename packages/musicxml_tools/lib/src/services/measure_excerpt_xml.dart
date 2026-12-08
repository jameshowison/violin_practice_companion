import 'package:xml/xml.dart';

/// Measure [measureNumber] of [musicXml] alone, as a score of its own: the
/// measure editor's preview, engraved in a fraction of the time the whole
/// piece takes. Null when the bar isn't there.
///
/// The bar opens with the attributes in force where it sits (divisions,
/// key, time, clef, carried from the bars before it and overridden by its
/// own), so it engraves as it reads in the piece. Only the first part is
/// kept, and nothing that would draw outside the bar: no title or credits,
/// no layout hints (`<print>`).
///
/// With [hidePreamble] the clef, key and time are still stated, so the notes
/// read and space as they should, but not drawn (`print-object="no"`; checked
/// headlessly: the key's accidentals go, the notes' own stay): the editor
/// draws them apart, as [buildPreambleXml] of the same excerpt.
String? buildMeasureExcerptXml(String musicXml, int measureNumber,
    {bool hidePreamble = false}) {
  final doc = XmlDocument.parse(musicXml);
  final root = doc.rootElement;
  final part = root.findElements('part').firstOrNull;
  if (part == null) return null;

  // The latest of each attribute, in document order up to and including the
  // bar; the bar's own come last, so they win.
  final inForce = <String, XmlElement>{};
  XmlElement? bar;
  for (final m in part.findElements('measure')) {
    for (final a in m.findElements('attributes')) {
      for (final c in a.childElements) {
        // A clef or key per staff (`number=`) would need one entry each;
        // the app's scores have one staff, so the name is enough.
        inForce[c.name.local] = c;
      }
    }
    if (m.getAttribute('number') == '$measureNumber') {
      bar = m;
      break;
    }
  }
  if (bar == null) return null;

  final excerpt = bar.copy();
  excerpt.children.removeWhere((n) =>
      n is XmlElement &&
      (n.name.local == 'attributes' || n.name.local == 'print'));
  final attributes = XmlElement(XmlName.parts('attributes'), [], [
    // MusicXML's order for these children, so a strict reader accepts it.
    for (final name in const [
      'divisions',
      'key',
      'time',
      'staves',
      'clef',
      'transpose',
    ])
      if (inForce[name] case final e?) e.copy(),
  ]);
  if (hidePreamble) {
    for (final e in attributes.childElements) {
      if (const {'clef', 'key', 'time'}.contains(e.name.local)) {
        e.setAttribute('print-object', 'no');
      }
    }
  }
  excerpt.children.insert(0, attributes);

  final partList = root.findElements('part-list').firstOrNull;
  final partId = part.getAttribute('id') ?? 'P1';
  final scorePart = partList
      ?.findElements('score-part')
      .where((p) => p.getAttribute('id') == partId)
      .firstOrNull;
  final out = XmlElement(
    XmlName.parts('score-partwise'),
    [XmlAttribute(XmlName.parts('version'), root.getAttribute('version') ?? '4.0')],
    [
      XmlElement(XmlName.parts('part-list'), [], [
        scorePart?.copy() ??
            XmlElement(XmlName.parts('score-part'),
                [XmlAttribute(XmlName.parts('id'), partId)],
                [XmlElement(XmlName.parts('part-name'), [], [XmlText('Music')])]),
      ]),
      XmlElement(XmlName.parts('part'), [XmlAttribute(XmlName.parts('id'), partId)],
          [excerpt]),
    ],
  );
  return XmlDocument([
    XmlProcessing('xml', 'version="1.0" encoding="UTF-8"'),
    out,
  ]).toXmlString();
}
