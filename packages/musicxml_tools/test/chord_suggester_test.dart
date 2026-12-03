import 'dart:io';

import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:test/test.dart';

/// The bundled tunes, from the app's assets (this package sits two levels
/// under the app).
ParsedPiece _tune(String id) => MusicXmlParser().parse(
    File('../../assets/library/$id/score.musicxml').readAsStringSync());

/// The chord sounding at each bar's first note, as written (carried over
/// bars that state none) and as suggested.
List<(int, String?, String?)> _byBar(ParsedPiece p) {
  final suggested = {
    for (final s in ChordSuggester.suggest(p))
      if (s.noteIndex == _firstOnset(p, s.measureNumber)) s.measureNumber: s.chord.label,
  };
  String? written;
  String? heard;
  return [
    for (final m in p.measures)
      if (m.number != 0)
        (() {
          final first = m.notes.firstWhere((n) => !n.isChord, orElse: () => m.notes.first);
          written = first.chordSymbol ?? written;
          heard = suggested[m.number] ?? heard;
          final row = (m.number, written, heard);
          // The rest of the bar's written chords carry into the next.
          for (final n in m.notes) {
            written = n.chordSymbol ?? written;
          }
          return row;
        })(),
  ];
}

int _firstOnset(ParsedPiece p, int bar) =>
    p.measures.firstWhere((m) => m.number == bar).notes.indexWhere((n) => !n.isChord);

void main() {
  test('agrees with the chords written in the bundled tunes', () {
    for (final (id, floor) in [('lightly_row', 0.9), ('old_joe_clark', 0.75)]) {
      final rows = _byBar(_tune(id));
      final scored = rows.where((r) => r.$2 != null).toList();
      // A V7 where a V is written agrees: it is that chord, with the
      // melody's seventh in it.
      bool same(String? a, String? b) => a == b || b == '${a}7';
      final agree = scored.where((r) => same(r.$2, r.$3)).length;
      final ratio = agree / scored.length;
      // ignore: avoid_print
      print('$id: $agree of ${scored.length} bars agree '
          '(${[for (final r in scored) if (!same(r.$2, r.$3)) '${r.$1}: ${r.$2}≠${r.$3}'].join(', ')})');
      expect(ratio, greaterThanOrEqualTo(floor), reason: id);
    }
  });

  test('every bundled tune gets a chord on a real note of each bar', () {
    for (final dir in Directory('../../assets/library').listSync().whereType<Directory>()) {
      final p = _tune(dir.uri.pathSegments[dir.uri.pathSegments.length - 2]);
      final out = ChordSuggester.suggest(p);
      expect(out, isNotEmpty, reason: dir.path);
      for (final s in out) {
        final m = p.measures.firstWhere((m) => m.number == s.measureNumber);
        expect(m.notes[s.noteIndex].isChord, isFalse, reason: '$s in ${dir.path}');
      }
      final bars = {for (final s in out) s.measureNumber};
      final played = {
        for (final m in p.measures)
          if (m.number != 0 && m.notes.any((n) => !n.isRest)) m.number,
      };
      expect(bars, played, reason: dir.path);
    }
  });

  test('accepting bars writes only the changes', () {
    final p = _tune('lightly_row');
    final s = ChordSuggester.suggest(p);
    // Accept everything: the written chords already agree, so the result
    // reads the same chords back.
    final all = {for (final m in p.measures) m.number};
    final xml = ChordXmlInjector.setChords(
        File('../../assets/library/lightly_row/score.musicxml').readAsStringSync(),
        ChordSuggester.edits(p, s, all));
    final again = MusicXmlParser().parse(xml);
    final before = [for (final r in _byBar(p)) r.$2];
    final after = [for (final r in _byBar(again)) r.$2];
    expect([for (var i = 0; i < before.length; i++) after[i] == before[i] || after[i] == '${before[i]}7'],
        everyElement(isTrue));
    // Nothing accepted: nothing changes.
    expect(ChordSuggester.edits(p, s, const {}), isEmpty);
  });

  test('a C major scale tune gets I, IV and V', () {
    // C E G | F A C | G B D | C — one chord per bar, the obvious one.
    String bar(int n, List<String> steps, {bool last = false}) => '''
<measure number="$n">${n == 1 ? '<attributes><divisions>1</divisions><key><fifths>0</fifths></key><time><beats>3</beats><beat-type>4</beat-type></time></attributes>' : ''}
${steps.map((s) => '<note><pitch><step>$s</step><octave>4</octave></pitch><duration>1</duration><type>quarter</type></note>').join()}</measure>''';
    final p = MusicXmlParser().parse('<score-partwise><part id="P1">'
        '${bar(1, ['C', 'E', 'G'])}${bar(2, ['F', 'A', 'C'])}'
        '${bar(3, ['G', 'B', 'D'])}${bar(4, ['C', 'G', 'E'])}</part></score-partwise>');
    expect([for (final s in ChordSuggester.suggest(p)) s.chord.label],
        ['C', 'F', 'G', 'C']);
  });

  test('a bar whose halves differ is split at the half', () {
    final p = MusicXmlParser().parse('''<score-partwise><part id="P1">
<measure number="1"><attributes><divisions>1</divisions><key><fifths>0</fifths></key>
<time><beats>4</beats><beat-type>4</beat-type></time></attributes>
<note><pitch><step>C</step><octave>4</octave></pitch><duration>1</duration><type>quarter</type></note>
<note><pitch><step>E</step><octave>4</octave></pitch><duration>1</duration><type>quarter</type></note>
<note><pitch><step>B</step><octave>3</octave></pitch><duration>1</duration><type>quarter</type></note>
<note><pitch><step>D</step><octave>4</octave></pitch><duration>1</duration><type>quarter</type></note></measure>
<measure number="2"><note><pitch><step>C</step><octave>4</octave></pitch><duration>4</duration><type>whole</type></note></measure>
</part></score-partwise>''');
    expect(ChordSuggester.suggest(p).map((s) => '${s.measureNumber}:${s.noteIndex} ${s.chord}'),
        ['1:0 C', '1:2 G', '2:0 C']);
  });

  group('modal tunes', () {
    /// Bars of quarter notes ("F#4"), with a one-sharp signature.
    ParsedPiece tune(List<List<String>> bars) {
      String note(String n) {
        final alter = n.contains('#') ? '<alter>1</alter>' : '';
        return '<note><pitch><step>${n[0]}</step>$alter<octave>${n[n.length - 1]}</octave>'
            '</pitch><duration>1</duration><type>quarter</type></note>';
      }

      final b = StringBuffer('<score-partwise><part id="P1">');
      for (var i = 0; i < bars.length; i++) {
        b.write('<measure number="${i + 1}">');
        if (i == 0) {
          b.write('<attributes><divisions>1</divisions><key><fifths>1</fifths></key>'
              '<time><beats>4</beats><beat-type>4</beat-type></time></attributes>');
        }
        b.write(bars[i].map(note).join());
        b.write('</measure>');
      }
      return MusicXmlParser().parse('$b</part></score-partwise>');
    }

    test('one sharp, ending on A and leaning on it, is A dorian: Am and G', () {
      final p = tune([
        ['A4', 'C5', 'E5', 'A5'],
        ['G4', 'B4', 'D5', 'G5'],
        ['A4', 'E5', 'C5', 'E5'],
        ['D5', 'F#5', 'A5', 'F#5'],
        ['G4', 'B4', 'D5', 'B4'],
        ['A4', 'A4', 'A4', 'A4'],
      ]);
      expect(p.keyMode, KeyMode.major); // what the signature alone says
      expect(ChordSuggester.melodyMode(p), KeyMode.dorian);
      expect([for (final s in ChordSuggester.suggest(p)) s.chord.label],
          ['Am', 'G', 'Am', 'D', 'G', 'Am']);
    });

    test('a half-bar scale run takes the chord it runs to: no split', () {
      String n(String step, int oct, int dur, {bool sharp = false}) =>
          '<note><pitch><step>$step</step>${sharp ? '<alter>1</alter>' : ''}'
          '<octave>$oct</octave></pitch><duration>$dur</duration>'
          '<type>${const {1: 'eighth', 2: 'quarter', 8: 'whole'}[dur]}</type></note>';
      final p = MusicXmlParser().parse('<score-partwise><part id="P1">'
          '<measure number="1"><attributes><divisions>2</divisions><key><fifths>1</fifths></key>'
          '<time><beats>4</beats><beat-type>4</beat-type></time></attributes>'
          '${n('A', 4, 2)}${n('C', 5, 2)}${n('E', 5, 2)}${n('A', 5, 2)}</measure>'
          // Eighths E D E F# running up to two long Gs.
          '<measure number="2">${n('E', 5, 1)}${n('D', 5, 1)}${n('E', 5, 1)}'
          '${n('F', 5, 1, sharp: true)}${n('G', 5, 2)}${n('G', 5, 2)}</measure>'
          '<measure number="3">${n('A', 4, 8)}</measure></part></score-partwise>');
      expect(ChordSuggester.melodyMode(p), KeyMode.dorian);
      expect([for (final s in ChordSuggester.suggest(p)) '${s.measureNumber}:${s.chord}'],
          ['1:Am', '2:G', '3:Am']);
    });

    test('a major tune that ends on its 5th stays major', () {
      final p = tune([
        ['G4', 'B4', 'D5', 'G5'],
        ['C5', 'E5', 'G5', 'E5'],
        ['D5', 'F#5', 'A5', 'F#5'],
        ['G4', 'B4', 'D5', 'D5'],
      ]);
      expect(ChordSuggester.melodyMode(p), KeyMode.major);
      expect([for (final s in ChordSuggester.suggest(p)) s.chord.label],
          ['G', 'C', 'D', 'G']);
    });
  });
}
