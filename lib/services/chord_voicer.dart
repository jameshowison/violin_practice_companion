import 'package:musicxml_tools/musicxml_tools.dart';

import '../models/chord_shape.dart';

/// Works out chord shapes on four strings tuned in fifths (G D A E: the
/// mandolin and the violin) from a chord's pitches, for chords the shape
/// library doesn't have and for the voicing palette (plan.md §8, 2.3–2.4).
///
/// Frets are counted in semitones, so for the violin a "fret" is how far
/// above the open string the finger stops it: 2 is a high 1st finger, 4 a
/// high 2nd. First position only: frets 0 to 7 (the 4th finger reaches the
/// next string's open note).
class ChordVoicer {
  ChordVoicer._();

  static const gdae = [55, 62, 69, 76];

  /// Shapes for [chord], best first, at most [limit]. [violinHand] keeps
  /// only what a violinist's fingers can stop together ([_violinPlayable]). A mandolin is strummed
  /// across all four courses, so [allStrings] (its default) sounds every
  /// string; a fiddle plays two or three neighbouring strings
  /// ([allStrings] false), and then a string may be left out at either
  /// edge. Empty for a chord whose quality the app doesn't know.
  static List<ChordShape> voicings(
    ChordSymbol chord, {
    List<int> openMidi = gdae,
    bool allStrings = true,
    bool violinHand = false,
    int maxFret = 7,
    int limit = 6,
  }) {
    final pcs = chord.pitchClasses;
    if (pcs == null) return const [];
    final root = pcs.first;
    final third = [
      for (final i in chord.quality!.intervals)
        if (i == 3 || i == 4) (root + i) % 12,
    ].firstOrNull;
    final seventh = [
      for (final i in chord.quality!.intervals)
        if (i == 10 || i == 11 || i == 9) (root + i) % 12,
    ].firstOrNull;

    // Each string's options: the chord tones in reach, or (fiddle) silent.
    final options = [
      for (final open in openMidi)
        [
          for (var f = 0; f <= maxFret; f++)
            if (pcs.contains((open + f) % 12)) f,
          if (!allStrings) null,
        ],
    ];

    final scored = <(ChordShape, double)>[];
    void walk(int s, List<int?> frets) {
      if (s == openMidi.length) {
        final score = violinHand && !_violinPlayable(frets)
            ? null
            : _score(frets, openMidi, root, third, seventh, pcs, allStrings);
        if (score != null) {
          scored.add((ChordShape(chord.label, [...frets]), score));
        }
        return;
      }
      for (final f in options[s]) {
        frets.add(f);
        walk(s + 1, frets);
        frets.removeLast();
      }
    }

    walk(0, []);
    scored.sort((a, b) => b.$2.compareTo(a.$2));
    return [for (final (shape, _) in scored.take(limit)) shape];
  }

  /// How good [frets] is as a beginner's chord, or null when it can't be
  /// played or isn't the chord: it needs the root, the third (a power or
  /// sus chord excepted) and any seventh or sixth, and its stopped notes
  /// must sit under four fingers.
  static double? _score(List<int?> frets, List<int> openMidi, int root,
      int? third, int? seventh, List<int> pcs, bool allStrings) {
    final sounded = [
      for (var i = 0; i < frets.length; i++)
        if (frets[i] != null) (string: i, fret: frets[i]!),
    ];
    if (sounded.length < (allStrings ? frets.length : 2)) return null;
    // A fiddle's silent strings are at the edges: it bows neighbours.
    if (!allStrings) {
      final first = sounded.first.string, last = sounded.last.string;
      if (last - first + 1 != sounded.length) return null;
    }
    final tones = {for (final s in sounded) (openMidi[s.string] + s.fret) % 12};
    if (!tones.contains(root)) return null;
    if (third != null && !tones.contains(third)) return null;
    // A seventh chord without its seventh is the plain triad.
    if (seventh != null && !tones.contains(seventh)) return null;

    final stopped = [for (final s in sounded) if (s.fret > 0) s.fret];
    if (stopped.isNotEmpty) {
      final lo = stopped.reduce((a, b) => a < b ? a : b);
      final hi = stopped.reduce((a, b) => a > b ? a : b);
      if (hi - lo > 4) return null;
      // One finger per distinct fret, except that one finger can stop two
      // neighbouring strings at the same fret (a fifth).
      if (fingersNeeded(sounded) > 4) return null;
    }

    var score = 0.0;
    score += tones.length * 1.0; // fuller chords first
    if (tones.length == pcs.length) score += 0.5;
    // The lowest note the chord's root: it sounds like the chord.
    final low = sounded.first;
    if ((openMidi[low.string] + low.fret) % 12 == root) score += 1.0;
    for (final s in sounded) {
      if (s.fret == 0) score += 0.6; // open strings ring and need no finger
      score -= s.fret * 0.15; // nearer the scroll is easier
    }
    score -= fingersNeeded(sounded) * 0.3;
    if (!allStrings) score += sounded.length * 0.2;
    return score;
  }

  /// Whether a violinist's left hand in first position can stop [frets]:
  /// each finger has its own two places (1L or 1, 2L or 2, 3 or 3H, 4), so
  /// one finger can't be low on one string and high on another, and it
  /// stops two strings only at the same place on neighbouring strings (a
  /// fifth).
  static bool _violinPlayable(List<int?> frets) {
    final byFinger = <int, List<(int, int)>>{};
    for (var i = 0; i < frets.length; i++) {
      final f = frets[i];
      if (f == null || f == 0) continue;
      final finger = f >= 7 ? 4 : (f + 1) ~/ 2;
      (byFinger[finger] ??= []).add((i, f));
    }
    for (final stops in byFinger.values) {
      if (stops.length > 2) return false;
      if (stops.length == 2 &&
          (stops[0].$2 != stops[1].$2 || stops[1].$1 - stops[0].$1 != 1)) {
        return false;
      }
    }
    return true;
  }

  /// How many fingers [sounded] needs: one per stopped note, except that one
  /// finger stops two neighbouring strings at the same fret (a fifth).
  static int fingersNeeded(List<({int string, int fret})> sounded) {
    var fingers = 0;
    final stopped = [for (final s in sounded) if (s.fret > 0) s];
    for (var i = 0; i < stopped.length; i++) {
      final s = stopped[i];
      final sharesWithPrev = i > 0 &&
          stopped[i - 1].fret == s.fret &&
          stopped[i - 1].string == s.string - 1;
      if (!sharesWithPrev) fingers++;
    }
    return fingers;
  }
}
