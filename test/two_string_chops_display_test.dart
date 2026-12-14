// The chord bars' chops: the run model, the bar's text, the narrow-bar rule,
// the preference and its drawer switch (docs/two-string-chops-plan.md).
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:score_view/score_view.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:violin_practice_companion/models/chord_palette.dart';
import 'package:violin_practice_companion/models/piece.dart';
import 'package:violin_practice_companion/ui/piece_menu/menu_items.dart';
import 'package:violin_practice_companion/services/instrument_setting.dart';
import 'package:violin_practice_companion/services/piece_display_prefs.dart';
import 'package:violin_practice_companion/services/providers.dart';
import 'package:violin_practice_companion/services/two_string_chop.dart';
import 'package:violin_practice_companion/widgets/chord_swatch.dart';

/// A rest, so the key's mode is the signature's (no melody to guess from).
NoteEvent _rest({String? chord}) => NoteEvent(
      pitch: 'R',
      midiNumber: 0,
      octave: 4,
      noteValue: NoteValue.whole,
      dotted: false,
      isRest: true,
      chordSymbol: chord,
    );

ParsedPiece _progression(int fifths, List<String> chords) => ParsedPiece(
      keySignature: '',
      keyFifths: fifths,
      keyMode: KeyMode.major,
      measures: [
        for (var i = 0; i < chords.length; i++)
          Measure(number: i + 1, notes: [_rest(chord: chords[i])]),
      ],
    );

List<ChordRunRegion> _runs(ParsedPiece p, {bool withChops = true}) =>
    chordRunRegions(
        EngravedMeasureMap.identity([for (final m in p.measures) m.number]), p,
        withChops: withChops);

Piece _piece(String id) =>
    Piece(id: id, title: id, musicXmlFilePath: '/x/$id.musicxml', sections: const []);

void main() {
  group('chordRunRegions', () {
    final piece = _progression(1, ['G', 'Em7', 'N.C.']);

    test('withChops false: no chop, the name kept beside the label', () {
      final runs = _runs(piece, withChops: false);
      expect(runs.map((r) => r.chop), everyElement(isNull));
      expect(runs.map((r) => r.label), ['G (I)', 'Em7 (vi7)', 'N.C.']);
      expect(runs.map((r) => r.name), ['G', 'Em7', 'N.C.']);
      expect(runs.map(chordRunText), ['G (I)', 'Em7 (vi7)', 'N.C.']);
    });

    test('withChops true: a chop wherever the chord parses', () {
      final runs = _runs(piece);
      expect(runs.map(chordRunText),
          ['G (I) [G5+2]', 'Em7 (vi7) [E2+2]', 'N.C.']);
      expect(runs.last.chop, isNull);
      expect(chordRunText(runs.first, showRootName: false), 'G (I) [5+2]');
    });
  });

  test('chord names show proper flats and sharps', () {
    expect(chordDisplayName('Bb7'), 'B♭7');
    expect(chordDisplayName('F#m'), 'F♯m');
    expect(chordDisplayName('Bm7b5'), 'Bm7♭5');
    expect(chordDisplayName('C/Bb'), 'C/B♭');
    final runs = _runs(_progression(2, ['D', 'F#m', 'Bb']), withChops: false);
    expect(runs.map((r) => r.label), ['D (I)', 'F♯m (iii)', 'B♭ (♭VI)']);
    expect(runs.map((r) => r.name), ['D', 'F♯m', 'B♭']);
  });

  // The plan's worked examples: I IV V I in four keys, style B.
  test('worked examples, as the bars read', () {
    const table = {
      1: ['G (I) [G5+2]', 'C (IV) [−3 C5]', 'D (V) [−3 D7]', 'G (I) [G5+2]'],
      2: ['D (I) [−3 D7]', 'G (IV) [G5+2]', 'A (V) [A7+2]', 'D (I) [−3 D7]'],
      3: ['A (I) [A7+2]', 'D (IV) [−3 D7]', 'E (V) [E2+2]', 'A (I) [A7+2]'],
      -1: ['F (I) [F3+2]', 'B♭ (IV) [B♭3+0]', 'C (V) [−3 C5]', 'F (I) [F3+2]'],
    };
    const chords = {
      1: ['G', 'C', 'D', 'G'],
      2: ['D', 'G', 'A', 'D'],
      3: ['A', 'D', 'E', 'A'],
      -1: ['F', 'Bb', 'C', 'F'],
    };
    for (final e in table.entries) {
      expect(_runs(_progression(e.key, chords[e.key]!)).map(chordRunText),
          e.value,
          reason: 'fifths ${e.key}');
    }
  });

  group('chordBarFit: a narrow bar drops the bracket, then the degree', () {
    ChordBarFit fit(double width, {double? bracket = 40}) => chordBarFit(
        width: width,
        height: 24,
        labelWidth: 40,
        nameWidth: 12,
        bracketWidth: bracket);
    final inset = 2 * 24 * chordLabelInsetFraction;
    final gap = 24 * chopBracketGapFraction;

    test('in order', () {
      expect(fit(inset + 40 + gap + 40), ChordBarFit.labelAndChop);
      expect(fit(inset + 40 + gap + 39), ChordBarFit.label);
      expect(fit(inset + 40), ChordBarFit.label);
      expect(fit(inset + 39), ChordBarFit.name);
      expect(fit(inset + 11), ChordBarFit.none);
    });

    test('without a chop it is the label rule as before', () {
      expect(fit(1000, bracket: null), ChordBarFit.label);
    });

    test('the bracket is wider with the root name (style B) than without', () {
      final chop = chopForName('G');
      expect(chopBracketWidth(24, chop, showRootName: true),
          greaterThan(chopBracketWidth(24, chop, showRootName: false)));
    });
  });

  group('the preference', () {
    Future<ProviderContainer> container(InstrumentSet set) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final c = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        instrumentFeaturesProvider.overrideWithValue(InstrumentFeatures.of(set)),
      ]);
      addTearDown(c.dispose);
      c.read(selectedPieceProvider.notifier).state = _piece('a');
      return c;
    }

    test('off by default; on only with chords, on the mandolin', () async {
      final c = await container(InstrumentSet.mandolin);
      expect(c.read(twoStringChopsProvider), isFalse);
      c.read(twoStringChopsPrefProvider.notifier).state = true;
      expect(c.read(twoStringChopsProvider), isTrue);
      c.read(showChordsPrefProvider.notifier).state = false;
      expect(c.read(twoStringChopsProvider), isFalse);
      // The saved choice outlasts the chords being off.
      expect(c.read(twoStringChopsPrefProvider), isTrue);
    });

    test('never on the violin, whatever is saved', () async {
      final c = await container(InstrumentSet.fiddle);
      c.read(twoStringChopsPrefProvider.notifier).state = true;
      expect(c.read(twoStringChopsProvider), isFalse);
    });

    test('only the mandolin offers it', () {
      for (final set in InstrumentSet.values) {
        expect(InstrumentFeatures.of(set).twoStringChops,
            set == InstrumentSet.mandolin,
            reason: '$set');
      }
    });

    test('a toggle reaches no xml or engrave provider', () async {
      final c = await container(InstrumentSet.mandolin);
      final rebuilt = <String>[];
      final watched = {
        'staffXml': staffXmlProvider,
        'staffFingeringXml': staffFingeringXmlProvider,
        'tabScore': tabScoreProvider,
        'parsedPiece': parsedPieceProvider,
        'pieceViewXml': pieceViewXmlProvider,
      };
      for (final e in watched.entries) {
        c.listen(e.value, (_, _) => rebuilt.add(e.key), fireImmediately: false);
      }
      await Future<void>.delayed(Duration.zero);
      await pumpEventQueue();
      rebuilt.clear();
      c.read(twoStringChopsPrefProvider.notifier).state = true;
      c.read(twoStringChopsPrefProvider.notifier).state = false;
      await pumpEventQueue();
      expect(rebuilt, isEmpty);
    });
  });

  group('the menu switches', () {
    Future<ProviderContainer> pump(WidgetTester tester, InstrumentSet set) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      late ProviderContainer c;
      await tester.pumpWidget(ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          instrumentFeaturesProvider
              .overrideWithValue(InstrumentFeatures.of(set)),
        ],
        child: Builder(builder: (context) {
          c = ProviderScope.containerOf(context);
          return const MaterialApp(
              home: Scaffold(
                  body: Column(
                      children: [ChordSymbolSwitch(), TwoStringChopsSwitch()])));
        }),
      ));
      c.read(selectedPieceProvider.notifier).state = _piece('a');
      await tester.pump();
      return c;
    }

    final tile = find.byKey(const ValueKey('two_string_chops_tile'));

    testWidgets('mandolin: under Chord symbols, and it switches', (tester) async {
      final c = await pump(tester, InstrumentSet.mandolin);
      expect(tile, findsOneWidget);
      expect(tester.getTopLeft(tile).dy,
          greaterThan(tester.getTopLeft(find.text('Chord symbols')).dy));
      await tester.tap(tile);
      await tester.pump();
      expect(c.read(twoStringChopsProvider), isTrue);
    });

    testWidgets('greyed out while chord symbols are off', (tester) async {
      final c = await pump(tester, InstrumentSet.mandolin);
      c.read(showChordsPrefProvider.notifier).state = false;
      await tester.pump();
      expect(tester.widget<SwitchListTile>(tile).onChanged, isNull);
    });

    // The menu shows the chops switch only where the instrument has them
    // (`'chops'` in ui/piece_menu/menu_items.dart).
    test('not offered on the violin', () {
      expect(InstrumentFeatures.of(InstrumentSet.fiddle).twoStringChops,
          isFalse);
      expect(InstrumentFeatures.of(InstrumentSet.mandolin).twoStringChops,
          isTrue);
    });
  });
}

TwoStringChop chopForName(String name) => chopFor(ChordSymbol.parse(name)!)!;
