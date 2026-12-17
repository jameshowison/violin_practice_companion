import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:violin_practice_companion/screens/lyrics_editor_screen.dart';
import 'package:violin_practice_companion/services/lyric_reader.dart';
import 'package:violin_practice_companion/services/piece_display_prefs.dart';

// Words here are public domain (Jane Taylor, 1806) or nonsense syllables.

/// [systems] printed lines of one bar of four quarter notes each.
String _xml(int systems) {
  final b = StringBuffer('<?xml version="1.0"?><score-partwise><part-list>'
      '<score-part id="P1"><part-name>V</part-name></score-part></part-list>'
      '<part id="P1">');
  for (var n = 1; n <= systems; n++) {
    b.write('<measure number="$n">');
    b.write(n == 1
        ? '<attributes><divisions>2</divisions><key><fifths>0</fifths></key>'
            '<time><beats>4</beats><beat-type>4</beat-type></time>'
            '<clef><sign>G</sign><line>2</line></clef></attributes>'
        : '<print new-system="yes"/>');
    for (var i = 0; i < 4; i++) {
      b.write('<note><pitch><step>C</step><octave>5</octave></pitch>'
          '<duration>2</duration><type>quarter</type></note>');
    }
    b.write('</measure>');
  }
  b.write('</part></score-partwise>');
  return b.toString();
}

void main() {
  group('LyricScanLayout', () {
    // A staff a tenth of the page tall, its lines from 0.2 to 0.3.
    const staff = ui.Rect.fromLTRB(0.05, 0.2, 0.95, 0.3);
    const next = ui.Rect.fromLTRB(0.05, 0.7, 0.95, 0.8);
    PageText at(String text, double top, {double left = 0.1, double right = 0.9}) =>
        PageText(text, ui.Rect.fromLTRB(left, top, right, top + 0.03));

    test('rows under a staff are verses, top down, words in x order', () {
      final rows = LyricScanLayout.rows(staff, next, [
        at('2. Up a - bove', 0.36),
        at('lit - tle star', 0.32, left: 0.5),
        at('Twin - kle twin - kle', 0.32, right: 0.45),
      ]);
      expect(rows, ['Twin-kle twin-kle lit-tle star', '2. Up a-bove']);
    });

    test('drops text on a staff, far below it, and chord names', () {
      final rows = LyricScanLayout.rows(staff, next, [
        at('o o o', 0.25), // noteheads read as letters
        at('G D7 G', 0.65), // over the next staff
        at('Twin - kle', 0.32),
        at('More words', 0.62), // beyond reach (3 staff heights)
      ]);
      expect(rows, ['Twin-kle']);
    });

    test('pieces of one line at slightly different heights are one row', () {
      final rows = LyricScanLayout.rows(staff, next, [
        PageText('Twin - kle', const ui.Rect.fromLTRB(0.1, 0.33, 0.3, 0.36)),
        PageText('twin - kle', const ui.Rect.fromLTRB(0.35, 0.34, 0.6, 0.37)),
        PageText('lit - tle', const ui.Rect.fromLTRB(0.65, 0.335, 0.9, 0.365)),
      ]);
      expect(rows, ['Twin-kle twin-kle lit-tle']);
    });

    test('a glyph hanging under the staff is not verse 1', () {
      final rows = LyricScanLayout.rows(staff, next, [
        at('o', 0.305, left: 0.4, right: 0.42),
        at('Twin - kle', 0.33),
      ]);
      expect(rows, ['Twin-kle']);
    });

    test('a row well below the stacked verses is not one', () {
      final rows = LyricScanLayout.rows(staff, null, [
        at('Twin - kle', 0.32),
        at('Up a - bove', 0.36),
        at('Then the trav - \'ller', 0.5), // a stanza after the music
      ]);
      expect(rows, ['Twin-kle', 'Up a-bove']);
    });

    test('the band reaches down to the next staff at most', () {
      final b = LyricScanLayout.band(staff, next);
      expect(b.top, staff.bottom);
      expect(b.bottom, 0.7);
      // With no staff below, reach and a line's height past it.
      expect(LyricScanLayout.band(staff, null).bottom, closeTo(0.75, 1e-9));
    });

    test('verses run one line per system, a gap an empty line', () {
      expect(
          LyricScanLayout.verses([
            ['twin-kle twin-kle', 'up a-bove'],
            ['lit-tle star'],
            ['how I won-der', 'like a dia-mond'],
          ]),
          ['twin-kle twin-kle\nlit-tle star\nhow I won-der',
              'up a-bove\n\nlike a dia-mond']);
    });

    test('a page with words under few of its systems has no lyrics', () {
      expect(
          LyricScanLayout.verses([
            ['Allegro moderato'],
            [],
            [],
          ]),
          isEmpty);
      expect(LyricScanLayout.verses([[], []]), isEmpty);
    });
  });

  group('LyricsEditorScreen line by line', () {
    Future<void> pump(WidgetTester tester, String xml, {String? text}) async {
      SharedPreferences.setMockInitialValues({});
      final sp = await SharedPreferences.getInstance();
      await tester.pumpWidget(ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(sp)],
        child: MaterialApp(
            home: LyricsEditorScreen(sourceXml: xml, initialText: text)),
      ));
      await tester.pumpAndSettle();
    }

    String status(WidgetTester tester) =>
        tester.widget<Text>(find.byKey(const ValueKey('lyrics_status'))).data!;

    String line(WidgetTester tester, int l) => tester
        .widget<Text>(find.byKey(ValueKey('lyrics_line_$l')))
        .textSpan!
        .toPlainText();

    testWidgets('a scan\'s text opens laid line by line, a short line marked',
        (tester) async {
      await pump(tester, _xml(2),
          text: 'Twin-kle twin-kle\nlit-tle star');
      expect(status(tester), contains('line by line'));
      expect(status(tester), contains('1 line looks short'));
      expect(line(tester, 0), 'Line 1');
      expect(line(tester, 1), 'Line 2 · 1 short');
      // Not yet in the score, so it can be saved.
      final save = tester.widget<TextButton>(find.byKey(const ValueKey('lyrics_save')));
      expect(save.onPressed, isNotNull);
    });

    testWidgets('joining the lines falls back to one stream', (tester) async {
      await pump(tester, _xml(2), text: 'la la la la\nla la la la');
      expect(status(tester), contains('line by line'));
      await tester.enterText(
          find.byKey(const ValueKey('lyrics_text')), 'la la la la la la la la');
      await tester.pump();
      expect(status(tester), isNot(contains('line by line')));
      expect(find.byKey(const ValueKey('lyrics_line_0')), findsNothing);
    });

    testWidgets('a verse in the score opens one line per system, unchanged',
        (tester) async {
      final xml = ScannedLyrics.writeInto(
              _xml(2), ['Twin-kle twin-\nkle lit-tle star'])
          .xml;
      await pump(tester, xml);
      final field =
          tester.widget<TextField>(find.byKey(const ValueKey('lyrics_text')));
      expect(field.controller!.text, 'Twin-kle twin-\nkle lit-tle star');
      final save = tester.widget<TextButton>(find.byKey(const ValueKey('lyrics_save')));
      expect(save.onPressed, isNull);
      expect(status(tester), contains('line by line'));
    });

    testWidgets('a scan\'s text already in the score opens clean',
        (tester) async {
      const text = 'Twin-kle twin-kle\nlit-tle star how I';
      final xml = ScannedLyrics.writeInto(_xml(2), [text]).xml;
      await pump(tester, xml, text: text);
      final save = tester.widget<TextButton>(find.byKey(const ValueKey('lyrics_save')));
      expect(save.onPressed, isNull);
    });

    testWidgets('a line that runs over is laid out, its extra words listed',
        (tester) async {
      await pump(tester, _xml(2), text: 'la la la la la la\nla la la');
      expect(status(tester), contains('line 1 runs over'));
      expect(line(tester, 0), 'Line 1 · 2 over');
      // Four placed on line 1, two left over, three placed on line 2.
      expect(find.byKey(const ValueKey('lyrics_left_over_4')), findsOneWidget);
      expect(find.byKey(const ValueKey('lyrics_left_over_5')), findsOneWidget);
      expect(find.byKey(const ValueKey('lyrics_left_over_6')), findsNothing);
      expect(find.text('la'), findsNWidgets(9));
      final save = tester.widget<TextButton>(find.byKey(const ValueKey('lyrics_save')));
      expect(save.onPressed, isNull);
    });

    testWidgets('typing shows Done, which puts the keyboard away',
        (tester) async {
      await pump(tester, _xml(2), text: 'la la la la\nla la la la');
      expect(find.byKey(const ValueKey('lyrics_done_typing')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('lyrics_text')));
      await tester.pump();
      expect(find.byKey(const ValueKey('lyrics_done_typing')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('lyrics_done_typing')));
      await tester.pump();
      expect(find.byKey(const ValueKey('lyrics_done_typing')), findsNothing);
    });
  });
}
