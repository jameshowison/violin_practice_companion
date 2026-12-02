import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:violin_practice_companion/models/instrument_profile.dart';
import 'package:violin_practice_companion/models/piece.dart';
import 'package:violin_practice_companion/models/piece_filter.dart';
import 'package:violin_practice_companion/models/piece_library.dart';
import 'package:violin_practice_companion/models/piece_meta.dart';
import 'package:violin_practice_companion/screens/exercise_builder_screen.dart';
import 'package:violin_practice_companion/services/exercises.dart';
import 'package:violin_practice_companion/services/instrument_setting.dart';
import 'package:violin_practice_companion/services/piece_activity_store.dart';
import 'package:violin_practice_companion/services/piece_display_prefs.dart';
import 'package:violin_practice_companion/services/piece_repository.dart';

const profiles = [
  InstrumentProfile.violin,
  InstrumentProfile.viola,
  InstrumentProfile.cello,
  InstrumentProfile.mandolin,
  InstrumentProfile.recorder,
  InstrumentProfile.irishFlute,
];

/// Records what the upgrade writes.
class _Repo extends PieceRepository {
  final written = <String, String>{};

  @override
  Future<Piece> writeEditedMusicXml(Piece piece, String newMusicXml) async {
    written[piece.id] = newMusicXml;
    return piece;
  }
}

void main() {
  test('exercises from an older generator are rebuilt, current ones left', () async {
    Piece piece(String id) => Piece(
        id: id, title: id, musicXmlFilePath: '/tmp/$id.xml', sections: const []);
    final old = ExerciseRecipe.tryParse('{"v":1,"kind":"oneNote","note":69,'
        '"rhythm":"mississippi","instrument":"violin"}')!;
    const current = ExerciseRecipe(
        kind: ExerciseKind.scale, rhythm: 'runPony', instrument: 'violin');
    PieceMeta metaOf(ExerciseRecipe? r) => PieceMeta(
        keyShort: 'C', keyName: 'C major', signature: '', exercise: r);
    final repo = _Repo();
    final n = await upgradeExercises(
        repo, [piece('old'), piece('new'), piece('tune')], {
      'old': metaOf(old),
      'new': metaOf(current),
      'tune': metaOf(null),
    });
    expect(n, 1);
    expect(repo.written.keys, ['old']);
    final xml = repo.written['old']!;
    final recipe = ExerciseRecipe.fromScore(xml)!;
    expect(recipe.outdated, isFalse);
    expect(recipe.rhythm, 'mississippi');
    expect(MusicXmlParser().parse(xml).markedBpm, ExerciseGenerator.rhythmTempo);
    expect(xml, contains('<lyric'));
  });

  group('starter exercises', () {
    for (final p in profiles) {
      test('${p.id}: all fit, and generate', () {
        final recipes = starterRecipes(p);
        expect(recipes.length, greaterThanOrEqualTo(2));
        for (final r in recipes) {
          expect(
              () => ExerciseGenerator.generate(r, exerciseInstrumentOf(p)),
              returnsNormally,
              reason: r.encode());
        }
      });
    }

    test('the strings start on their second-highest open string', () {
      final violin = starterRecipes(InstrumentProfile.violin);
      expect(violin.where((r) => r.kind == ExerciseKind.oneNote).map((r) => r.note),
          [69, 69]);
      final cello = starterRecipes(InstrumentProfile.cello);
      expect(cello.first.tonic, 'C');
      expect(cello.where((r) => r.kind == ExerciseKind.oneNote).first.note, 50);
    });
  });

  test('rhythms by instrument: fiddle for bows, strums for the pick', () {
    Set<RhythmGroup> groups(InstrumentProfile p) =>
        {for (final r in rhythmsFor(p)) r.group};
    expect(groups(InstrumentProfile.violin),
        {RhythmGroup.plain, RhythmGroup.twinkle, RhythmGroup.fiddle});
    expect(groups(InstrumentProfile.mandolin), {
      RhythmGroup.plain, RhythmGroup.twinkle, RhythmGroup.picking,
      RhythmGroup.strum,
    });
    expect(groups(InstrumentProfile.recorder),
        {RhythmGroup.plain, RhythmGroup.twinkle});
  });

  test('the cello reads its exercise in bass clef, the recorder an octave up',
      () {
    final cello = ExerciseGenerator.generate(
        const ExerciseRecipe(
            kind: ExerciseKind.scale, tonic: 'C', octaves: 2, instrument: 'cello'),
        exerciseInstrumentOf(InstrumentProfile.cello));
    expect(cello, contains('<sign>F</sign><line>4</line>'));
    final parsed = MusicXmlParser().parse(cello);
    expect(parsed.allNotes.first.midiNumber, 36);
  });

  test('the recipe and the marks survive the repairs a saved piece goes through',
      () {
    const r = ExerciseRecipe(
        kind: ExerciseKind.scale,
        tonic: 'A',
        form: ScaleForm.melodicMinor,
        rhythm: 'runPony',
        instrument: 'violin');
    final xml = ExerciseGenerator.generate(
        r, exerciseInstrumentOf(InstrumentProfile.violin));
    final repaired = PieceRepository.repair(xml);
    expect(PieceMeta.fromHeader(repaired).exercise, r);
    expect(PieceMeta.fromHeader(repaired).isExercise, isTrue);
    expect(PieceMeta.fromHeader(repaired).keyName, 'A minor');

    final before = MusicXmlParser().parse(xml).allNotes;
    final after = MusicXmlParser().parse(repaired).allNotes;
    expect([for (final n in after) n.midiNumber],
        [for (final n in before) n.midiNumber]);
    expect([for (final n in after) n.noteValue],
        [for (final n in before) n.noteValue]);
    expect(after.take(6).map((n) => n.bowing), [
      Bowing.down, Bowing.up, Bowing.down, Bowing.up, Bowing.down, Bowing.up,
    ]);
    expect(after.where((n) => n.tieStart), isEmpty);
    expect(MusicXmlParser().parse(repaired).markedBpm,
        ExerciseGenerator.rhythmTempo);
    // The beams by the beat are kept, not redrawn by the bar.
    expect('<beam '.allMatches(repaired).length,
        '<beam '.allMatches(xml).length);
  });

  group('the list', () {
    Piece piece(String id) =>
        Piece(id: id, title: id, musicXmlAssetPath: 'a/$id.xml', sections: const []);
    const tune = PieceMeta(keyShort: 'D', keyName: 'D major', signature: '2♯');
    const exercise = PieceMeta(
        keyShort: 'D',
        keyName: 'D major',
        signature: '2♯',
        exercise: ExerciseRecipe(kind: ExerciseKind.scale, instrument: 'violin'));
    final now = DateTime(2026, 12, 2);

    PieceListResult run(PieceTab tab, {String query = ''}) => filterPieces(
          pieces: [piece('tune'), piece('scale')],
          library: PieceLibrary.empty,
          meta: const {'tune': tune, 'scale': exercise},
          activity: {
            'scale': PieceActivity(openedAt: now),
            'tune': PieceActivity(openedAt: now.subtract(const Duration(hours: 1))),
          },
          recorded: const {},
          filter: PieceFilter(tab: tab),
          query: query,
        );

    List<String> ids(PieceListResult r) => [for (final x in r.rows) x.piece.id];

    test('All leaves exercises out; Exercises shows only them', () {
      expect(ids(run(PieceTab.all)), ['tune']);
      expect(ids(run(PieceTab.exercises)), ['scale']);
      expect(ids(run(PieceTab.all, query: 'scale')), isEmpty);
    });

    test('Recents shows both, and the tabs count each', () {
      expect(ids(run(PieceTab.recent)), ['scale', 'tune']);
      final counts = run(PieceTab.all).tabCounts;
      expect(counts[PieceTab.exercises], 1);
      expect(counts[PieceTab.all], 1);
    });
  });

  group('the builder', () {
    Future<void> pump(WidgetTester tester, InstrumentSet set) async {
      tester.view.physicalSize = const Size(375, 667);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({'app.instruments': set.name});
      final sp = await SharedPreferences.getInstance();
      await tester.pumpWidget(ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(sp)],
        child: const MaterialApp(home: ExerciseBuilderScreen()),
      ));
      await tester.pumpAndSettle();
    }

    String preview(WidgetTester tester) => tester
        .widget<Text>(find.byKey(const ValueKey('exercise_preview_title')))
        .data!;

    testWidgets('opens on the first starter scale, and follows the choices',
        (tester) async {
      await pump(tester, InstrumentSet.violin);
      expect(preview(tester), 'D major scale, 1 octave');

      await tester.tap(find.byKey(const ValueKey('exercise_tonic_G')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('exercise_octaves_2')));
      await tester.pumpAndSettle();
      expect(preview(tester), 'G major scale, 2 octaves');

      // To minor keeps the signature: G major's relative, E minor.
      await tester.tap(find.byKey(const ValueKey('exercise_mode_minor')));
      await tester.pumpAndSettle();
      expect(preview(tester), startsWith('E minor scale'));

      await tester.tap(find.byKey(const ValueKey('exercise_form_harmonic')));
      await tester.pumpAndSettle();
      expect(preview(tester), startsWith('E harmonic minor scale'));

      await tester.scrollUntilVisible(
          find.byKey(const ValueKey('exercise_rhythm_runPony')), 100,
          scrollable: find.descendant(
              of: find.byKey(const ValueKey('exercise_builder_list')),
              matching: find.byType(Scrollable)));
      await tester.tap(find.byKey(const ValueKey('exercise_rhythm_runPony')));
      await tester.pumpAndSettle();
      expect(preview(tester), endsWith(': Run po-ny, run po-ny'));
      // The fiddle's rhythms are there, the mandolin's strums aren't.
      expect(find.byKey(const ValueKey('exercise_rhythm_shuffle')), findsOneWidget);
      expect(find.byKey(const ValueKey('exercise_rhythm_islandStrum')), findsNothing);
    });

    testWidgets('one note offers the open strings', (tester) async {
      await pump(tester, InstrumentSet.mandolin);
      await tester.tap(find.byKey(const ValueKey('exercise_kind_oneNote')));
      await tester.pumpAndSettle();
      expect(find.text('Open G'), findsOneWidget);
      expect(find.text('Open E'), findsOneWidget);
      expect(preview(tester), startsWith('Open A: '));
    });

    testWidgets('two octaves are off where they don’t fit',
        (tester) async {
      await pump(tester, InstrumentSet.violin);
      // Two octaves of E would need E6; one octave fits, so E stays on.
      await tester.tap(find.byKey(const ValueKey('exercise_tonic_E')));
      await tester.pumpAndSettle();
      final two = find.byKey(const ValueKey('exercise_octaves_2'));
      expect(two, findsOneWidget);
      await tester.tap(two);
      await tester.pumpAndSettle();
      expect(preview(tester), 'E major scale, 1 octave');
    });
  });
}
