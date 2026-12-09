import 'dart:math' as math;

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';

import '../services/recording_loudness.dart';
import '../services/trim_window.dart';

/// The trimmer's strip: the whole recording's loudness, a yellow bracket over
/// the part kept, and a grab tab under each edge.
///
/// In the manner of the Photos and Voice Memos trimmers, with one change: the
/// tabs hang BELOW the strip, the start's off to the left of its edge and the
/// end's off to the right, so the finger that holds one sits under the
/// waveform rather than on it, and the two never overlap however close the
/// edges get. The strip is inset by a tab's width at each side so a tab at
/// the very start or end of the recording is still on screen.
///
/// The strip only reports the finger: the screen clamps, snaps and seeks.
class TrimStrip extends StatefulWidget {
  const TrimStrip({
    super.key,
    required this.envelope,
    required this.window,
    this.playheadSeconds,
    this.activeEdge,
    required this.onEdgeDragStart,
    required this.onEdgeDragUpdate,
    required this.onEdgeDragEnd,
    required this.onTap,
  });

  /// Null while it is measured, or when the file couldn't be decoded: the
  /// bracket still works over a flat strip.
  final LoudnessEnvelope? envelope;
  final TrimWindow window;
  final double? playheadSeconds;
  final TrimEdge? activeEdge;

  final ValueChanged<TrimEdge> onEdgeDragStart;

  /// How far the finger moved, in seconds, and how many seconds one logical
  /// pixel is (for a snap tolerance in pixels).
  final void Function(TrimEdge edge, double deltaSeconds, double secondsPerPixel)
      onEdgeDragUpdate;
  final ValueChanged<TrimEdge> onEdgeDragEnd;

  /// A tap on the strip away from either edge: play from there.
  final ValueChanged<double> onTap;

  static const double stripHeight = 64;
  static const double tabHeight = 44;
  static const double tabWidth = 44;
  static const double height = stripHeight + tabHeight;

  /// How near an edge a finger on the strip itself still takes it.
  static const double grabSlop = 28;

  static const Color bracketYellow = Color(0xFFFFC21A);

  @override
  State<TrimStrip> createState() => _TrimStripState();
}

class _TrimStripState extends State<TrimStrip> {
  TrimEdge? _dragging;
  double _width = 0;

  double get _inner => math.max(1, _width - 2 * TrimStrip.tabWidth);
  double get _secondsPerPixel =>
      widget.window.duration <= 0 ? 0 : widget.window.duration / _inner;
  double _xOf(double seconds) => widget.window.duration <= 0
      ? TrimStrip.tabWidth
      : TrimStrip.tabWidth + seconds / widget.window.duration * _inner;
  double _secondsAt(double x) => ((x - TrimStrip.tabWidth) * _secondsPerPixel)
      .clamp(0.0, widget.window.duration)
      .toDouble();

  /// The edge a finger at [p] takes hold of, or null.
  TrimEdge? _edgeAt(Offset p) {
    final sx = _xOf(widget.window.start), ex = _xOf(widget.window.end);
    if (p.dy >= TrimStrip.stripHeight) {
      if (p.dx >= sx - TrimStrip.tabWidth - 8 && p.dx <= sx + 4) {
        return TrimEdge.start;
      }
      if (p.dx >= ex - 4 && p.dx <= ex + TrimStrip.tabWidth + 8) {
        return TrimEdge.end;
      }
      return null;
    }
    final ds = (p.dx - sx).abs(), de = (p.dx - ex).abs();
    if (math.min(ds, de) > TrimStrip.grabSlop) return null;
    // Both in reach (a short window): the side of the bracket the finger is
    // on decides, so either can still be pulled outwards.
    if (ds == de) return p.dx < sx ? TrimEdge.start : TrimEdge.end;
    return ds < de ? TrimEdge.start : TrimEdge.end;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return LayoutBuilder(builder: (context, constraints) {
      _width = constraints.maxWidth;
      final sx = _xOf(widget.window.start), ex = _xOf(widget.window.end);
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        // From the finger's first touch, so the edge doesn't lag it by the
        // touch slop.
        dragStartBehavior: DragStartBehavior.down,
        onHorizontalDragDown: (d) => _dragging = _edgeAt(d.localPosition),
        onHorizontalDragStart: (_) {
          final edge = _dragging;
          if (edge != null) widget.onEdgeDragStart(edge);
        },
        onHorizontalDragUpdate: (d) {
          final edge = _dragging;
          if (edge == null) return;
          widget.onEdgeDragUpdate(
              edge, d.delta.dx * _secondsPerPixel, _secondsPerPixel);
        },
        onHorizontalDragEnd: (_) => _endDrag(),
        onHorizontalDragCancel: _endDrag,
        onTapUp: (d) {
          if (d.localPosition.dy < TrimStrip.stripHeight &&
              _edgeAt(d.localPosition) == null) {
            widget.onTap(_secondsAt(d.localPosition.dx));
          }
        },
        child: SizedBox(
          height: TrimStrip.height,
          width: double.infinity,
          child: Stack(children: [
            Positioned.fill(
              child: CustomPaint(
                painter: _StripPainter(
                  envelope: widget.envelope,
                  window: widget.window,
                  playhead: widget.playheadSeconds,
                  active: widget.activeEdge,
                  wave: scheme.onSurface.withValues(alpha: 0.75),
                  ground: scheme.surfaceContainerHighest,
                  grip: const Color(0xFF7A5600),
                ),
              ),
            ),
            // Findable, and announced, but transparent to the finger: the
            // GestureDetector above takes every touch.
            _tabMarker(const Key('trim_tab_start'), 'Start handle',
                sx - TrimStrip.tabWidth),
            _tabMarker(const Key('trim_tab_end'), 'End handle', ex),
          ]),
        ),
      );
    });
  }

  Widget _tabMarker(Key key, String label, double left) => Positioned(
        left: left,
        top: TrimStrip.stripHeight,
        width: TrimStrip.tabWidth,
        height: TrimStrip.tabHeight,
        child: IgnorePointer(
          child: Semantics(label: label, child: SizedBox.expand(key: key)),
        ),
      );

  void _endDrag() {
    final edge = _dragging;
    _dragging = null;
    if (edge != null) widget.onEdgeDragEnd(edge);
  }
}

class _StripPainter extends CustomPainter {
  _StripPainter({
    required this.envelope,
    required this.window,
    required this.playhead,
    required this.active,
    required this.wave,
    required this.ground,
    required this.grip,
  });

  final LoudnessEnvelope? envelope;
  final TrimWindow window;
  final double? playhead;
  final TrimEdge? active;
  final Color wave, ground, grip;

  @override
  void paint(Canvas canvas, Size size) {
    const pad = TrimStrip.tabWidth, h = TrimStrip.stripHeight;
    final inner = math.max(1.0, size.width - 2 * pad);
    final d = window.duration;
    double xOf(double s) => d <= 0 ? pad : pad + s / d * inner;
    final strip = Rect.fromLTWH(pad, 0, inner, h);

    canvas.drawRRect(
        RRect.fromRectAndRadius(strip, const Radius.circular(6)),
        Paint()..color = ground);

    // One bar per 3 px, mirrored about the middle, as Voice Memos draws.
    final env = envelope;
    if (env != null && d > 0) {
      final paint = Paint()
        ..color = wave
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round;
      const step = 3.0;
      final mid = h / 2;
      for (var x = pad + 1.5; x < pad + inner; x += step) {
        final t0 = (x - pad - step / 2) / inner * d;
        final t1 = (x - pad + step / 2) / inner * d;
        final level = env.meanBetween(math.max(0, t0), t1);
        final half = math.max(1.0, level * (h / 2 - 6));
        canvas.drawLine(Offset(x, mid - half), Offset(x, mid + half), paint);
      }
    }

    final sx = xOf(window.start), ex = xOf(window.end);

    // Dim what is cut.
    final dim = Paint()..color = Colors.black.withValues(alpha: 0.45);
    canvas.save();
    canvas.clipRRect(RRect.fromRectAndRadius(strip, const Radius.circular(6)));
    if (sx > pad) canvas.drawRect(Rect.fromLTRB(pad, 0, sx, h), dim);
    if (ex < pad + inner) {
      canvas.drawRect(Rect.fromLTRB(ex, 0, pad + inner, h), dim);
    }
    canvas.restore();

    // The bracket: top and bottom rails, an edge bar at each end, and a tab
    // hanging from each edge bar, outwards.
    const yellow = TrimStrip.bracketYellow;
    final rail = Paint()..color = yellow;
    canvas.drawRect(Rect.fromLTRB(sx, 0, ex, 3), rail);
    canvas.drawRect(Rect.fromLTRB(sx, h - 3, ex, h), rail);
    _edge(canvas, sx, TrimEdge.start);
    _edge(canvas, ex, TrimEdge.end);

    final p = playhead;
    if (p != null && d > 0) {
      final x = xOf(p.clamp(0, d).toDouble());
      canvas.drawRect(Rect.fromLTWH(x - 2, 2, 4, h - 4),
          Paint()..color = Colors.black.withValues(alpha: 0.5));
      canvas.drawRect(
          Rect.fromLTWH(x - 1, 2, 2, h - 4), Paint()..color = Colors.white);
    }
  }

  void _edge(Canvas canvas, double x, TrimEdge which) {
    const h = TrimStrip.stripHeight,
        tw = TrimStrip.tabWidth,
        th = TrimStrip.tabHeight;
    final isActive = active == which;
    final fill = Paint()
      ..color = isActive
          ? Color.lerp(TrimStrip.bracketYellow, Colors.orange, 0.35)!
          : TrimStrip.bracketYellow;
    // Edge bar, centred on the time it marks.
    canvas.drawRect(Rect.fromLTRB(x - 2.5, 0, x + 2.5, h), fill);
    // The tab: flush with the edge bar on its inner side, rounded outside.
    final left = which == TrimEdge.start ? x + 2.5 - tw : x - 2.5;
    final tab = Rect.fromLTWH(left, h - 1, tw, th - 3);
    canvas.drawRRect(
      RRect.fromRectAndCorners(
        tab,
        bottomLeft: const Radius.circular(12),
        bottomRight: const Radius.circular(12),
        topLeft: which == TrimEdge.start
            ? const Radius.circular(12)
            : Radius.zero,
        topRight:
            which == TrimEdge.end ? const Radius.circular(12) : Radius.zero,
      ),
      fill,
    );
    // Grip: two short lines, the iOS trimmer's.
    final g = Paint()
      ..color = grip
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    final c = tab.center;
    for (final dx in [-4.0, 4.0]) {
      canvas.drawLine(
          Offset(c.dx + dx, c.dy - 8), Offset(c.dx + dx, c.dy + 8), g);
    }
  }

  @override
  bool shouldRepaint(_StripPainter old) =>
      old.envelope != envelope ||
      old.window != window ||
      old.playhead != playhead ||
      old.active != active ||
      old.wave != wave ||
      old.ground != ground;
}
