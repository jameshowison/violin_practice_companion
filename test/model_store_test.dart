// The scanning models' download store (lib/services/model_store_io.dart)
// against a local HttpServer: verify, resume, mirrors, set clean-up, the
// launch size check, Android's adoption of the old bundled copies.
// Removed by scripts/fdroid_prepare.sh along with the store itself.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:violin_practice_companion/services/model_manifest.dart';
import 'package:violin_practice_companion/services/model_store.dart';
import 'package:violin_practice_companion/services/model_store_state.dart';

Uint8List _bytes(int n, int seed) =>
    Uint8List.fromList(List.generate(n, (i) => (i * 31 + seed) & 0xff));

String _sha(List<int> b) => crypto.sha256.convert(b).toString();

/// A tiny release: name → bytes, with switches for how the server misbehaves.
class _Server {
  _Server(this.files);

  final Map<String, Uint8List> files;
  late HttpServer _server;
  final requests = <String>[]; // "<path> <range header or ->"

  /// Paths answered 404.
  final notFound = <String>{};

  /// Serve these bytes instead of the real ones (a corrupt mirror).
  final corrupt = <String, Uint8List>{};

  /// Ignore Range and send the whole file with 200.
  bool ignoreRange = false;

  /// Cut the connection after this many body bytes, once per path.
  final cutAfter = <String, int>{};

  /// Send /release/<name> through a redirect to /signed/<name>, as GitHub does.
  bool redirect = true;

  String get base => 'http://127.0.0.1:${_server.port}/release/';

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen(_handle);
  }

  Future<void> stop() => _server.close(force: true);

  Future<void> _handle(HttpRequest req) async {
    final path = req.uri.path;
    requests.add('$path ${req.headers.value(HttpHeaders.rangeHeader) ?? '-'}');
    final name = path.split('/').last;
    final res = req.response;
    if (notFound.contains(name) || path.startsWith('/gone/')) {
      res.statusCode = 404;
      await res.close();
      return;
    }
    if (redirect && path.startsWith('/release/')) {
      res.statusCode = 302;
      res.headers.set(HttpHeaders.locationHeader, '/signed/$name?expires=1');
      await res.close();
      return;
    }
    final body = corrupt[name] ?? files[name];
    if (body == null) {
      res.statusCode = 404;
      await res.close();
      return;
    }
    var start = 0;
    final range = req.headers.value(HttpHeaders.rangeHeader);
    if (range != null && !ignoreRange) {
      start = int.parse(RegExp(r'bytes=(\d+)-').firstMatch(range)!.group(1)!);
      res.statusCode = 206;
      res.headers.set(HttpHeaders.contentRangeHeader,
          'bytes $start-${body.length - 1}/${body.length}');
    }
    final rest = body.sublist(start);
    res.contentLength = rest.length;
    final cut = cutAfter.remove(name);
    if (cut != null) {
      final socket = await res.detachSocket();
      socket.add(rest.sublist(0, cut));
      await socket.flush();
      socket.destroy();
      return;
    }
    res.add(rest);
    await res.close();
  }
}

void main() {
  late Directory tmp;
  late Directory root;
  late _Server server;
  final a = _bytes(300000, 1);
  final b = _bytes(120000, 2);
  final stores = <ModelStore>[];

  ModelSet setOf(Map<String, Uint8List> files, {String id = 'test-1', List<String>? mirrors}) =>
      ModelSet(
        id: id,
        mirrors: mirrors ?? [server.base],
        files: [
          for (final e in files.entries)
            ModelFile(name: e.key, size: e.value.length, sha256: _sha(e.value), assetDir: 'x'),
        ],
      );

  ModelStore store(ModelSet set,
      {ModelTransport? transport, Future<List<File>> Function()? legacy}) {
    final s = ModelStore(
      root: () async => root,
      set: set,
      transport: transport ?? HttpModelTransport(idleTimeout: const Duration(seconds: 5)),
      legacyCopies: legacy,
      retryDelays: const [],
    );
    stores.add(s);
    return s;
  }

  File blob(List<int> bytes) => File('${root.path}/blobs/${_sha(bytes)}.onnx');
  File part(List<int> bytes) => File('${root.path}/blobs/${_sha(bytes)}.onnx.part');
  List<String> blobNames() => Directory('${root.path}/blobs')
      .listSync()
      .map((e) => e.uri.pathSegments.last)
      .toList()
    ..sort();

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('model_store_test');
    root = Directory('${tmp.path}/models')..createSync();
    server = _Server({'a.onnx': a, 'b.onnx': b});
    await server.start();
  });

  tearDown(() async {
    for (final s in stores) {
      s.dispose();
    }
    stores.clear();
    await server.stop();
    await tmp.delete(recursive: true);
  });

  test('downloads every file through the redirect, verifies, marks the set complete',
      () async {
    final s = store(setOf(server.files));
    final seen = <ModelStoreState>[];
    final sub = s.states.listen(seen.add);
    expect(await s.ensure(), isA<ModelsReady>());
    await sub.cancel();
    expect(blob(a).readAsBytesSync(), a);
    expect(blob(b).readAsBytesSync(), b);
    expect(File('${root.path}/sets/test-1/complete').existsSync(), isTrue);
    expect(await s.resolve('assets/engine/omr_models/a.onnx'), blob(a).path);
    expect(seen.first, const ModelsDownloading(0, 420000));
    expect(seen.whereType<ModelsDownloading>().last.bytes, 420000);
    // Each file asked at the release URL, then fetched from the signed one.
    expect(server.requests, [
      '/release/a.onnx -',
      '/signed/a.onnx -',
      '/release/b.onnx -',
      '/signed/b.onnx -',
    ]);
  });

  test('resolve throws ModelsNotReady before the set is in', () async {
    final s = store(setOf(server.files));
    expect(() => s.resolve('x/a.onnx'), throwsA(isA<ModelsNotReady>()));
  });

  test('a checksum mismatch renames nothing and leaves no part file', () async {
    server.corrupt['b.onnx'] = _bytes(b.length, 99); // right size, wrong bytes
    final s = store(setOf(server.files));
    final state = await s.ensure();
    expect(state, isA<ModelsFailed>());
    expect((state as ModelsFailed).reason, ModelFailure.checksum);
    expect(state.message, contains('sha256'));
    expect(blob(b).existsSync(), isFalse);
    expect(part(b).existsSync(), isFalse);
    expect(File('${root.path}/sets/test-1/complete').existsSync(), isFalse);
    expect(() => s.resolve('x/a.onnx'), throwsA(isA<ModelsNotReady>()));
  });

  test('an interrupted download resumes with Range from the release URL (206)', () async {
    server.cutAfter['a.onnx'] = 100000;
    final s = store(setOf(server.files));
    final first = await s.ensure();
    expect(first, isA<ModelsFailed>());
    expect((first as ModelsFailed).reason, ModelFailure.network);
    expect(part(a).lengthSync(), 100000);
    expect(blob(a).existsSync(), isFalse);

    server.requests.clear();
    expect(await s.ensure(), isA<ModelsReady>());
    expect(blob(a).readAsBytesSync(), a);
    // The Range goes to the github.com-style URL again, and along the redirect.
    expect(server.requests.take(2),
        ['/release/a.onnx bytes=100000-', '/signed/a.onnx bytes=100000-']);
  });

  test('a server that ignores Range (200) starts the file again', () async {
    server.ignoreRange = true;
    part(a)
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(_bytes(5000, 77)); // half a file of something else
    final s = store(setOf(server.files));
    expect(await s.ensure(), isA<ModelsReady>());
    expect(blob(a).readAsBytesSync(), a);
    expect(server.requests.first, '/release/a.onnx bytes=5000-');
  });

  test('a 404 on the first mirror falls through to the next', () async {
    final dead = server.base.replaceFirst('/release/', '/gone/'); // always 404
    final s = store(setOf(server.files, mirrors: [dead, server.base]));
    expect(await s.ensure(), isA<ModelsReady>());
    expect(server.requests.where((r) => r.startsWith('/gone/')), hasLength(2));
    expect(blob(b).readAsBytesSync(), b);
  });

  test('404 at every mirror is notFound', () async {
    server.notFound.add('b.onnx');
    final s = store(setOf(server.files));
    final state = await s.ensure();
    expect((state as ModelsFailed).reason, ModelFailure.notFound);
    expect(blob(a).existsSync(), isTrue); // the file that came stays
  });

  test('an old set is deleted only after the new one verifies', () async {
    final old = _bytes(5000, 3);
    // An earlier set: a (shared with the new set) and old.
    final oldBlob = blob(old)..parent.createSync(recursive: true);
    oldBlob.writeAsBytesSync(old);
    blob(a).writeAsBytesSync(a);
    final oldMarker = File('${root.path}/sets/homr-old/complete')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('[]');

    server.notFound.add('b.onnx');
    final s = store(setOf(server.files, id: 'test-2'));
    expect(await s.ensure(), isA<ModelsFailed>());
    expect(oldMarker.existsSync(), isTrue);
    expect(oldBlob.existsSync(), isTrue);

    server.notFound.clear();
    server.requests.clear();
    expect(await s.ensure(), isA<ModelsReady>());
    expect(oldMarker.existsSync(), isFalse);
    expect(oldBlob.existsSync(), isFalse);
    expect(blobNames(), [blob(a), blob(b)].map((f) => f.uri.pathSegments.last).toList()..sort());
    // The shared file was never downloaded again.
    expect(server.requests.any((r) => r.contains('a.onnx')), isFalse);
  });

  test('a size mismatch at launch downloads that file again', () async {
    expect(await store(setOf(server.files)).ensure(), isA<ModelsReady>());
    blob(b).writeAsBytesSync(b.sublist(0, 1000)); // truncated since
    server.requests.clear();

    final relaunch = store(setOf(server.files));
    expect(await relaunch.ensure(), isA<ModelsReady>());
    expect(blob(b).readAsBytesSync(), b);
    expect(server.requests, ['/release/b.onnx -', '/signed/b.onnx -']);
  });

  test('a complete set at launch makes no request', () async {
    expect(await store(setOf(server.files)).ensure(), isA<ModelsReady>());
    server.requests.clear();
    expect(await store(setOf(server.files)).ensure(), isA<ModelsReady>());
    expect(server.requests, isEmpty);
  });

  test('a full disk is diskFull', () async {
    final s = store(setOf(server.files), transport: _DiskFullTransport());
    final state = await s.ensure();
    expect((state as ModelsFailed).reason, ModelFailure.diskFull);
  });

  test('concurrent ensure calls share one run', () async {
    final s = store(setOf(server.files));
    final r = await Future.wait([s.ensure(), s.ensure()]);
    expect(r, everyElement(isA<ModelsReady>()));
    expect(server.requests.where((r) => r.startsWith('/signed/')), hasLength(2));
  });

  group('adopting the copies an older Android install made', () {
    late Directory cache;
    late Directory installDir;

    setUp(() {
      cache = Directory('${tmp.path}/cache')..createSync();
      installDir = Directory('${cache.path}/bundled_assets/1765000000000/$omrAssetDir')
        ..createSync(recursive: true);
    });

    test('moves verified copies in without downloading, and deletes the rest', () async {
      final goodA = File('${installDir.path}/a.onnx')..writeAsBytesSync(a);
      final badB = File('${installDir.path}/b.onnx')..writeAsBytesSync(_bytes(b.length, 5));
      final halfPart = File('${installDir.path}/a.onnx.part')..writeAsBytesSync([1, 2, 3]);
      final s = store(setOf(server.files),
          legacy: () async => [goodA, badB, halfPart]);
      expect(await s.ensure(), isA<ModelsReady>());
      expect(blob(a).readAsBytesSync(), a);
      expect(blob(b).readAsBytesSync(), b);
      expect(server.requests.any((r) => r.contains('a.onnx')), isFalse);
      expect(server.requests.where((r) => r.startsWith('/signed/b.onnx')), hasLength(1));
      expect(goodA.existsSync(), isFalse);
      expect(badB.existsSync(), isFalse);
      expect(halfPart.existsSync(), isFalse);
    });

    test('bundledAssetModelCopies finds the five models and their parts, nothing else',
        () async {
      final ocrDir = Directory('${cache.path}/bundled_assets/1765000000000/$ocrAssetDir')
        ..createSync(recursive: true);
      final older = Directory('${cache.path}/bundled_assets/1700000000000/$omrAssetDir')
        ..createSync(recursive: true);
      final seg = homrModelSet.files.first.name;
      final det = homrModelSet.files.firstWhere((f) => f.assetDir == ocrAssetDir).name;
      File('${installDir.path}/$seg').writeAsStringSync('x');
      File('${older.path}/$seg.part').writeAsStringSync('x');
      File('${ocrDir.path}/$det').writeAsStringSync('x');
      // The soundfont's copy shares the folder and must be left alone.
      File('${cache.path}/bundled_assets/1765000000000/generaluser_gs.sf2').writeAsStringSync('x');
      File('${installDir.path}/notes.txt').writeAsStringSync('x');

      final found = (await bundledAssetModelCopies(cacheDir: cache))
          .map((f) => f.path.substring(cache.path.length))
          .toList()
        ..sort();
      expect(found, [
        '/bundled_assets/1700000000000/$omrAssetDir/$seg.part',
        '/bundled_assets/1765000000000/$ocrAssetDir/$det',
        '/bundled_assets/1765000000000/$omrAssetDir/$seg',
      ]..sort());
    });

    test('no bundled_assets folder (iOS, a new install) is no copies', () async {
      expect(await bundledAssetModelCopies(cacheDir: cache), isEmpty);
    });
  });

  group('ModelFolderView (OMR_MODELS_DIR)', () {
    test('finds files in the folder or its omr_models/ocr_models subfolders', () async {
      final dir = Directory('${tmp.path}/engine');
      Directory('${dir.path}/omr_models').createSync(recursive: true);
      Directory('${dir.path}/ocr_models').createSync(recursive: true);
      File('${dir.path}/omr_models/a.onnx').writeAsBytesSync(a);
      final view = ModelFolderView(dir, set: setOf(server.files));
      final missing = await view.ensure();
      expect((missing as ModelsFailed).message, contains('b.onnx'));
      File('${dir.path}/ocr_models/b.onnx').writeAsBytesSync(b);
      expect(await view.ensure(), isA<ModelsReady>());
      expect(await view.resolve('$ocrAssetDir/b.onnx'), '${dir.path}/ocr_models/b.onnx');
      expect(await view.resolve('$omrAssetDir/other.onnx'), isNull);
      expect(server.requests, isEmpty);
    });
  });
}

class _DiskFullTransport implements ModelTransport {
  @override
  Future<void> fetch(Uri url, File part,
      {required int expectedSize, void Function(int bytesInPart)? onProgress}) async {
    throw FileSystemException(
        'write failed', part.path, const OSError('No space left on device', 28));
  }
}
