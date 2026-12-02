import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'launch_timing.dart';
import 'piece_storage_io.dart';

/// Where `scripts/push_dev_library.sh` stages a library, under Documents.
const String devLibraryFolder = 'dev_library';

/// The Documents folders a dev library mirrors, ids and layout as-is.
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

/// The per-piece display settings a dev library carries
/// (`display.<name>.<pieceId>`, see `pieceDisplayPref`): how a mandolin piece's
/// frets are placed, a property of the repertoire. Layout settings — spacing,
/// view, annotations — stay per device, since a phone and an iPad want them
/// different. (`numbers`, the per-piece violin/mandolin choice, went when the
/// instruments became separate settings.)
const Set<String> devLibrarySyncedDisplay = {'fretStyle'};

/// Cached score-to-audio alignments (`MediaAlignmentStore`, one pref per
/// alignment key) travel too: they are computed per device, and two devices
/// aligning the same recording with different builds otherwise play it with
/// different highlight timing. Carried as the pref's raw JSON string, not its
/// decoded value, so Dart and Python fingerprint it byte-for-byte alike — the
/// two languages print some doubles differently (`1e-05` vs `0.00001`).
const String devLibraryAlignmentPrefix = 'mediaAlignment.';

/// What marks an exercise's score: its recipe field
/// (`ExerciseRecipe.miscellaneousField`).
const String devLibraryExerciseMarker = 'name="stringlings-exercise"';

/// The ids of the exercises among [root]'s `scanned_pieces/` (plan.md §8,
/// Phase 5). Exercises are app content, not library content: each device
/// makes its own (for its own player's instrument), and they regenerate from
/// their recipes, so the dev library carries none of them. Mirrored by
/// `exercise_ids` in `scripts/pull_dev_library.sh`.
Future<Set<String>> devLibraryExerciseIds(Directory root) async {
  final dir = Directory('${root.path}/scanned_pieces');
  if (!await dir.exists()) return {};
  final ids = <String>{};
  await for (final f in dir.list()) {
    if (f is! File || !f.path.endsWith('.musicxml')) continue;
    try {
      if ((await f.readAsString()).contains(devLibraryExerciseMarker)) {
        final name = f.path.split('/').last;
        ids.add(name.substring(0, name.length - '.musicxml'.length));
      }
    } catch (_) {}
  }
  return ids;
}

/// Whether sync key [key] (`file:media/<id>/…`, `title:<id>`,
/// `display:fretStyle.<id>`, `alignment:media:<id>:<mediaId>`, …) belongs to
/// one of [pieceIds]: one of its parts, split on `:`, `/` and `.`, is the
/// id. Ids are `slug_timestamp`, so no other part is ever one. Mirrored by
/// `belongs_to` in `scripts/pull_dev_library.sh`.
bool devLibraryKeyBelongsTo(String key, Set<String> pieceIds) =>
    pieceIds.isNotEmpty && key.split(RegExp(r'[:/.]')).any(pieceIds.contains);

/// The push half of the dev-library sync: merges a library staged in
/// `Documents/dev_library/` into this device's own Documents and prefs.
///
/// The library is a private sibling repo kept OUTSIDE the app and copied on
/// over the cable (`scripts/sync_dev_library.sh`), so a release build ships
/// none of it and a store install never has a `state.json` to find — that
/// absence is the whole gate. Not `kDebugMode`: physical-device installs are
/// release builds, and that is where the library is wanted most.
///
/// Everything is a three-way merge per item — a file, a media row, a title, or
/// the library blob — between the library (L), this device (D) and the
/// fingerprints recorded at this device's last sync (the base, B):
///
///   L == D          in sync
///   D == B, L != B  the library moved on: apply L (write or delete)
///   L == B, D != B  this device moved on: keep D for the next pull
///   all differ      conflict: keep D, warn, and leave B so the pull sees it
///
/// The pull half is `scripts/pull_dev_library.sh`, which applies the same
/// table the other way. The two must fingerprint identically — see [fnv1a]
/// and [canonicalJson], mirrored in that script.
class DevLibraryIngester {
  /// [skipUnchanged]: return at once when the staging folder is exactly as it
  /// was at the last conflict-free ingest — see [_stagedStamp]. What the app
  /// does at launch; tests that re-ingest the same staging leave it off.
  ///
  /// [deleteStagingWhenSettled]: once an ingest ends with no conflicts, delete
  /// the staging folder. What the app does at launch: by then every staged
  /// file is either in Documents or deliberately not, and the base records
  /// the library, so the copy is dead weight — a whole second library, on an
  /// iPad several hundred MB of video. The next push stages afresh. With a
  /// conflict it stays, so each launch retries until a pull settles it.
  DevLibraryIngester({
    Directory? root,
    this.skipUnchanged = false,
    this.deleteStagingWhenSettled = false,
  }) : _root = root;

  Directory? _root;
  final bool skipUnchanged;
  final bool deleteStagingWhenSettled;

  static const _baseKey = 'devLibrary.base';

  /// The staging stamp of the last ingest that ended with no conflicts.
  static const _stampKey = 'devLibrary.ingestedStamp';
  static const _libraryKey = 'pieceLibrary'; // PieceLibraryStore's key
  static const _mediaPrefix = 'pieceMedia.'; // PieceMediaStore's key prefix
  static const _displayPrefix = 'display.'; // pieceDisplayPref's key prefix

  /// Null when no library has been staged — the normal case, and the only one
  /// a released app will ever see.
  Future<DevLibraryReport?> ingest() async {
    final docs = _root ??= await getApplicationDocumentsDirectory();
    final stage = Directory('${docs.path}/$devLibraryFolder');
    final stateFile = File('${stage.path}/state.json');
    if (!await stateFile.exists()) return null;

    final prefs = await SharedPreferences.getInstance();
    final stamp = await _stagedStamp(stage);
    if (skipUnchanged && prefs.getString(_stampKey) == stamp) {
      debugPrint('[dev_library] staging unchanged since last merge; skipped');
      // The stamp is only kept after a conflict-free merge, so this staging is
      // settled: a device that merged it before deletion existed sheds it here.
      if (deleteStagingWhenSettled) await _deleteStaging(stage);
      return null;
    }

    final storage = PieceStorage(root: docs);
    // Normalise the title cache first, so this side reads the same index the
    // pull script will.
    await storage.loadScannedPieces();

    final state =
        jsonDecode(await stateFile.readAsString()) as Map<String, dynamic>;
    LaunchTiming.mark('  ingest: state.json + index read');
    final lib = await _snapshot(stage, _stateValues(state),
        only: await _readManifest(stage));
    LaunchTiming.mark('  ingest: library snapshot (${lib.fps.length} keys)');
    final dev = await _snapshot(docs, await _deviceValues(docs, prefs));
    LaunchTiming.mark('  ingest: device snapshot (${dev.fps.length} keys)');
    final base = _decodeBase(prefs.getString(_baseKey));
    // Exercises on either side are left out entirely: never written, never
    // deleted, never in the base ([devLibraryExerciseIds]).
    final exercises = {
      ...await devLibraryExerciseIds(docs),
      ...await devLibraryExerciseIds(stage),
    };

    final report = DevLibraryReport();
    final nextBase = <String, String>{};
    final apply = <String>[];

    for (final key in {...lib.fps.keys, ...dev.fps.keys, ...base.keys}) {
      if (devLibraryKeyBelongsTo(key, exercises)) {
        report.skipped++;
        continue;
      }
      final l = lib.fps[key], d = dev.fps[key];
      var b = base[key];
      // A fresh device's library blob is just the first-launch seed: when the
      // library HAS one, take it rather than calling it a conflict. Only then —
      // with no library blob, the device's is the only copy there is.
      if (key == _libraryKey && b == null && l != null) b = d;
      // Likewise a number setting this device chose before display settings
      // travelled: the library's wins the first time the two meet.
      if (key.startsWith('display:') && b == null && l != null) b = d;
      // And an alignment this device computed before alignments travelled:
      // the library's wins, so two devices that disagree converge on one
      // instead of each pull overwriting the other's.
      if (key.startsWith('alignment:') && b == null && l != null) b = d;
      if (l == d) {
        if (l != null) nextBase[key] = l;
      } else if (d == b) {
        apply.add(key);
        if (l != null) nextBase[key] = l;
      } else {
        if (l == b) {
          report.kept++;
        } else {
          report.conflicts.add(key);
        }
        if (b != null) nextBase[key] = b;
      }
    }

    await _apply(apply,
        stage: stage, docs: docs, lib: lib, prefs: prefs, storage: storage,
        report: report);
    LaunchTiming.mark('  ingest: applied ${apply.length}');
    await prefs.setString(_baseKey, jsonEncode(nextBase));
    // Skipping is only sound when the base now equals the library on every
    // key, which is exactly "no conflicts": then the same staging can apply
    // nothing next time, whatever this device does meanwhile. A conflict
    // leaves the base behind the library, so keep merging until a pull
    // settles it.
    report.conflicts.isEmpty
        ? await prefs.setString(_stampKey, stamp)
        : await prefs.remove(_stampKey);
    debugPrint('[dev_library] $report');
    if (deleteStagingWhenSettled && report.conflicts.isEmpty) {
      await _deleteStaging(stage);
    }
    return report;
  }

  static Future<void> _deleteStaging(Directory stage) async {
    try {
      await stage.delete(recursive: true);
    } catch (e) {
      // Left for next launch; the stamp makes that a quick skip.
      debugPrint('[dev_library] could not delete staging: $e');
    }
  }

  Future<void> _apply(
    List<String> keys, {
    required Directory stage,
    required Directory docs,
    required _Snapshot lib,
    required SharedPreferences prefs,
    required PieceStorage storage,
    required DevLibraryReport report,
  }) async {
    final titles = <String, String?>{};
    // pieceId -> mediaId -> the library's row, or null to drop it.
    final rows = <String, Map<String, Object?>>{};

    for (final key in keys) {
      final present = lib.fps.containsKey(key);
      final value = lib.values[key];
      present ? report.written++ : report.deleted++;
      if (key.startsWith('file:')) {
        final rel = key.substring(5);
        final target = File('${docs.path}/$rel');
        if (present) {
          await target.parent.create(recursive: true);
          await File('${stage.path}/$rel').copy(target.path);
        } else if (await target.exists()) {
          await target.delete();
        }
      } else if (key.startsWith('title:')) {
        titles[key.substring(6)] = present ? value as String : null;
      } else if (key.startsWith('media:')) {
        final [pieceId, mediaId] = key.substring(6).split('/');
        (rows[pieceId] ??= {})[mediaId] = present ? value : null;
      } else if (key.startsWith('display:')) {
        final prefKey = '$_displayPrefix${key.substring(8)}';
        present
            ? await prefs.setString(prefKey, value as String)
            : await prefs.remove(prefKey);
      } else if (key.startsWith('alignment:')) {
        final prefKey = '$devLibraryAlignmentPrefix${key.substring(10)}';
        present
            ? await prefs.setString(prefKey, value as String)
            : await prefs.remove(prefKey);
      } else if (key == _libraryKey) {
        present
            ? await prefs.setString(_libraryKey, jsonEncode(value))
            : await prefs.remove(_libraryKey);
      }
    }

    for (final MapEntry(key: pieceId, value: changes) in rows.entries) {
      final prefKey = '$_mediaPrefix$pieceId';
      final current = _decodeList(prefs.getString(prefKey));
      final next = <Object?>[
        // Keep this device's order, replacing or dropping changed rows...
        for (final row in current)
          if (!changes.containsKey(_idOf(row)))
            row
          else if (changes[_idOf(row)] != null)
            changes[_idOf(row)],
        // ...then append the library's new rows in the library's order.
        for (final MapEntry(:key, :value) in changes.entries)
          if (value != null && !current.any((r) => _idOf(r) == key)) value,
      ];
      next.isEmpty
          ? await prefs.remove(prefKey)
          : await prefs.setString(prefKey, jsonEncode(next));
    }

    if (titles.isNotEmpty) {
      await _writeTitles(docs, titles);
      await storage.loadScannedPieces(); // drops rows whose file is gone
    }
  }

  // ── Snapshots ─────────────────────────────────────────────────────────────

  /// Fingerprints of every synced file under [root], plus the prefs-held
  /// [values] (already keyed `title:` / `media:` / `display:` /
  /// `alignment:` / `pieceLibrary`).
  ///
  /// [only], when given, limits the files to those paths: the staged library's
  /// manifest (see [_readManifest]).
  Future<_Snapshot> _snapshot(
      Directory root, Map<String, Object?> values, {Set<String>? only}) async {
    final fps = <String, String>{};
    for (final folder in devLibrarySyncedFolders) {
      final dir = Directory('${root.path}/$folder');
      if (!await dir.exists()) continue;
      await for (final entity in dir.list(recursive: true)) {
        if (entity is! File) continue;
        final rel = entity.path.substring(root.path.length + 1);
        if (_ignored(rel)) continue;
        if (only != null && !only.contains(rel)) continue;
        fps['file:$rel'] = await fileFingerprint(rel, entity);
      }
    }
    for (final MapEntry(:key, :value) in values.entries) {
      fps[key] = 'j${fnv1a(utf8.encode(canonicalJson(value)))}';
    }
    return _Snapshot(fps, values);
  }

  /// Size and mtime of `state.json` and `manifest.json`. Every push writes a
  /// fresh manifest, so any push moves this; a launch with nothing new pushed
  /// does not. Two stats instead of fingerprinting every staged and local file
  /// — that full merge cost ~97ms on the phone (~0.5s on the simulator) on
  /// every launch, nearly all of the piece-list spinner.
  static Future<String> _stagedStamp(Directory stage) async {
    final parts = <String>[];
    for (final name in ['state.json', 'manifest.json']) {
      final f = File('${stage.path}/$name');
      if (!await f.exists()) {
        parts.add('-');
        continue;
      }
      final st = await f.stat();
      parts.add('${st.size}@${st.modified.microsecondsSinceEpoch}');
    }
    return parts.join(' ');
  }

  /// The files the last push actually sent, from the staging folder's
  /// `manifest.json` (`{"files": [relative paths]}`), or null when there is no
  /// manifest (a push from before it existed): then every staged file counts.
  ///
  /// Needed because the push can no longer clear the staging folder first.
  /// `devicectl copy to --remove-existing-content` did that, and on iOS 27 it
  /// emptied the WHOLE app container — Documents and the prefs plist — not just
  /// the destination folder. Without it, a file deleted from the library stays
  /// behind in staging; the manifest is what says it is gone.
  static Future<Set<String>?> _readManifest(Directory stage) async {
    final file = File('${stage.path}/manifest.json');
    if (!await file.exists()) return null;
    try {
      final files = (jsonDecode(await file.readAsString()) as Map)['files'];
      return {for (final f in files as List) f as String};
    } catch (_) {
      return null;
    }
  }

  static bool _ignored(String rel) =>
      rel == 'scanned_pieces/index.json' ||
      rel.split('/').last.startsWith('.');

  /// Library side: `state.json` is `{titles, pieceMedia, display, alignments,
  /// pieceLibrary}`, `display` keyed `<name>.<pieceId>`, `alignments` keyed by
  /// alignment key with the pref's raw string as the value.
  static Map<String, Object?> _stateValues(Map<String, dynamic> state) => {
        for (final MapEntry(:key, :value)
            in ((state['titles'] as Map?) ?? {}).entries)
          'title:$key': value,
        for (final MapEntry(key: pieceId, value: list)
            in ((state['pieceMedia'] as Map?) ?? {}).entries)
          for (final row in list as List) 'media:$pieceId/${_idOf(row)}': row,
        for (final MapEntry(:key, :value)
            in ((state['display'] as Map?) ?? {}).entries)
          if (_syncedDisplay(key as String) && value is String)
            'display:$key': value,
        for (final MapEntry(:key, :value)
            in ((state['alignments'] as Map?) ?? {}).entries)
          if (value is String) 'alignment:$key': value,
        if (state['pieceLibrary'] != null) _libraryKey: state['pieceLibrary'],
      };

  /// Device side: the same things, read from where the app keeps them.
  static Future<Map<String, Object?>> _deviceValues(
      Directory docs, SharedPreferences prefs) async {
    final values = <String, Object?>{};
    for (final MapEntry(:key, :value) in (await _readTitles(docs)).entries) {
      if (value.isNotEmpty) values['title:$key'] = value;
    }
    for (final key in prefs.getKeys()) {
      if (!key.startsWith(_mediaPrefix)) continue;
      final pieceId = key.substring(_mediaPrefix.length);
      for (final row in _decodeList(prefs.getString(key))) {
        values['media:$pieceId/${_idOf(row)}'] = row;
      }
    }
    for (final key in prefs.getKeys()) {
      if (!key.startsWith(_displayPrefix)) continue;
      final rest = key.substring(_displayPrefix.length);
      final value = prefs.get(key);
      if (_syncedDisplay(rest) && value is String) values['display:$rest'] = value;
    }
    for (final key in prefs.getKeys()) {
      if (!key.startsWith(devLibraryAlignmentPrefix)) continue;
      final value = prefs.get(key);
      if (value is String) {
        values['alignment:${key.substring(devLibraryAlignmentPrefix.length)}'] =
            value;
      }
    }
    final library = prefs.getString(_libraryKey);
    if (library != null) {
      try {
        values[_libraryKey] = jsonDecode(library);
      } catch (_) {}
    }
    return values;
  }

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

  // ── Helpers ───────────────────────────────────────────────────────────────

  /// `<name>.<pieceId>` for a [devLibrarySyncedDisplay] name.
  static bool _syncedDisplay(String rest) {
    final dot = rest.indexOf('.');
    return dot > 0 &&
        devLibrarySyncedDisplay.contains(rest.substring(0, dot));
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

  static Map<String, String> _decodeBase(String? raw) {
    if (raw == null) return {};
    try {
      return (jsonDecode(raw) as Map).cast<String, String>();
    } catch (_) {
      return {};
    }
  }
}

class _Snapshot {
  _Snapshot(this.fps, this.values);
  final Map<String, String> fps;
  final Map<String, Object?> values;
}

/// Media and scan images are compared by size — hashing tens of MB on every
/// launch buys nothing a re-recording or re-scan wouldn't also change.
/// Everything else (scores, sections) is small and hashed.
Future<String> fileFingerprint(String rel, File file) async =>
    rel.startsWith('media/') ||
            rel.startsWith('teacher_recordings/') ||
            rel.startsWith('scan_sources/')
        ? 's${await file.length()}'
        : 'h${fnv1a(await file.readAsBytes())}';

/// 32-bit FNV-1a, as lowercase hex. Stable across runs and languages, unlike
/// `String.hashCode`; `scripts/pull_dev_library.sh` implements the same.
String fnv1a(List<int> bytes) {
  var h = 0x811c9dc5;
  for (final b in bytes) {
    h = ((h ^ b) * 0x01000193) & 0xffffffff;
  }
  return h.toRadixString(16);
}

/// JSON with object keys sorted and no whitespace — what Python's
/// `json.dumps(v, sort_keys=True, separators=(',', ':'), ensure_ascii=False)`
/// produces, so both sides fingerprint a decoded value identically.
String canonicalJson(Object? v) {
  if (v is Map) {
    final keys = [for (final k in v.keys) k as String]..sort();
    return '{${keys.map((k) => '${jsonEncode(k)}:${canonicalJson(v[k])}').join(',')}}';
  }
  if (v is List) return '[${v.map(canonicalJson).join(',')}]';
  return jsonEncode(v);
}

/// What one ingest did, printed as a single `[dev_library]` log line so a sync
/// can be confirmed from the log without looking at the screen.
class DevLibraryReport {
  int written = 0, deleted = 0, kept = 0;

  /// Keys left out because they belong to an exercise.
  int skipped = 0;
  final List<String> conflicts = [];

  @override
  String toString() => '$written written, $deleted deleted, '
      '$kept local changes awaiting pull'
      '${skipped == 0 ? '' : ', $skipped exercise keys left out'}'
      '${conflicts.isEmpty ? '' : '; CONFLICTS (kept this device\'s): ${conflicts.join(', ')}'}';
}
