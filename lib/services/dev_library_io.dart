import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'piece_storage_io.dart';

/// Where `scripts/dev_library_sync.py` stages a changeset, under Documents.
const String devLibraryFolder = 'dev_library';

/// The changeset in [devLibraryFolder]: what this device lacks.
const String devLibraryChanges = 'changes.json';

/// The Documents folders the dev library carries, ids and layout as-is.
/// Mirrored by `FOLDERS` in `scripts/dev_library_sync.py`.
const List<String> devLibrarySyncedFolders = [
  'scanned_pieces',
  'editable_fixtures',
  'section_overrides',
  'media',
  'teacher_recordings',
  'scan_sources',
  'abc_sources',
  'source_originals',
  'instrument_layers',
];

/// The per-piece display settings the dev library carries
/// (`display.<name>.<pieceId>`, see `pieceDisplayPref`): how a mandolin piece's
/// frets are placed, a property of the repertoire. Layout settings — spacing,
/// view, annotations — stay per device. The sync script decides what travels
/// (`SYNCED_DISPLAY` there); this is for code that asks the same question,
/// such as the share bundle.
const Set<String> devLibrarySyncedDisplay = {'fretStyle'};

/// The app's half of the dev-library sync: applies a changeset staged in
/// `Documents/dev_library/` at launch, then deletes the staging folder.
///
/// All the deciding is done on the Mac (`scripts/dev_library_sync.py`): it
/// keeps what each device holds as a git branch in the library, merges
/// there, and stages only what this device lacks, as files under
/// `dev_library/<their path>` plus `changes.json`:
///
/// ```json
/// {"version": 3, "from": "<sha>", "to": "<sha>",
///  "files":  ["scanned_pieces/x.musicxml", …],   // move into place
///  "delete": ["media/p/m1/source.mp4", …],
///  "titles": {"<pieceId>": "Title" | null},
///  "media":  {"<pieceId>": {"<mediaId>": {…row…} | null}},
///  "prefs":  {"display.fretStyle.<id>": "…" | null,
///             "mediaAlignment.<key>": "…" | null, "pieceLibrary": "…" | null}}
/// ```
///
/// The app stays the only writer of its own data. Applying twice is
/// harmless: a file already moved is skipped, everything else is a set.
/// The library is a private sibling repo copied on over the cable, so a
/// release build ships none of it and a store install never has a changeset
/// to find; that absence is the whole gate. Not `kDebugMode`: physical-device
/// installs are release builds, where the library is wanted most.
class DevLibraryApplier {
  DevLibraryApplier({Directory? root}) : _root = root;

  Directory? _root;

  static const _libraryKey = 'pieceLibrary'; // PieceLibraryStore's key
  static const _mediaPrefix = 'pieceMedia.'; // PieceMediaStore's key prefix

  /// The old sync's records (its three-way merge base and staging stamp).
  /// The first changeset proves the device is on the new sync, which reads
  /// the base once (to rebuild a git base) and never again.
  static const _oldPrefs = ['devLibrary.base', 'devLibrary.ingestedStamp'];

  /// Null when nothing is staged: the normal case, and the only one a
  /// released app will ever see.
  Future<DevLibraryReport?> apply() async {
    final docs = _root ??= await getApplicationDocumentsDirectory();
    final stage = Directory('${docs.path}/$devLibraryFolder');
    if (!await stage.exists()) return null;
    final changesFile = File('${stage.path}/$devLibraryChanges');
    if (!await changesFile.exists()) {
      // A staged library from the old sync, or a push that never finished:
      // nothing here is current.
      debugPrint('[dev_library] staging without $devLibraryChanges; removed');
      await _deleteStaging(stage);
      return null;
    }
    final changes =
        jsonDecode(await changesFile.readAsString()) as Map<String, dynamic>;
    final prefs = await SharedPreferences.getInstance();
    final report = DevLibraryReport();

    for (final rel in _strings(changes['files'])) {
      if (!_safe(rel)) continue;
      final src = File('${stage.path}/$rel');
      if (!await src.exists()) {
        report.missing++; // moved by an earlier, interrupted launch
        continue;
      }
      final target = File('${docs.path}/$rel');
      await target.parent.create(recursive: true);
      // A move within one disk: instant, and it keeps the file's time, which
      // the next sync's listing relies on to know the file without copying
      // it back.
      await src.rename(target.path);
      report.written++;
    }
    for (final rel in _strings(changes['delete'])) {
      if (!_safe(rel)) continue;
      final target = File('${docs.path}/$rel');
      if (await target.exists()) await target.delete();
      report.deleted++;
    }

    final prefChanges = (changes['prefs'] as Map?) ?? const {};
    for (final MapEntry(:key, :value) in prefChanges.entries) {
      final name = key as String;
      if (!_prefAllowed(name)) continue;
      value == null
          ? await prefs.remove(name)
          : await prefs.setString(name, value as String);
      report.prefs++;
    }

    final media = (changes['media'] as Map?) ?? const {};
    for (final MapEntry(key: pieceId, value: rows) in media.entries) {
      await _applyRows(prefs, pieceId as String, (rows as Map).cast());
      report.prefs += rows.length;
    }

    final titles = ((changes['titles'] as Map?) ?? const {}).cast<String, String?>();
    final storage = PieceStorage(root: docs);
    if (titles.isNotEmpty) {
      await _writeTitles(docs, titles);
      report.titles += titles.length;
    }
    // Reconciles the title index with the files now present (drops rows
    // whose file went, adds files that came).
    if (titles.isNotEmpty || report.written + report.deleted > 0) {
      await storage.loadScannedPieces();
    }

    for (final key in _oldPrefs) {
      await prefs.remove(key);
    }
    await _deleteStaging(stage);
    debugPrint('[dev_library] $report');
    return report;
  }

  /// Merges one piece's media rows: keeps this device's order, replacing or
  /// dropping changed rows, then appends new rows in the changeset's order.
  static Future<void> _applyRows(SharedPreferences prefs, String pieceId,
      Map<String, Object?> changes) async {
    final prefKey = '$_mediaPrefix$pieceId';
    final current = _decodeList(prefs.getString(prefKey));
    final next = <Object?>[
      for (final row in current)
        if (!changes.containsKey(_idOf(row)))
          row
        else if (changes[_idOf(row)] != null)
          changes[_idOf(row)],
      for (final MapEntry(:key, :value) in changes.entries)
        if (value != null && !current.any((r) => _idOf(r) == key)) value,
    ];
    next.isEmpty
        ? await prefs.remove(prefKey)
        : await prefs.setString(prefKey, jsonEncode(next));
  }

  static Future<void> _deleteStaging(Directory stage) async {
    try {
      await stage.delete(recursive: true);
    } catch (e) {
      debugPrint('[dev_library] could not delete staging: $e');
    }
  }

  /// A path inside one of the synced folders, never outside Documents.
  static bool _safe(String rel) {
    final parts = rel.split('/');
    return parts.length > 1 &&
        devLibrarySyncedFolders.contains(parts.first) &&
        !parts.contains('..') &&
        !parts.contains('');
  }

  /// Only the prefs the sync carries, so a bad changeset can't touch others.
  static bool _prefAllowed(String key) =>
      key == _libraryKey ||
      key.startsWith('mediaAlignment.') ||
      (key.startsWith('display.') &&
          devLibrarySyncedDisplay.contains(key.split('.')[1]));

  static Iterable<String> _strings(Object? list) =>
      list is List ? list.whereType<String>() : const [];

  // ── scanned_pieces/index.json ─────────────────────────────────────────────

  static Future<Map<String, String>> _readTitles(Directory docs) async {
    final file = File('${docs.path}/scanned_pieces/index.json');
    if (!await file.exists()) return {};
    try {
      final rows =
          (jsonDecode(await file.readAsString()) as Map)['pieces'] as List;
      return {
        for (final r in rows)
          (r as Map)['id'] as String: (r['title'] as String?) ?? '',
      };
    } catch (_) {
      return {};
    }
  }

  /// Sets (or, for null, drops) titles in the index, keeping its order and
  /// appending new ids. [PieceStorage.loadScannedPieces] then reconciles it
  /// with the files actually present.
  static Future<void> _writeTitles(
      Directory docs, Map<String, String?> changes) async {
    final current = await _readTitles(docs);
    final rows = <Map<String, String>>[
      for (final MapEntry(key: id, value: title) in current.entries)
        if (!changes.containsKey(id))
          {'id': id, 'title': title}
        else if (changes[id] != null)
          {'id': id, 'title': changes[id]!},
      for (final MapEntry(key: id, value: title) in changes.entries)
        if (title != null && !current.containsKey(id))
          {'id': id, 'title': title},
    ];
    final file = File('${docs.path}/scanned_pieces/index.json');
    await file.parent.create(recursive: true);
    await file.writeAsString(jsonEncode({'version': 2, 'pieces': rows}));
  }

  static String _idOf(Object? row) => (row as Map)['id'] as String;

  static List<Object?> _decodeList(String? raw) {
    if (raw == null) return const [];
    try {
      return [
        for (final r in jsonDecode(raw) as List)
          if (r is Map && r['id'] is String) r,
      ];
    } catch (_) {
      return const [];
    }
  }
}

/// What one apply did, printed as a single `[dev_library]` log line so a sync
/// can be confirmed from the log without looking at the screen.
class DevLibraryReport {
  int written = 0, deleted = 0, missing = 0, titles = 0, prefs = 0;

  @override
  String toString() => 'applied: $written files written, $deleted deleted, '
      '$titles titles, $prefs settings'
      '${missing == 0 ? '' : ', $missing already in place'}';
}
