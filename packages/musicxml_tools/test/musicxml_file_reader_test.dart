import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:test/test.dart';

String _note(String step, {String voice = '1', String staff = '1'}) => '''
<note><pitch><step>$step</step><octave>4</octave></pitch><duration>1</duration>
<voice>$voice</voice><type>quarter</type><staff>$staff</staff></note>''';

String _score(String parts, {String partList = '', String title = 'Lightly Row'}) => '''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE score-partwise PUBLIC "-//Recordare//DTD MusicXML 4.0 Partwise//EN" "http://www.musicxml.org/dtds/partwise.dtd">
<score-partwise version="4.0">
  <work><work-title>$title</work-title></work>
  <part-list>$partList</part-list>
  $parts
</score-partwise>''';

const _attrs = '<attributes><divisions>1</divisions><key><fifths>2</fifths></key>'
    '<time><beats>2</beats><beat-type>4</beat-type></time>'
    '<clef><sign>G</sign><line>2</line></clef></attributes>';

Uint8List _bytes(String s) => Uint8List.fromList(utf8.encode(s));

List<String> _steps(String xml) =>
    MusicXmlParser().parse(xml).measures.expand((m) => m.notes).map((n) => n.pitch.replaceAll(RegExp(r'\d'), '')).toList();

void main() {
  test('a one-part score reads as it is, titled from the file', () {
    final xml = _score(
      '<part id="P1"><measure number="1">$_attrs${_note('A')}${_note('B')}</measure></part>',
      partList: '<score-part id="P1"><part-name>Violin</part-name></score-part>',
    );
    final f = MusicXmlFileReader.read(_bytes(xml), fileName: 'x.musicxml');
    expect(f.title, 'Lightly Row');
    expect(f.notes, isEmpty);
    expect(_steps(f.xml), ['A', 'B']);
  });

  test('keeps only the first part', () {
    final xml = _score(
      '<part id="P1"><measure number="1">$_attrs${_note('A')}${_note('B')}</measure></part>'
      '<part id="P2"><measure number="1">$_attrs${_note('C')}${_note('D')}</measure></part>',
      partList: '<part-group type="start" number="1"/>'
          '<score-part id="P1"><part-name>Violin I</part-name></score-part>'
          '<score-part id="P2"><part-name>Piano</part-name></score-part>'
          '<part-group type="stop" number="1"/>',
    );
    final f = MusicXmlFileReader.read(_bytes(xml));
    expect(_steps(f.xml), ['A', 'B']);
    expect(f.xml, isNot(contains('P2')));
    expect(f.notes, ['Kept the first of 2 parts, Violin I.']);
  });

  test('keeps the top staff’s first voice', () {
    final xml = _score(
      '<part id="P1"><measure number="1">'
      '<attributes><divisions>1</divisions><staves>2</staves>'
      '<clef number="1"><sign>G</sign><line>2</line></clef>'
      '<clef number="2"><sign>F</sign><line>4</line></clef></attributes>'
      '${_note('E')}${_note('F')}'
      '<backup><duration>2</duration></backup>'
      '${_note('G', voice: '2')}<forward><duration>1</duration><voice>2</voice></forward>'
      '<backup><duration>2</duration></backup>'
      '${_note('C', voice: '5', staff: '2')}${_note('D', voice: '5', staff: '2')}'
      '</measure></part>',
    );
    final f = MusicXmlFileReader.read(_bytes(xml));
    expect(_steps(f.xml), ['E', 'F']);
    expect(f.xml, isNot(contains('<backup')));
    expect(f.xml, isNot(contains('<staves')));
    expect(f.xml, isNot(contains('<sign>F')));
    expect(f.notes, ['Kept the top staff only.', 'Kept the first voice only.']);
  });

  group('oneLine, which scans go through too', () {
    test('drops a second voice, so the bar plays its own length', () {
      // A held note under a moving line, as a scan of a piano page reads:
      // voice 1 moves, voice 2 holds from the bar's start.
      final xml = _score('<part id="P1"><measure number="1">$_attrs'
          '${_note('E')}${_note('F')}'
          '<backup><duration>2</duration></backup>'
          '<note><pitch><step>C</step><octave>4</octave></pitch><duration>2</duration>'
          '<voice>2</voice><type>half</type></note>'
          '</measure></part>');
      // Read as it is, the held C is played after E and F.
      expect(_steps(xml), ['E', 'F', 'C']);
      final line = MusicXmlFileReader.oneLine(xml);
      expect(_steps(line.xml), ['E', 'F']);
      expect(line.xml, isNot(contains('<backup')));
      expect(line.notes, ['Kept the first voice only.']);
    });

    test('leaves a one-line score exactly as it was', () {
      final xml = _score('<part id="P1"><measure number="1">$_attrs'
          '${_note('A')}${_note('B')}</measure></part>');
      final line = MusicXmlFileReader.oneLine(xml);
      expect(line.xml, xml);
      expect(line.notes, isEmpty);
    });

    test('a split staff keeps its first voice, not the other staff', () {
      // Two staves joined on the page, the top one with two voices.
      final xml = _score('<part id="P1"><measure number="1">'
          '<attributes><divisions>1</divisions><staves>2</staves>'
          '<time><beats>2</beats><beat-type>4</beat-type></time>'
          '<clef number="1"><sign>G</sign><line>2</line></clef>'
          '<clef number="2"><sign>F</sign><line>4</line></clef></attributes>'
          '${_note('E')}${_note('F')}'
          '<backup><duration>2</duration></backup>'
          '${_note('G', voice: '2')}${_note('A', voice: '2')}'
          '<backup><duration>2</duration></backup>'
          '${_note('C', voice: '5', staff: '2')}${_note('D', voice: '5', staff: '2')}'
          '</measure></part>');
      final parts = StaffSplitter.split(xml).map((p) => MusicXmlFileReader.oneLine(p).xml).toList();
      expect(parts.map(_steps), [
        ['E', 'F'],
        ['C', 'D'],
      ]);
    });

    test('something that isn\'t XML comes back untouched', () {
      final line = MusicXmlFileReader.oneLine('not xml <');
      expect(line.xml, 'not xml <');
      expect(line.notes, isEmpty);
    });
  });

  test('a forward inside the kept voice stays', () {
    final xml = _score('<part id="P1"><measure number="1">$_attrs'
        '${_note('A')}<forward><duration>1</duration></forward></measure></part>');
    expect(MusicXmlFileReader.read(_bytes(xml)).xml, contains('<forward>'));
  });

  test('reads a compressed .mxl through its container', () {
    final xml = _score('<part id="P1"><measure number="1">$_attrs${_note('C')}</measure></part>');
    const container = '<?xml version="1.0"?><container><rootfiles>'
        '<rootfile full-path="score/tune.xml" media-type="application/vnd.recordare.musicxml+xml"/>'
        '</rootfiles></container>';
    final archive = Archive()
      ..addFile(ArchiveFile.bytes('mimetype', utf8.encode('application/vnd.recordare.musicxml')))
      ..addFile(ArchiveFile.bytes('META-INF/container.xml', utf8.encode(container)))
      ..addFile(ArchiveFile.bytes('score/tune.xml', utf8.encode(xml)));
    final mxl = Uint8List.fromList(ZipEncoder().encode(archive));
    expect(_steps(MusicXmlFileReader.read(mxl).xml), ['C']);
  });

  test('reads UTF-16 with a byte-order mark', () {
    final xml = _score('<part id="P1"><measure number="1">$_attrs${_note('D')}</measure></part>',
        title: 'Für Elise');
    final b = <int>[0xFF, 0xFE];
    for (final u in xml.codeUnits) {
      b..add(u & 0xFF)..add(u >> 8);
    }
    final f = MusicXmlFileReader.read(Uint8List.fromList(b));
    expect(f.title, 'Für Elise');
    expect(_steps(f.xml), ['D']);
  });

  test('falls back to the file name for a title', () {
    final xml = _score('<part id="P1"><measure number="1">$_attrs${_note('D')}</measure></part>',
        title: '');
    expect(MusicXmlFileReader.read(_bytes(xml), fileName: '/x/Song_of_the_Wind.mxl').title,
        'Song of the Wind');
  });

  test('refuses what it can’t read, in words', () {
    expect(() => MusicXmlFileReader.read(_bytes('not xml <')), throwsFormatException);
    expect(() => MusicXmlFileReader.read(_bytes('<html/>')), throwsFormatException);
    expect(() => MusicXmlFileReader.read(_bytes('<score-timewise/>')),
        throwsA(isA<FormatException>().having((e) => e.message, 'message', contains('timewise'))));
    expect(() => MusicXmlFileReader.read(_bytes(_score('<part id="P1"><measure number="1"/></part>'))),
        throwsFormatException);
  });

  group('the piece id a sent-out file carries', () {
    final plain = _score(
      '<part id="P1"><measure number="1">$_attrs${_note('A')}</measure></part>',
      partList: '<score-part id="P1"><part-name>Violin</part-name></score-part>',
    );

    test('goes in the header, before the part list, and reads back out', () {
      final tagged = PieceIdTag.write(plain, 'scan_lightly_row_1');
      expect(tagged, contains('<identification><miscellaneous>'
          '<miscellaneous-field name="stringlings-piece-id">scan_lightly_row_1'
          '</miscellaneous-field></miscellaneous></identification>'));
      expect(tagged.indexOf('<identification>'), lessThan(tagged.indexOf('<part-list>')));
      expect(tagged.indexOf('<work>'), lessThan(tagged.indexOf('<identification>')));
      final f = MusicXmlFileReader.read(_bytes(tagged));
      expect(f.pieceId, 'scan_lightly_row_1');
      // Taken out: the stored score holds no id.
      expect(f.xml, isNot(contains('identification')));
      expect(f.xml, isNot(contains('stringlings-piece-id')));
    });

    test('joins an existing identification, and replaces an old id', () {
      final withIdent = plain.replaceFirst('<part-list>',
          '<identification><encoding><software>X</software></encoding></identification><part-list>');
      final twice = PieceIdTag.write(PieceIdTag.write(withIdent, 'old'), 'new');
      expect(RegExp('stringlings-piece-id').allMatches(twice).length, 1);
      final f = MusicXmlFileReader.read(_bytes(twice));
      expect(f.pieceId, 'new');
      expect(f.xml, contains('<software>X</software>'));
      expect(f.xml, isNot(contains('miscellaneous')));
    });

    test('is null for a file from anywhere else', () {
      expect(MusicXmlFileReader.read(_bytes(plain)).pieceId, isNull);
    });
  });
}
