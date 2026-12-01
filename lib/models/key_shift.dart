/// A move of key, as written music needs it: how many letter names
/// ([steps]) and how many semitones. A fifth down is (-4, -7); an octave up
/// is (7, 12).
///
/// One type for every move the app makes (plan.md §8, Phase 3): a piece's
/// own key, and the default for music written in another clef (a violin
/// part read a fifth lower on the viola or cello).
typedef Interval = ({int steps, int semitones});

/// No move at all.
const Interval unison = (steps: 0, semitones: 0);

/// A fifth lower: a violin tune on a viola keeps the violin's finger
/// patterns, a string lower (some method books transcribe so); on a cello,
/// the keys cello books start in. The key changes, so a recording of the
/// violin part no longer matches the notes.
const Interval fifthDown = (steps: -4, semitones: -7);

/// The move to a key [fifthsDelta] fifths round the circle from the piece's
/// own: up (0 to 11 semitones), or [down] (0 to -11). Spelled by letter, so
/// A major +1 is E major, never F♭.
Interval keyShift(int fifthsDelta, {bool down = false}) {
  final semitones = (fifthsDelta * 7 % 12 + 12) % 12;
  final steps = (fifthsDelta * 4 % 7 + 7) % 7;
  if (semitones == 0) return unison;
  return down
      ? (steps: steps - 7, semitones: semitones - 12)
      : (steps: steps, semitones: semitones);
}

/// How [by] changes a key signature, in fifths (-5 to +6).
int fifthsOf(Interval by) {
  final d = ((by.semitones * 7) % 12 + 12) % 12;
  return d > 6 ? d - 12 : d;
}

/// [by] as stored: `none` and `fifthDown` (the names the viola's setting
/// was saved under before it was a move), else `steps,semitones`.
String encodeShift(Interval by) => switch (by) {
      unison => 'none',
      fifthDown => 'fifthDown',
      _ => '${by.steps},${by.semitones}',
    };

/// The inverse of [encodeShift]. Throws on anything else.
Interval decodeShift(String s) => switch (s) {
      'none' => unison,
      'fifthDown' => fifthDown,
      _ => () {
          final [steps, semitones] = s.split(',').map(int.parse).toList();
          return (steps: steps, semitones: semitones);
        }(),
    };
