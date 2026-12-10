import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:violin_practice_companion/models/piece_media.dart';
import 'package:violin_practice_companion/services/loudness.dart';
import 'package:violin_practice_companion/services/loudness_normalizer_io.dart';
import 'package:violin_practice_companion/services/piece_media_store.dart';

void main() {
  late Directory docs;
  late PieceMediaStore store;
  late List<double> gains; // what the native side was asked for
  late List<int> advances; // and how far it was asked to move the sound
  late int measures;
  late List<int> lags; // what each timing check finds, in turn (then 0)

  Future<String> resolve(String relative) async => '${docs.path}/$relative';

  /// Writes a file at [destination], as the native encoder would.
  Future<Map<String, Object?>?> writes(String source, String destination,
      double gainDb, {int advanceFrames = 0, double advanceRate = 0}) async {
    gains.add(gainDb);
    advances.add(advanceFrames);
    await File(destination).writeAsBytes(List.filled(300, 2));
    return {'bytes': 300, 'clipped': 0};
  }

  LoudnessNormalizer normalizer(Loudness? measured,
          {NativeLevelAudio? native, bool settled = true}) =>
      LoudnessNormalizer(
        store: store,
        resolve: resolve,
        nativeLevel: native ?? writes,
        measure: (_) async {
          measures++;
          return measured;
        },
        checkTiming: (_, _) async =>
            (frames: lags.isEmpty ? 0 : lags.removeAt(0), rate: 44100.0),
        isSettled: (_, _) async => settled,
      );

  const mp3 = MediaRef.appFile('media/p1/import_1/source.mp3');
  const levelled = MediaRef.appFile('media/p1/import_1/level.m4a');
  const imported = PieceMedia(
    id: 'import_1',
    label: 'Orchestra',
    kind: MediaKind.imported,
    alignmentKey: 'media:p1:import_1',
    audio: mp3,
    analysis: mp3,
  );
  const quiet = Loudness(-39.9, -23.3);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    docs = await Directory.systemTemp.createTemp('loudness_normalizer_test');
    await Directory('${docs.path}/media/p1/import_1').create(recursive: true);
    await File(await resolve(mp3.path)).writeAsBytes(List.filled(1000, 1));
    store = PieceMediaStore();
    await store.add('p1', imported);
    gains = [];
    advances = [];
    lags = [];
    measures = 0;
  });

  tearDown(() => docs.delete(recursive: true));

  Future<PieceMedia> stored() async => (await store.load('p1')).single;
  Future<bool> exists(MediaRef ref) async => File(await resolve(ref.path)).exists();

  test('a quiet recording is levelled, and swapped in at the next launch', () async {
    final n = normalizer(quiet);
    await n.levelNow('p1', imported);
    expect(gains.single, closeTo(19.9, 1e-9));
    // Mid-session nothing moves: the transport may be playing the original.
    expect((await stored()).audio, mp3);
    expect(await exists(levelled), isTrue);

    await n.applyFinishedLevels(); // next launch
    final media = await stored();
    expect(media.audio, levelled);
    expect(media.analysis, levelled);
    expect(media.video, isNull);
    expect(media.alignmentKey, imported.alignmentKey,
        reason: 'the copy keeps its timing, so the cached alignment holds');
    expect(await exists(mp3), isTrue);

    await n.applyFinishedLevels(); // the launch after
    expect(await exists(mp3), isFalse);
  });

  test('a video is levelled into an mp4, picture and all', () async {
    const mov = MediaRef.appFile('media/p1/import_1/source.mov');
    await File(await resolve(mov.path)).writeAsBytes(List.filled(1000, 1));
    const video = PieceMedia(
      id: 'import_1',
      label: 'Teacher video',
      kind: MediaKind.imported,
      alignmentKey: 'media:p1:import_1',
      audio: mov,
      analysis: mov,
      video: mov,
    );
    await store.save('p1', [video]);
    final n = normalizer(quiet);
    await n.levelNow('p1', video);
    await n.applyFinishedLevels();
    const mp4 = MediaRef.appFile('media/p1/import_1/level.mp4');
    final media = await stored();
    expect([media.audio, media.analysis, media.video], [mp4, mp4, mp4]);
  });

  test('a recording near the target is left alone, and not measured again', () async {
    final n = normalizer(const Loudness(-19.2, -4));
    await n.levelNow('p1', imported);
    await n.levelNow('p1', imported);
    expect(gains, isEmpty);
    expect(measures, 1);
    await n.applyFinishedLevels();
    expect((await stored()).audio, mp3);
  });

  test('the levelled copy is never measured', () async {
    final n = normalizer(quiet);
    await n.levelNow('p1', imported);
    await n.applyFinishedLevels();
    await n.levelNow('p1', await stored());
    expect(measures, 1);
    expect(gains.length, 1);
  });

  test('a video still waiting on its shrink waits', () async {
    final n = normalizer(quiet, settled: false);
    await n.levelNow('p1', imported);
    expect(measures, 0);
  });

  test('a failing file is retried, but not forever', () async {
    final n = normalizer(quiet, native: (s, d, g, {advanceFrames = 0, advanceRate = 0}) async {
      gains.add(g);
      throw PlatformException(code: 'level_failed');
    });
    for (var i = 0; i < 5; i++) {
      await n.levelNow('p1', imported);
    }
    expect(gains.length, LoudnessNormalizer.maxAttempts);
    await n.applyFinishedLevels();
    expect((await stored()).audio, mp3);
  });

  test('a file that cannot be decoded is not retried forever', () async {
    final n = normalizer(null);
    for (var i = 0; i < 5; i++) {
      await n.levelNow('p1', imported);
    }
    expect(measures, LoudnessNormalizer.maxAttempts);
  });

  test('a medium deleted before the swap leaves no orphan behind', () async {
    final n = normalizer(quiet);
    await n.levelNow('p1', imported);
    await store.remove('p1', imported.id);
    await n.applyFinishedLevels();
    expect(await exists(levelled), isFalse);
  });

  test('assets and the synthesized score are never touched', () async {
    const asset = PieceMedia(
      id: 'melody',
      label: 'Melody',
      kind: MediaKind.bundled,
      alignmentKey: 'p1:bundled',
      audio: MediaRef.asset('assets/library/p1/melody.mp3'),
    );
    final n = normalizer(quiet);
    await n.levelNow('p1', asset);
    await n.levelNow('p1', PieceMedia.synthesized);
    expect(measures, 0);
  });

  test('a copy that is late is made again, moved by what was measured', () async {
    lags = [448, 0]; // Android's AAC encoder, 2026-12-10
    final n = normalizer(quiet);
    await n.levelNow('p1', imported);
    expect(advances, [0, 448]);
    await n.applyFinishedLevels();
    expect((await stored()).audio, levelled);
  });

  test('a copy whose timing still does not match is thrown away', () async {
    lags = [448, 3];
    final n = normalizer(quiet);
    await n.levelNow('p1', imported);
    expect(advances, [0, 448]);
    expect(await exists(levelled), isFalse);
    await n.applyFinishedLevels();
    expect((await stored()).audio, mp3, reason: 'never swapped in');
  });

  test('a levelled copy synced from another device is never levelled again', () async {
    const synced = PieceMedia(
      id: 'import_1',
      label: 'Orchestra',
      kind: MediaKind.imported,
      alignmentKey: 'media:p1:import_1',
      audio: levelled,
      analysis: levelled,
    );
    await File(await resolve(levelled.path)).writeAsBytes(List.filled(500, 3));
    await store.save('p1', [synced]);
    // Capped at −23.5 where it was made; measured fresh, it would want +3.5.
    final n = normalizer(const Loudness(-23.5, -0.5));
    await n.levelNow('p1', synced);
    expect(measures, 0);
    expect(gains, isEmpty);
  });

  test('a copy far more off than an encoder delays is left alone for good', () async {
    lags = [1865]; // the Book 1 video on Android: an empty edit, not the encoder
    final n = normalizer(quiet);
    await n.levelNow('p1', imported);
    await n.levelNow('p1', imported);
    expect(advances, [0], reason: 'neither made again nor retried');
    expect(await exists(levelled), isFalse);
    await n.applyFinishedLevels();
    expect((await stored()).audio, mp3);
  });

  group('lagOf', () {
    // Deterministic noise, and a copy of it [shift] frames late.
    Float64List noise(int n, int seed) {
      final r = math.Random(seed);
      return Float64List.fromList([for (var i = 0; i < n; i++) r.nextDouble() * 2 - 1]);
    }

    (List<Float64List>, List<Float64List>) windows(int shift, {int count = 3}) {
      const len = 400, reach = 50;
      final ws = <Float64List>[], spans = <Float64List>[];
      for (var k = 0; k < count; k++) {
        final src = noise(len + 2 * reach + 200, k);
        ws.add(Float64List.sublistView(src, reach + 100, reach + 100 + len));
        // The copy: everything [shift] later, and 3x louder.
        final span = Float64List(len + 2 * reach);
        for (var i = 0; i < span.length; i++) {
          final j = 100 + i - shift;
          span[i] = 3 * src[j];
        }
        spans.add(span);
      }
      return (ws, spans);
    }

    test('finds a copy in step', () {
      final (w, s) = windows(0);
      expect(LoudnessNormalizer.lagOf(w, s, 50), 0);
    });

    test('finds a late copy, and an early one', () {
      final (w, s) = windows(17);
      expect(LoudnessNormalizer.lagOf(w, s, 50), 17);
      final (w2, s2) = windows(-9);
      expect(LoudnessNormalizer.lagOf(w2, s2, 50), -9);
    });

    test('places a steady tone that grows louder where it is', () {
      // Raw correlation picked a period later, where the copy is louder
      // (Andantino's violin, 2283 frames off).
      const len = 400, reach = 50;
      double tone(int i) => math.sin(2 * math.pi * i / 40) * (1 + i / 100);
      final ws = [
        for (final at in [500, 900])
          Float64List.fromList([for (var i = 0; i < len; i++) tone(at + i)])
      ];
      final spans = [
        for (final at in [500, 900])
          Float64List.fromList(
              [for (var i = 0; i < len + 2 * reach; i++) 2 * tone(at - reach + i)])
      ];
      expect(LoudnessNormalizer.lagOf(ws, spans, reach), 0);
    });

    test('cannot place silence', () {
      final silent = [Float64List(400), Float64List(400)];
      final spans = [Float64List(500), Float64List(500)];
      expect(LoudnessNormalizer.lagOf(silent, spans, 50), isNull);
    });

    test('windows that disagree give no answer', () {
      final (w, s) = windows(5, count: 2);
      final (w2, s2) = windows(20, count: 2);
      expect(LoudnessNormalizer.lagOf([w[0], w2[1]], [s[0], s2[1]], 50), isNull);
    });
  });
}
