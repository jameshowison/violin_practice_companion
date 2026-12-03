import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:test/test.dart';

/// Figures measured off a scanned page by the chord probe
/// (integration_test/chord_ocr_probe_test.dart), in its pixels: a 3818 px
/// wide page of 2/2 lines, four bars each, the staff 125 px high.
const _w = 3818.0;
double _x(num px) => px / _w;

ScannedChordLine _line(List<num> candidates, Map<String, num> words,
        {num left = 178, num right = 3657}) =>
    ScannedChordLine(
      left: _x(left),
      right: _x(right),
      staffHeight: _x(125),
      barlineCandidates: [for (final c in candidates) _x(c)],
      words: [for (final e in words.entries) ScannedChordWord(e.key.split('#').first, _x(e.value))],
    );

/// 12 bars of 2/2 in three lines (breaks at bars 5 and 9): quarters, but
/// eighths in bar 7.
String _score() {
  String q(String step) =>
      '<note><pitch><step>$step</step><octave>4</octave></pitch><duration>2</duration><type>quarter</type></note>';
  String e(String step) =>
      '<note><pitch><step>$step</step><octave>4</octave></pitch><duration>1</duration><type>eighth</type></note>';
  final b = StringBuffer('<score-partwise><part id="P1">');
  for (var m = 1; m <= 12; m++) {
    b.write('<measure number="$m">');
    if (m == 1) {
      b.write('<attributes><divisions>2</divisions><key><fifths>1</fifths></key>'
          '<time><beats>2</beats><beat-type>2</beat-type></time></attributes>');
    }
    if (m == 5 || m == 9) b.write('<print new-system="yes"/>');
    b.write(m == 7 ? [for (final s in 'CBACBAGA'.split('')) e(s)].join() : [for (final s in 'AGAB'.split('')) q(s)].join());
    b.write('</measure>');
  }
  return '$b</part></score-partwise>';
}

void main() {
  test('the bars on each printed line, from the system breaks', () {
    expect(ScannedChords.systems(_score()), [
      [1, 2, 3, 4],
      [5, 6, 7, 8],
      [9, 10, 11, 12],
    ]);
  });

  test('chord lines are chord names only', () {
    expect(ScannedChords.chordWords('Am  G'), ['Am', 'G']);
    expect(ScannedChords.chordWords('D7 N.C. F#m'), ['D7', 'F#m']);
    expect(ScannedChords.chordWords('Chorus G'), ['G']);
    expect(ScannedChords.chordWords('13 A7'), ['A7']);
    expect(ScannedChords.chordWords('Allegro'), isNull);
    expect(ScannedChords.chordWords('D1 DL2 D'), isNull);
    expect(ScannedChords.chordWords('REST A'), isNull);
    expect(ScannedChords.chordWords('Chorus'), isNull);
    expect(ScannedChords.chordWords(''), isNull);
  });

  group('barlines', () {
    const units = [32, 32, 32, 32];
    List<int> px(List<double> xs) => [for (final x in xs) (x * _w).round()];

    test("a repeat sign after the clef isn't a bar of its own", () {
      final line = _line([178, 432, 1295, 2013, 2830, 3657], const {});
      expect(px(ScannedChords.bars(line, units, fifths: 1)), [178, 1295, 2013, 2830, 3657]);
    });

    test('stems that span the staff are left out', () {
      final line = _line([178, 362, 1122, 1975, 2363, 2843, 3261, 3657], const {});
      expect(px(ScannedChords.bars(line, units, fifths: 1)), [178, 1122, 1975, 2843, 3657]);
    });

    test('the looser search fills in when the strict one finds too few', () {
      final line = ScannedChordLine(
        left: _x(178),
        right: _x(3657),
        staffHeight: _x(125),
        barlineCandidates: [_x(2013), _x(3657)],
        looseCandidates: [for (final c in [700, 1295, 2013, 2830, 3657]) _x(c)],
        words: const [],
      );
      expect(px(ScannedChords.bars(line, units, fifths: 1)), [178, 1295, 2013, 2830, 3657]);
    });

    test('too few found: the bars are spaced by their length', () {
      final line = _line([1295], const {});
      final edges = px(ScannedChords.bars(line, units, fifths: 1));
      expect(edges.first, 178);
      expect(edges.last, 3657);
      expect(edges, hasLength(5));
    });
  });

  test('chords land on the downbeat, or mid-bar where printed there', () {
    final xml = _score();
    final piece = MusicXmlParser().parse(xml);
    final placed = ScannedChords.place(piece, xml, [
      _line([178, 432, 1295, 2013, 2830, 3657], {'Am': 497, 'G': 2044}),
      // G over bar 7's fifth eighth (the B), just past half way.
      _line([178, 1149, 1875, 2821, 3645], {'Am': 373, 'G': 2382, 'Am#2': 2853}, right: 3660),
      _line([178, 362, 1122, 1975, 2363, 2843, 3261, 3657], {'Am': 429, 'G': 2014}),
    ]);
    expect(placed, {
      (1, 0): 'Am',
      (3, 0): 'G',
      (5, 0): 'Am',
      (7, 4): 'G',
      (8, 0): 'Am',
      (9, 0): 'Am',
      (11, 0): 'G',
    });
  });

  test('lines that do not match the systems place nothing', () {
    final xml = _score();
    final piece = MusicXmlParser().parse(xml);
    expect(ScannedChords.place(piece, xml, [_line([], {'Am': 497})]), isEmpty);
  });
}
