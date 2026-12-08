import 'package:flutter_test/flutter_test.dart';
import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:violin_practice_companion/services/two_string_chop.dart';

/// `G5/D2 (−3)`: root-string fret / other-string fret, as the plan's table.
String _cell(String name) {
  final c = chopFor(ChordSymbol.parse(name)!)!;
  final root = '${c.rootString == ChopString.g ? 'G' : 'D'}${c.rootFret}';
  final other = '${c.otherString == ChopString.g ? 'G' : 'D'}${c.otherFret}';
  final step = c.step < 0 ? '−${-c.step}' : '+${c.step}';
  return '$root/$other ($step)';
}

void main() {
  // docs/two-string-chops-plan.md, "Every root, worked through".
  const table = <String, List<String>>{
    'C': ['G5/D2 (−3)', 'G5/D1 (−4)', 'G5/D1 (−4)', 'G5/D2 (−3)', 'G5/D5 (+0)'],
    'C#': ['G6/D3 (−3)', 'G6/D2 (−4)', 'G6/D2 (−4)', 'G6/D3 (−3)', 'G6/D6 (+0)'],
    'D': ['G7/D4 (−3)', 'G7/D3 (−4)', 'G7/D3 (−4)', 'G7/D4 (−3)', 'G7/D7 (+0)'],
    'Eb': ['D1/G3 (+2)', 'D1/G3 (+2)', 'D1/G2 (+1)', 'D1/G4 (+3)', 'D1/G3 (+2)'],
    'E': ['D2/G4 (+2)', 'D2/G4 (+2)', 'D2/G3 (+1)', 'D2/G5 (+3)', 'D2/G4 (+2)'],
    'F': ['D3/G5 (+2)', 'D3/G5 (+2)', 'D3/G4 (+1)', 'D3/G6 (+3)', 'D3/G5 (+2)'],
    'F#': ['D4/G6 (+2)', 'D4/G6 (+2)', 'D4/G5 (+1)', 'D4/G7 (+3)', 'D4/G6 (+2)'],
    'G': ['D5/G7 (+2)', 'D5/G7 (+2)', 'D5/G6 (+1)', 'D5/G8 (+3)', 'D5/G7 (+2)'],
    'Ab': ['D6/G8 (+2)', 'D6/G8 (+2)', 'D6/G7 (+1)', 'D6/G9 (+3)', 'D6/G8 (+2)'],
    'A': ['D7/G9 (+2)', 'D7/G9 (+2)', 'D7/G8 (+1)', 'D7/G10 (+3)', 'D7/G9 (+2)'],
    'Bb': ['G3/D3 (+0)', 'G3/D3 (+0)', 'G3/D2 (−1)', 'G3/D4 (+1)', 'G3/D3 (+0)'],
    'B': ['G4/D1 (−3)', 'G4/D4 (+0)', 'G4/D3 (−1)', 'G4/D1 (−3)', 'G4/D4 (+0)'],
  };
  const suffixes = ['', 'm', 'dim', 'aug', 'sus4'];

  group('chopFor: every root and quality', () {
    for (final e in table.entries) {
      test(e.key, () {
        expect([for (final s in suffixes) _cell('${e.key}$s')], e.value);
      });
    }
    test('enharmonic spellings chop the same', () {
      expect(_cell('Db'), _cell('C#'));
      expect(_cell('Gb'), _cell('F#'));
      expect(_cell('G#'), _cell('Ab'));
      expect(_cell('A#m'), _cell('Bbm'));
    });
  });

  test("the user's original chop chart (G string / D string)", () {
    const chart = {
      'G': (7, 5), 'C': (5, 2), 'D': (7, 4), 'Em': (4, 2),
      'F': (5, 3), 'A': (9, 7), 'Bb': (3, 3),
    };
    for (final e in chart.entries) {
      final c = chopFor(ChordSymbol.parse(e.key)!)!;
      final gFret = c.rootString == ChopString.g ? c.rootFret : c.otherFret;
      final dFret = c.rootString == ChopString.d ? c.rootFret : c.otherFret;
      expect((gFret, dFret), e.value, reason: e.key);
    }
  });

  test('only the triad counts; a slash chord chops on its root', () {
    expect(_cell('D7'), _cell('D'));
    expect(_cell('Am7'), _cell('Am'));
    expect(_cell('Gmaj7'), _cell('G'));
    expect(_cell('G/B'), _cell('G'));
    expect(_cell('Csus2'), _cell('Csus4'));
  });

  test('a chord whose quality will not parse has no chop', () {
    expect(chopFor(ChordSymbol.parse('Cadd9')!), isNull);
    expect(ChordSymbol.parse('N.C.'), isNull);
  });

  test('bracket text: style B, and style A without the name', () {
    String b(String n, {bool name = true}) =>
        chopFor(ChordSymbol.parse(n)!)!.bracketText(showRootName: name);
    expect(b('G'), '[G5+2]');
    expect(b('C'), '[−3 C5]');
    expect(b('Bb'), '[B♭3+0]');
    expect(b('G', name: false), '[5+2]');
    expect(b('C', name: false), '[−3 5]');
    expect(chopFor(ChordSymbol.parse('C')!)!.stepText, '−3');
  });
}
