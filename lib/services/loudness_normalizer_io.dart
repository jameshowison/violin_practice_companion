import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:audio_decoder/audio_decoder.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/piece_media.dart';
import 'deferred_media_swaps_io.dart';
import 'loudness.dart';
import 'media_paths.dart';
import 'media_tools.dart';
import 'piece_media_store.dart';
import 'video_shrinker_io.dart';

/// Calls the native re-encoder: `levelAudio` on the media tools channel
/// (`ios/Runner/MediaToolsPlugin.swift`, `android/.../AudioLeveler.kt`):
/// the gain, then a peak limiter. [advanceFrames] (at [advanceRate] Hz)
/// moves the sound that much earlier, to undo an encoder's delay.
/// Returns `{bytes, clipped, limitedDb}`; throws [PlatformException] on failure.
typedef NativeLevelAudio = Future<Map<String, Object?>?> Function(
    String source, String destination, double gainDb,
    {int advanceFrames, double advanceRate});

/// How far a copy's sound sits from its source's, decoded as the app decodes
/// them: frames late (negative: early) at the decoded rate, or null if that
/// can't be told (no sound to compare, different rates, windows disagreeing).
typedef CheckTiming = Future<({int frames, double rate})?> Function(
    String source, String copy);

/// Measures a file: decodes it and returns its [Loudness], or null if it
/// can't be read.
typedef MeasureLoudness = Future<Loudness?> Function(String absolutePath);

/// Brings every recording to one loudness, [Loudness.targetLufs], the level
/// the rendered score is scaled to (`ScoreRenderer`), so switching between
/// the score and a recording, or between recordings, keeps the volume.
///
/// Each recording the user adds (imported, recorded, shared, synced) is
/// measured once. One within [Loudness.toleranceDb] of the target is left as
/// it is; any other is re-encoded with the gain that brings it there, by the
/// native `levelAudio`, as a new file in the medium's folder, which replaces
/// the old one at the next launch ([DeferredMediaSwaps]). The player's volume
/// can't do this: it only turns down, and AVPlayer ignores it on AirPlay.
///
/// The copy must keep the sound's timing, so the medium keeps its cached
/// alignment, and each one is checked: decoded as the app decodes it, against
/// the original. On iOS it matches to the sample (an m4a, an mp3 and video
/// tracks, 2026-12-09/10). Android's encoder came out 448 frames (10 ms)
/// late, so a copy that is off is made again with the sound moved by what was
/// measured, and checked again; one that still doesn't match is thrown away.
///
/// A file is remembered as measured by its path and size, so the launch pass
/// decodes nothing twice. A new copy is remembered as it is made; and since
/// a levelled file measures at the target, measuring one again would only
/// leave it alone.
class LoudnessNormalizer {
  LoudnessNormalizer({
    PieceMediaStore? store,
    NativeLevelAudio? nativeLevel,
    MeasureLoudness? measure,
    CheckTiming? checkTiming,
    Future<String> Function(String relativePath)? resolve,
    Future<bool> Function(String pieceId, PieceMedia media)? isSettled,
  })  : _store = store ?? PieceMediaStore(),
        _native = nativeLevel ?? _channelLevel,
        _measure = measure ?? _decodeAndMeasure,
        _checkTiming = checkTiming ?? decodeAndCompareTiming,
        _resolve = resolve ?? resolveMediaPath,
        _isSettled = isSettled ?? VideoShrinker.instance.isSettled {
    _swaps = DeferredMediaSwaps(
        keyPrefix: 'loudness',
        logTag: 'loudness',
        store: _store,
        resolve: _resolve);
  }

  static final LoudnessNormalizer instance = LoudnessNormalizer();

  /// After the video shrinker's pass (20 s), which a video waits for.
  static const Duration launchPassDelay = Duration(seconds: 30);

  /// The most a copy may be moved to make its timing match. Android's AAC
  /// encoder delays the sound 448 frames (10 ms). A larger offset was a
  /// source whose audio starts with an empty 80 ms edit, which Android's
  /// decoder skips and the player doesn't (the Book 1 video, 2026-12-10):
  /// "correcting" it put the sound 80 ms early against the picture.
  static const double maxAdvanceSeconds = 0.025;

  /// As for a shrink: a failure may be transient, but not retried forever.
  static const int maxAttempts = 3;

  /// The copy's name, next to the original: `level.mp4` for a video (its
  /// picture is copied in), `level.m4a` for sound alone.
  static const String levelledStem = 'level';

  static const String _measuredKey = 'loudness.measured';
  static const String _attemptsKey = 'loudness.attempts';
  static const String _mediaPrefix = 'pieceMedia.'; // PieceMediaStore's key prefix

  final PieceMediaStore _store;
  final NativeLevelAudio _native;
  final MeasureLoudness _measure;
  final CheckTiming _checkTiming;
  final Future<String> Function(String) _resolve;
  final Future<bool> Function(String, PieceMedia) _isSettled;
  late final DeferredMediaSwaps _swaps;

  Future<void> _queue = Future.value();

  /// Levels [media]'s sound in the background, one file at a time. Safe to
  /// call for any medium: one with no sound of its own, an asset, or one
  /// already measured is a no-op.
  void enqueue(String pieceId, PieceMedia media) {
    _queue = _queue.then((_) => levelNow(pieceId, media)).catchError((Object e) {
      debugPrint('[loudness] ${media.id}: $e');
    });
  }

  /// [enqueue] without the queue: returns once this one file is done.
  @visibleForTesting
  Future<void> levelNow(String pieceId, PieceMedia media) async {
    final audio = media.audio;
    if (audio == null || audio.isAsset || media.isSynthesized) return;
    // A copy this made, wherever it was made: one synced from another device
    // is new here, and a capped one (Galopede's demo, −23.5) would otherwise
    // be levelled again, its limiting stacked past maxLimitDb.
    if (_isLevelledCopy(audio.path)) return;
    // A video waits until its shrink is done and swapped in, or the two
    // passes would each replace the same file.
    if (!await _isSettled(pieceId, media)) return;

    final prefs = await SharedPreferences.getInstance();
    if (_swaps.pendingPaths(prefs).contains(audio.path)) return;
    final source = await _resolve(audio.path);
    final file = File(source);
    if (!await file.exists()) return;
    final fileKey = '${audio.path}|${await file.length()}';
    if (_measured(prefs).containsKey(fileKey)) return;
    final attempts = _attempts(prefs);
    if ((attempts[fileKey] ?? 0) >= maxAttempts) return;
    Future<void> recordAttempt() async {
      final latest = _attempts(prefs)..[fileKey] = (attempts[fileKey] ?? 0) + 1;
      await prefs.setString(_attemptsKey, jsonEncode(latest));
    }

    final loudness = await _measure(source);
    if (loudness == null) {
      await recordAttempt();
      return;
    }
    final gain = loudness.gainToTarget();
    if (gain == 0) {
      debugPrint('[loudness] ${media.id}: $loudness, left as is');
      await _remember(prefs, fileKey, 0);
      return;
    }

    final isVideo = media.video == audio;
    final target = _targetFor(audio.path, isVideo ? 'mp4' : 'm4a');
    final destination = await _resolve(target);
    Map<String, Object?>? outcome;
    var advance = 0;
    var advanceRate = 0.0;
    for (var pass = 1;; pass++) {
      try {
        outcome = await _native(source, destination, gain,
            advanceFrames: advance, advanceRate: advanceRate);
      } on MissingPluginException {
        return; // an older native build; nothing to remember
      } on PlatformException catch (e) {
        debugPrint('[loudness] ${media.id} failed: ${e.message}');
        await recordAttempt();
        return;
      }
      if (!await File(destination).exists()) {
        await recordAttempt();
        return;
      }
      final lag = await _checkTiming(source, destination);
      if (lag != null && lag.frames == 0) break;
      if (lag != null && lag.frames.abs() > lag.rate * maxAdvanceSeconds) {
        // Not an encoder's delay: the source's own timing is something the
        // decoder reads differently from the player (an empty edit before
        // the sound, say), and matching the decoder would move the sound
        // against the picture. Left as it is, for good.
        debugPrint('[loudness] ${media.id}: the copy is ${lag.frames} frames '
            'off at ${lag.rate.round()} Hz, more than an encoder delays; '
            'left as it is');
        await _deleteQuietly(destination);
        await _remember(prefs, fileKey, 0);
        return;
      }
      if (lag == null || pass == 2) {
        debugPrint('[loudness] ${media.id}: the copy\'s timing '
            '${lag == null ? "couldn't be checked" : 'is off by ${lag.frames} frames'}'
            ', not used');
        await _deleteQuietly(destination);
        await recordAttempt();
        return;
      }
      debugPrint('[loudness] ${media.id}: the copy is ${lag.frames} frames '
          'late at ${lag.rate.round()} Hz; making it again');
      advance += lag.frames;
      advanceRate = lag.rate;
    }
    final copy = File(destination);
    debugPrint('[loudness] ${media.id}: $loudness, '
        '${gain >= 0 ? '+' : ''}${gain.toStringAsFixed(1)} dB '
        '(peaks limited by ${((outcome?['limitedDb'] as num?) ?? 0).toStringAsFixed(1)} dB, '
        '${outcome?['clipped'] ?? 0} samples clipped) → $target; '
        'swapped in at next launch');
    await _remember(prefs, fileKey, gain);
    // The copy is at the target: never measured again.
    await _remember(prefs, '$target|${await copy.length()}', 0);
    await _swaps.record(prefs,
        pieceId: pieceId, mediaId: media.id, from: audio.path, to: target);
  }

  /// Points each levelled medium at its new file, and deletes the originals
  /// the previous launch's swaps retired. Call at launch, before any piece's
  /// media are read (after the shrinker's own swaps).
  Future<void> applyFinishedLevels() => _swaps.apply();

  /// After [launchPassDelay], queues every stored medium. The measured record
  /// keeps this to a quick no-op for files already done.
  void scheduleLaunchPass() {
    Timer(launchPassDelay, () async {
      try {
        final prefs = await SharedPreferences.getInstance();
        for (final key in prefs.getKeys()) {
          if (!key.startsWith(_mediaPrefix)) continue;
          final pieceId = key.substring(_mediaPrefix.length);
          for (final media in await _store.load(pieceId)) {
            enqueue(pieceId, media);
          }
        }
      } catch (e) {
        debugPrint('[loudness] launch pass failed: $e');
      }
    });
  }

  /// `level.<ext>` or `level_<n>.<ext>`: a name only [_targetFor] gives.
  static bool _isLevelledCopy(String path) {
    final name = path.substring(path.lastIndexOf('/') + 1);
    return RegExp('^$levelledStem(_\\d+)?\\.[a-z0-9]+\$').hasMatch(name);
  }

  /// `level.<ext>` in [path]'s folder, or `level_2.<ext>` if [path] is
  /// already that (a file levelled once, then changed by a sync).
  static String _targetFor(String path, String extension) {
    final slash = path.lastIndexOf('/');
    final folder = slash < 0 ? '' : path.substring(0, slash + 1);
    final plain = '$folder$levelledStem.$extension';
    return plain == path ? '$folder${levelledStem}_2.$extension' : plain;
  }

  Future<void> _remember(SharedPreferences prefs, String fileKey, double gain) async {
    final latest = _measured(prefs)..[fileKey] = double.parse(gain.toStringAsFixed(2));
    await prefs.setString(_measuredKey, jsonEncode(latest));
  }

  static Map<String, num> _measured(SharedPreferences prefs) {
    try {
      final raw = prefs.getString(_measuredKey);
      if (raw == null) return {};
      return (jsonDecode(raw) as Map).cast<String, num>();
    } catch (_) {
      return {};
    }
  }

  static Map<String, int> _attempts(SharedPreferences prefs) {
    try {
      final raw = prefs.getString(_attemptsKey);
      if (raw == null) return {};
      return (jsonDecode(raw) as Map).cast<String, int>();
    } catch (_) {
      return {};
    }
  }

  static Future<Loudness?> _decodeAndMeasure(String absolutePath) async {
    final pcm = await const AudioDecoder().decodeFile(absolutePath);
    if (pcm == null || pcm.samples.isEmpty) return null;
    final l = await compute(_measureIsolate, (pcm.samples, pcm.sampleRate));
    // On the channels' average, as Loudness is defined, whatever the
    // platform's mixdown: iOS's is 3 dB above it for stereo.
    final mixDb = 20 * math.log(pcm.mixGain) / math.ln10;
    return Loudness(l.lufs - mixDb, l.peakDb - mixDb);
  }

  static Loudness _measureIsolate((Float64List, double) args) =>
      Loudness.measure(args.$1, args.$2);

  static Future<void> _deleteQuietly(String path) async {
    try {
      await File(path).delete();
    } catch (_) {}
  }

  /// The default [CheckTiming]: decodes the source, keeps a few short
  /// windows of it, then decodes the copy and finds each window in it.
  static Future<({int frames, double rate})?> decodeAndCompareTiming(
      String source, String copy) async {
    final a = await const AudioDecoder().decodeFile(source);
    if (a == null) return null;
    final rate = a.sampleRate;
    final starts = windowStarts(a.samples.length, rate);
    final len = (rate * timingWindowSeconds).round();
    // Only the windows are kept: a long recording decoded twice at once
    // would be hundreds of MB.
    final windows = [
      for (final s in starts) Float64List.fromList(a.samples.sublist(s, s + len))
    ];
    final b = await const AudioDecoder().decodeFile(copy);
    if (b == null || b.sampleRate != rate) return null;
    final reach = (rate * timingReachSeconds).round();
    final spans = <Float64List>[];
    final usable = <Float64List>[];
    for (var i = 0; i < starts.length; i++) {
      final from = starts[i] - reach, to = starts[i] + len + reach;
      if (from < 0 || to > b.samples.length) continue;
      usable.add(windows[i]);
      spans.add(Float64List.fromList(b.samples.sublist(from, to)));
    }
    final frames = await compute(_lagIsolate, (usable, spans, reach));
    return frames == null ? null : (frames: frames, rate: rate);
  }

  /// How alike a window and the copy must be to place it: a copy only
  /// turned up and re-encoded matched at 0.9998 (Andantino, iOS).
  static const double _minMatch = 0.9;

  /// Each window is this long, and is looked for this far either side.
  static const double timingWindowSeconds = 0.25;
  static const double timingReachSeconds = 0.05;

  /// Where the windows start: five, spread through the middle of the sound.
  @visibleForTesting
  static List<int> windowStarts(int length, double rate) {
    final len = (rate * timingWindowSeconds).round();
    final reach = (rate * timingReachSeconds).round();
    if (length < len + 2 * reach) return const [];
    return [
      for (var k = 1; k <= 5; k++)
        (((length - len) * k / 6).round()).clamp(reach, length - len - reach)
    ];
  }

  static int? _lagIsolate((List<Float64List>, List<Float64List>, int) args) =>
      lagOf(args.$1, args.$2, args.$3);

  /// The lag at which each window best matches its span of the copy (span =
  /// window ± [reach]), if the windows that can be placed agree: at least
  /// two, and all but one of them. Null otherwise.
  ///
  /// The match is normalised (the correlation over both windows' energy), so
  /// the copy's gain doesn't matter and a louder stretch of a near-periodic
  /// tone can't win at the wrong lag, as it did raw: Andantino's violin was
  /// "found" 2283 frames early. A window whose best match is under
  /// [_minMatch] (silence, or the limiter's doing) is not counted.
  @visibleForTesting
  static int? lagOf(List<Float64List> windows, List<Float64List> spans, int reach) {
    final lags = <int>[];
    for (var w = 0; w < windows.length; w++) {
      final a = windows[w], b = spans[w];
      final n = a.length;
      var energyA = 0.0;
      for (final v in a) {
        energyA += v * v;
      }
      // Silence (−60 dBFS RMS or less) can't be placed.
      if (energyA / n < 1e-6) continue;
      var energyB = 0.0;
      for (var i = 0; i < n; i++) {
        energyB += b[i] * b[i];
      }
      var best = -1.0, at = 0;
      for (var d = 0; d <= 2 * reach; d++) {
        if (d > 0) {
          final gone = b[d - 1], come = b[d + n - 1];
          energyB += come * come - gone * gone;
        }
        if (energyB <= 0) continue;
        var sum = 0.0;
        for (var i = 0; i < n; i++) {
          sum += a[i] * b[d + i];
        }
        final match = sum / math.sqrt(energyA * energyB);
        if (match > best) {
          best = match;
          at = d - reach;
        }
      }
      if (best >= _minMatch) lags.add(at);
    }
    if (lags.length < 2) return null;
    final counts = <int, int>{};
    for (final l in lags) {
      counts[l] = (counts[l] ?? 0) + 1;
    }
    final top = counts.entries.reduce((x, y) => y.value > x.value ? y : x);
    return top.value >= 2 && top.value >= lags.length - 1 ? top.key : null;
  }

  static Future<Map<String, Object?>?> _channelLevel(
          String source, String destination, double gainDb,
          {int advanceFrames = 0, double advanceRate = 0}) =>
      MediaTools.channel.invokeMapMethod<String, Object?>('levelAudio', {
        'source': source,
        'destination': destination,
        'gainDb': gainDb,
        'advanceFrames': advanceFrames,
        'advanceRate': advanceRate,
      });
}
