import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/piece_media.dart';
import 'piece_media_store.dart';

/// Replacing a medium's file with a better copy of itself, made in the
/// background during one session: [record] the finished copy, and [apply]
/// points the medium at it at the next launch, before any piece is open.
/// Used by `VideoShrinker` (a smaller picture) and `LoudnessNormalizer` (the
/// sound at the common loudness).
///
/// **Why at launch.** Pointing the medium at the new file mid-session would
/// reload the transport under whoever is playing it
/// (`_MediaTransport.didUpdateWidget` compares media by value), and the
/// session-long media list would then hand the old paths back to the next
/// edit. The original is deleted one launch later still, once nothing can be
/// holding its path: a session that read the media list before the swap
/// landed would otherwise find its file gone mid-play.
class DeferredMediaSwaps {
  DeferredMediaSwaps({
    required String keyPrefix,
    required this.logTag,
    required this.store,
    required this.resolve,
  })  : _readyKey = '$keyPrefix.ready',
        _retiredKey = '$keyPrefix.retired';

  /// For the debug log, e.g. `video_shrink`.
  final String logTag;
  final String _readyKey;
  final String _retiredKey;
  final PieceMediaStore store;
  final Future<String> Function(String relativePath) resolve;

  static const String _mediaPrefix = 'pieceMedia.'; // PieceMediaStore's key prefix

  /// Remembers that [to] is ready to replace [from] in medium [mediaId].
  Future<void> record(SharedPreferences prefs,
      {required String pieceId,
      required String mediaId,
      required String from,
      required String to}) async {
    final list = ready(prefs)
      ..add({'pieceId': pieceId, 'mediaId': mediaId, 'from': from, 'to': to});
    await prefs.setString(_readyKey, jsonEncode(list));
  }

  /// Every file a swap is waiting on, either end of it.
  Set<String> pendingPaths(SharedPreferences prefs) => {
        for (final e in ready(prefs)) ...[
          if (e['from'] is String) e['from'] as String,
          if (e['to'] is String) e['to'] as String,
        ],
      };

  /// Points each medium a finished copy belongs to at its new file, and
  /// deletes the originals the previous launch's swaps retired. Call at
  /// launch, before any piece's media are read.
  ///
  /// Checks the medium still names the original first: in between, it may
  /// have been deleted, or replaced by a dev-library sync. Then the new file
  /// is the orphan and is the one removed.
  Future<void> apply() async {
    final prefs = await SharedPreferences.getInstance();
    await _deleteRetired(prefs);
    final entries = ready(prefs);
    if (entries.isEmpty) return;
    final retired = prefs.getStringList(_retiredKey) ?? [];
    for (final entry in entries) {
      final pieceId = entry['pieceId'] as String?;
      final mediaId = entry['mediaId'] as String?;
      final from = entry['from'] as String?;
      final to = entry['to'] as String?;
      if (pieceId == null || mediaId == null || from == null || to == null) continue;
      final fromRef = MediaRef.appFile(from);
      final toRef = MediaRef.appFile(to);
      final media =
          (await store.load(pieceId)).where((m) => m.id == mediaId).firstOrNull;
      final names = media == null
          ? const <MediaRef?>[]
          : [media.audio, media.analysis, media.video];
      final newFile = File(await resolve(to));
      try {
        if (names.contains(fromRef) && await newFile.exists()) {
          await store.update(pieceId, media!.withFileReplaced(fromRef, toRef));
          retired.add(from);
          debugPrint('[$logTag] $mediaId now plays $to');
        } else if (!names.contains(toRef) && await newFile.exists()) {
          await newFile.delete();
        }
      } catch (e) {
        debugPrint('[$logTag] swap for $mediaId failed: $e');
      }
    }
    await prefs.setStringList(_retiredKey, retired);
    await prefs.remove(_readyKey);
  }

  /// Deletes retired originals that no stored medium names any more. One a
  /// row names again (a dev-library sync can bring the old row back) is kept.
  Future<void> _deleteRetired(SharedPreferences prefs) async {
    final retired = prefs.getStringList(_retiredKey);
    if (retired == null || retired.isEmpty) return;
    final named = <String>{};
    for (final key in prefs.getKeys()) {
      if (!key.startsWith(_mediaPrefix)) continue;
      for (final m in await store.load(key.substring(_mediaPrefix.length))) {
        for (final ref in [m.audio, m.analysis, m.video]) {
          if (ref != null && !ref.isAsset) named.add(ref.path);
        }
      }
    }
    for (final path in retired) {
      if (named.contains(path)) continue;
      try {
        final file = File(await resolve(path));
        if (await file.exists()) await file.delete();
      } catch (e) {
        debugPrint('[$logTag] could not delete $path: $e');
      }
    }
    await prefs.remove(_retiredKey);
  }

  /// The swaps recorded and not yet applied.
  List<Map<String, dynamic>> ready(SharedPreferences prefs) {
    try {
      final raw = prefs.getString(_readyKey);
      if (raw == null) return [];
      return (jsonDecode(raw) as List).cast<Map<String, dynamic>>();
    } catch (_) {
      return [];
    }
  }
}
