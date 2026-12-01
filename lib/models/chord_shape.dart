/// A chord fingering for mandolin standard tuning (GDAE, 4 courses).
///
/// [frets] holds one entry per course, ordered **low → high**: `[G, D, A, E]`.
/// A value of `0` means the open course, a positive int is the fret, and `null`
/// means the course is not played (muted). [fingers], when given, is the same
/// length and order (`0`/`null` = open/none). Barre chords use [baseFret] as
/// the leftmost fret shown (1 = nut position).
///
/// Rendering order is high → low (E on top) to match the tab stave — see
/// `ChordDiagram`.
///
/// [labels], when given, is the violin's finger position on each string, in
/// the same order (`0`, `1`, `2L`, `3H`; null for a string not played): the
/// fiddle's diagram draws these instead of fret numbers (plan.md §8, 2.3),
/// verbatim, L and H included. The frets still place them along the string.
class ChordShape {
  final String name;
  final List<int?> frets; // length 4, [G, D, A, E] low→high
  final List<int?>? fingers;
  final int baseFret;
  final List<String?>? labels;

  const ChordShape(this.name, this.frets,
      {this.fingers, this.baseFret = 1, this.labels});

  ChordShape withLabels(List<String?> labels) =>
      ChordShape(name, frets, fingers: fingers, baseFret: baseFret, labels: labels);

  /// Same strings stopped at the same places: two shapes that are one
  /// voicing.
  bool sameVoicing(ChordShape other) =>
      frets.length == other.frets.length &&
      [for (var i = 0; i < frets.length; i++) frets[i] == other.frets[i]]
          .every((b) => b);

  /// Highest fretted position (0 if all open/muted). Drives the fret-window size.
  int get maxFret =>
      frets.whereType<int>().fold(0, (m, f) => f > m ? f : m);
}
