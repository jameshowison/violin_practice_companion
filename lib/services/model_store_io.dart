import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart';

import 'model_manifest.dart';
import 'model_store_state.dart';

/// Downloads and keeps the scanning models (docs/omr-model-download-plan.md).
///
/// Layout under [root] (the caller's `models/` directory):
///
///     blobs/<sha256>.onnx         a verified file, stored by content
///     blobs/<sha256>.onnx.part    a download in progress (resumed with Range)
///     sets/<set id>/complete      written once every file of the set is in
///
/// A file reaches its blob name only by an atomic rename after its size and
/// SHA-256 have matched, so a blob of the right size is a verified one, and
/// [ensure] on a complete set costs a listing and a size check per file.
/// Other sets, and blobs no longer named, are deleted only once the pinned
/// set is complete, never before.
class ModelStore implements ScanModelSource {
  ModelStore({
    required this._root,
    ModelSet? set,
    ModelTransport? transport,
    Future<String> Function(String path)? hash,
    Future<void> Function(String path)? excludeFromBackup,
    this._legacyCopies,
    this.retryDelays = const [Duration(seconds: 30), Duration(minutes: 2), Duration(minutes: 10)],
  })  : set = set ?? homrModelSet,
        _transport = transport ?? HttpModelTransport(),
        _hash = hash ?? sha256OfFile,
        _exclude = excludeFromBackup;

  final ModelSet set;
  final Future<Directory> Function() _root;
  final ModelTransport _transport;
  final Future<String> Function(String path) _hash;
  final Future<void> Function(String path)? _exclude;

  /// Model files an older version of the app left elsewhere, to be moved in
  /// instead of downloaded when they verify, and deleted either way (on
  /// Android, BundledAssetPlugin's copies out of the APK).
  final Future<List<File>> Function()? _legacyCopies;

  /// Waits before each automatic retry after a failure, while the app runs.
  /// After the last, it waits for the next launch (or a "Try now").
  final List<Duration> retryDelays;

  final _states = StreamController<ModelStoreState>.broadcast();
  ModelStoreState _state = const ModelsAbsent();
  Future<ModelStoreState>? _running;
  Timer? _retry;
  int _attempt = 0;
  Directory? _dir;

  @override
  ModelStoreState get state => _state;

  @override
  Stream<ModelStoreState> get states => _states.stream;

  ModelStoreState _emit(ModelStoreState s) {
    if (s != _state) {
      _state = s;
      _states.add(s);
    }
    return s;
  }

  @override
  Future<ModelStoreState> ensure() =>
      _running ??= _run().whenComplete(() => _running = null);

  @override
  Future<String?> resolve(String assetKey) async {
    final f = set.byName(assetKey.split('/').last);
    final dir = _dir;
    if (f == null) return null;
    if (_state is! ModelsReady || dir == null) throw ModelsNotReady(_state);
    return _blob(dir, f).path;
  }

  /// Stops automatic retries (tests, and a store being replaced).
  void dispose() {
    _retry?.cancel();
    _states.close();
  }

  File _blob(Directory dir, ModelFile f) => File('${dir.path}/blobs/${f.blobName}');
  File _marker(Directory dir, String setId) => File('${dir.path}/sets/$setId/complete');

  Future<ModelStoreState> _run() async {
    _retry?.cancel();
    try {
      final dir = _dir ??= await _root();
      if (await _isComplete(dir)) {
        await _cleanUp(dir);
        _attempt = 0;
        return _emit(const ModelsReady());
      }
      await Directory('${dir.path}/blobs').create(recursive: true);
      await _adoptLegacy(dir);

      final total = set.totalBytes;
      var done = 0;
      for (final f in set.files) {
        if (await _hasSize(_blob(dir, f), f.size)) done += f.size;
      }
      _emit(ModelsDownloading(done, total));
      for (final f in set.files) {
        final blob = _blob(dir, f);
        if (await _hasSize(blob, f.size)) continue;
        if (await blob.exists()) await blob.delete();
        final failure = await _fetch(f, blob, done, total);
        if (failure != null) return _fail(failure.$1, failure.$2);
        done += f.size;
      }
      await _writeMarker(dir);
      await _cleanUp(dir);
      _attempt = 0;
      return _emit(const ModelsReady());
    } on FileSystemException catch (e) {
      return _fail(_isDiskFull(e) ? ModelFailure.diskFull : ModelFailure.other, '$e');
    } catch (e) {
      return _fail(ModelFailure.other, '$e');
    }
  }

  ModelStoreState _fail(ModelFailure reason, String message) {
    debugPrint('[models] download failed (${reason.name}): $message');
    if (_attempt < retryDelays.length) {
      _retry = Timer(retryDelays[_attempt++], () => ensure());
    }
    return _emit(ModelsFailed(reason, message));
  }

  static bool _isDiskFull(FileSystemException e) {
    final code = e.osError?.errorCode;
    // ENOSPC is 28 on both Linux/Android and Darwin.
    return code == 28 || (e.osError?.message.toLowerCase().contains('no space') ?? false);
  }

  /// The set's marker is there and every blob has its size. A wrong size
  /// (a file truncated or replaced since) deletes that blob and the marker,
  /// so the file downloads again.
  Future<bool> _isComplete(Directory dir) async {
    final marker = _marker(dir, set.id);
    if (!await marker.exists()) return false;
    var ok = true;
    for (final f in set.files) {
      final blob = _blob(dir, f);
      if (await _hasSize(blob, f.size)) continue;
      ok = false;
      if (await blob.exists()) {
        debugPrint('[models] ${f.name} has the wrong size; downloading it again');
        await blob.delete();
      }
    }
    if (!ok) await marker.delete();
    return ok;
  }

  static Future<bool> _hasSize(File f, int size) async {
    try {
      return await f.length() == size;
    } on FileSystemException {
      return false;
    }
  }

  /// Each mirror in turn until one serves the pinned bytes. Null on success,
  /// else why the last mirror failed.
  Future<(ModelFailure, String)?> _fetch(ModelFile f, File blob, int base, int total) async {
    final part = File('${blob.path}.part');
    final tried = <String>[];
    var reason = ModelFailure.network;
    var allNotFound = true;
    var lastShown = -1;
    void progress(int inPart) {
      // About one update per megabyte: plenty for a progress bar.
      if (inPart - lastShown < (1 << 20) && inPart != f.size) return;
      lastShown = inPart;
      _emit(ModelsDownloading(base + inPart, total));
    }

    for (final url in set.urlsFor(f)) {
      try {
        await _transport.fetch(url, part, expectedSize: f.size, onProgress: progress);
      } on FileSystemException {
        rethrow; // the device's disk, not the mirror: no use trying the next one
      } on ModelTransportException catch (e) {
        tried.add('$url: ${e.message}');
        if (e.statusCode != 404) allNotFound = false;
        reason = e.statusCode == 404 && allNotFound ? ModelFailure.notFound : ModelFailure.network;
        continue;
      } on Exception catch (e) {
        // SocketException, HttpException, TimeoutException, ...: the part
        // file is kept, and resumed next time.
        tried.add('$url: $e');
        allNotFound = false;
        reason = ModelFailure.network;
        continue;
      }
      allNotFound = false;
      final size = await part.exists() ? await part.length() : -1;
      if (size != f.size) {
        tried.add('$url: $size bytes, expected ${f.size}');
        await _deleteQuietly(part);
        reason = ModelFailure.checksum;
        continue;
      }
      final got = await _hash(part.path);
      if (got != f.sha256) {
        tried.add('$url: sha256 $got, expected ${f.sha256}');
        await _deleteQuietly(part);
        reason = ModelFailure.checksum;
        continue;
      }
      await part.rename(blob.path);
      await _excludeQuietly(blob.path);
      return null;
    }
    return (reason, '${f.name}: ${tried.join('; ')}');
  }

  /// Moves [_legacyCopies] that verify into the store, and deletes them all.
  Future<void> _adoptLegacy(Directory dir) async {
    final List<File> legacy;
    try {
      legacy = await _legacyCopies?.call() ?? const [];
    } catch (e) {
      debugPrint('[models] could not list old model copies: $e');
      return;
    }
    for (final file in legacy) {
      final f = set.byName(file.uri.pathSegments.last);
      try {
        if (f != null &&
            !await _hasSize(_blob(dir, f), f.size) &&
            await _hasSize(file, f.size) &&
            await _hash(file.path) == f.sha256) {
          await _move(file, _blob(dir, f));
          await _excludeQuietly(_blob(dir, f).path);
          debugPrint('[models] adopted the bundled copy of ${f.name}');
        }
      } on FileSystemException catch (e) {
        if (_isDiskFull(e)) rethrow;
        debugPrint('[models] could not adopt ${file.path}: $e');
      } finally {
        await _deleteQuietly(file);
      }
    }
  }

  static Future<void> _move(File from, File to) async {
    try {
      await from.rename(to.path);
    } on FileSystemException {
      // Another filesystem: copy beside the target, then rename into place.
      final tmp = File('${to.path}.adopt');
      await from.copy(tmp.path);
      await tmp.rename(to.path);
      await _deleteQuietly(from);
    }
  }

  Future<void> _writeMarker(Directory dir) async {
    final marker = _marker(dir, set.id);
    await marker.parent.create(recursive: true);
    final tmp = File('${marker.path}.tmp');
    await tmp.writeAsString(jsonEncode([
      for (final f in set.files) {'name': f.name, 'size': f.size, 'sha256': f.sha256},
    ]), flush: true);
    await tmp.rename(marker.path);
  }

  /// Deletes every other set, and every blob (or part) the pinned set doesn't
  /// name. Only ever called once the pinned set is complete.
  Future<void> _cleanUp(Directory dir) async {
    try {
      final sets = Directory('${dir.path}/sets');
      if (await sets.exists()) {
        await for (final e in sets.list()) {
          if (e.uri.pathSegments.where((s) => s.isNotEmpty).last != set.id) {
            debugPrint('[models] deleting old model set ${e.path}');
            await e.delete(recursive: true);
          }
        }
      }
      final keep = {for (final f in set.files) f.blobName};
      final blobs = Directory('${dir.path}/blobs');
      if (await blobs.exists()) {
        await for (final e in blobs.list()) {
          if (!keep.contains(e.uri.pathSegments.last)) await e.delete(recursive: true);
        }
      }
    } catch (e) {
      debugPrint('[models] clean-up failed: $e');
    }
  }

  Future<void> _excludeQuietly(String path) async {
    try {
      await _exclude?.call(path);
    } catch (e) {
      debugPrint('[models] could not exclude $path from backup: $e');
    }
  }

  static Future<void> _deleteQuietly(File f) async {
    try {
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }
}

/// SHA-256 of a file, streamed on another isolate (the 94 MB decoder takes
/// about a second on a phone, and must not stall the UI).
Future<String> sha256OfFile(String path) => Isolate.run(() async =>
    (await crypto.sha256.bind(File(path).openRead()).first).toString());

/// A [ModelTransport] failure. [statusCode] when the server answered.
class ModelTransportException implements Exception {
  ModelTransportException(this.message, {this.statusCode});
  final String message;
  final int? statusCode;
  @override
  String toString() => 'ModelTransportException: $message';
}

/// How a file gets from a URL into a part file. The store tests run against a
/// local server through [HttpModelTransport]; Phase 3 adds a background one.
abstract interface class ModelTransport {
  /// Fetches [url] into [part]. When [part] already holds bytes, asks only
  /// for the rest (`Range`), and appends; a server that answers the whole
  /// file instead (200) starts the file again. Returns once the body has
  /// ended; the store checks size and hash.
  Future<void> fetch(Uri url, File part,
      {required int expectedSize, void Function(int bytesInPart)? onProgress});
}

/// [ModelTransport] on `dart:io`'s [HttpClient]: works on both platforms, but
/// only while the app runs (iOS suspends it soon after it leaves the
/// foreground). What's in the part file is resumed at the next launch.
class HttpModelTransport implements ModelTransport {
  HttpModelTransport({
    HttpClient Function()? client,
    this.maxRedirects = 5,
    this.idleTimeout = const Duration(seconds: 60),
  }) : _newClient = client ?? HttpClient.new;

  final HttpClient Function() _newClient;
  final int maxRedirects;

  /// No bytes for this long ends the attempt (the part file is kept).
  final Duration idleTimeout;

  @override
  Future<void> fetch(Uri url, File part,
      {required int expectedSize, void Function(int bytesInPart)? onProgress}) async {
    var offset = await part.exists() ? await part.length() : 0;
    if (offset > expectedSize) {
      await part.delete();
      offset = 0;
    }
    if (offset == expectedSize) return;
    final client = _newClient()
      ..connectionTimeout = const Duration(seconds: 30)
      ..userAgent = 'Stringlings';
    try {
      // Redirects are followed by hand, so the Range header goes along each
      // hop. Every attempt starts at [url] itself, the github.com address:
      // the signed URL it redirects to expires, so it is never reused.
      var target = url;
      var hops = 0;
      while (true) {
        final request = await client.getUrl(target);
        request.followRedirects = false;
        if (offset > 0) request.headers.set(HttpHeaders.rangeHeader, 'bytes=$offset-');
        final response = await request.close();
        final status = response.statusCode;
        if (status >= 300 && status < 400) {
          final location = response.headers.value(HttpHeaders.locationHeader);
          await response.drain<void>();
          if (location == null || ++hops > maxRedirects) {
            throw ModelTransportException('redirect without end at $target', statusCode: status);
          }
          target = target.resolve(location);
          continue;
        }
        if (status == 416 && offset > 0) {
          // The server has no bytes past what we hold: the part is bad.
          await response.drain<void>();
          await part.delete();
          offset = 0;
          target = url;
          hops = 0;
          continue;
        }
        final int start;
        if (status == 206) {
          start = _contentRangeStart(response.headers.value(HttpHeaders.contentRangeHeader));
          if (start != offset) {
            await response.drain<void>();
            await part.delete();
            throw ModelTransportException('206 from byte $start, asked for $offset');
          }
        } else if (status == 200) {
          start = 0; // Range ignored, or none asked: the whole file again
        } else {
          await response.drain<void>();
          throw ModelTransportException('HTTP $status for $target', statusCode: status);
        }
        await _write(response, part, start, expectedSize, onProgress);
        return;
      }
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _write(HttpClientResponse response, File part, int start, int expectedSize,
      void Function(int)? onProgress) async {
    final raf = await part.open(mode: start == 0 ? FileMode.write : FileMode.append);
    var have = start;
    try {
      // Awaiting each write holds the socket back while the disk catches up,
      // so a 94 MB file never sits in memory.
      await for (final chunk in response.timeout(idleTimeout)) {
        have += chunk.length;
        if (have > expectedSize) {
          throw ModelTransportException('more than the expected $expectedSize bytes');
        }
        await raf.writeFrom(chunk);
        onProgress?.call(have);
      }
    } on ModelTransportException {
      await raf.close();
      await part.delete();
      rethrow;
    } finally {
      try {
        await raf.close();
      } catch (_) {}
    }
  }

  /// `bytes 100-199/1000` → 100; -1 when unreadable.
  static int _contentRangeStart(String? header) {
    final m = RegExp(r'bytes\s+(\d+)-').firstMatch(header ?? '');
    return m == null ? -1 : int.parse(m.group(1)!);
  }
}

/// A read-only view of a folder that already holds the models: dev runs and
/// integration tests (`--dart-define=OMR_MODELS_DIR=<dir>`), which must never
/// download 162 MB. Each file is looked for in [dir], `dir/omr_models/` and
/// `dir/ocr_models/`, so the main checkout's `assets/engine` covers all five.
/// Sizes are checked, not hashes; nothing is ever written.
class ModelFolderView implements ScanModelSource {
  ModelFolderView(this.dir, {ModelSet? set}) : set = set ?? homrModelSet;

  final Directory dir;
  final ModelSet set;
  final _states = StreamController<ModelStoreState>.broadcast();
  ModelStoreState _state = const ModelsAbsent();
  final _paths = <String, String>{};

  @override
  ModelStoreState get state => _state;

  @override
  Stream<ModelStoreState> get states => _states.stream;

  @override
  Future<ModelStoreState> ensure() async {
    final missing = <String>[];
    for (final f in set.files) {
      String? found;
      for (final sub in ['', 'omr_models/', 'ocr_models/']) {
        final file = File('${dir.path}/$sub${f.name}');
        if (await ModelStore._hasSize(file, f.size)) {
          found = file.path;
          break;
        }
      }
      if (found == null) {
        missing.add(f.name);
      } else {
        _paths[f.name] = found;
      }
    }
    final s = missing.isEmpty
        ? const ModelsReady()
        : ModelsFailed(ModelFailure.other, '${dir.path} lacks ${missing.join(', ')}');
    if (s != _state) {
      _state = s;
      _states.add(s);
    }
    return s;
  }

  @override
  Future<String?> resolve(String assetKey) async {
    final name = assetKey.split('/').last;
    if (set.byName(name) == null) return null;
    if (_state is! ModelsReady) await ensure();
    return _paths[name] ?? (throw ModelsNotReady(_state));
  }
}
