import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:violin_practice_companion/services/dev_library_io.dart';

/// The app's half of the dev-library sync: applying a staged changeset.
/// The deciding (what this device lacks) is `scripts/dev_library_sync.py`,
/// tested by `scripts/test_dev_library_sync.py`.
void main() {
  late Directory docs;

  Directory stage() => Directory('${docs.path}/$devLibraryFolder');

  void write(Directory root, String rel, String content) {
    final f = File('${root.path}/$rel');
    f.parent.createSync(recursive: true);
    f.writeAsStringSync(content);
  }

  String? read(String rel) {
    final f = File('${docs.path}/$rel');
    return f.existsSync() ? f.readAsStringSync() : null;
  }

  void stageChanges({
    Map<String, String> files = const {},
    List<String> delete = const [],
    Map<String, String?> titles = const {},
    Map<String, Map<String, Object?>> media = const {},
    Map<String, String?> prefs = const {},
  }) {
    for (final MapEntry(:key, :value) in files.entries) {
      write(stage(), key, value);
    }
    write(stage(), devLibraryChanges, jsonEncode({
      'version': 3,
      'from': 'a',
      'to': 'b',
      'files': files.keys.toList(),
      'delete': delete,
      'titles': titles,
      'media': media,
      'prefs': prefs,
    }));
  }

  Map<String, Object?> row(String id, {String label = 'x'}) =>
      {'id': id, 'label': label, 'kind': 'imported'};

  Future<DevLibraryReport?> launch() => DevLibraryApplier(root: docs).apply();

  Future<List<String>> mediaIds(String pieceId) async {
    final raw = (await SharedPreferences.getInstance())
        .getString('pieceMedia.$pieceId');
    if (raw == null) return [];
    return [for (final r in jsonDecode(raw) as List) r['id'] as String];
  }

  Future<Map<String, String>> indexTitles() async {
    final raw = read('scanned_pieces/index.json');
    if (raw == null) return {};
    return {
      for (final r in (jsonDecode(raw) as Map)['pieces'] as List)
        r['id'] as String: r['title'] as String,
    };
  }

  const score = 'scanned_pieces/tune_1.musicxml';

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    docs = await Directory.systemTemp.createTemp('dev_library_test');
  });

  tearDown(() async {
    if (await docs.exists()) await docs.delete(recursive: true);
  });

  test('nothing staged: does nothing at all', () async {
    expect(await launch(), isNull);
    expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
  });

  test('files move into place, titles and settings land, staging goes',
      () async {
    stageChanges(
      files: {score: '<score/>', 'media/p/m1/source.mp3': 'audio'},
      titles: {'tune_1': 'Tune'},
      media: {'p': {'m1': row('m1')}},
      prefs: {
        'pieceLibrary': '{"collections":[]}',
        'display.fretStyle.tune_1': 'classic',
        'mediaAlignment.media:p:m1': '{"anchors":[1e-05]}',
      },
    );
    final report = (await launch())!;
    expect(report.written, 2);
    expect(read(score), '<score/>');
    expect(read('media/p/m1/source.mp3'), 'audio');
    expect(await indexTitles(), {'tune_1': 'Tune'});
    expect(await mediaIds('p'), ['m1']);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('pieceLibrary'), '{"collections":[]}');
    expect(prefs.getString('display.fretStyle.tune_1'), 'classic');
    // Verbatim: the raw pref string, not re-encoded.
    expect(prefs.getString('mediaAlignment.media:p:m1'), '{"anchors":[1e-05]}');
    expect(stage().existsSync(), isFalse);
    expect(await launch(), isNull, reason: 'the next launch has nothing');
  });

  test("a moved file keeps its staged time (the next sync's listing relies "
      'on it)', () async {
    stageChanges(files: {score: '<score/>'});
    final staged = File('${stage().path}/$score');
    final when = DateTime(2026, 1, 2, 3, 4, 5);
    staged.setLastModifiedSync(when);
    await launch();
    expect(File('${docs.path}/$score').lastModifiedSync(), when);
  });

  test('deletes, title removal and setting removal', () async {
    write(docs, score, '<score/>');
    write(docs, 'scanned_pieces/index.json',
        jsonEncode({'version': 2, 'pieces': [{'id': 'tune_1', 'title': 'T'}]}));
    SharedPreferences.setMockInitialValues({
      'display.fretStyle.tune_1': 'classic',
      'pieceMedia.p': jsonEncode([row('m1'), row('m2')]),
    });
    stageChanges(
      delete: [score],
      titles: {'tune_1': null},
      media: {'p': {'m1': null}},
      prefs: {'display.fretStyle.tune_1': null},
    );
    await launch();
    expect(read(score), isNull);
    expect(await indexTitles(), isEmpty);
    expect(await mediaIds('p'), ['m2']);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('display.fretStyle.tune_1'), isNull);
  });

  test("media rows keep this device's order; new ones are appended",
      () async {
    SharedPreferences.setMockInitialValues({
      'pieceMedia.p': jsonEncode([row('b'), row('a', label: 'old')]),
    });
    stageChanges(media: {
      'p': {'a': row('a', label: 'new'), 'c': row('c')},
    });
    await launch();
    expect(await mediaIds('p'), ['b', 'a', 'c']);
    final raw = (await SharedPreferences.getInstance()).getString('pieceMedia.p')!;
    expect((jsonDecode(raw) as List)[1]['label'], 'new');
  });

  test('an interrupted apply finishes on the next launch', () async {
    stageChanges(files: {score: '<score/>'}, titles: {'tune_1': 'Tune'});
    // As if the first launch moved the file, then died.
    File('${docs.path}/$score').parent.createSync(recursive: true);
    File('${stage().path}/$score').renameSync('${docs.path}/$score');
    final report = (await launch())!;
    expect(report.missing, 1);
    expect(read(score), '<score/>');
    expect(await indexTitles(), {'tune_1': 'Tune'});
  });

  test('staging without a changeset (the old sync\'s) is removed', () async {
    write(stage(), 'state.json', '{}');
    write(stage(), 'scanned_pieces/x.musicxml', '<x/>');
    expect(await launch(), isNull);
    expect(stage().existsSync(), isFalse);
    expect(read('scanned_pieces/x.musicxml'), isNull);
  });

  test("the old sync's records go with the first changeset", () async {
    SharedPreferences.setMockInitialValues({
      'devLibrary.base': '{}',
      'devLibrary.ingestedStamp': 'x',
    });
    stageChanges();
    await launch();
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getKeys(), isEmpty);
  });

  test('nothing outside the synced folders or prefs is touched', () async {
    stageChanges(
      files: {},
      delete: ['../outside.txt', 'Library/x', 'scanned_pieces/../../x'],
      prefs: {'instrument': 'viola', 'display.spacing.tune_1': 'wide'},
    );
    write(docs, 'Library/x', 'keep');
    await launch();
    expect(read('Library/x'), 'keep');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getKeys(), isEmpty);
  });
}
