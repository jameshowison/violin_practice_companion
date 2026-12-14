import 'package:flutter/material.dart';

import '../splash/stringlings_art.g.dart';

/// The piece menu's Fingerings icon: one stringling peeking over the red
/// A-string rule, as Playful draws it on an open string in the annotated
/// staff (`_paintStringling` in staff_view_verovio.dart): the head cut off by
/// the rule, three fingers of each hand curled over it.
///
/// Drawn in a 24×24 box like a Material icon; [size] scales it.
class StringlingPeekIcon extends StatelessWidget {
  const StringlingPeekIcon({super.key, this.size = 24});

  final double size;

  @override
  Widget build(BuildContext context) => SizedBox.square(
        dimension: size,
        child: const CustomPaint(painter: _PeekPainter()),
      );
}

class _PeekPainter extends CustomPainter {
  const _PeekPainter();

  static const _rule = Color(0xFFC62828);

  @override
  void paint(Canvas canvas, Size size) {
    final k = size.shortestSide / 24;
    canvas.save();
    canvas.scale(k);
    final ink = Paint()..color = kStringlingsPupil;
    const ruleTop = 17.0, ruleH = 3.0;

    // The head: an ellipse whose lower part is behind the rule.
    canvas.save();
    canvas.clipRect(const Rect.fromLTRB(0, 0, 24, ruleTop));
    canvas.drawOval(
        Rect.fromCenter(center: const Offset(12, 15.2), width: 16, height: 14.8),
        ink);
    final white = Paint()..color = kStringlingsEyeWhite;
    for (final x in const [9.3, 14.7]) {
      final eye =
          Rect.fromCenter(center: Offset(x, 13.6), width: 3.52, height: 4.4);
      canvas.save();
      canvas.clipPath(Path()..addOval(eye));
      canvas.drawOval(eye, white);
      canvas.drawCircle(Offset(x + 0.24, 14.5), 0.96, ink);
      canvas.restore();
    }
    canvas.restore();

    canvas.drawRRect(
        RRect.fromLTRBR(1, ruleTop, 23, ruleTop + ruleH,
            const Radius.circular(ruleH / 2)),
        Paint()..color = _rule);
    for (final x in const [4.18, 5.28, 6.38, 16.66, 17.76, 18.86]) {
      canvas.drawRRect(
          RRect.fromLTRBR(x, 16.47, x + 0.96, 16.47 + 2.78,
              const Radius.circular(0.48)),
          ink);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_PeekPainter oldDelegate) => false;
}
