import 'package:flutter_test/flutter_test.dart';
import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:violin_practice_companion/services/chord_melody.dart';
import 'package:violin_practice_companion/services/chord_voicer.dart';

const _gdae = ChordVoicer.gdae;

List<MelodyVoicing> _under(int midi, String inEffect, {List<String>? also}) =>
    ChordMelodyVoicer.under(midi,
        inEffect: inEffect,
        candidates: [
          for (final c in [inEffect, ...(also ?? ['D', 'G', 'A', 'A7', 'Em', 'Bm', 'F#m'])])
            ChordSymbol.parse(c)!,
        ]);

List<int> _sounding(MelodyVoicing v) => [
      for (var i = 0; i < 4; i++)
        if (v.shape.frets[i] != null) _gdae[i] + v.shape.frets[i]!,
    ];

String _note(String step, int octave, {int alter = 0, String type = 'quarter',
        int duration = 1, String extra = '', bool chord = false}) =>
    '<note>${chord ? '<chord/>' : ''}<pitch><step>$step</step>'
    '${alter == 0 ? '' : '<alter>$alter</alter>'}<octave>$octave</octave></pitch>'
    '<duration>$duration</duration>$extra<type>$type</type></note>';

const _rest = '<note><rest/><duration>1</duration><type>quarter</type></note>';

ParsedPiece _piece(List<String> measures, {int fifths = 2, bool pickup = false}) {
  final b = StringBuffer('<score-partwise><part id="P1">');
  for (var i = 0; i < measures.length; i++) {
    final number = pickup ? i : i + 1;
    b.write('<measure number="$number"${pickup && i == 0 ? ' implicit="yes"' : ''}>');
    if (i == 0) {
      b.write('<attributes><divisions>1</divisions><key><fifths>$fifths</fifths></key>'
          '<time><beats>4</beats><beat-type>4</beat-type></time></attributes>');
    }
    b.write(measures[i]);
    b.write('</measure>');
  }
  b.write('</part></score-partwise>');
  return MusicXmlParser().parse(b.toString());
}

void main() {
  group('ChordMelodyVoicer', () {
    final melodies = {81: 'D', 79: 'A7', 78: 'D', 76: 'A7', 74: 'D', 69: 'D'};

    test('the melody is always the highest note, on the highest sounding string', () {
      melodies.forEach((midi, chord) {
        final vs = _under(midi, chord);
        expect(vs, isNotEmpty, reason: '$midi');
        for (final v in vs) {
          final p = _sounding(v);
          expect(p.last, midi, reason: '$midi $v');
          expect(p.sublist(0, p.length - 1), everyElement(lessThan(midi)),
              reason: '$midi $v');
          for (var s = v.melodyString + 1; s < 4; s++) {
            expect(v.shape.frets[s], isNull, reason: '$midi $v: above the melody');
          }
        }
      });
    });

    test('the sounding strings are neighbours: no silent string mid-strum', () {
      melodies.forEach((midi, chord) {
        for (final v in _under(midi, chord)) {
          final on = [for (var i = 0; i < 4; i++) if (v.shape.frets[i] != null) i];
          expect(on.last - on.first + 1, on.length, reason: '$midi $v');
        }
      });
    });

    test('the chord in effect comes first', () {
      expect(_under(81, 'D').first.chord, 'D');
      expect(_under(79, 'A7').first.chord, 'A7');
    });

    test("when the written chord lacks the melody note, its 7th leads", () {
      // G5 under a written A: the A7 holds the G, and beats G and Em.
      expect(_under(79, 'A').first.chord, 'A7');
    });

    test('passing chords are offered when they hold the melody note', () {
      // G5 over A7: G and Em both hold a G.
      final chords = {for (final v in _under(79, 'A7')) v.chord};
      expect(chords, containsAll(['A7', 'G', 'Em']));
      // ...and a chord without the melody note is never offered.
      expect(chords, isNot(contains('D')));
    });

    test('a full chord holds its root and third; every note is a chord tone', () {
      melodies.forEach((midi, chord) {
        for (final v in _under(midi, chord)) {
          final pcs = ChordSymbol.parse(v.chord!)!.pitchClasses!;
          final tones = {for (final p in _sounding(v)) p % 12};
          expect(pcs.toSet().containsAll(tones), isTrue, reason: '$midi $v');
          if (!v.isDoubleStop) {
            expect(tones, contains(pcs[0]), reason: '$midi $v');
            expect(tones, contains(pcs[1]), reason: '$midi $v');
          }
        }
      });
    });

    test('double stops follow the chords and are named by interval', () {
      final vs = _under(81, 'D');
      final firstDouble = vs.indexWhere((v) => v.isDoubleStop);
      expect(firstDouble, greaterThan(0));
      expect(vs.skip(firstDouble), everyElement(predicate<MelodyVoicing>((v) => v.isDoubleStop)));
      // A5 over the open A: an octave.
      expect(vs.where((v) => v.key == 'x,x,0,5').single.intervalName, 'octave');
    });

    test('a strum that stops short at both ends ranks below one that reaches an edge', () {
      // A5 on the A string isn't in first position, so take E5 on the A
      // string (fret 7) over D-and-A only vs. reaching the G.
      final vs = ChordMelodyVoicer.under(76,
          inEffect: 'A', candidates: [ChordSymbol.parse('A')!], maxChords: 20, maxDoubleStops: 20);
      int rank(bool Function(MelodyVoicing) f) => vs.indexWhere(f);
      final middleOnly = rank((v) => v.shape.frets[0] == null && v.shape.frets[3] == null);
      final reachesEdge = rank((v) => v.shape.frets[0] != null || v.shape.frets[3] != null);
      expect(reachesEdge, isNot(-1));
      if (middleOnly != -1) expect(reachesEdge, lessThan(middleOnly));
    });

    test('the melody stays on the fingered string when it can', () {
      // A4: the open A, or the D string's 7th fret (both strum from the G).
      int firstOnD({int? preferred}) => ChordMelodyVoicer.under(69,
              inEffect: 'D',
              candidates: [ChordSymbol.parse('D')!],
              preferredString: preferred,
              maxDoubleStops: 20)
          .indexWhere((v) => v.melodyString == 1);
      expect(firstOnD(), isNot(-1));
      expect(firstOnD(preferred: 1), lessThan(firstOnD(preferred: 2)));
    });

    test('a chord the app does not know offers nothing', () {
      expect(
          ChordMelodyVoicer.under(81,
              candidates: [ChordSymbol.parse('D-7')!]),
          isEmpty);
    });
  });

  group('chordMelodySpots', () {
    test("a bar's long notes are its spots, the top note of a stack", () {
      final p = _piece([
        // A long note on beat 3: the spot, not the downbeat.
        _note('A', 5) + _note('F', 5, alter: 1) + _note('F', 5, alter: 1, type: 'half', duration: 2),
        _note('D', 5, type: 'whole', duration: 4) +
            _note('F', 5, alter: 1, type: 'whole', duration: 4, chord: true),
        // Two long notes: two spots.
        _note('G', 5, type: 'half', duration: 2) + _note('E', 5, type: 'half', duration: 2),
      ]);
      expect(chordMelodySpots(p), {(1, 2), (2, 1), (3, 0), (3, 1)});
    });

    test('a bar with no long note falls back to its downbeat', () {
      final p = _piece([_note('A', 5) + _note('F', 5, alter: 1) + _note('E', 5) + _note('D', 5)]);
      expect(chordMelodySpots(p), {(1, 0)});
    });

    test('a short note tied into a long one is long; the tied-over note is never a spot', () {
      final p = _piece([
        _note('A', 4),
        _rest + _note('D', 5) + _note('E', 5) +
            _note('F', 5, alter: 1, extra: '<tie type="start"/>', type: 'quarter'),
        _note('F', 5, alter: 1, extra: '<tie type="stop"/>', type: 'whole', duration: 4),
        _note('G', 5, type: 'whole', duration: 4),
      ], pickup: true);
      // Bar 0 is a pickup; bar 2 is all tied over, so it has none.
      expect(chordMelodySpots(p), {(1, 3), (3, 0)});
    });

    test("the player's choices add and take away spots", () {
      final p = _piece([_note('A', 5) + _note('F', 5, alter: 1) + _note('F', 5, alter: 1, type: 'half', duration: 2)]);
      expect(chordMelodySpots(p, overrides: {(1, 0): true, (1, 2): false}), {(1, 0)});
      expect(chordMelodySpots(p, overrides: {(1, 1): true}), {(1, 1), (1, 2)});
    });

    test("the bar's notes for the chips: stack tops, no rests or tied-over notes", () {
      final p = _piece([
        _rest + _note('D', 5) + _note('F', 5, alter: 1, chord: true) +
            _note('E', 5, extra: '<tie type="start"/>', type: 'half', duration: 2),
        _note('E', 5, extra: '<tie type="stop"/>') + _note('G', 5, type: 'half', duration: 2) + _rest,
      ]);
      expect([for (final n in chordMelodyBarNotes(p, 1)) n.index], [2, 3]);
      expect([for (final n in chordMelodyBarNotes(p, 2)) n.index], [1]);
    });
  });

  group('chordInEffect and candidates', () {
    test('the latest chord symbol at or before the note, across bars', () {
      final h = '<harmony><root><root-step>A</root-step></root><kind text="7">dominant</kind></harmony>';
      final p = _piece([
        h + _note('G', 5, type: 'whole', duration: 4),
        _note('E', 5) + _note('E', 5) + _note('E', 5) + _note('E', 5),
      ]);
      expect(chordInEffect(p, 1, 0), 'A7');
      expect(chordInEffect(p, 2, 3), 'A7');
    });

    test('falls back to the suggestion, and to null', () {
      final p = _piece([_note('D', 5, type: 'whole', duration: 4)]);
      expect(chordInEffect(p, 1, 0), isNull);
      expect(
          chordInEffect(p, 1, 0,
              suggested: [ChordSuggestion(1, 0, ChordSymbol.parse('D')!)]),
          'D');
    });

    test("the key's chords follow the one in effect, with V7 and no diminished", () {
      final p = _piece([_note('D', 5, type: 'whole', duration: 4)]);
      final names = [for (final c in chordMelodyCandidates(p, 1, inEffect: 'Bm')) c.label];
      expect(names.first, 'Bm');
      expect(names, containsAll(['D', 'G', 'A', 'Em', 'F#m', 'A7']));
      expect(names.where((n) => n == 'Bm'), hasLength(1));
      expect(names, isNot(contains('C#dim')));
    });

    test('a dorian tune offers its ♭VII and no V7', () {
      // One sharp, ending on a long A: A dorian.
      final p = _piece([
        _note('A', 4) + _note('C', 5) + _note('E', 5) + _note('A', 5),
        _note('G', 4) + _note('B', 4) + _note('D', 5) + _note('B', 4),
        _note('A', 4, type: 'whole', duration: 4),
      ], fifths: 1);
      final names = [for (final c in chordMelodyCandidates(p, 1)) c.label];
      expect(names.first, 'Am');
      expect(names, contains('G'));
      expect(names, isNot(contains('E7')));
    });
  });
}
