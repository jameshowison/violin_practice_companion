import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:violin_practice_companion/models/alignment_hints.dart';
import 'package:violin_practice_companion/models/piece.dart';
import 'package:violin_practice_companion/models/piece_media.dart';
import 'package:violin_practice_companion/screens/agent_alignment_screen.dart';

NoteEvent _whole() => const NoteEvent(
      pitch: 'A4',
      midiNumber: 69,
      octave: 4,
      noteValue: NoteValue.whole,
      dotted: false,
      isRest: false,
    );

void main() {
  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    testWidgets('${platform.name}: the sound answers go into the words sent',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(750, 1334); // iPhone SE, 2x
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      final parsed = ParsedPiece(
        keySignature: 'C',
        keyFifths: 0,
        keyMode: KeyMode.major,
        beatsPerMeasure: 4,
        measures: [
          for (var b = 1; b <= 4; b++)
            Measure(number: b, notes: [_whole()], repeatEnd: b == 4),
        ],
      );
      AlignmentHints? told;
      await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
          theme: ThemeData(platform: platform),
          home: AgentAlignmentScreen(
            piece: const Piece(
                id: 'p',
                title: 'Galopede',
                musicXmlFilePath: 'p.musicxml',
                sections: []),
            parsed: parsed,
            media: const PieceMedia(
              id: 'm',
              label: 'Teacher',
              kind: MediaKind.imported,
              alignmentKey: 'm',
              contentStartSeconds: 1.2,
            ),
            repeats: ParsedPiece.repeatsOf(parsed.measures),
            plan: PlayingPlan.asWritten,
            hints: AlignmentHints.none,
            onHintsChanged: (h) => told = h,
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Cut to the tune you trimmed'), findsOneWidget);
      // No alignment stored: its row isn't offered.
      expect(find.byKey(const Key('agent_send_alignment')), findsNothing);

      final chip = find.byKey(const Key('sound_players_The tune with piano'));
      await tester.ensureVisible(chip);
      await tester.tap(chip);
      await tester.pump();
      expect(told!.sound, {'players': 'The tune with piano'});
      await tester.ensureVisible(find.byKey(const Key('agent_words')));
      expect(
          tester.widget<Text>(find.byKey(const Key('agent_words'))).data,
          '- It plays the score as written (Bars 1–4 twice).\n'
          "- Who's playing? The tune with piano");
      expect(tester.takeException(), isNull);
    });
  }
}
