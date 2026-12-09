import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

/// Which edge of the trimmer's bracket.
enum TrimEdge { start, end }

/// A bracket over a recording of [duration] seconds: [start] < [end], at
/// least [minGap] apart, inside 0…[duration].
@immutable
class TrimWindow {
  final double start;
  final double end;
  final double duration;

  /// The shortest window the trimmer allows: a second is shorter than any
  /// tune, and keeps the two handles from landing on each other.
  static const double minGap = 1.0;

  /// Within this of 0 or the end counts as "not trimmed there".
  static const double edgeSlack = 0.05;

  const TrimWindow._(this.start, this.end, this.duration);

  /// The window as stored (null: that end untrimmed), clamped into range.
  factory TrimWindow.initial(
      {double? start, double? end, required double duration}) {
    final d = math.max(0.0, duration);
    final gap = math.min(minGap, d);
    final e = (end ?? d).clamp(gap, d).toDouble();
    final s = (start ?? 0).clamp(0.0, e - gap).toDouble();
    return TrimWindow._(s, e, d);
  }

  TrimWindow get whole => TrimWindow._(0, duration, duration);

  double get length => end - start;

  double edge(TrimEdge which) => which == TrimEdge.start ? start : end;

  /// [which] edge moved to [seconds], clamped so the other edge, the gap and
  /// the recording's bounds all hold.
  TrimWindow withEdge(TrimEdge which, double seconds) {
    final gap = math.min(minGap, duration);
    return which == TrimEdge.start
        ? TrimWindow._(seconds.clamp(0.0, end - gap).toDouble(), end, duration)
        : TrimWindow._(
            start, seconds.clamp(start + gap, duration).toDouble(), duration);
  }

  /// What `MediaActions.setContentWindow` stores: null for an end left where
  /// the recording itself starts or stops, so that end goes back to being
  /// inferred from the audio.
  ({double? start, double? end}) get stored => (
        start: start <= edgeSlack ? null : _round(start),
        end: end >= duration - edgeSlack ? null : _round(end),
      );

  static double _round(double s) => (s * 100).round() / 100;

  @override
  bool operator ==(Object other) =>
      other is TrimWindow &&
      other.start == start &&
      other.end == end &&
      other.duration == duration;

  @override
  int get hashCode => Object.hash(start, end, duration);

  @override
  String toString() => 'TrimWindow($start–$end of $duration)';
}

/// Seeks a player no faster than it can answer: one seek in flight, and of
/// the requests made meanwhile only the latest, sent when it lands.
///
/// The native players seek exactly (AVPlayer with zero tolerance, ExoPlayer
/// to the exact frame), and a drag asks for a position every frame; queueing
/// every one of them would leave the sound trailing the finger by seconds.
class ThrottledSeeker {
  ThrottledSeeker(this._seek, {this.onLanded});

  final Future<void> Function(Duration position) _seek;

  /// After each seek, with the position it went to and how long it took.
  final void Function(Duration position, Duration took)? onLanded;

  Duration? _pending;
  bool _busy = false;
  Completer<void>? _idle;

  bool get busy => _busy;

  /// A request is waiting for the seek in flight; checked from [onLanded] to
  /// tell the last landing from one about to be superseded.
  bool get hasPending => _pending != null;

  /// Seeks to [position], now or as soon as the seek in flight lands.
  /// Completes once the player has caught up with the latest request.
  Future<void> request(Duration position) {
    _pending = position;
    if (_busy) return (_idle ??= Completer<void>()).future;
    return _drain();
  }

  Future<void> _drain() async {
    _busy = true;
    try {
      while (_pending != null) {
        final next = _pending!;
        _pending = null;
        final watch = Stopwatch()..start();
        try {
          await _seek(next);
        } catch (e) {
          debugPrint('ThrottledSeeker: seek to $next failed — $e');
        }
        onLanded?.call(next, watch.elapsed);
      }
    } finally {
      _busy = false;
      final idle = _idle;
      _idle = null;
      idle?.complete();
    }
  }
}
