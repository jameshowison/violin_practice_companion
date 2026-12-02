import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:violin_practice_companion/services/dev_library_io.dart';

/// The push half of the dev-library sync, one test per row of the three-way
/// table in [DevLibraryIngester]'s doc comment. The pull half is the same table
/// run the other way, in `scripts/pull_dev_library.sh`.
void main() {
  late Directory docs;

  Directory stage() => Directory('${docs.path}/$devLibraryFolder');

  Future<void> write(Directory root, String rel, String content) async {
    final f = File('${root.path}/$rel');
    await f.parent.create(recursive: true);
    await f.writeAsString(content);
  }

  String? read(String rel) {
    final f = File('${docs.path}/$rel');
    return f.existsSync() ? f.readAsStringSync() : null;
  }

  Future<void> stageLibrary({
    Map<String, String> files = const {},
    Map<String, String> titles = const {},
    Map<String, List<Map<String, Object?>>> media = const {},
    Map<String, String> display = const {},
    Map<String, String> alignments = const {},
    Object? library,
  }) async {
    if (await stage().exists()) await stage().delete(recursive: true);
    await stage().create(recursive: true);
    for (final MapEntry(:key, :value) in files.entries) {
      await write(stage(), key, value);
    }
    await write(stage(), 'state.json', jsonEncode({
      'version': 2,
      'titles': titles,
      'pieceMedia': media,
      'display': display,
      'alignments': alignments,
      'pieceLibrary': library,
    }));
  }

  Map<String, Object?> row(String id, {String label = 'x'}) => {
        'id': id,
        'label': label,
        'kind': 'imported',
        'alignmentKey': 'media:p:$id',
        'audio': {'storage': 'appFile', 'path': 'media/p/$id/source.mp3'},
        'analysis': {'storage': 'appFile', 'path': 'media/p/$id/source.mp3'},
        'avOffsetMs': 0,
      };

  Future<DevLibraryReport> ingest() async =>
      (await DevLibraryIngester(root: docs).ingest())!;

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
  String xml(String title) =>
      '<score-partwise><work><work-title>$title</work-title></work></score-partwise>';

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    docs = await Directory.systemTemp.createTemp('dev_library_test');
  });

  tearDown(() async {
    if (await docs.exists()) await docs.delete(recursive: true);
  });

  test('no staged library: does nothing at all', () async {
    expect(await DevLibraryIngester(root: docs).ingest(), isNull);
    expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
  });

  test('fresh device: everything in the library lands, ids intact', () async {
    await stageLibrary(
      files: {
        score: xml('Tune'),
        'section_overrides/tune_1.sections.json': '{"sections":[]}',
        'media/p/m1/source.mp3': 'audio',
      },
      titles: {'tune_1': 'Tune'},
      media: {'p': [row('m1')]},
      library: {'collections': []},
    );
    final report = await ingest();
    expect(report.conflicts, isEmpty);
    expect(read(score), xml('Tune'));
    expect(read('media/p/m1/source.mp3'), 'audio');
    expect(await indexTitles(), {'tune_1': 'Tune'});
    expect(await mediaIds('p'), ['m1']);
    final prefs = await SharedPreferences.getInstance();
    expect(jsonDecode(prefs.getString('pieceLibrary')!), {'collections': []});
  });

  test('a second launch is a no-op', () async {
    await stageLibrary(files: {score: xml('Tune')}, titles: {'tune_1': 'Tune'});
    await ingest();
    final again = await ingest();
    expect(again.written + again.deleted + again.kept, 0);
  });

  // The launch-time skip on its own: skip the merge when nothing new is staged.
  // (The app also deletes settled staging; that is [appLaunch] below.)
  Future<DevLibraryReport?> launch() =>
      DevLibraryIngester(root: docs, skipUnchanged: true).ingest();

  // A push always writes new staging files; pin the mtime forward so the test
  // never depends on the clock having ticked between two writes.
  Future<void> bumpStagingClock() async {
    final f = File('${stage().path}/state.json');
    await f.setLastModified(
        (await f.lastModified()).add(const Duration(seconds: 5)));
  }

  test('nothing new staged: the launch skips the merge', () async {
    await stageLibrary(files: {score: xml('Tune')}, titles: {'tune_1': 'Tune'});
    expect(await launch(), isNotNull);
    expect(await launch(), isNull);
    expect(read(score), xml('Tune'));
  });

  test('a new push is merged at the next launch', () async {
    await stageLibrary(files: {score: xml('Tune')});
    await launch();
    await stageLibrary(files: {score: xml('Tune v2')});
    await bumpStagingClock();
    final report = await launch();
    expect(report?.written, greaterThan(0));
    expect(read(score), xml('Tune v2'));
  });

  test('after a conflict, later launches keep merging', () async {
    await stageLibrary(files: {score: xml('Tune')});
    await launch();
    await write(docs, score, xml('Device edit'));
    await stageLibrary(files: {score: xml('Library edit')});
    await bumpStagingClock();
    expect((await launch())?.conflicts, ['file:$score']);
    // Same staging again: the conflict still stands, so no skip.
    expect((await launch())?.conflicts, ['file:$score']);
  });

  // What the app actually constructs (see devLibraryProvider).
  Future<DevLibraryReport?> appLaunch() => DevLibraryIngester(
          root: docs, skipUnchanged: true, deleteStagingWhenSettled: true)
      .ingest();

  test('a settled merge deletes the staging copy, and the next launch is quiet',
      () async {
    await stageLibrary(
      files: {score: xml('Tune'), 'media/p/m1/source.mp3': 'audio'},
      titles: {'tune_1': 'Tune'},
      media: {'p': [row('m1')]},
    );
    expect((await appLaunch())?.conflicts, isEmpty);
    expect(await stage().exists(), isFalse,
        reason: 'a second copy of the whole library is dead weight');
    expect(read('media/p/m1/source.mp3'), 'audio');
    expect(await mediaIds('p'), ['m1']);
    expect(await appLaunch(), isNull);

    // The next push stages afresh and merges as usual against the base.
    await stageLibrary(
      files: {score: xml('Tune, edited'), 'media/p/m1/source.mp3': 'audio'},
      titles: {'tune_1': 'Tune'},
      media: {'p': [row('m1')]},
    );
    final report = await appLaunch();
    expect(report?.conflicts, isEmpty);
    expect(read(score), xml('Tune, edited'));
  });

  test('staging merged by an older build is deleted on the skip path', () async {
    await stageLibrary(files: {score: xml('Tune')}, titles: {'tune_1': 'Tune'});
    await launch(); // a build without deletion: settled, stamp recorded
    expect(await stage().exists(), isTrue);
    expect(await appLaunch(), isNull, reason: 'unchanged staging is skipped');
    expect(await stage().exists(), isFalse);
    expect(read(score), xml('Tune'));
  });

  test('a merge with a conflict keeps the staging copy to retry', () async {
    await stageLibrary(files: {score: xml('Tune')});
    await launch();
    await write(docs, score, xml('Device edit'));
    await stageLibrary(files: {score: xml('Library edit')});
    await bumpStagingClock();
    expect((await appLaunch())?.conflicts, ['file:$score']);
    expect(await stage().exists(), isTrue);
  });

  test('library changed, device untouched: the library is applied', () async {
    await stageLibrary(files: {score: xml('Tune')}, media: {'p': [row('m1')]});
    await ingest();
    await stageLibrary(
        files: {score: xml('Tune v2')},
        media: {'p': [row('m1', label: 'renamed'), row('m2')]});
    final report = await ingest();
    expect(read(score), xml('Tune v2'));
    expect(await mediaIds('p'), ['m1', 'm2']);
    expect(report.conflicts, isEmpty);
  });

  test('library deleted something, device untouched: deleted here too',
      () async {
    await stageLibrary(files: {score: xml('Tune')}, media: {'p': [row('m1')]});
    await ingest();
    await stageLibrary();
    final report = await ingest();
    expect(read(score), isNull);
    expect(await mediaIds('p'), isEmpty);
    expect(report.deleted, 2);
  });

  test('a file left behind in staging but absent from the manifest counts as '
      'deleted', () async {
    // A device push can't clear old staging (devicectl's
    // --remove-existing-content wiped a whole container), so a file the
    // library dropped is still physically staged; the manifest says it's gone.
    await stageLibrary(files: {score: xml('Tune')}, titles: {'tune_1': 'Tune'});
    await ingest();
    await write(stage(), 'manifest.json', jsonEncode({'files': <String>[]}));
    final report = await ingest();
    expect(read(score), isNull);
    expect(report.deleted, 1);
  });

  test('a manifest that lists the staged files changes nothing', () async {
    await stageLibrary(files: {score: xml('Tune')}, titles: {'tune_1': 'Tune'});
    await write(stage(), 'manifest.json', jsonEncode({'files': [score]}));
    await ingest();
    expect(read(score), xml('Tune'));
  });

  test('device changed, library untouched: the device edit is kept for the '
      'next pull', () async {
    await stageLibrary(files: {score: xml('Tune')});
    await ingest();
    await write(docs, score, xml('Edited on device'));
    // A piece made on this device since the last sync, too.
    await write(docs, 'scanned_pieces/new_2.musicxml', xml('New'));

    final report = await ingest();
    expect(read(score), xml('Edited on device'));
    expect(read('scanned_pieces/new_2.musicxml'), xml('New'));
    expect(report.kept, greaterThanOrEqualTo(2));
    expect(report.conflicts, isEmpty);
    // Still pending: the base was not advanced, so the pull will see it.
    expect((await ingest()).kept, greaterThanOrEqualTo(2));
  });

  test('a piece deleted on the device is not resurrected', () async {
    await stageLibrary(files: {score: xml('Tune')});
    await ingest();
    await File('${docs.path}/$score').delete();
    final report = await ingest();
    expect(read(score), isNull);
    expect(report.kept, 1);
  });

  test('both sides changed: conflict, the device copy is kept', () async {
    await stageLibrary(files: {score: xml('Tune')});
    await ingest();
    await write(docs, score, xml('Device edit'));
    await stageLibrary(files: {score: xml('Library edit')});
    final report = await ingest();
    expect(read(score), xml('Device edit'));
    expect(report.conflicts, ['file:$score']);
  });

  test('a fresh device takes the library blob over its own first-launch seed',
      () async {
    SharedPreferences.setMockInitialValues(
        {'pieceLibrary': jsonEncode({'seedVersion': 1})});
    await stageLibrary(library: {'seedVersion': 1, 'collections': ['x']});
    final report = await ingest();
    expect(report.conflicts, isEmpty);
    final prefs = await SharedPreferences.getInstance();
    expect(jsonDecode(prefs.getString('pieceLibrary')!)['collections'], ['x']);
  });

  test('a device blob is never deleted when the library has none', () async {
    // Regression: the fresh-device rule above once applied with no library
    // blob too, and the push deleted the device's only copy.
    SharedPreferences.setMockInitialValues(
        {'pieceLibrary': jsonEncode({'collections': ['mine']})});
    await stageLibrary();
    final report = await ingest();
    expect(report.deleted, 0);
    expect(report.kept, 1);
    final prefs = await SharedPreferences.getInstance();
    expect(jsonDecode(prefs.getString('pieceLibrary')!)['collections'], ['mine']);
  });

  test('device media the library has never seen are kept for the pull',
      () async {
    SharedPreferences.setMockInitialValues(
        {'pieceMedia.p': jsonEncode([row('mine')])});
    await stageLibrary(media: {'p': [row('m1')]});
    final report = await ingest();
    expect(await mediaIds('p'), ['mine', 'm1']);
    expect(report.kept, 1);
  });

  test('a piece\'s fret placement travels; layout settings do not', () async {
    await stageLibrary(display: {
      'fretStyle.lightly_row': 'openStrings',
      'numbers.lightly_row': 'mandolinFret', // retired: ignored
      'spacing.lightly_row': '0.8', // not a synced setting: ignored
    });
    final report = await ingest();
    expect(report.conflicts, isEmpty);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('display.fretStyle.lightly_row'), 'openStrings');
    expect(prefs.getString('display.numbers.lightly_row'), isNull);
    expect(prefs.getString('display.spacing.lightly_row'), isNull);

    // Changed here afterwards: kept for the pull, not overwritten.
    await prefs.setString('display.fretStyle.lightly_row', 'matchFingering');
    await prefs.setString('display.view.lightly_row', 'tab');
    final again = await ingest();
    expect(again.kept, 1);
    expect(prefs.getString('display.fretStyle.lightly_row'), 'matchFingering');
  });

  test('the first time they meet, the library\'s fret setting wins over one '
      'the device chose before settings travelled', () async {
    SharedPreferences.setMockInitialValues(
        {'display.fretStyle.p': 'matchFingering'});
    await stageLibrary(display: {'fretStyle.p': 'openStrings'});
    final report = await ingest();
    expect(report.conflicts, isEmpty);
    expect((await SharedPreferences.getInstance())
        .getString('display.fretStyle.p'), 'openStrings');
  });

  test('cached alignments travel, verbatim', () async {
    const a = '{"generationBpm":70,"anchors":[{"scoreMs":0.0,"audioSec":1e-05}]}';
    await stageLibrary(alignments: {'media:p:m1': a});
    expect((await ingest()).conflicts, isEmpty);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('mediaAlignment.media:p:m1'), a);

    // Realigned here afterwards: kept for the pull, not overwritten.
    await prefs.setString('mediaAlignment.media:p:m1', '{"x":1}');
    expect((await ingest()).kept, 1);
    expect(prefs.getString('mediaAlignment.media:p:m1'), '{"x":1}');
  });

  test('the first time they meet, the library\'s alignment wins over one the '
      'device computed before alignments travelled', () async {
    SharedPreferences.setMockInitialValues(
        {'mediaAlignment.media:p:m1': 'mine', 'mediaAlignment.media:p:m2': 'only'});
    await stageLibrary(alignments: {'media:p:m1': 'library'});
    final report = await ingest();
    expect(report.conflicts, isEmpty);
    expect(report.kept, 1); // m2, which the library has never seen
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('mediaAlignment.media:p:m1'), 'library');
    expect(prefs.getString('mediaAlignment.media:p:m2'), 'only');
  });

  test('scan sources travel with the library', () async {
    await stageLibrary(files: {'scan_sources/tune_1/page_1_crop.jpg': 'crop'});
    await ingest();
    expect(read('scan_sources/tune_1/page_1_crop.jpg'), 'crop');
  });

  test('fingerprints match the Python pull script', () {
    // The same two values, computed by scripts/pull_dev_library.sh's
    // fnv1a / canonical_json, must give these exact strings.
    expect(fnv1a(utf8.encode('hello')), '4f9f2cab');
    expect(canonicalJson({'b': 1, 'a': [true, null, 'é', 0.5]}),
        '{"a":[true,null,"é",0.5],"b":1}');
  });

  group('exercises stay out of the library', () {
    const exercise = 'scanned_pieces/scale_1.musicxml';
    final exerciseXml = '<score-partwise><identification><miscellaneous>'
        '<miscellaneous-field name="stringlings-exercise">{}</miscellaneous-field>'
        '</miscellaneous></identification></score-partwise>';

    test('a device\'s exercise is neither deleted nor recorded', () async {
      await write(docs, exercise, exerciseXml);
      await write(docs, 'section_overrides/scale_1.sections.json', '{}');
      await stageLibrary(files: {score: xml('Tune')}, titles: {'tune_1': 'Tune'});
      final report = await ingest();
      expect(report.conflicts, isEmpty);
      expect(read(exercise), exerciseXml);
      expect(read('section_overrides/scale_1.sections.json'), '{}');
      expect(read(score), xml('Tune'));
      expect(report.skipped, greaterThan(0));
      final base = jsonDecode((await SharedPreferences.getInstance())
          .getString('devLibrary.base')!) as Map;
      expect(base.keys.where((k) => (k as String).contains('scale_1')), isEmpty);
    });

    test('an exercise that reached the library is not applied', () async {
      await stageLibrary(
          files: {exercise: exerciseXml}, titles: {'scale_1': 'D major scale'});
      await ingest();
      expect(read(exercise), isNull);
      expect(await indexTitles(), isEmpty);
    });

    test('keys belong to a piece by any part of them', () {
      const ids = {'scale_1'};
      for (final key in [
        'file:scanned_pieces/scale_1.musicxml',
        'file:media/scale_1/m1/source.mp3',
        'file:instrument_layers/scale_1.violin.json',
        'title:scale_1',
        'media:scale_1/m1',
        'display:fretStyle.scale_1',
        'alignment:media:scale_1:m1',
      ]) {
        expect(devLibraryKeyBelongsTo(key, ids), isTrue, reason: key);
      }
      expect(devLibraryKeyBelongsTo('title:scale_12', ids), isFalse);
      expect(devLibraryKeyBelongsTo('pieceLibrary', ids), isFalse);
      expect(devLibraryKeyBelongsTo('title:scale_1', const {}), isFalse);
    });

    test('the Python pull script finds and skips the same keys', () async {
      // Runs exercise_ids / belongs_to straight out of the script, so the
      // two halves can't drift apart.
      final script = File('scripts/pull_dev_library.sh').readAsStringSync();
      final start = script.indexOf('EXERCISE_MARKER =');
      final end = script.indexOf('\n\n', script.indexOf('def belongs_to'));
      expect(start, greaterThan(0));
      await write(docs, exercise, exerciseXml);
      await write(docs, score, xml('Tune'));
      final keys = [
        'file:media/scale_1/m1/source.mp3',
        'alignment:media:scale_1:m1',
        'title:tune_1',
        'pieceLibrary',
      ];
      final code = 'import os, re, json, sys\n'
          '${script.substring(start, end)}\n'
          'ids = exercise_ids(sys.argv[1])\n'
          'print(json.dumps({"ids": sorted(ids), "skip": '
          '[belongs_to(k, ids) for k in json.loads(sys.argv[2])]}))\n';
      final ProcessResult r;
      try {
        r = await Process.run('python3', ['-c', code, docs.path, jsonEncode(keys)]);
      } on ProcessException {
        markTestSkipped('no python3');
        return;
      }
      expect(r.exitCode, 0, reason: '${r.stderr}');
      final out = jsonDecode(r.stdout as String) as Map;
      expect(out['ids'], (await devLibraryExerciseIds(docs)).toList());
      expect(out['skip'],
          [for (final k in keys) devLibraryKeyBelongsTo(k, {'scale_1'})]);
      expect(out['skip'], [true, true, false, false]);
    });
  });
}
