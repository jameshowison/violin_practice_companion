import 'package:musicxml_tools/musicxml_tools.dart';

import 'chord_voicer.dart';

/// Which of the two low strings a chop's root is on.
enum ChopString { g, d }

/// A mandolin chop: a two-finger shape on the G and D strings, the chord's
/// root and one other chord tone (docs/two-string-chops-plan.md).
///
/// Named from the root: [step] is the fret step from the root's finger to
/// the other finger, so `+2` is G = D5 + G7 and `−3` is C = G5 + D2. The
/// other finger is on the other string, always.
class TwoStringChop {
  final ChopString rootString;
  final int rootFret;
  final int otherFret;

  /// The root as the chord name spells it (`G`, `Bb`, `F#`).
  final String rootName;

  const TwoStringChop({
    required this.rootString,
    required this.rootFret,
    required this.otherFret,
    required this.rootName,
  });

  ChopString get otherString =>
      rootString == ChopString.g ? ChopString.d : ChopString.g;

  int get step => otherFret - rootFret;

  /// `+2`, `+0`, `−3`: a real minus sign (U+2212).
  String get stepText => step < 0 ? '−${-step}' : '+$step';

  /// The root's name with ♭ and ♯ (`B♭`), as the bracket prints it.
  String get rootDisplay =>
      rootName.replaceAll('b', '♭').replaceAll('#', '♯');

  /// The bracket as text: `[G5+2]`, `[−3 C5]`, or without the root's name
  /// (style A) `[5+2]`, `[−3 5]`. A negative step comes first, since that
  /// finger is lower on the neck.
  String bracketText({bool showRootName = true}) {
    final root = '${showRootName ? rootDisplay : ''}$rootFret';
    return step < 0 ? '[$stepText $root]' : '[$root$stepText]';
  }

  @override
  bool operator ==(Object other) =>
      other is TwoStringChop &&
      other.rootString == rootString &&
      other.rootFret == rootFret &&
      other.otherFret == otherFret &&
      other.rootName == rootName;

  @override
  int get hashCode => Object.hash(rootString, rootFret, otherFret, rootName);

  @override
  String toString() => 'TwoStringChop(${bracketText()})';
}

/// The chop for [chord], or null when its root or quality won't parse.
///
/// Every chord with a known quality gets one (the plan's rule):
/// 1. root on the D string (fret 1–7) with the 5th below it on the G string;
/// 2. otherwise root on the G string (always fret 3–7) with the 3rd above on
///    the D string, if it is fretted and the chord has a 3rd;
/// 3. otherwise the 5th above on the D string.
/// Only the triad counts: sevenths and sixths are ignored, a slash chord
/// chops on its root, a suspended chord (no 3rd) on its 5th.
TwoStringChop? chopFor(ChordSymbol chord) {
  final pcs = chord.pitchClasses;
  if (pcs == null) return null;
  final intervals = chord.quality!.intervals;
  final fifth = intervals.where((i) => i >= 6 && i <= 8).firstOrNull;
  final third = intervals.where((i) => i == 3 || i == 4).firstOrNull;
  final root = pcs.first;
  final g = ChordVoicer.gdae[0], d = ChordVoicer.gdae[1];

  if (fifth != null) {
    final r = (root - d) % 12;
    if (r >= 1 && r <= 7) {
      return TwoStringChop(
          rootString: ChopString.d,
          rootFret: r,
          // The 5th an octave down, on G: `r + t − 5` for G and D a fifth apart.
          otherFret: r + fifth + (d - g) - 12,
          rootName: chord.rootName);
    }
  }
  final r = (root - g) % 12;
  // `r + t − 7`: the tone t above the root on G, found on D, 7 above G.
  if (third != null && r + third - (d - g) >= 1) {
    return TwoStringChop(
        rootString: ChopString.g,
        rootFret: r,
        otherFret: r + third - (d - g),
        rootName: chord.rootName);
  }
  // No 5th either (no quality today): nothing to pair the root with.
  if (fifth == null) return null;
  return TwoStringChop(
      rootString: ChopString.g,
      rootFret: r,
      otherFret: r + fifth - (d - g),
      rootName: chord.rootName);
}
