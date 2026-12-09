import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:violin_practice_companion/services/chord_melody_providers.dart';
import 'package:violin_practice_companion/services/instrument_setting.dart';
import 'package:violin_practice_companion/services/midi_generator.dart';
import 'package:violin_practice_companion/services/piece_display_prefs.dart';
import 'package:violin_practice_companion/services/providers.dart';
import 'package:violin_practice_companion/widgets/chord_diagram.dart';
import 'package:violin_practice_companion/widgets/chord_melody_panel.dart';
import 'package:violin_practice_companion/widgets/recorder_fingering_panel.dart';

String _n(String step, int octave, {int alter = 0, String type = 'quarter', int d = 1}) =>
    '<note><pitch><step>$step</step>${alter == 0 ? '' : '<alter>$alter</alter>'}'
    '<octave>$octave</octave></pitch><duration>$d</duration><type>$type</type></note>';

// Lightly Row's first two bars, up an octave in D, with D and A7.
final _parsed = MusicXmlParser().parse('<?xml version="1.0"?>'
    '<score-partwise version="3.1"><part-list><score-part id="P1"><part-name>M</part-name>'
    '</score-part></part-list><part id="P1">'
    '<measure number="1"><attributes><divisions>1</divisions><key><fifths>2</fifths></key>'
    '<time><beats>4</beats><beat-type>4</beat-type></time><clef><sign>G</sign><line>2</line></clef></attributes>'
    '<harmony><root><root-step>D</root-step></root><kind>major</kind></harmony>'
    '${_n('A', 5)}${_n('F', 5, alter: 1)}${_n('F', 5, alter: 1, type: 'half', d: 2)}</measure>'
    '<measure number="2">'
    '<harmony><root><root-step>A</root-step></root><kind text="7">dominant</kind></harmony>'
    '${_n('G', 5)}${_n('E', 5)}${_n('E', 5, type: 'half', d: 2)}</measure>'
    '</part></score-partwise>');

Future<ProviderContainer> _pump(WidgetTester tester,
    {Size size = const Size(874, 402),
    InstrumentSet set = InstrumentSet.mandolin,
    TargetPlatform platform = TargetPlatform.iOS}) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(ProviderScope(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      instrumentFeaturesProvider.overrideWithValue(InstrumentFeatures.of(set)),
      parsedPieceProvider.overrideWith((ref) async => _parsed),
    ],
    child: MaterialApp(
      theme: ThemeData(platform: platform),
      home: Scaffold(
        body: FingeringPanelSlot(
          highlight: ValueNotifier<HighlightEvent?>(null),
          events: () => const [],
          child: const Placeholder(key: ValueKey('score')),
        ),
      ),
    ),
  ));
  await tester.pump();
  return ProviderScope.containerOf(tester.element(find.byKey(const ValueKey('score'))));
}

String _text(WidgetTester tester, String key) {
  final w = tester.widget(find.byKey(ValueKey(key)));
  return w is Text ? (w.data ?? w.textSpan!.toPlainText()) : '';
}

void main() {
  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    testWidgets('landscape mandolin ($platform): the chord panel on the right',
        (tester) async {
      await _pump(tester, platform: platform);
      final panel = find.byKey(const ValueKey('chord_melody_panel'));
      expect(panel, findsOneWidget);
      expect(tester.getTopLeft(panel).dx,
          greaterThan(tester.getTopRight(find.byKey(const ValueKey('score'))).dx - 1));
      expect(_text(tester, 'chord_melody_note'), 'A');
      // Bar 1's long note (the half note on beat 3) is its chord spot.
      expect(find.byKey(const ValueKey('chord_melody_option')), findsOneWidget);
      expect(find.text('SUGGESTED · EASIEST'), findsOneWidget);
      // The footer's pill: name first, in the degree's colour.
      expect(tester.widget<ChordNamePill>(find.byKey(const ValueKey('chord_melody_chord'))).chord, 'D');
      expect(find.text('D (I)'), findsWidgets);
      expect(find.byKey(const ValueKey('chord_melody_next')), findsOneWidget);
      expect(find.textContaining('Next chord · bar 1'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets("the bar's notes as chips: a tap goes to that note", (tester) async {
    final c = await _pump(tester);
    expect(find.byKey(const ValueKey('chord_melody_chips')), findsOneWidget);
    expect(find.text('F♯▲'), findsOneWidget, reason: 'the long note is marked');
    await tester.tap(find.byKey(const ValueKey('chord_melody_chip_1_2')));
    await tester.pump();
    expect(c.read(fingeringFocusProvider), (measure: 1, note: 2));
    expect(_text(tester, 'chord_melody_note'), 'F♯');
    expect(find.byKey(const ValueKey('chord_melody_spot')), findsOneWidget);
  });

  testWidgets('a tap on another bar moves the panel to that bar', (tester) async {
    final c = await _pump(tester);
    expect(_text(tester, 'chord_melody_note'), 'A');
    // As the staff's tap does: the bar selected, and the note tapped.
    c.read(measureSelectionProvider.notifier).state =
        MeasureSelection.afterTap(null, 2);
    c.read(fingeringFocusProvider.notifier).state = (measure: 2, note: 0);
    await tester.pump();
    expect(_text(tester, 'chord_melody_note'), 'G');
    expect(find.text('BAR 2'), findsOneWidget);
    expect(tester.widget<ChordNamePill>(find.byKey(const ValueKey('chord_melody_chord'))).chord,
        'A7');
  });

  testWidgets('the badge makes a note a chord spot, alongside the others, and back',
      (tester) async {
    final c = await _pump(tester);
    await tester.tap(find.byKey(const ValueKey('chord_melody_option')));
    await tester.pump();
    expect(c.read(chordMelodySpotPrefProvider), {chordMelodyPrefKey(1, 0): true});
    expect(c.read(chordMelodySpotsProvider), containsAll([(1, 0), (1, 2)]));
    expect(find.text('A▲'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('chord_melody_spot')));
    await tester.pump();
    expect(c.read(chordMelodySpotPrefProvider), isEmpty,
        reason: 'back to the default is no choice at all');

    // Taking the long note's spot away is a choice too.
    c.read(fingeringFocusProvider.notifier).state = (measure: 1, note: 2);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('chord_melody_spot')));
    await tester.pump();
    expect(c.read(chordMelodySpotPrefProvider), {chordMelodyPrefKey(1, 2): false});
    expect(c.read(chordMelodySpotsProvider), isNot(contains((1, 2))));
  });

  testWidgets('picking another shape keeps it for that note, and back again',
      (tester) async {
    final c = await _pump(tester);
    final choices = c.read(chordMelodyChoicesProvider((1, 0))).voicings;
    expect(choices.length, greaterThan(1));
    final other = choices[1];
    await tester.tap(find.byKey(ValueKey('chord_melody_alt_${other.key}')));
    await tester.pump();
    expect(c.read(chordMelodyPrefProvider), {chordMelodyPrefKey(1, 0): other.key});
    expect(find.text('YOUR PICK'), findsOneWidget);

    await tester.tap(find.byKey(ValueKey('chord_melody_alt_${choices.first.key}')));
    await tester.pump();
    expect(c.read(chordMelodyPrefProvider), isEmpty);
    expect(find.text('SUGGESTED · EASIEST'), findsOneWidget);
  });

  testWidgets('the other shapes hide and show, and the next chord stays',
      (tester) async {
    final c = await _pump(tester);
    final alts = find.byWidgetPredicate((w) =>
        w.key is ValueKey<String> &&
        (w.key! as ValueKey<String>).value.startsWith('chord_melody_alt_'));
    expect(alts, findsWidgets);
    await tester.tap(find.byKey(const ValueKey('chord_melody_toggle')));
    await tester.pump();
    expect(alts, findsNothing);
    expect(c.read(chordMelodyShowOthersProvider), isFalse);
    expect(find.byKey(const ValueKey('chord_melody_next')), findsOneWidget);
    // Main shape + next chord's thumbnail.
    expect(find.byType(ChordDiagram), findsNWidgets(2));
  });

  testWidgets('portrait mandolin, and landscape violin: no panel', (tester) async {
    await _pump(tester, size: const Size(402, 874));
    expect(find.byKey(const ValueKey('chord_melody_panel')), findsNothing);
    await _pump(tester, set: InstrumentSet.violin);
    expect(find.byKey(const ValueKey('chord_melody_panel')), findsNothing);
  });
}
