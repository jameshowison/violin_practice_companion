import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:violin_practice_companion/models/piece.dart';
import 'package:violin_practice_companion/services/musicxml_import.dart';
import 'package:violin_practice_companion/services/piece_repository.dart';
import 'package:violin_practice_companion/services/piece_storage_io.dart';

/// A file sent to a chat app carries the piece's id (PieceIdTag), so the
/// agent's edit comes back as an update to that piece, not a copy.
void main() {
  late Directory root;
  late PieceRepository repo;
  late Piece piece;
  late String stored;
  const sections = [Section(label: 'A', startMeasure: 1), Section(label: 'B', startMeasure: 5)];

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    root = await Directory.systemTemp.createTemp('musicxml_import');
    repo = PieceRepository(storage: PieceStorage(root: root));
    final storage = PieceStorage(root: root);
    final xml = File('assets/library/lightly_row/score.musicxml').readAsStringSync();
    await storage.saveScannedPieceAs('tune_1', 'My Lightly Row', PieceRepository.repair(xml));
    await repo.saveSections('tune_1', sections);
    piece = (await storage.loadScannedPieces()).single.copyWith(sections: sections);
    stored = await repo.loadMusicXml(piece);
  });

  tearDown(() => root.delete(recursive: true));

  Uint8List sentOut(String xml) => Uint8List.fromList(utf8.encode(PieceIdTag.write(xml, 'tune_1')));

  /// The stored score with a chord added to bar 1, as an agent might.
  String edited() => ChordXmlInjector.setChords(stored, {(1, 0): 'C'});

  Future<MusicXmlImportResult?> import(Uint8List bytes, MusicXmlUpdateChoice? choice,
          {void Function()? asked}) =>
      importMusicXml(repo, bytes, pieces: [piece], onUpdate: (p) async {
        expect(p.id, 'tune_1');
        asked?.call();
        return choice;
      });

  test('update replaces the music in place, keeps title and sections, and undoes', () async {
    final result = await import(sentOut(edited()), MusicXmlUpdateChoice.update);
    expect(result!.action, MusicXmlImportAction.updated);
    expect(result.piece.id, 'tune_1');
    expect(result.piece.title, 'My Lightly Row');
    expect(result.piece.sections, sections);
    final now = await repo.loadMusicXml(piece);
    expect(now, contains('<harmony'));
    expect(now, isNot(contains('stringlings-piece-id')));
    expect(await PieceStorage(root: root).loadScannedPieces(), hasLength(1));

    await result.undo!.restore(repo);
    expect(await repo.loadMusicXml(piece), stored);
  });

  test('add as new makes a second piece and leaves the first alone', () async {
    final result = await import(sentOut(edited()), MusicXmlUpdateChoice.addAsNew);
    expect(result!.action, MusicXmlImportAction.added);
    expect(result.piece.id, isNot('tune_1'));
    expect(await repo.loadMusicXml(piece), stored);
  });

  test('cancel does nothing', () async {
    expect(await import(sentOut(edited()), null), isNull);
    expect(await PieceStorage(root: root).loadScannedPieces(), hasLength(1));
  });

  test('the same music comes back unchanged, without asking', () async {
    var asked = 0;
    final result = await import(sentOut(stored), MusicXmlUpdateChoice.update, asked: () => asked++);
    expect(result!.action, MusicXmlImportAction.unchanged);
    expect(asked, 0);
  });

  test('an id the library lacks, or no id, is a new piece', () async {
    var asked = 0;
    final other = Uint8List.fromList(utf8.encode(PieceIdTag.write(edited(), 'gone')));
    expect((await import(other, MusicXmlUpdateChoice.update, asked: () => asked++))!.action,
        MusicXmlImportAction.added);
    final plain = Uint8List.fromList(utf8.encode(edited()));
    expect((await import(plain, MusicXmlUpdateChoice.update, asked: () => asked++))!.action,
        MusicXmlImportAction.added);
    expect(asked, 0);
  });

  test('sections whose bars are gone are found again', () async {
    // Down to four bars: B started on bar 5.
    var shorter = stored;
    while (MusicXmlParser().parse(shorter).measures.length > 4) {
      shorter = MeasureXmlEditor.deleteMeasure(
          shorter, MusicXmlParser().parse(shorter).measures.last.number);
    }
    final result = await import(sentOut(shorter), MusicXmlUpdateChoice.update);
    expect(result!.piece.sections.map((s) => s.startMeasure), isNot(contains(5)));
  });
}
