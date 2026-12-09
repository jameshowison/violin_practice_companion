import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:test/test.dart';
import 'package:xml/xml.dart';

String _note(String step, int octave, int duration, int staff, int voice,
        {bool chord = false}) =>
    '<note>${chord ? '<chord/>' : ''}<pitch><step>$step</step><octave>$octave</octave></pitch>'
    '<duration>$duration</duration><voice>$voice</voice><staff>$staff</staff></note>';

String _backup(int d) => '<backup><duration>$d</duration></backup>';

String _score(List<String> measures) => '''<?xml version="1.0" encoding="UTF-8"?>
<score-partwise version="4.0">
  <part-list><score-part id="P1"><part-name>Music</part-name></score-part></part-list>
  <part id="P1">
${[for (final (i, m) in measures.indexed) '<measure number="${i + 1}">$m</measure>'].join('\n')}
  </part>
</score-partwise>''';

/// Each bar of [xml] as its notes ("C5/4", "r/8" for a rest), with any
/// `<backup>`/`<forward>` as "<-n"/"->n".
List<String> _bars(String xml) => [
      for (final m in XmlDocument.parse(xml).findAllElements('measure'))
        [
          for (final e in m.childElements)
            if (e.name.local == 'note')
              '${e.getElement('chord') != null ? '+' : ''}'
                  '${e.getElement('rest') != null ? 'r' : '${e.findAllElements('step').first.innerText}${e.findAllElements('octave').first.innerText}'}'
                  '/${e.getElement('duration')!.innerText}'
            else if (e.name.local == 'backup')
              '<-${e.getElement('duration')!.innerText}'
            else if (e.name.local == 'forward')
              '->${e.getElement('duration')!.innerText}',
        ].join(' '),
    ];

void main() {
  // Two treble staves in 2/4 (divisions 4), interleaved as the recogniser
  // writes them: upper C5 (4) + lower C4 (4), backup, upper C5 (3) B4 (1)
  // against lower G4 (4).
  final attrs = '<attributes><divisions>4</divisions><key><fifths>0</fifths></key>'
      '<time><beats>2</beats><beat-type>4</beat-type></time><staves>2</staves>'
      '<clef number="1"><sign>G</sign><line>2</line></clef>'
      '<clef number="2"><sign>G</sign><line>2</line></clef></attributes>';
  final bar1 = attrs +
      '<harmony><root><root-step>C</root-step></root><kind>major</kind></harmony>' +
      _note('C', 5, 4, 1, 1) +
      _backup(4) +
      _note('C', 4, 4, 2, 5) +
      _note('C', 5, 3, 1, 1) +
      _backup(3) +
      _note('G', 4, 4, 2, 5) +
      _backup(1) +
      _note('B', 4, 1, 1, 1);
  final twoStaves = _score([bar1]);

  test('counts the staves', () {
    expect(StaffSplitter.staffCount(twoStaves), 2);
    expect(StaffSplitter.staffCount(_score([_note('C', 5, 8, 1, 1)])), 1);
  });

  test('one score per staff, each in time order on its own', () {
    final parts = StaffSplitter.split(twoStaves);
    expect(parts, hasLength(2));
    expect(_bars(parts[0]), ['C5/4 C5/3 B4/1']);
    expect(_bars(parts[1]), ['C4/4 G4/4']);
  });

  test('each part is a plain single-staff score', () {
    for (final (i, part) in StaffSplitter.split(twoStaves).indexed) {
      final doc = XmlDocument.parse(part);
      expect(doc.findAllElements('staves'), isEmpty, reason: 'part $i');
      expect(doc.findAllElements('staff'), isEmpty, reason: 'part $i');
      final clefs = doc.findAllElements('clef').toList();
      expect(clefs, hasLength(1), reason: 'part $i');
      expect(clefs.single.getAttribute('number'), isNull, reason: 'part $i');
      expect([for (final v in doc.findAllElements('voice')) v.innerText].toSet(), {'1'},
          reason: 'part $i');
      // The chord name goes with both, before the bar's first note.
      expect(doc.findAllElements('harmony'), hasLength(1), reason: 'part $i');
    }
  });

  test('a bar with nothing on a staff gets a whole-bar rest', () {
    final parts = StaffSplitter.split(_score([
      bar1,
      _note('D', 5, 8, 1, 1), // the lower staff is silent here
    ]));
    expect(_bars(parts[1]), ['C4/4 G4/4', 'r/8']);
    final rest = XmlDocument.parse(parts[1]).findAllElements('rest').single;
    expect(rest.getAttribute('measure'), 'yes');
  });

  test('chords stay chords, and a late entry gets a forward', () {
    final parts = StaffSplitter.split(_score([
      attrs +
          _note('E', 5, 8, 1, 1) +
          _note('C', 5, 8, 1, 1, chord: true) +
          _backup(8) +
          '<forward><duration>4</duration></forward>' +
          _note('G', 4, 4, 2, 5),
    ]));
    expect(_bars(parts[0]), ['E5/8 +C5/8']);
    expect(_bars(parts[1]), ['->4 G4/4']);
  });

  test('two voices on one staff stay two voices', () {
    final parts = StaffSplitter.split(_score([
      attrs +
          _note('E', 5, 8, 1, 1) +
          _backup(8) +
          _note('C', 5, 4, 1, 2) +
          _note('D', 5, 4, 1, 2) +
          _backup(8) +
          _note('C', 4, 8, 2, 5),
    ]));
    expect(_bars(parts[0]), ['E5/8 <-8 C5/4 D5/4']);
    final voices = [
      for (final v in XmlDocument.parse(parts[0]).findAllElements('voice')) v.innerText
    ];
    expect(voices, ['1', '2', '2']);
  });

  test('a single-staff score comes back as it was', () {
    final one = _score([_note('C', 5, 8, 1, 1)]);
    expect(StaffSplitter.split(one), [one]);
  });
}
