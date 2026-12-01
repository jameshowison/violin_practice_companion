import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:test/test.dart';
import 'package:xml/xml.dart';

String _bar(String body) => '''
<score-partwise><part-list><score-part id="P1"/></part-list><part id="P1">
<measure number="1"><attributes><divisions>1</divisions><key><fifths>2</fifths></key>
<time><beats>4</beats><beat-type>4</beat-type></time></attributes>$body</measure>
<measure number="2"><harmony><root><root-step>A</root-step></root><kind>major</kind></harmony>
<note><pitch><step>A</step><octave>4</octave></pitch><duration>4</duration><type>whole</type></note></measure>
</part></score-partwise>''';

String _q(String step) =>
    '<note><pitch><step>$step</step><octave>4</octave></pitch>'
    '<duration>1</duration><type>quarter</type></note>';

String _h(String step, [String kind = 'major', String extra = '']) =>
    '<harmony>$extra<root><root-step>$step</root-step></root><kind>$kind</kind></harmony>';

List<String?> _symbols(String xml, [int bar = 1]) => [
      for (final n in MusicXmlParser().parse(xml).measures[bar - 1].notes)
        n.chordSymbol,
    ];

void main() {
  group('ChordSymbol', () {
    test('reads and writes the names the parser builds', () {
      for (final label in ['A', 'F#m', 'Bb7', 'Dmaj7', 'Esus4', 'D/F#', 'C#dim', 'G-7']) {
        final c = ChordSymbol.parse(label)!;
        expect(c.label, label);
        expect(MusicXmlParser.parseHarmonyLabel(c.toHarmony()), label);
      }
      expect(ChordSymbol.parse('N.C.'), isNull);
      expect(ChordSymbol.parse('G-7')!.quality, isNull);
    });

    test('knows its pitch classes', () {
      expect(ChordSymbol.parse('D')!.pitchClasses, [2, 6, 9]);
      expect(ChordSymbol.parse('Bm')!.pitchClasses, [11, 2, 6]);
      expect(ChordSymbol.parse('A7')!.pitchClasses, [9, 1, 4, 7]);
    });

    test('diatonic triads are spelled by the key', () {
      String deg(int fifths, KeyMode mode, int d) =>
          ChordSymbol.diatonicTriad(fifths, mode, d).label;
      expect([for (var d = 0; d < 7; d++) deg(2, KeyMode.major, d)],
          ['D', 'Em', 'F#m', 'G', 'A', 'Bm', 'C#dim']);
      expect([for (var d = 0; d < 7; d++) deg(-2, KeyMode.major, d)],
          ['Bb', 'Cm', 'Dm', 'Eb', 'F', 'Gm', 'Adim']);
      expect(deg(0, KeyMode.minor, 0), 'Am');
      expect(deg(0, KeyMode.minor, 4), 'Em');
      // A mixolydian: two sharps, tonic A; its VII is G.
      expect(deg(2, KeyMode.mixolydian, 0), 'A');
      expect(deg(2, KeyMode.mixolydian, 6), 'G');
    });
  });

  group('replaceMeasureNotes writes the notes\' chords', () {
    test('mid-bar chords stay on their notes', () {
      final xml = _bar('${_h('D')}${_q('D')}${_q('F')}${_h('G')}${_q('G')}${_q('B')}');
      final notes = MusicXmlParser().parse(xml).measures.first.notes;
      expect(_symbols(xml), ['D', null, 'G', null]);
      final out = MeasureXmlEditor.replaceMeasureNotes(xml, 1, notes, 1);
      expect(_symbols(out), ['D', null, 'G', null]);
      expect(_symbols(out, 2), ['A']);
    });

    test('adds, moves and removes a chord', () {
      final xml = _bar('${_h('D')}${_q('D')}${_q('F')}${_q('G')}${_q('B')}');
      final notes = MusicXmlParser().parse(xml).measures.first.notes;
      final edited = [
        notes[0].copyWith(clearChordSymbol: true),
        notes[1].copyWith(chordSymbol: 'D'),
        notes[2].copyWith(chordSymbol: 'Em7'),
        notes[3],
      ];
      final out = MeasureXmlEditor.replaceMeasureNotes(xml, 1, edited, 1);
      expect(_symbols(out), [null, 'D', 'Em7', null]);
      final doc = XmlDocument.parse(out);
      final bar = doc.findAllElements('measure').first;
      expect(bar.findElements('harmony'), hasLength(2));
      // Each just before its note.
      final kids = bar.childElements.map((e) => e.name.local).toList();
      expect(kids.sublist(kids.length - 6),
          ['note', 'harmony', 'note', 'harmony', 'note', 'note']);
    });

    test("an untouched chord keeps the publisher's own markup", () {
      final xml = _bar('${_h('D', 'major', '<offset>2</offset>')}${_q('D')}${_q('F')}${_q('G')}${_q('B')}');
      final notes = MusicXmlParser().parse(xml).measures.first.notes;
      final out = MeasureXmlEditor.replaceMeasureNotes(
          xml, 1, [notes[0], notes[1], notes[3].copyWith(chordSymbol: 'G'), notes[3]], 1);
      expect(out, contains('<offset>2</offset>'));
      expect(_symbols(out), ['D', null, 'G', null]);
    });

    test('a chord on a stacked note goes before its stem', () {
      final xml = _bar('${_q('D')}${_q('F')}${_q('G')}${_q('B')}');
      final notes = MusicXmlParser().parse(xml).measures.first.notes;
      final edited = [
        notes[0],
        notes[1].copyWith(isChord: true, chordSymbol: 'D'),
        notes[2],
        notes[3],
        notes[3],
      ];
      final out = MeasureXmlEditor.replaceMeasureNotes(xml, 1, edited, 1);
      expect(_symbols(out).first, 'D');
    });
  });

  group('ChordXmlInjector.setChords', () {
    test('adds, replaces and removes chords, leaving the notes', () {
      final xml = _bar('${_h('D')}${_q('D')}${_q('F')}${_q('G')}${_q('B')}');
      final out = ChordXmlInjector.setChords(xml, {
        (1, 0): 'G',
        (1, 2): 'A7',
        (2, 0): null,
      });
      expect(_symbols(out), ['G', null, 'A7', null]);
      expect(_symbols(out, 2), [null]);
      String notesOf(String x) => [
            for (final n in XmlDocument.parse(x).findAllElements('note')) n.toXmlString()
          ].join();
      expect(notesOf(out), notesOf(xml));
    });
  });
}
