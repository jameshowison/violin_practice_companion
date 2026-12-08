import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../models/chord_palette.dart';
import '../models/violin_string_palette.dart';
import '../services/two_string_chop.dart';

/// Label metrics as fractions of the swatch height, shared by the staff's chord
/// lane and the footer pills so the two are the same object at two sizes rather
/// than two things that merely look alike.
const chordLabelSizeFraction = 0.66;
const chordLabelInsetFraction = 0.34;

/// Corner radius as a fraction of the swatch height.
const chordSwatchRadiusFraction = 0.35;

/// Text style for a chord label on a swatch of [height] filled with [fill].
///
/// One weight and one size for the whole string: the degree and the chord name
/// are both things you read off the bar (`I` tells you the function, `(A)` tells
/// you which shape to grab), so neither is subordinate to the other.
TextStyle chordLabelStyle(double height, Color fill) => TextStyle(
      fontSize: height * chordLabelSizeFraction,
      height: 1.0,
      fontWeight: FontWeight.w700,
      color: ChordPalette.inkOn(fill),
    );

/// Paints the chord swatch — the one visual token shared by the staff's chord
/// lane and the "New chords" footer. Both go through here so a bar and its
/// diagram are matched by eye rather than by two independently maintained fills;
/// that lookup is the whole point of coloring them.
///
/// A flat fill in the degree's color, except degree III
/// ([ChordPalette.hatchedDegree]), which is drawn as diagonal hashes because it
/// pulls towards both II and IV and is rare enough that picking one would be
/// arbitrary.
///
/// Every swatch also gets a hairline edge in a darkened version of its own fill.
/// That is not decoration: the palette spans from saturated red to parchment, and
/// measured on the staff the parchment I bar was almost invisible against the
/// page — which defeats the whole purpose, since the bar exists to show a chord's
/// EXTENT. The edge defines the shape without touching the hue.
void paintChordSwatch(
  Canvas canvas,
  RRect rrect, {
  required int? degree,
  required bool minor,
}) {
  final fill = ChordPalette.of(degree, minor: minor);
  canvas.drawRRect(rrect, Paint()..color = fill);
  final r = rrect.outerRect;

  if (degree == ChordPalette.hatchedDegree) {
    final alt =
        minor ? ChordPalette.dim(ChordPalette.iiiAlt) : ChordPalette.iiiAlt;
    // Hash metrics scale off the swatch height, so they read the same on a
    // full-height lane bar and on a footer pill.
    final hatch = Paint()
      ..color = alt
      ..strokeWidth = r.height * 0.34
      ..style = PaintingStyle.stroke;
    canvas.save();
    canvas.clipRRect(rrect);
    for (var x = r.left - r.height; x < r.right + r.height; x += r.height) {
      canvas.drawLine(Offset(x, r.bottom), Offset(x + r.height, r.top), hatch);
    }
    canvas.restore();
  }

  final edgeWidth = (r.height * 0.07).clamp(1.0, 2.0);
  canvas.drawRRect(
    rrect.deflate(edgeWidth / 2),
    Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = edgeWidth
      ..color = ChordPalette.dim(ChordPalette.dim(fill)).withValues(alpha: 0.8),
  );
}

/// A labelled chord pill — the staff's chord bar as a standalone widget, sized to
/// its label.
///
/// Used as the "New chords" footer header so a diagram is topped by *the thing
/// you are looking for on the staff*, at the same size and in the same style,
/// rather than by a separate colour legend you have to translate.
class ChordPill extends StatelessWidget {
  /// Name first, e.g. `A (I)` ([chordLabelText]) — the same string the lane
  /// bar carries.
  final String label;
  final int? degree;
  final bool minor;

  /// Matches a chord lane bar at a typical zoom.
  final double height;

  const ChordPill({
    super.key,
    required this.label,
    required this.degree,
    required this.minor,
    this.height = 22,
  });

  @override
  Widget build(BuildContext context) {
    final fill = ChordPalette.of(degree, minor: minor);
    return SizedBox(
      height: height,
      child: CustomPaint(
        painter: _ChordSwatchPainter(degree, minor),
        child: Center(
          widthFactor: 1,
          child: Padding(
            padding: EdgeInsets.symmetric(
                horizontal: height * chordLabelInsetFraction),
            child: Text(label, style: chordLabelStyle(height, fill)),
          ),
        ),
      ),
    );
  }
}

class _ChordSwatchPainter extends CustomPainter {
  final int? degree;
  final bool minor;

  _ChordSwatchPainter(this.degree, this.minor);

  @override
  void paint(Canvas canvas, Size size) {
    paintChordSwatch(
      canvas,
      RRect.fromRectAndRadius(
        Offset.zero & size,
        Radius.circular(size.height * chordSwatchRadiusFraction),
      ),
      degree: degree,
      minor: minor,
    );
  }

  @override
  bool shouldRepaint(_ChordSwatchPainter old) =>
      old.degree != degree || old.minor != minor;
}

// ── Two-string chop bracket (docs/two-string-chops-plan.md) ────────────────

/// Style B (`[G5+2]`, the root's name before its chip) when true; style A
/// (`[5+2]`) when false. The one line to flip between them.
const chopShowsRootName = true;

/// Clear space between a chord bar's label and its chop bracket, of the bar.
const chopBracketGapFraction = 0.25;

/// One piece of the bracket: a run of text, or the root's chip, laid out
/// from the bracket's left edge with its centre at [dy] off the bar's centre.
typedef _ChopPart = ({TextPainter text, double left, double dy, Rect? chip});

/// The bracket's parts and width at [barHeight]: all sizes are fractions of
/// the bar, as the label's are, so a footer pill or a print can reuse it.
({List<_ChopPart> parts, double width}) _chopLayout(
    double barHeight, TwoStringChop chop, bool showRootName) {
  final h = barHeight;
  Color stringColour(ChopString s) =>
      ViolinStringPalette.byString[s == ChopString.g ? 'G' : 'D']!;
  // Slight fretboard offset, like the fingering lane: D up, G down.
  double lift(ChopString s) => (s == ChopString.d ? -1 : 1) * h * 0.125;
  TextPainter text(String s, double size, Color c) => TextPainter(
        text: TextSpan(
          text: s,
          style: TextStyle(
              fontSize: size, height: 1.0, fontWeight: FontWeight.w800, color: c),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout();

  final pad = h * 0.16; // backing's inner edge to the first and last part
  final gap = h * 0.1; // between the step and the root
  final chipSide = h * 0.67;
  final rootDy = lift(chop.rootString);
  final tag = text(chop.stepText, h * 0.5, stringColour(chop.otherString));
  final name = showRootName
      ? text(chop.rootDisplay, h * 0.54, const Color(0xFF1A1A1A))
      : null;
  final fret = text('${chop.rootFret}', h * 0.46, const Color(0xFFFFFFFF));

  final parts = <_ChopPart>[];
  var x = pad;
  void addTag() {
    parts.add((text: tag, left: x, dy: lift(chop.otherString), chip: null));
    x += tag.width;
  }

  void addRoot() {
    if (name != null) {
      parts.add((text: name, left: x, dy: rootDy, chip: null));
      x += name.width + h * 0.06;
    }
    final side = math.max(chipSide, fret.width + h * 0.2);
    parts.add((
      text: fret,
      left: x + (side - fret.width) / 2,
      dy: rootDy,
      chip: Rect.fromLTWH(x, rootDy - chipSide / 2, side, chipSide),
    ));
    x += side;
  }

  // A negative step is lower on the neck, so it comes first: `[−3 C5]`.
  if (chop.step < 0) {
    addTag();
    x += gap;
    addRoot();
  } else {
    addRoot();
    x += gap;
    addTag();
  }
  return (parts: parts, width: x + pad);
}

/// How wide [paintChopBracket] draws at [barHeight].
double chopBracketWidth(double barHeight, TwoStringChop chop,
        {bool showRootName = chopShowsRootName}) =>
    _chopLayout(barHeight, chop, showRootName).width;

/// Paints [chop]'s bracket on a chord bar [barHeight] tall: a white backing
/// (which keeps the string colours readable on any degree's fill), the
/// root's fret in a chip of its string's colour, the root's name before it
/// ([showRootName], style B) and the step to the other finger in the other
/// string's colour. [left] is the bracket's left edge, [centreY] the bar's
/// vertical centre.
void paintChopBracket(Canvas canvas, double left, double centreY,
    double barHeight, TwoStringChop chop,
    {bool showRootName = chopShowsRootName}) {
  final h = barHeight;
  final layout = _chopLayout(h, chop, showRootName);
  final backing = RRect.fromRectAndRadius(
    Rect.fromLTWH(left, centreY - h * 0.46, layout.width, h * 0.92),
    Radius.circular(h * 0.2),
  );
  canvas.drawRRect(backing, Paint()..color = const Color(0xFFFFFFFF));
  canvas.drawRRect(
    backing,
    Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0
      ..color = const Color(0x2E000000), // rgba(0,0,0,0.18)
  );
  final chipFill = Paint()
    ..color = ViolinStringPalette.byString[
        chop.rootString == ChopString.g ? 'G' : 'D']!;
  for (final p in layout.parts) {
    final chip = p.chip;
    if (chip != null) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
            chip.shift(Offset(left, centreY)), Radius.circular(h * 0.17)),
        chipFill,
      );
    }
    p.text.paint(canvas,
        Offset(left + p.left, centreY + p.dy - p.text.height / 2));
  }
}

/// What a chord bar [width] wide has room for, at its bar [height]: the
/// label and the chop bracket, the label alone, the chord's name alone
/// (the degree dropped), or nothing, where the colour carries it. Widths
/// are the laid-out text's; [bracketWidth] is null without a chop.
ChordBarFit chordBarFit({
  required double width,
  required double height,
  required double labelWidth,
  required double nameWidth,
  double? bracketWidth,
}) {
  final room = width - 2 * height * chordLabelInsetFraction;
  if (bracketWidth != null &&
      labelWidth + height * chopBracketGapFraction + bracketWidth <= room) {
    return ChordBarFit.labelAndChop;
  }
  if (labelWidth <= room) return ChordBarFit.label;
  if (nameWidth <= room) return ChordBarFit.name;
  return ChordBarFit.none;
}

enum ChordBarFit { labelAndChop, label, name, none }
