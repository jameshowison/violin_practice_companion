import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:test/test.dart';

const violin = ExerciseInstrument(
  id: 'violin',
  clefSign: 'G',
  clefLine: 2,
  lowestMidi: 55,
  highestMidi: 83,
  marks: MarkStyle.bow,
  openMidi: [55, 62, 69, 76],
  strings: ['G', 'D', 'A', 'E'],
);

const mandolin = ExerciseInstrument(
  id: 'mandolin',
  clefSign: 'G',
  clefLine: 2,
  lowestMidi: 55,
  highestMidi: 83,
  marks: MarkStyle.pick,
  openMidi: [55, 62, 69, 76],
  strings: ['G', 'D', 'A', 'E'],
);

const recorder = ExerciseInstrument(
  id: 'recorder',
  clefSign: 'G',
  clefLine: 2,
  lowestMidi: 60,
  highestMidi: 86,
  soundingSemitones: 12,
);

ParsedPiece _parse(String xml) => MusicXmlParser().parse(xml);

List<NoteEvent> _notes(ParsedPiece p) =>
    [for (final n in p.allNotes) if (!n.isRest) n];

void main() {
  group('scales', () {
    test('D major, one octave, on the violin: up, down, a long tonic', () {
      const r = ExerciseRecipe(
          kind: ExerciseKind.scale, tonic: 'D', instrument: 'violin');
      final p = _parse(ExerciseGenerator.generate(r, violin));
      expect(p.keyFifths, 2);
      expect(p.beatsPerMeasure, 4);
      final midis = [for (final n in _notes(p)) n.midiNumber];
      expect(midis, [
        62, 64, 66, 67, 69, 71, 73, 74, 73, 71, 69, 67, 66, 64, 62,
      ]);
      // 14 quarters, then the tonic holds the rest of bar 4 (a half).
      expect(p.measures, hasLength(4));
      expect(_notes(p).last.noteValue, NoteValue.half);
    });

    test('starts on the lowest tonic the octaves fit above', () {
      // G major, two octaves: G3 to G5 fits the violin's first position.
      const g2 = ExerciseRecipe(
          kind: ExerciseKind.scale, tonic: 'G', octaves: 2, instrument: 'violin');
      expect(ExerciseGenerator.startMidi(g2, violin), 55);
      // E major two octaves would need E6: no.
      const e2 = ExerciseRecipe(
          kind: ExerciseKind.scale, tonic: 'E', octaves: 2, instrument: 'violin');
      expect(ExerciseGenerator.fits(e2, violin), isFalse);
      expect(() => ExerciseGenerator.generate(e2, violin), throwsArgumentError);
    });

    test('flat keys are spelled with flats', () {
      const r = ExerciseRecipe(
          kind: ExerciseKind.scale, tonic: 'Bb', instrument: 'violin');
      final xml = ExerciseGenerator.generate(r, violin);
      final p = _parse(xml);
      expect(p.keyFifths, -2);
      expect(_notes(p).take(8).map((n) => n.pitch).toList(),
          ['Bb3', 'C4', 'D4', 'Eb4', 'F4', 'G4', 'A4', 'Bb4']);
      // In the key, so no printed accidentals.
      expect(xml, isNot(contains('<accidental>')));
    });

    test('minor forms: natural by default, harmonic and melodic raised', () {
      String pitches(ScaleForm f) => _notes(_parse(ExerciseGenerator.generate(
              ExerciseRecipe(
                  kind: ExerciseKind.scale,
                  tonic: 'A',
                  form: f,
                  instrument: 'violin'),
              violin)))
          .map((n) => n.pitch)
          .join(' ');
      expect(pitches(ScaleForm.naturalMinor),
          'A3 B3 C4 D4 E4 F4 G4 A4 G4 F4 E4 D4 C4 B3 A3');
      expect(pitches(ScaleForm.harmonicMinor),
          'A3 B3 C4 D4 E4 F4 G#4 A4 G#4 F4 E4 D4 C4 B3 A3');
      // Up raised, down natural.
      expect(pitches(ScaleForm.melodicMinor),
          'A3 B3 C4 D4 E4 F#4 G#4 A4 G4 F4 E4 D4 C4 B3 A3');
      final xml = ExerciseGenerator.generate(
          const ExerciseRecipe(
              kind: ExerciseKind.scale,
              tonic: 'A',
              form: ScaleForm.melodicMinor,
              instrument: 'violin'),
          violin);
      // The way down restores the naturals in the bar that raised them.
      expect(xml, contains('<accidental>natural</accidental>'));
      expect(_parse(xml).keyMode, KeyMode.minor);
    });

    test('an arpeggio goes 1 3 5 up and back', () {
      const r = ExerciseRecipe(
          kind: ExerciseKind.arpeggio, tonic: 'G', octaves: 2, instrument: 'violin');
      final midis = [
        for (final n in _notes(_parse(ExerciseGenerator.generate(r, violin))))
          n.midiNumber
      ];
      expect(midis, [55, 59, 62, 67, 71, 74, 79, 74, 71, 67, 62, 59, 55]);
    });
  });

  group('rhythms', () {
    test('Run pony on each note of a scale, in 2/4', () {
      const r = ExerciseRecipe(
          kind: ExerciseKind.scale,
          tonic: 'D',
          rhythm: 'runPony',
          instrument: 'violin');
      final p = _parse(ExerciseGenerator.generate(r, violin));
      expect(p.beatsPerMeasure, 2);
      // 14 notes of 6, then the tonic as a half.
      expect(_notes(p), hasLength(14 * 6 + 1));
      expect(p.measures, hasLength(15));
      final first = _notes(p).take(6).map((n) => n.noteValue).toList();
      expect(first, [
        NoteValue.eighth, NoteValue.sixteenth, NoteValue.sixteenth,
        NoteValue.eighth, NoteValue.sixteenth, NoteValue.sixteenth,
      ]);
      expect(_notes(p).take(6).every((n) => n.midiNumber == 62), isTrue);
    });

    test('one note is four bars of the rhythm on it', () {
      const r = ExerciseRecipe(
          kind: ExerciseKind.oneNote,
          note: 69,
          rhythm: 'mississippi',
          instrument: 'violin');
      expect(ExerciseGenerator.title(r, violin), 'Open A: Mis-sis-sip-pi hot dog');
      final p = _parse(ExerciseGenerator.generate(r, violin));
      expect(p.measures, hasLength(4));
      expect(_notes(p), hasLength(24));
      expect(_notes(p).every((n) => n.midiNumber == 69), isTrue);
    });

    test('every rhythm fills its bars exactly', () {
      for (final rhythm in ExerciseRhythm.all) {
        expect(rhythm.length % 4, 0, reason: rhythm.id);
        expect(rhythm.length == 8 || rhythm.length % 16 == 0 || rhythm.length == 4,
            isTrue,
            reason: rhythm.id);
        final p = _parse(ExerciseGenerator.generate(
            ExerciseRecipe(
                kind: ExerciseKind.scale, tonic: 'G', rhythm: rhythm.id,
                instrument: 'mandolin'),
            mandolin));
        final bar = p.beatsPerMeasure * 8; // thirty-seconds
        for (final m in p.measures) {
          final units = m.notes
              .fold(0, (a, n) => a + thirtySecondUnits(n.noteValue, n.dotted));
          expect(units, bar, reason: '${rhythm.id} bar ${m.number}');
        }
      }
    });
  });

  test('beams go by the beat, sixteenths on a second beam', () {
    final xml = ExerciseGenerator.generate(
        const ExerciseRecipe(
            kind: ExerciseKind.oneNote, note: 69, rhythm: 'runPony',
            instrument: 'violin'),
        violin);
    final firstBar = xml.substring(
        xml.indexOf('<measure number="1">'), xml.indexOf('<measure number="2">'));
    final beams = RegExp(r'<beam number="(\d)">([^<]*)</beam>')
        .allMatches(firstBar)
        .map((m) => '${m[1]}:${m[2]}')
        .toList();
    expect(beams, [
      '1:begin', '1:continue', '2:begin', '1:end', '2:end',
      '1:begin', '1:continue', '2:begin', '1:end', '2:end',
    ]);
    // The beams are stated, so the generic beamer leaves them.
    final quarters = ExerciseGenerator.generate(
        const ExerciseRecipe(kind: ExerciseKind.scale, instrument: 'violin'),
        violin);
    expect(quarters, isNot(contains('<beam')));
  });

  group('marks', () {
    List<Bowing?> bows(String xml) =>
        [for (final n in _notes(_parse(xml))) n.bowing];

    test('a bow alternates, marked on the first pattern only', () {
      final xml = ExerciseGenerator.generate(
          const ExerciseRecipe(
              kind: ExerciseKind.oneNote, note: 69, rhythm: 'runPony',
              instrument: 'violin'),
          violin);
      final b = bows(xml);
      expect(b.take(6), [
        Bowing.down, Bowing.up, Bowing.down, Bowing.up, Bowing.down, Bowing.up,
      ]);
      expect(b.skip(6).every((x) => x == null), isTrue);
    });

    test('the shuffle slurs two and shows both starts of its odd strokes', () {
      final xml = ExerciseGenerator.generate(
          const ExerciseRecipe(
              kind: ExerciseKind.oneNote, note: 69, rhythm: 'shuffle',
              instrument: 'violin'),
          violin);
      expect(bows(xml).take(8), [
        Bowing.down, null, Bowing.up, Bowing.down, // slurred down, up, down
        Bowing.up, null, Bowing.down, Bowing.up, // and the reverse
      ]);
      expect(bows(xml).skip(8).every((x) => x == null), isTrue);
      // One slur a pattern, one pattern a bar, four bars; and marked kept,
      // so the piece screen never asks whether they are ties.
      expect('<slur type="start"'.allMatches(xml).length, 4);
      expect(MusicXmlNormalizer.slursKept(xml), isTrue);
      expect(MusicXmlNormalizer.slurTieCount(xml), 0);
    });

    test('a pick is down on the beat, up between: the island strum', () {
      final xml = ExerciseGenerator.generate(
          const ExerciseRecipe(
              kind: ExerciseKind.oneNote, note: 69, rhythm: 'islandStrum',
              instrument: 'mandolin'),
          mandolin);
      expect(bows(xml).take(6), [
        Bowing.down, Bowing.down, Bowing.up, Bowing.up, Bowing.down, Bowing.up,
      ]);
      // Every note, every bar: the direction is the exercise.
      expect(bows(xml).every((x) => x != null), isTrue);
    });

    test('winds get no marks', () {
      final xml = ExerciseGenerator.generate(
          const ExerciseRecipe(
              kind: ExerciseKind.scale, tonic: 'G', rhythm: 'runPony',
              instrument: 'recorder'),
          recorder);
      expect(bows(xml).every((x) => x == null), isTrue);
    });
  });

  group('transposing instruments', () {
    test('the recorder is chosen in its written range and stored sounding', () {
      const r = ExerciseRecipe(
          kind: ExerciseKind.scale, tonic: 'G', instrument: 'recorder');
      // Written G4; G3 is under the range.
      expect(ExerciseGenerator.startMidi(r, recorder), 67);
      final p = _parse(ExerciseGenerator.generate(r, recorder));
      expect(_notes(p).first.midiNumber, 79); // sounding G5
    });

    test('a chart can rule a key out', () {
      final keyless = ExerciseInstrument(
        id: 'irishFlute',
        clefSign: 'G',
        clefLine: 2,
        lowestMidi: 62,
        highestMidi: 86,
        playable: (m) => const {0, 2, 4, 5, 7, 9, 11}.contains((m - 62) % 12),
      );
      expect(
          ExerciseGenerator.fits(
              const ExerciseRecipe(
                  kind: ExerciseKind.scale, tonic: 'D', octaves: 2,
                  instrument: 'irishFlute'),
              keyless),
          isTrue);
      expect(
          ExerciseGenerator.fits(
              const ExerciseRecipe(
                  kind: ExerciseKind.scale, tonic: 'Eb', instrument: 'irishFlute'),
              keyless),
          isFalse);
    });
  });

  test('the tonic lists are relatives, index for index', () {
    for (var i = 0; i < ExerciseGenerator.majorTonics.length; i++) {
      expect(
          ExerciseGenerator.keyFifths(
              ExerciseGenerator.minorTonics[i], ScaleForm.naturalMinor),
          ExerciseGenerator.keyFifths(
              ExerciseGenerator.majorTonics[i], ScaleForm.major),
          reason: ExerciseGenerator.majorTonics[i]);
    }
  });

  test('a rhythm is written slow; a plain scale takes the default tempo', () {
    final rhythm = _parse(ExerciseGenerator.generate(
        const ExerciseRecipe(
            kind: ExerciseKind.oneNote, note: 69, rhythm: 'runPony',
            instrument: 'violin'),
        violin));
    expect(rhythm.markedBpm, ExerciseGenerator.rhythmTempo);
    final plain = _parse(ExerciseGenerator.generate(
        const ExerciseRecipe(kind: ExerciseKind.scale, instrument: 'violin'),
        violin));
    expect(plain.markedBpm, isNull);
  });

  group('lyrics', () {
    test('every rhythm with words has a syllable for each note', () {
      for (final r in ExerciseRhythm.all) {
        if (r.group == RhythmGroup.plain) {
          expect(r.syllables, isEmpty);
        } else {
          expect(r.syllables.length, r.steps.length, reason: r.id);
        }
      }
    });

    test('the words are sung on every pattern, the closing note silent', () {
      final p = _parse(ExerciseGenerator.generate(
          const ExerciseRecipe(
              kind: ExerciseKind.scale, tonic: 'D', rhythm: 'mississippi',
              instrument: 'violin'),
          violin));
      final notes = _notes(p);
      String sung(NoteEvent n) => n.lyrics[1]?.text ?? '';
      expect(notes.take(6).map(sung).toList(),
          ['Mis', 'sis', 'sip', 'pi', 'hot', 'dog']);
      expect(notes.skip(6).take(6).map(sung).toList(),
          ['Mis', 'sis', 'sip', 'pi', 'hot', 'dog']);
      expect(notes.first.lyrics[1]!.syllabic, 'begin');
      expect(notes[3].lyrics[1]!.syllabic, 'end');
      expect(notes[4].lyrics[1]!.syllabic, 'single');
      expect(notes.last.lyrics, isEmpty);
      expect(p.verseCount, 1);
    });

    test('a plain scale has none', () {
      final xml = ExerciseGenerator.generate(
          const ExerciseRecipe(kind: ExerciseKind.scale, instrument: 'violin'),
          violin);
      expect(xml, isNot(contains('<lyric')));
    });
  });

  group('the recipe', () {
    test('travels in the score and reads back', () {
      const r = ExerciseRecipe(
          kind: ExerciseKind.scale,
          tonic: 'C',
          form: ScaleForm.harmonicMinor,
          octaves: 2,
          rhythm: 'apple',
          instrument: 'viola');
      final xml = ExerciseGenerator.generate(
          r,
          const ExerciseInstrument(
              id: 'viola', clefSign: 'C', clefLine: 3,
              lowestMidi: 48, highestMidi: 76, marks: MarkStyle.bow));
      expect(ExerciseRecipe.fromScore(xml), r);
      expect(xml, contains('<sign>C</sign><line>3</line>'));
      expect(ExerciseRecipe.fromScore('<score-partwise/>'), isNull);
      expect(ExerciseRecipe.fromScore(xml)!.outdated, isFalse);
    });

    test('a recipe from the first generator is outdated, and regenerates current',
        () {
      final old = ExerciseRecipe.tryParse('{"v":1,"kind":"scale","tonic":"D",'
          '"form":"major","octaves":1,"rhythm":"runPony","instrument":"violin"}')!;
      expect(old.generator, 1);
      expect(old.outdated, isTrue);
      final xml = ExerciseGenerator.generate(old, violin);
      expect(ExerciseRecipe.fromScore(xml)!.outdated, isFalse);
    });

    test('titles name the key, the form, the octaves and the rhythm', () {
      expect(
          ExerciseGenerator.title(
              const ExerciseRecipe(
                  kind: ExerciseKind.scale, tonic: 'Bb', instrument: 'violin'),
              violin),
          'B♭ major scale, 1 octave');
      expect(
          ExerciseGenerator.title(
              const ExerciseRecipe(
                  kind: ExerciseKind.arpeggio,
                  tonic: 'E',
                  form: ScaleForm.naturalMinor,
                  octaves: 2,
                  rhythm: 'runPony',
                  instrument: 'violin'),
              violin),
          'E minor arpeggio, 2 octaves: Run po-ny, run po-ny');
    });
  });
}
