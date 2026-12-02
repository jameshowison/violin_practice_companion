import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:violin_practice_companion/services/piece_storage_io.dart';

/// A minimal score carrying its own `<work-title>`, which is how a title is
/// recovered when the index doesn't know it. Real imported pieces all carry one
/// (the ABC converter writes it).
String scoreXml(String title) => '''
<?xml version="1.0" encoding="UTF-8"?>
<score-partwise version="4.0">
  <work><work-title>$title</work-title></work>
  <part-list><score-part id="P1"><part-name>Violin</part-name></score-part></part-list>
  <part id="P1"><measure number="1"><note><rest/><duration>4</duration></note></measure></part>
</score-partwise>
''';

void main() {
  late Directory root;
  late PieceStorage storage;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('piece_storage_test');
    storage = PieceStorage(root: root);
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  Directory scannedDir() => Directory('${root.path}/scanned_pieces');
  File indexFile() => File('${scannedDir().path}/index.json');

  Future<void> writePiece(String id, String title) async {
    await scannedDir().create(recursive: true);
    await File('${scannedDir().path}/$id.musicxml').writeAsString(scoreXml(title));
  }

  /// The pre-fix index: a bare JSON array whose rows carry an ABSOLUTE path.
  Future<void> writeLegacyIndex(List<(String id, String title)> rows,
      {required String container}) async {
    await scannedDir().create(recursive: true);
    await indexFile().writeAsString(json.encode([
      for (final (id, title) in rows)
        {
          'id': id,
          'title': title,
          'musicXmlFilePath':
              '/var/mobile/Containers/Data/Application/$container/Documents/scanned_pieces/$id.musicxml',
        },
    ]));
  }

  group('the reinstall bug', () {
    test('a legacy index whose paths point at a DEAD container still loads every '
        'piece', () async {
      // Exactly the observed failure: index.json recorded absolute paths under
      // container UUIDs that no longer exist, while the files themselves sit in
      // the current container. Before the fix the list rendered but every piece
      // failed to open.
      await writePiece('old_joe_clark_1785451113047', 'Old Joe Clark');
      await writePiece('reel_1785452349623', 'A Reel');
      await writeLegacyIndex(
        [
          ('old_joe_clark_1785451113047', 'Old Joe Clark'),
          ('reel_1785452349623', 'A Reel'),
        ],
        container: 'E28A0002-B939-4612-8BF9-774F617B7A2F', // long gone
      );

      final pieces = await storage.loadScannedPieces();

      expect(pieces.map((p) => p.title), ['Old Joe Clark', 'A Reel']);
      // Every path is recomputed against the CURRENT root, so it resolves...
      for (final p in pieces) {
        expect(p.musicXmlFilePath, startsWith(root.path));
        expect(File(p.musicXmlFilePath!).existsSync(), isTrue);
        // ...and the content is actually readable, which is what used to throw.
        expect(await storage.readScannedMusicXml(p.musicXmlFilePath!),
            contains('<work-title>'));
      }
    });

    test('the legacy index is repaired in place, dropping the stale path', () async {
      await writePiece('tune_1', 'Tune One');
      await writeLegacyIndex([('tune_1', 'Tune One')], container: 'DEAD-BEEF');

      await storage.loadScannedPieces();

      final rewritten = json.decode(await indexFile().readAsString());
      expect(rewritten, isA<Map>());
      expect(rewritten['version'], 2);
      expect(rewritten['pieces'], [
        {'id': 'tune_1', 'title': 'Tune One'}
      ]);
      // The field that went stale is gone entirely.
      expect(await indexFile().readAsString(), isNot(contains('musicXmlFilePath')));
    });

    test('a stale absolute handle still reads, by falling back to the filename',
        () async {
      await writePiece('tune_1785451113047', 'Tune');
      const stale =
          '/var/mobile/Containers/Data/Application/GONE/Documents/scanned_pieces/tune_1785451113047.musicxml';
      expect(await storage.readScannedMusicXml(stale), contains('<work-title>'));
    });

    test('a handle that matches nothing anywhere still throws', () async {
      await expectLater(
        storage.readScannedMusicXml('/nope/missing.musicxml'),
        throwsA(isA<FileSystemException>()),
      );
    });
  });

  group('the directory is the source of truth', () {
    test('pieces are recovered with NO index at all, titled from the score',
        () async {
      await writePiece('lost_1785451113047', 'Recovered Tune');
      expect(indexFile().existsSync(), isFalse);

      final pieces = await storage.loadScannedPieces();

      expect(pieces, hasLength(1));
      expect(pieces.single.title, 'Recovered Tune');
      expect(indexFile().existsSync(), isTrue); // and the cache is rebuilt
    });

    test('an index row whose file is gone becomes no piece', () async {
      await writePiece('present_1', 'Present');
      await writeLegacyIndex(
        [('present_1', 'Present'), ('deleted_2', 'Deleted')],
        container: 'X',
      );

      final pieces = await storage.loadScannedPieces();

      expect(pieces.map((p) => p.id), ['present_1']);
      // The orphan row is pruned — the index was append-only before, with no
      // delete path anywhere in the app.
      expect(await indexFile().readAsString(), isNot(contains('deleted_2')));
    });

    test('a file the index has never heard of is picked up', () async {
      await writePiece('indexed_1', 'Indexed');
      await writePiece('stranger_2', 'Stranger');
      await writeLegacyIndex([('indexed_1', 'Indexed')], container: 'X');

      final pieces = await storage.loadScannedPieces();

      expect(pieces.map((p) => p.title), containsAll(['Indexed', 'Stranger']));
    });

    test('a corrupt index loses titles, not songs', () async {
      await writePiece('tune_1', 'From The Score');
      await scannedDir().create(recursive: true);
      await indexFile().writeAsString('{ this is not json');

      final pieces = await storage.loadScannedPieces();

      expect(pieces.single.title, 'From The Score');
    });

    test('an empty store is empty, and does not create an index', () async {
      expect(await storage.loadScannedPieces(), isEmpty);
      expect(indexFile().existsSync(), isFalse);
    });
  });

  group('title precedence', () {
    test('the index wins over the score title', () async {
      await writePiece('t_1', 'Score Title');
      await writeLegacyIndex([('t_1', 'Index Title')], container: 'X');
      final pieces = await storage.loadScannedPieces();
      expect(pieces.single.title, 'Index Title');
    });

    test('a score with no title at all falls back to the id', () async {
      await scannedDir().create(recursive: true);
      await File('${scannedDir().path}/untitled_9.musicxml')
          .writeAsString('<score-partwise><part id="P1"/></score-partwise>');
      final pieces = await storage.loadScannedPieces();
      expect(pieces.single.title, 'untitled_9');
    });
  });

  group('round trips', () {
    test('save then load returns the piece, readable', () async {
      final saved = await storage.saveScannedPiece('New Tune', scoreXml('New Tune'));

      final pieces = await storage.loadScannedPieces();
      expect(pieces.map((p) => p.id), [saved.id]);
      expect(pieces.single.title, 'New Tune');
      expect(await storage.readScannedMusicXml(pieces.single.musicXmlFilePath!),
          contains('New Tune'));
    });

    test('save leaves an index that load agrees with, unchanged on reload',
        () async {
      await storage.saveScannedPiece('One', scoreXml('One'));
      await storage.saveScannedPiece('Two', scoreXml('Two'));
      final afterSave = await indexFile().readAsString();

      await storage.loadScannedPieces();

      // No repair needed the second time: save already left it consistent.
      expect(await indexFile().readAsString(), afterSave);
    });

    test('update overwrites in place without touching the index', () async {
      final saved = await storage.saveScannedPiece('Tune', scoreXml('Tune'));
      final before = await indexFile().readAsString();

      await storage.updateScannedPieceFile(
          saved.musicXmlFilePath!, scoreXml('Edited'));

      expect(await storage.readScannedMusicXml(saved.musicXmlFilePath!),
          contains('Edited'));
      expect(await indexFile().readAsString(), before);
    });

    test('editable fixtures resolve by id, never by a stored path', () async {
      expect(await storage.fixtureFilePathIfExists('lightly_row'), isNull);
      final path = await storage.writeFixtureFile('lightly_row', scoreXml('LR'));
      expect(await storage.fixtureFilePathIfExists('lightly_row'), path);
      expect(await storage.readScannedMusicXml(path), contains('LR'));
    });

    test('section overrides round trip', () async {
      expect(await storage.loadSectionsOverride('p1'), isNull);
      await storage.saveSectionsOverride('p1', [
        {'label': 'A', 'startMeasure': 1}
      ]);
      expect(await storage.loadSectionsOverride('p1'), [
        {'label': 'A', 'startMeasure': 1}
      ]);
    });
  });

  group('deleting a piece', () {
    test('removes the file, the listing and the index row', () async {
      // The gap this class's doc comment calls out: the index used to be
      // append-only with no delete path, so orphan rows accumulated.
      await writePiece('keep_1', 'Keep');
      await writePiece('drop_2', 'Drop');
      await storage.loadScannedPieces(); // materialize the index

      await storage.deleteScannedPiece('drop_2');

      expect(File('${scannedDir().path}/drop_2.musicxml').existsSync(), isFalse);
      expect((await storage.loadScannedPieces()).map((p) => p.id), ['keep_1']);
      expect(await indexFile().readAsString(), isNot(contains('drop_2')));
    });

    test('deleting the last piece leaves a valid empty index', () async {
      await writePiece('only_1', 'Only');
      await storage.loadScannedPieces();

      await storage.deleteScannedPiece('only_1');

      expect(await storage.loadScannedPieces(), isEmpty);
      final decoded = json.decode(await indexFile().readAsString());
      expect(decoded['version'], 2);
      expect(decoded['pieces'], isEmpty);
    });

    test('deleting an id that was never there is a silent no-op', () async {
      await writePiece('keep_1', 'Keep');

      await storage.deleteScannedPiece('never_existed_9');

      expect((await storage.loadScannedPieces()).map((p) => p.id), ['keep_1']);
    });

    test('section overrides and editable fixtures delete independently',
        () async {
      await storage.saveSectionsOverride('p1', [
        {'label': 'A', 'startMeasure': 1}
      ]);
      await storage.saveSectionsOverride('p2', [
        {'label': 'B', 'startMeasure': 1}
      ]);
      await storage.writeFixtureFile('p1', scoreXml('Fixture'));

      await storage.deleteSectionsOverride('p1');
      expect(await storage.loadSectionsOverride('p1'), isNull);
      expect(await storage.loadSectionsOverride('p2'), isNotNull,
          reason: 'another id must be untouched');
      expect(await storage.fixtureFilePathIfExists('p1'), isNotNull,
          reason: 'the editable copy is a separate artifact');

      await storage.deleteFixtureFile('p1');
      expect(await storage.fixtureFilePathIfExists('p1'), isNull);

      // Both are idempotent.
      await storage.deleteSectionsOverride('p1');
      await storage.deleteFixtureFile('p1');
    });

    test('deleting a piece leaves an editable fixture of the same id alone',
        () async {
      // Guards against prefix/dir confusion between the two stores.
      await writePiece('shared_id_1', 'Scan');
      await storage.writeFixtureFile('shared_id_1', scoreXml('Fixture'));

      await storage.deleteScannedPiece('shared_id_1');

      expect(await storage.loadScannedPieces(), isEmpty);
      expect(await storage.fixtureFilePathIfExists('shared_id_1'), isNotNull);
    });
  });

  group('originals', () {
    File originalOf(String id) =>
        File('${root.path}/source_originals/$id.musicxml');

    test('a new piece keeps what arrived, and an edit leaves it alone',
        () async {
      final piece = await storage.saveScannedPiece('Tune', scoreXml('Tune'));
      expect(await storage.readOriginal(piece.id), scoreXml('Tune'));

      await storage.updateScannedPieceFile(
          piece.musicXmlFilePath!, scoreXml('Edited'));
      expect(await storage.readScannedMusicXml(piece.musicXmlFilePath!),
          scoreXml('Edited'));
      expect(await storage.readOriginal(piece.id), scoreXml('Tune'));
    });

    test('a piece stored before originals gets one on its first overwrite',
        () async {
      await writePiece('old_1', 'Before');
      expect(await storage.readOriginal('old_1'), isNull);
      await storage.updateScannedPieceFile(
          '${scannedDir().path}/old_1.musicxml', scoreXml('After'));
      expect(await storage.readOriginal('old_1'), scoreXml('Before'));
    });

    test('a shared piece keeps the score it was shared with', () async {
      await storage.saveScannedPieceAs('shared_1', 'Shared', scoreXml('One'));
      await storage.saveScannedPieceAs('shared_1', 'Shared', scoreXml('Two'));
      expect(await storage.readOriginal('shared_1'), scoreXml('One'));
    });

    test('an edited bundled piece has no original of its own', () async {
      final path = await storage.writeFixtureFile('lightly_row', scoreXml('A'));
      await storage.updateScannedPieceFile(path, scoreXml('B'));
      expect(await storage.readOriginal('lightly_row'), isNull);
    });

    test('deleting a piece deletes its original', () async {
      final piece = await storage.saveScannedPiece('Gone', scoreXml('Gone'));
      expect(originalOf(piece.id).existsSync(), isTrue);
      await storage.deleteScannedPiece(piece.id);
      expect(originalOf(piece.id).existsSync(), isFalse);
    });
  });

  test('a stored title can be set, keeping the order; an unknown id is ignored',
      () async {
    final a = await storage.saveScannedPiece('A', scoreXml('A'));
    final b = await storage.saveScannedPiece('B', scoreXml('B'));
    await storage.setScannedTitle(a.id, 'A again');
    await storage.setScannedTitle('nope_1', 'X');
    final pieces = await storage.loadScannedPieces();
    expect([for (final p in pieces) p.id], [a.id, b.id]);
    expect([for (final p in pieces) p.title], ['A again', 'B']);
  });
}
