// "Ties or slurs?": slurs that look like ties are asked about, never changed
// silently, and the answer is written into the score.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:violin_practice_companion/models/piece.dart';
import 'package:violin_practice_companion/services/piece_display_prefs.dart';
import 'package:violin_practice_companion/services/piece_repository.dart';
import 'package:violin_practice_companion/services/providers.dart';
import 'package:violin_practice_companion/widgets/slur_tie_prompt.dart';

const _slurred = '<?xml version="1.0"?><score-partwise><part-list>'
    '<score-part id="P1"><part-name>V</part-name></score-part></part-list>'
    '<part id="P1"><measure number="1"><attributes><divisions>2</divisions>'
    '</attributes>'
    '<note><pitch><step>A</step><octave>4</octave></pitch><duration>2</duration>'
    '<type>quarter</type><notations><slur type="start"/></notations></note>'
    '<note><pitch><step>A</step><octave>4</octave></pitch><duration>2</duration>'
    '<type>quarter</type><notations><slur type="stop"/></notations></note>'
    '</measure></part></score-partwise>';

/// Holds one score in memory; records what was written.
class _Repo extends PieceRepository {
  _Repo(this.xml);
  String xml;
  int writes = 0;

  @override
  Future<String> loadMusicXml(Piece piece) async => xml;

  @override
  Future<Piece> writeEditedMusicXml(Piece piece, String newMusicXml) async {
    writes++;
    xml = newMusicXml;
    return piece;
  }
}

class _Host extends ConsumerWidget {
  const _Host(this.id);
  final String id;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Scaffold(
        body: Center(
          child: ElevatedButton(
            key: const ValueKey('ask'),
            onPressed: () async => maybeAskSlursOrTies(context, ref,
                await ref.read(pieceRepositoryProvider).loadMusicXml(
                    ref.read(selectedPieceProvider)!)),
            child: Text(id),
          ),
        ),
      );
}

Future<_Repo> _pump(WidgetTester tester, String id, String xml) async {
  SharedPreferences.setMockInitialValues({});
  final sp = await SharedPreferences.getInstance();
  final repo = _Repo(xml);
  final piece = Piece(
      id: id, title: id, musicXmlFilePath: '/tmp/$id.xml', sections: const []);
  await tester.pumpWidget(ProviderScope(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(sp),
      pieceRepositoryProvider.overrideWithValue(repo),
      piecesProvider.overrideWith((ref) async => [piece]),
      selectedPieceProvider.overrideWith((ref) => piece),
    ],
    child: MaterialApp(home: _Host(id)),
  ));
  return repo;
}

void main() {
  testWidgets('"Make it a tie" writes the tie', (tester) async {
    final repo = await _pump(tester, 'a', _slurred);
    await tester.tap(find.byKey(const ValueKey('ask')));
    await tester.pumpAndSettle();
    expect(find.text('Ties or slurs?'), findsOneWidget);
    expect(find.text('Make it a tie'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('slur_tie_convert_button')));
    await tester.pumpAndSettle();
    expect(repo.writes, 1);
    expect(repo.xml, contains('<tie type="start"/>'));
    expect(MusicXmlNormalizer.slurTieCount(repo.xml), 0);
  });

  testWidgets('"Keep slurs" marks the score, which is not asked again',
      (tester) async {
    final repo = await _pump(tester, 'b', _slurred);
    await tester.tap(find.byKey(const ValueKey('ask')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('slur_tie_keep_button')));
    await tester.pumpAndSettle();
    expect(repo.writes, 1);
    expect(repo.xml, contains('<slur type="start"/>'));
    expect(repo.xml, isNot(contains('<tie ')));
    expect(MusicXmlNormalizer.slursKept(repo.xml), isTrue);
  });

  testWidgets('an exercise, already marked, is never asked', (tester) async {
    final xml = ExerciseGenerator.generate(
        const ExerciseRecipe(
            kind: ExerciseKind.oneNote, note: 69, rhythm: 'shuffle',
            instrument: 'violin'),
        const ExerciseInstrument(
            id: 'violin', clefSign: 'G', clefLine: 2,
            lowestMidi: 55, highestMidi: 83, marks: MarkStyle.bow));
    final repo = await _pump(tester, 'c', PieceRepository.repair(xml));
    await tester.tap(find.byKey(const ValueKey('ask')));
    await tester.pumpAndSettle();
    expect(find.text('Ties or slurs?'), findsNothing);
    expect(repo.writes, 0);
    // And the repairs every saved piece goes through keep its slurs.
    expect(repo.xml, contains('<slur type="start"'));
    expect(repo.xml, isNot(contains('<tie ')));
  });
}
