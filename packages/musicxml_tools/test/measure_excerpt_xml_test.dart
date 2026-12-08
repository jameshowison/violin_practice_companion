import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:test/test.dart';
import 'package:xml/xml.dart';

const _xml = '''<?xml version="1.0" encoding="UTF-8"?>
<score-partwise version="4.0">
  <work><work-title>A Tune</work-title></work>
  <part-list><score-part id="P1"><part-name>Violin</part-name></score-part></part-list>
  <part id="P1">
    <measure number="1">
      <attributes><divisions>2</divisions><key><fifths>2</fifths></key>
        <time><beats>4</beats><beat-type>4</beat-type></time>
        <clef><sign>G</sign><line>2</line></clef></attributes>
      <note><pitch><step>D</step><octave>4</octave></pitch><duration>8</duration><type>whole</type></note>
    </measure>
    <measure number="2">
      <print new-system="yes"/>
      <attributes><time><beats>3</beats><beat-type>4</beat-type></time></attributes>
      <note><pitch><step>E</step><octave>4</octave></pitch><duration>6</duration><type>half</type><dot/>
        <notations><technical><up-bow/></technical></notations></note>
    </measure>
    <measure number="3">
      <note><pitch><step>F</step><alter>1</alter><octave>4</octave></pitch><duration>6</duration><type>half</type><dot/></note>
    </measure>
  </part>
</score-partwise>''';

void main() {
  XmlDocument excerpt(int n) =>
      XmlDocument.parse(buildMeasureExcerptXml(_xml, n)!);

  test('the bar alone, with the attributes in force where it sits', () {
    final doc = excerpt(3);
    final measures = doc.findAllElements('measure').toList();
    expect(measures.map((m) => m.getAttribute('number')), ['3']);
    final a = measures.single.findElements('attributes').single;
    expect(a.childElements.map((e) => e.name.local),
        ['divisions', 'key', 'time', 'clef']);
    expect(a.findAllElements('beats').single.innerText, '3',
        reason: 'bar 2 changed the meter');
    expect(a.findAllElements('fifths').single.innerText, '2');
    expect(doc.findAllElements('work'), isEmpty, reason: 'no title');
  });

  test('keeps the bar\'s marks, drops its layout hints', () {
    final doc = excerpt(2);
    expect(doc.findAllElements('up-bow'), hasLength(1));
    expect(doc.findAllElements('print'), isEmpty);
    expect(doc.findAllElements('attributes'), hasLength(1));
    expect(MusicXmlParser().parse(doc.toXmlString()).measures.single.notes
        .map((n) => n.pitch), ['E4']);
  });

  test('hidePreamble states the clef, key and time without drawing them', () {
    final doc = XmlDocument.parse(
        buildMeasureExcerptXml(_xml, 3, hidePreamble: true)!);
    for (final name in ['clef', 'key', 'time']) {
      expect(doc.findAllElements(name).single.getAttribute('print-object'),
          'no', reason: name);
    }
    expect(doc.findAllElements('divisions').single.getAttribute('print-object'),
        isNull);
  });

  test('null for a bar that isn\'t there', () {
    expect(buildMeasureExcerptXml(_xml, 9), isNull);
  });
}
