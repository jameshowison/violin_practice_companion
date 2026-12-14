// The piece screen's settings menu (plan.md §11): the phone's ⋮ with a row
// per section, the tablet's icon bar, a section's panel with Advanced
// folded, and the settings that moved into it.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:violin_practice_companion/models/display_mode.dart';
import 'package:violin_practice_companion/models/piece.dart';
import 'package:violin_practice_companion/models/piece_media.dart';
import 'package:violin_practice_companion/models/violin_string_palette.dart';
import 'package:violin_practice_companion/services/instrument_setting.dart';
import 'package:violin_practice_companion/services/piece_display_prefs.dart';
import 'package:violin_practice_companion/services/piece_list_providers.dart';
import 'package:violin_practice_companion/services/piece_repository.dart';
import 'package:violin_practice_companion/services/players.dart';
import 'package:violin_practice_companion/services/practice_mode.dart';
import 'package:violin_practice_companion/services/providers.dart';
import 'package:violin_practice_companion/ui/piece_menu/piece_menu.dart';
import 'package:score_view/score_view.dart';
import 'package:musicxml_tools/musicxml_tools.dart' show Section;
import 'package:violin_practice_companion/services/abc_source_store.dart';

const _piece = Piece(
    id: 'ww', title: 'We Wish You', musicXmlAssetPath: 'a/ww.xml', sections: []);

class _Repo extends PieceRepository {
  final saved = <List<Section>>[];
  List<Section> detected = const [];

  @override
  bool isBundled(String id) => false;

  @override
  Future<void> saveSections(String id, List<Section> sections) async =>
      saved.add(sections);

  @override
  Future<List<Section>> redetectSections(Piece piece,
          {String? sourceXml}) async =>
      detected;
}

/// No ABC source: detection runs from the piece alone.
class _NoAbc implements AbcSourceStore {
  @override
  Future<String?> read(String pieceId) async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _sections = [
  Section(label: 'A', startMeasure: 1),
  Section(label: 'B', startMeasure: 9),
];

class _Host extends ConsumerWidget {
  const _Host({required this.tablet});

  final bool tablet;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Scaffold(
        appBar: AppBar(actions: [
          if (tablet)
            PieceSectionBar(host: context, hostRef: ref)
          else
            PieceMenuButton(host: context, hostRef: ref),
        ]),
        body: const SizedBox.expand(),
      );
}

void main() {
  Future<ProviderContainer> pump(WidgetTester tester,
      {bool tablet = false,
      DisplayMode mode = DisplayMode.staff,
      Map<String, Object> prefs = const {},
      _Repo? repo,
      Piece piece = _piece,
      bool pushed = false}) async {
    SharedPreferences.setMockInitialValues(prefs);
    final sp = await SharedPreferences.getInstance();
    final c = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(sp),
      pieceRepositoryProvider.overrideWithValue(repo ?? _Repo()),
      abcSourceStoreProvider.overrideWithValue(_NoAbc()),
      pieceMediaProvider
          .overrideWith((ref, id) async => const [PieceMedia.synthesized]),
      allPieceMetaProvider.overrideWith((ref) async => {}),
      scanOriginalCountProvider.overrideWith((ref, id) async => 0),
      resolvedCountInProvider.overrideWithValue(null),
      selectedExerciseProvider.overrideWithValue(null),
      pieceVerseCountProvider.overrideWithValue(0),
      sectionLayoutAvailableProvider.overrideWithValue(true),
      printedLayoutAvailableProvider.overrideWithValue(false),
      instrumentViewProvider.overrideWith((ref) async => null),
    ]);
    addTearDown(c.dispose);
    c.read(selectedPieceProvider.notifier).state = piece;
    c.read(displayModePrefProvider.notifier).state = mode;
    tester.view.physicalSize =
        tablet ? const Size(834, 1194) : const Size(375, 667);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: pushed
          // Over a list, as the piece screen is, so Back has a page to leave.
          ? MaterialApp(initialRoute: '/piece', routes: {
              '/': (_) => const Text('piece list'),
              '/piece': (_) => _Host(tablet: tablet),
            })
          : MaterialApp(home: _Host(tablet: tablet)),
    ));
    await tester.pumpAndSettle();
    return c;
  }

  Future<void> tapKey(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(ValueKey(key)));
    await tester.pumpAndSettle();
  }

  group('the phone ⋮ menu', () {
    testWidgets('a row per section, in order', (tester) async {
      await pump(tester);
      await tapKey(tester, 'piece_bar_menu');
      final names = ['Player', 'Layout', 'Fingerings', 'Play & practice',
          'Edit', 'Share'];
      final ys = [for (final n in names) tester.getTopLeft(find.text(n)).dy];
      expect(ys, [...ys]..sort());
    });

    testWidgets('a section opens up front, Advanced folded, and live',
        (tester) async {
      final c = await pump(tester);
      await tapKey(tester, 'piece_bar_menu');
      await tapKey(tester, 'bar_menu_size'); // Layout
      expect(find.text('Fit whole piece'), findsOneWidget);
      expect(find.text('Staff spacing'), findsNothing,
          reason: 'under Advanced, folded');

      await tester.tap(find.text('Large'));
      await tester.pumpAndSettle();
      expect(c.read(staffSizeProvider), StaffSize.large);
      // Non-modal, live: still open, so the next choice is one tap away.
      expect(find.text('Medium'), findsOneWidget);
      expect(tester.takeException(), isNull, reason: 'no overflow on an SE');
      final right =
          tester.getRect(find.byKey(const ValueKey('staff_size_fixed'))).right;
      expect(right, lessThanOrEqualTo(375 - 8));
      expect(
          tester
              .getRect(find.byKey(const ValueKey('piece_menu_panel_layout')))
              .right,
          lessThanOrEqualTo(375 - 8),
          reason: 'the panel keeps off the screen edge');

      await tapKey(tester, 'piece_menu_advanced');
      expect(find.text('Staff spacing'), findsOneWidget);
      // Violin: chord symbols are not offered (InstrumentFeatures.chords).
      expect(find.text('Chord symbols'), findsNothing);
    });

    testWidgets('back to the rows, and a tap outside closes it',
        (tester) async {
      await pump(tester);
      await tapKey(tester, 'piece_bar_menu');
      await tapKey(tester, 'piece_menu_play');
      expect(find.text('Count-in'), findsOneWidget);
      await tapKey(tester, 'piece_menu_back');
      expect(find.text('Count-in'), findsNothing);
      expect(find.text('Share'), findsOneWidget);

      await tester.tapAt(const Offset(40, 600));
      await tester.pumpAndSettle();
      expect(find.text('Share'), findsNothing);
    });

    testWidgets('Back closes the panel and stays on the piece',
        (tester) async {
      await pump(tester, pushed: true);
      await tapKey(tester, 'piece_bar_menu');
      await tapKey(tester, 'bar_menu_size');
      expect(find.byKey(const ValueKey('piece_menu_panel_layout')),
          findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('piece_menu_panel_layout')),
          findsNothing);
      expect(find.byKey(const ValueKey('piece_bar_menu')), findsOneWidget);
      // With the panel shut, Back leaves the piece as usual.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('piece list'), findsOneWidget);
    });

    testWidgets('a rotation closes the panel', (tester) async {
      await pump(tester);
      await tapKey(tester, 'piece_bar_menu');
      await tapKey(tester, 'bar_menu_size');
      tester.view.physicalSize = const Size(667, 375);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('piece_menu_panel_layout')),
          findsNothing);
    });

    testWidgets('the panel opens on the rows again', (tester) async {
      await pump(tester);
      await tapKey(tester, 'piece_bar_menu');
      await tapKey(tester, 'piece_menu_edit');
      await tapKey(tester, 'piece_bar_menu'); // closes
      await tapKey(tester, 'piece_bar_menu');
      expect(find.text('Fingerings'), findsOneWidget);
    });

    testWidgets('chord symbols are up front for a mandolin', (tester) async {
      await pump(tester,
          prefs: {instrumentSetKeyBase: InstrumentSet.mandolin.name});
      await tapKey(tester, 'piece_bar_menu');
      await tapKey(tester, 'bar_menu_size');
      expect(find.text('Chord symbols'), findsOneWidget);
    });
  });

  group('Fingerings', () {
    testWidgets('String colour: Letters and Numbers only, saved per piece',
        (tester) async {
      final c = await pump(tester, mode: DisplayMode.staffFingering);
      await tapKey(tester, 'piece_bar_menu');
      await tapKey(tester, 'piece_menu_fingerings');
      expect(find.text('Note names'), findsOneWidget,
          reason: 'note names moved here from Layout');
      expect(find.text('String labels'), findsNothing,
          reason: 'merged into String colour');

      await tapKey(tester, 'string_colour_letters');
      expect(c.read(stringColourStyleProvider), StringColourStyle.letters);
      await tapKey(tester, 'string_colour_numbersOnly');
      expect(c.read(stringColourStyleProvider), StringColourStyle.numbersOnly);
      final sp = c.read(sharedPreferencesProvider)!;
      expect(sp.getString('display.stringColour.ww'), 'numbersOnly');
    });

    testWidgets('not shown in the plain staff view', (tester) async {
      await pump(tester);
      await tapKey(tester, 'piece_bar_menu');
      await tapKey(tester, 'piece_menu_fingerings');
      expect(find.text('String colour'), findsNothing);
      expect(find.text('Note names'), findsNothing);
    });
  });

  testWidgets('Play & practice ▸ Advanced holds the practice fades',
      (tester) async {
    final c = await pump(tester);
    await tapKey(tester, 'piece_bar_menu');
    await tapKey(tester, 'piece_menu_play');
    expect(find.byKey(const ValueKey('practice_auto_fade')), findsNothing);
    await tapKey(tester, 'piece_menu_advanced');
    await tester.scrollUntilVisible(
        find.byKey(const ValueKey('practice_auto_fade')), 50,
        scrollable: find.byType(Scrollable).last);
    await tapKey(tester, 'practice_auto_fade');
    expect(c.read(practiceAutoFadeProvider), isTrue);
  });

  testWidgets("Player ▸ Advanced: the playing player's colour",
      (tester) async {
    final c = await pump(tester);
    c.read(playersProvider.notifier).add('Ada', colour: 1);
    c.read(currentPlayerIdProvider.notifier).state = 'p2';
    await tester.pumpAndSettle();
    await tapKey(tester, 'piece_bar_menu');
    await tapKey(tester, 'bar_menu_player');
    await tapKey(tester, 'piece_menu_advanced');
    await tapKey(tester, 'player_colour_3');
    expect(c.read(currentPlayerProvider)!.colour, 3);
    expect(c.read(playersProvider).first.colour, 0,
        reason: 'the others keep theirs');
  });

  group('Edit ▸ Sections', () {
    const sectioned = Piece(
        id: 'ww',
        title: 'We Wish You',
        musicXmlAssetPath: 'a/ww.xml',
        sections: _sections);

    Future<void> openSections(WidgetTester tester) async {
      await tapKey(tester, 'piece_bar_menu');
      await tapKey(tester, 'piece_menu_edit');
      await tapKey(tester, 'piece_menu_advanced');
      await tester.ensureVisible(find.byKey(const ValueKey('clear_sections')));
      await tester.pumpAndSettle();
    }

    testWidgets('Delete all asks in a sheet, with the menu closed; Cancel '
        'keeps them', (tester) async {
      final repo = _Repo();
      final c = await pump(tester, repo: repo, piece: sectioned);
      await openSections(tester);
      await tapKey(tester, 'clear_sections');
      expect(find.byKey(const ValueKey('sections_confirm_sheet')),
          findsOneWidget);
      expect(find.text('Delete all sections?'), findsOneWidget);
      expect(find.byKey(const ValueKey('piece_menu_panel_edit')), findsNothing,
          reason: 'the menu closes first');
      await tapKey(tester, 'sections_confirm_cancel');
      expect(repo.saved, isEmpty);
      expect(c.read(selectedPieceProvider)!.sections, _sections);
    });

    testWidgets('Delete all, confirmed', (tester) async {
      final repo = _Repo();
      final c = await pump(tester, repo: repo, piece: sectioned);
      await openSections(tester);
      await tapKey(tester, 'clear_sections');
      await tapKey(tester, 'clear_sections_confirm');
      expect(repo.saved, [isEmpty]);
      expect(c.read(selectedPieceProvider)!.sections, isEmpty);
      expect(find.text('Sections deleted.'), findsOneWidget);
    });

    testWidgets('Re-detect lists Now and Detected, and replaces on confirm',
        (tester) async {
      const found = [
        Section(label: 'A', startMeasure: 1),
        Section(label: 'B', startMeasure: 5, startNote: 2),
        Section(label: 'C', startMeasure: 13),
      ];
      final repo = _Repo()..detected = found;
      final c = await pump(tester, repo: repo, piece: sectioned);
      await openSections(tester);
      await tapKey(tester, 'redetect_sections');
      expect(find.text('Replace sections?'), findsOneWidget);
      expect(find.text('Now'), findsOneWidget);
      expect(find.text('Detected'), findsOneWidget);
      expect(find.textContaining('bar 5, note 3'), findsOneWidget);
      await tapKey(tester, 'redetect_sections_replace');
      expect(repo.saved, [found]);
      expect(c.read(selectedPieceProvider)!.sections, found);
      expect(find.text('Sections re-detected.'), findsOneWidget);
    });
  });

  group('the tablet bar', () {
    testWidgets('an icon per section, each opening its panel',
        (tester) async {
      await pump(tester, tablet: true);
      expect(find.byKey(const ValueKey('piece_bar_menu')), findsNothing);
      for (final k in [
        'player_badge',
        'staff_view_menu_button',
        'piece_section_fingerings',
        'piece_section_play',
        'piece_section_edit',
        'piece_section_share',
      ]) {
        expect(find.byKey(ValueKey(k)), findsOneWidget, reason: k);
      }
      await tapKey(tester, 'staff_view_menu_button');
      expect(find.text('Fit whole piece'), findsOneWidget);
      expect(find.byKey(const ValueKey('piece_menu_back')), findsNothing);
      // Another section's button swaps the panel.
      await tapKey(tester, 'piece_section_share');
      expect(find.text('Fit whole piece'), findsNothing);
      expect(find.text('Print or share PDF…'), findsOneWidget);
    });
  });
}
