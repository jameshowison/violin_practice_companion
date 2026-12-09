import 'dart:math' as math;

import 'package:audio_decoder/audio_decoder.dart';
import 'package:flutter/foundation.dart';
import 'package:score_sync/score_sync.dart';

import '../models/piece_media.dart';
import 'media_paths.dart';

/// How loud a recording is over time, for the trimmer's strip
/// (`RecordingAlignmentScreen`), and the moments an edge snaps to.
///
/// [levels] are 0–1 per [hopSeconds]: RMS in decibels below the recording's
/// own loud level, so a quiet phone take draws as tall as a loud one and the
/// silences between phrases still show. [snapPoints] are where sound starts
/// (onsets, and the end of a silence) and where it stops (the start of a
/// silence), sorted.
@immutable
class LoudnessEnvelope {
  final Float32List levels;
  final double hopSeconds;
  final double durationSeconds;
  final List<double> snapPoints;

  const LoudnessEnvelope({
    required this.levels,
    required this.hopSeconds,
    required this.durationSeconds,
    this.snapPoints = const [],
  });

  /// [levels] and [snapPoints] of mono [samples] at [sampleRate].
  ///
  /// Onsets come from score_sync's [AudioEnergyEnvelopeExtractor] (the same
  /// detector the aligner's diagnostics use), thinned to [onsetSpacing] so a
  /// fast passage doesn't make every pixel a snap point.
  factory LoudnessEnvelope.fromSamples(
    Float64List samples,
    double sampleRate, {
    double hopSeconds = 0.02,
    double rangeDb = 50,
    double onsetSpacing = 0.25,
  }) {
    final duration = sampleRate <= 0 ? 0.0 : samples.length / sampleRate;
    final hop = math.max(1, (hopSeconds * sampleRate).round());
    final frames = samples.isEmpty ? 0 : (samples.length / hop).ceil();
    final rms = Float64List(frames);
    for (var f = 0; f < frames; f++) {
      final start = f * hop;
      final end = math.min(start + hop, samples.length);
      var sum = 0.0;
      for (var i = start; i < end; i++) {
        sum += samples[i] * samples[i];
      }
      rms[f] = end > start ? math.sqrt(sum / (end - start)) : 0;
    }
    final actualHop = sampleRate <= 0 ? hopSeconds : hop / sampleRate;
    final levels = levelsFromRms(rms, rangeDb: rangeDb);
    final onsets = const AudioEnergyEnvelopeExtractor().detectOnsetTimes(
        EnergyEnvelope(rms, actualHop),
        minSpacingSeconds: onsetSpacing);
    final silences = silenceEdges(levels, actualHop);
    final points = <double>{...onsets, ...silences}.toList()..sort();
    return LoudnessEnvelope(
      levels: levels,
      hopSeconds: actualHop,
      durationSeconds: duration,
      snapPoints: points,
    );
  }

  /// The average level in [fromSeconds, toSeconds), for drawing one column
  /// of a strip that has fewer pixels than [levels] has frames. (The peak
  /// would draw every column of a busy tune full height.)
  double meanBetween(double fromSeconds, double toSeconds) {
    if (levels.isEmpty || hopSeconds <= 0) return 0;
    final (a, b) = _frames(fromSeconds, toSeconds);
    var sum = 0.0;
    for (var i = a; i < b; i++) {
      sum += levels[i];
    }
    return sum / (b - a);
  }

  (int, int) _frames(double fromSeconds, double toSeconds) {
    final a = (fromSeconds / hopSeconds).floor().clamp(0, levels.length - 1);
    final b = (toSeconds / hopSeconds).ceil().clamp(a + 1, levels.length);
    return (a, b);
  }

  /// The loudest level in [fromSeconds, toSeconds).
  double peakBetween(double fromSeconds, double toSeconds) {
    if (levels.isEmpty || hopSeconds <= 0) return 0;
    final (a, b) = _frames(fromSeconds, toSeconds);
    var peak = 0.0;
    for (var i = a; i < b; i++) {
      if (levels[i] > peak) peak = levels[i];
    }
    return peak;
  }
}

/// RMS frames to 0–1: decibels relative to the 98th-percentile frame (the
/// recording's loud level, not one click), with [rangeDb] below it at 0.
@visibleForTesting
Float32List levelsFromRms(Float64List rms, {double rangeDb = 50}) {
  final out = Float32List(rms.length);
  if (rms.isEmpty) return out;
  final sorted = Float64List.fromList(rms)..sort();
  final loud = sorted[((sorted.length - 1) * 0.98).round()];
  if (loud <= 0) return out;
  for (var i = 0; i < rms.length; i++) {
    final r = rms[i];
    if (r <= 0) continue;
    final db = 20 * math.log(r / loud) / math.ln10;
    out[i] = ((db + rangeDb) / rangeDb).clamp(0.0, 1.0).toDouble();
  }
  return out;
}

/// Where a silence starts and where it ends: [levels] below [threshold] for
/// at least [minSilenceSeconds]. A recording that starts or ends silent has
/// no edge there (0 and the end are edges already).
@visibleForTesting
List<double> silenceEdges(Float32List levels, double hopSeconds,
    {double threshold = 0.3, double minSilenceSeconds = 0.3}) {
  if (hopSeconds <= 0) return const [];
  final minFrames = math.max(1, (minSilenceSeconds / hopSeconds).round());
  final edges = <double>[];
  var runStart = -1;
  void closeRun(int end) {
    if (runStart < 0) return;
    if (end - runStart >= minFrames) {
      if (runStart > 0) edges.add(runStart * hopSeconds);
      if (end < levels.length) edges.add(end * hopSeconds);
    }
    runStart = -1;
  }

  for (var i = 0; i < levels.length; i++) {
    if (levels[i] < threshold) {
      if (runStart < 0) runStart = i;
    } else {
      closeRun(i);
    }
  }
  closeRun(levels.length);
  return edges;
}

/// The point of [points] (sorted) nearest [seconds], if one is within
/// [tolerance]; null otherwise.
double? snapTarget(double seconds, List<double> points, double tolerance) {
  if (points.isEmpty || tolerance <= 0) return null;
  // Binary search for the first point >= seconds.
  var lo = 0, hi = points.length;
  while (lo < hi) {
    final mid = (lo + hi) >> 1;
    if (points[mid] < seconds) {
      lo = mid + 1;
    } else {
      hi = mid;
    }
  }
  double? best;
  for (final i in [lo - 1, lo]) {
    if (i < 0 || i >= points.length) continue;
    final d = (points[i] - seconds).abs();
    if (d <= tolerance && (best == null || d < (best - seconds).abs())) {
      best = points[i];
    }
  }
  return best;
}

/// Decodes a medium's sound and measures it, once per file per launch.
///
/// Reads [PieceMedia.analysis] (the file the content window's seconds count
/// in: for a user's recording the same file that plays), else the audio.
/// Works for imported and recorded files and for bundled assets alike, via
/// the same decoder the aligner uses (`MediaPlaybackService._runAlignment`).
/// Kept in memory only: an envelope is ~50 KB for a few minutes, and a decode
/// is a second or two, so a disk cache isn't worth a file format yet.
class RecordingLoudness {
  RecordingLoudness({AudioDecoderBase? decoder})
      : _decoder = decoder ?? const AudioDecoder();

  final AudioDecoderBase _decoder;
  static final Map<MediaRef, LoudnessEnvelope> _cache = {};

  Future<LoudnessEnvelope?> envelopeFor(PieceMedia media) async {
    final ref = media.analysis ?? media.audio;
    if (ref == null) return null;
    final cached = _cache[ref];
    if (cached != null) return cached;
    try {
      final path = await absolutePathOf(ref);
      final pcm = path != null
          ? await _decoder.decodeFile(path)
          : await _decoder.decodeBytes(await readMediaBytes(ref),
              extension: ref.extension);
      if (pcm == null || pcm.samples.isEmpty) return null;
      final envelope = LoudnessEnvelope.fromSamples(pcm.samples, pcm.sampleRate);
      if (_cache.length > 8) _cache.remove(_cache.keys.first);
      return _cache[ref] = envelope;
    } catch (e) {
      debugPrint('RecordingLoudness: could not measure $ref — $e');
      return null;
    }
  }
}
