import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:violin_practice_companion/models/instrument_profile.dart';
import 'package:violin_practice_companion/models/piece.dart';
import 'package:violin_practice_companion/services/instrument_layer_store.dart';
import 'package:violin_practice_companion/services/instrument_setting.dart';
import 'package:violin_practice_companion/services/instrument_view.dart';
import 'package:violin_practice_companion/services/midi_generator.dart';
import 'package:violin_practice_companion/services/piece_aligner.dart';
import 'package:violin_practice_companion/services/piece_display_prefs.dart';
import 'package:violin_practice_companion/services/providers.dart';
import 'package:violin_practice_companion/widgets/transpose_sheet.dart';
import 'package:wav/wav.dart';

import 'support/bundled_scores.dart';

/// Transposing a piece to another key (plan.md §8, Phase 3).
void main() {
  final lightlyRow = File(scorePath('lightly_row')).readAsStringSync();
  List<NoteEvent> notes(String xml) =>
      MusicXmlParser().parse(xml).measures.expand((m) => m.notes).toList();

  test('a key round the circle is spelled by letter, up or down', () {
    // One fifth flatwards: A major to D major, up a fourth or down a fifth.
    expect(keyShift(-1), (steps: 3, semitones: 5));
    expect(keyShift(-1, down: true), (steps: -4, semitones: -7));
    expect(keyShift(2), (steps: 1, semitones: 2));
    expect(keyShift(0), unison);
    expect(intervalName(keyShift(-1)), 'up a fourth');
    expect(intervalName(keyShift(-1, down: true)), 'down a fifth');
    expect(keyName(2, KeyMode.major), 'D major');
    expect(keyName(-2, KeyMode.minor), 'G minor');
  });

  test('a shifted violin view moves notes, key and chords; edits go back',
      () {
    const violin = InstrumentProfile.violin;
    final view =
        InstrumentView.of(violin, lightlyRow, shift: keyShift(-1));
    expect(view.isIdentity, isFalse);
    final source = MusicXmlParser().parse(lightlyRow);
    final shown = MusicXmlParser().parse(view.apply(lightlyRow));
    expect(shown.keyFifths, source.keyFifths - 1);
    final before = notes(lightlyRow), after = notes(view.apply(lightlyRow));
    for (var i = 0; i < before.length; i++) {
      if (before[i].isRest) continue;
      expect(after[i].midiNumber, before[i].midiNumber + 5);
    }
    final chordsBefore = [for (final n in before) ?n.chordSymbol];
    final chordsAfter = [for (final n in after) ?n.chordSymbol];
    expect(chordsBefore, isNotEmpty);
    expect(chordsAfter,
        [for (final c in chordsBefore) InstrumentView.transposeChord(c, keyShift(-1))]);
    // An edit on the shifted view lands in the source key, chords included.
    final back = view.toSource(after);
    expect([for (final n in back) n.pitch], [for (final n in before) n.pitch]);
    expect([for (final n in back) ?n.chordSymbol], chordsBefore);
    expect(view.keyToSource(shown.keyFifths), source.keyFifths);
  });

  test('chord names move by letter, the suffix and bass with them', () {
    expect(InstrumentView.transposeChord('F#m7/C#', keyShift(-1, down: true)),
        'Bm7/F#');
    expect(InstrumentView.transposeChord('E7', keyShift(-1)), 'A7');
    expect(InstrumentView.transposeChord('Bb', keyShift(2)), 'C');
    expect(InstrumentView.transposeChord('N.C.', keyShift(2)), 'N.C.');
  });

  test('a viola reading an alto part takes the key change alone', () {
    final alto = lightlyRow
        .replaceAll('<sign>G</sign>', '<sign>C</sign>')
        .replaceAll('<line>2</line>', '<line>3</line>');
    // A source already in alto: the viola's own clef, so the shift alone.
    final view = InstrumentView.of(InstrumentProfile.viola, alto,
        shift: keyShift(2));
    expect(view.interval, keyShift(2));
  });

  test('the nearer direction that keeps the tune in first position wins', () {
    const violin = InstrumentProfile.violin;
    final midis = [
      for (final n in notes(lightlyRow))
        if (!n.isRest) n.midiNumber,
    ];
    int outside(Interval i) {
      final (below, above) = outOfRange(midis, i.semitones, violin);
      return below + above;
    }

    // To D, up a fourth or down a fifth: the one picked keeps every note
    // between the open G and the E string's 4th finger.
    final best = bestKeyShift(-1, outside);
    expect(outside(best), 0);
    expect(best.semitones.abs(), lessThan(12));
    // Neither way is worse: the nearer wins.
    expect(bestKeyShift(-1, (_) => 0), keyShift(-1));
  });

  group("the viola's setting for violin music is the default key", () {
    const viola = InstrumentProfile.viola;
    final source = InstrumentView.read(lightlyRow)!;
    InstrumentView fit(Interval? shift) =>
        InstrumentView.fit(viola, source, shift: shift, otherClefShift: fifthDown);

    test('with no key of its own, a violin piece is read a fifth down', () {
      final v = fit(null);
      expect((v.keyMove, v.fromDefault, v.choosesOctave), (fifthDown, true, true));
    });

    test("a piece's own key replaces the default, the written one included",
        () {
      final asWritten = fit(unison);
      expect((asWritten.keyMove, asWritten.fromDefault), (unison, false));
      expect(asWritten.interval.semitones % 12, 0); // octaves only
      final g = fit(keyShift(-2));
      expect((g.keyMove, g.fromDefault), (keyShift(-2), false));
    });

    test('up and down to the same key read alike: the octave is chosen', () {
      expect(fit(keyShift(-1)).interval, fit(keyShift(-1, down: true)).interval);
    });

    test('a viola part needs no default', () {
      final alto = lightlyRow
          .replaceAll('<sign>G</sign>', '<sign>C</sign>')
          .replaceAll('<line>2</line>', '<line>3</line>');
      final v = InstrumentView.of(viola, alto, otherClefShift: fifthDown);
      expect(v.isIdentity, isTrue);
    });

    test('string choices are kept per key, the default\'s included', () {
      expect(layerIdOf(viola, fit(null)), 'viola_key-4_-7');
      expect(layerIdOf(viola, fit(unison)), 'viola');
      expect(layerIdOf(InstrumentProfile.violin, null), 'violin');
    });

    test('the drawer says where the key comes from', () {
      expect(transposeSummary(fit(null)), 'Moved down a fifth, as set for violin music');
      expect(transposeSummary(fit(unison)), isNull);
      expect(transposeSummary(fit(keyShift(2))), 'Moved up a second');
    });
  });

  group('the setting', () {
    Future<ProviderContainer> container(Map<String, Object> saved) async {
      SharedPreferences.setMockInitialValues(saved);
      final prefs = await SharedPreferences.getInstance();
      final c = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
      ]);
      addTearDown(c.dispose);
      c.read(selectedPieceProvider.notifier).state = const Piece(
          id: 'a', title: 'a', musicXmlFilePath: '/x/a.musicxml', sections: []);
      return c;
    }

    test('is per piece and saved; none until picked', () async {
      final c = await container({});
      expect(c.read(pieceKeyShiftProvider), isNull);
      c.read(pieceKeyShiftProvider.notifier).state = keyShift(-1, down: true);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('display.keyShift.a'), '-4,-7');

      final again = await container({'display.keyShift.a': '-4,-7'});
      expect(again.read(pieceKeyShiftProvider), keyShift(-1, down: true));
      // The written key, chosen, is a key of its own; none is not.
      again.read(pieceKeyShiftProvider.notifier).state = unison;
      expect((await SharedPreferences.getInstance())
          .getString('display.keyShift.a'), '0,0');
      again.read(pieceKeyShiftProvider.notifier).state = null;
      expect(again.read(pieceKeyShiftProvider), isNull);
    });

    test("a viola's old string choices move to its default's layer, once",
        () async {
      final dir = Directory.systemTemp.createTempSync('layers');
      addTearDown(() => dir.deleteSync(recursive: true));
      final store = InstrumentLayerStore(root: dir);
      await store.setStringChoices('a', 'viola', {'1:0': 2});
      SharedPreferences.setMockInitialValues({
        instrumentSetKey: 'viola',
        violaOtherClefShiftKeyBase: 'fifthDown',
      });
      final prefs = await SharedPreferences.getInstance();
      ProviderContainer make() {
        final c = ProviderContainer(overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          instrumentLayerStoreProvider.overrideWithValue(store),
          pieceMusicXmlProvider.overrideWith((ref) async => lightlyRow),
        ]);
        addTearDown(c.dispose);
        c.read(selectedPieceProvider.notifier).state = const Piece(
            id: 'a', title: 'a', musicXmlFilePath: '/x/a.musicxml', sections: []);
        return c;
      }

      final c = make();
      expect(await c.read(instrumentLayerIdProvider.future), 'viola_key-4_-7');
      expect(await c.read(stringChoicesProvider.future), {'1:0': 2});
      // Cleared since: not brought back.
      await store.setStringChoices('a', 'viola_key-4_-7', {});
      expect(await make().read(stringChoicesProvider.future), isEmpty);
      // The plain layer keeps its own, for reading as written.
      expect(await store.stringChoices('a', 'viola'), {'1:0': 2});
    });

    test('old values read as they did', () {
      expect(decodeShift('none'), unison);
      expect(decodeShift('fifthDown'), fifthDown);
      expect(encodeShift(fifthDown), 'fifthDown');
      expect(decodeShift(encodeShift(keyShift(3))), keyShift(3));
    });
  });

  test("a recording in the source key aligns in the source key, not the "
      "shown one", () {
    final source = MusicXmlParser().parse(lightlyRow);
    final shifted = MusicXmlParser().parse(
        InstrumentView.of(InstrumentProfile.violin, lightlyRow,
                shift: keyShift(-1))
            .apply(lightlyRow));
    final gen = MidiGenerator.forTest();
    final (wav, truth) = _synthesize(source, gen, bpm: 96);
    // What the service does when the view is 5 semitones above the source.
    final shown = AudioScoreAutoAligner(midiGenerator: gen).align(shifted, wav);
    final inSource = AudioScoreAutoAligner(midiGenerator: gen.transposed(-5))
        .align(shifted, wav);
    expect(inSource.averageDtwCost, lessThan(shown.averageDtwCost));
    final n = math.min(inSource.anchors.length, truth.length);
    expect(n, greaterThan(4));
    for (var i = 0; i < n; i++) {
      expect((inSource.anchors[i].audioSec - truth[i]).abs(), lessThan(0.25),
          reason: 'measure $i');
    }
  }, timeout: const Timeout(Duration(minutes: 5)));
}

const _rate = 22050;

/// [piece] at [bpm], as harmonic tones after a second of silence: the WAV,
/// and the second each performed measure starts at.
(Uint8List, List<double>) _synthesize(
    ParsedPiece piece, MidiGenerator gen, {required int bpm}) {
  const lead = 1.0;
  final data = gen.generate(piece, bpm);
  final total = data.totalDurationSeconds + lead + 1;
  final out = Float64List((total * _rate).round());
  for (final note in data.notes) {
    final f0 = 440.0 * math.pow(2, (note.midiNote - 69) / 12.0);
    final start = ((note.onsetSeconds + lead) * _rate).round();
    final end = ((note.offsetSeconds + lead) * _rate).round().clamp(0, out.length);
    for (var i = start; i < end; i++) {
      final t = (i - start) / _rate;
      final env = math.exp(-2.2 * t) * (1 - math.exp(-t * 400));
      var v = 0.0;
      for (var h = 1; h <= 4; h++) {
        v += math.sin(2 * math.pi * f0 * h * i / _rate) / h;
      }
      out[i] += 0.3 * env * v;
    }
  }
  return (
    Wav([out], _rate).write(),
    [for (final s in data.measureOnsetSeconds) s + lead],
  );
}
