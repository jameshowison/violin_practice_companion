import '../models/chord_symbol.dart';
import '../models/note_event.dart';
import '../models/parsed_piece.dart';
import 'chord_xml_injector.dart';

/// One suggested chord: [chord] from note [noteIndex] of bar
/// [measureNumber] (an index into that `Measure.notes`).
class ChordSuggestion {
  final int measureNumber;
  final int noteIndex;
  final ChordSymbol chord;

  /// False when the chord already sounding carries on here, so a lead sheet
  /// would write nothing.
  final bool isChange;

  const ChordSuggestion(this.measureNumber, this.noteIndex, this.chord,
      {this.isChange = true});

  @override
  String toString() => '$measureNumber:$noteIndex $chord${isChange ? '' : ' (held)'}';
}

/// Suggests chords for a melody (plan.md §8, 2.2): for each bar, or each
/// half bar when the two halves want different chords, the key's chord
/// (I, IV, V or V7, a ♭VII, then vi and ii) whose notes cover most of the melody
/// sounding there, by duration. Ties go to the simpler chord and to the one
/// already sounding; the first bar leans to I, and so does the end.
///
/// A suggestion, not an analysis: it is meant to be accepted bar by bar and
/// corrected with the chord editor.
class ChordSuggester {
  ChordSuggester._();

  /// A secondary chord (vi, ii, a minor v) is chosen over I, IV, V or ♭VII
  /// only when it covers this much more of the melody: a beginner's
  /// accompaniment is the three chords, and a tune that fits them is
  /// written with them.
  static const _secondaryMargin = 0.3;

  /// A half bar is worth its own chord only when it fits this much better.
  static const _splitMargin = 0.15;

  /// ...and only when each half's chord holds this much of its half (the
  /// coverage alone, before any prior). A half that is a scale run, half
  /// of it passing notes, is heard against the chord it runs to: E D E F♯
  /// up to a long G is G throughout, as Cold Frosty Morning's printed
  /// chords have it.
  static const _splitFit = 0.75;

  static List<ChordSuggestion> suggest(ParsedPiece piece) {
    final out = <ChordSuggestion>[];
    var meter = piece.openingMeter;
    var fifths = piece.keyFifths;
    final mode = melodyMode(piece);
    ChordSymbol? sounding;
    final last = piece.measures.lastWhere(
        (m) => m.notes.any((n) => !n.isRest),
        orElse: () => piece.measures.last);
    for (final m in piece.measures) {
      meter = m.timeChange ?? meter;
      fifths = m.keyChange ?? fifths;
      // A pickup is the lead-in to bar 1, which states the opening chord.
      if (m.number == 0) continue;
      final onsets = _onsets(m);
      // A bar of rests leaves the chord as it was.
      if (onsets.every((o) => m.notes[o.index].isRest)) continue;
      final candidates = _candidates(fifths, mode);
      final isFirst = out.isEmpty;
      final isLast = identical(m, last);
      final bar = meter.units.toDouble();

      ({ChordSymbol chord, double score, double fit}) best(double from, double to,
          {required ChordSymbol? before, bool start = false, bool end = false}) {
        ({ChordSymbol chord, double score, double fit})? primary, secondary;
        for (final (chord, prior, isPrimary) in candidates) {
          final fit = _coverage(m, onsets, from, to, chord);
          var s = fit + prior;
          if (chord == before) s += 0.05;
          if ((start || end) && chord == candidates.first.$1) s += 0.2;
          if (isPrimary) {
            if (primary == null || s > primary.score) {
              primary = (chord: chord, score: s, fit: fit);
            }
          } else if (secondary == null || s > secondary.score) {
            secondary = (chord: chord, score: s, fit: fit);
          }
        }
        return secondary != null &&
                secondary.score >= primary!.score + _secondaryMargin
            ? secondary
            : primary!;
      }

      final whole = best(0, bar, before: sounding, start: isFirst, end: isLast);
      final half = bar / 2;
      final halfNote = onsets.where((o) => o.at == half).firstOrNull;
      // Split only bars of two even halves with a note starting the second.
      if (meter.beats.isEven && halfNote != null) {
        final a = best(0, half, before: sounding, start: isFirst);
        final b = best(half, bar, before: a.chord, end: isLast);
        if (a.chord != b.chord &&
            a.fit >= _splitFit &&
            b.fit >= _splitFit &&
            (a.score + b.score) / 2 >= whole.score + _splitMargin) {
          out.add(ChordSuggestion(m.number, onsets.first.index, a.chord,
              isChange: a.chord != sounding));
          out.add(ChordSuggestion(m.number, halfNote.index, b.chord));
          sounding = b.chord;
          continue;
        }
      }
      out.add(ChordSuggestion(m.number, onsets.first.index, whole.chord,
          isChange: whole.chord != sounding));
      sounding = whole.chord;
    }
    return out;
  }

  /// The chord edits that accept [suggestions] for the bars in [accepted]
  /// and leave the rest of [piece] as written, for
  /// [ChordXmlInjector.setChords]. An accepted bar loses its own chords and
  /// gets the suggested ones, each written only where it changes what is
  /// already sounding, as a lead sheet writes them: the chord before it
  /// may be a suggestion or one written in a bar left alone.
  static Map<(int, int), String?> edits(ParsedPiece piece,
      List<ChordSuggestion> suggestions, Set<int> accepted) {
    final out = <(int, int), String?>{};
    final byBar = <int, List<ChordSuggestion>>{};
    for (final s in suggestions) {
      (byBar[s.measureNumber] ??= []).add(s);
    }
    String? sounding;
    for (final m in piece.measures) {
      if (!accepted.contains(m.number)) {
        for (final n in m.notes) {
          sounding = n.chordSymbol ?? sounding;
        }
        continue;
      }
      for (var i = 0; i < m.notes.length; i++) {
        if (m.notes[i].chordSymbol != null) out[(m.number, i)] = null;
      }
      for (final s in byBar[m.number] ?? const <ChordSuggestion>[]) {
        if (s.chord.label == sounding) continue;
        out[(m.number, s.noteIndex)] = s.chord.label;
        sounding = s.chord.label;
      }
    }
    return out;
  }

  /// The mode a melody is in. A score's own `<mode>` is kept unless it says
  /// major, which is also what a scan or an editor writes when it doesn't
  /// know. Then the melody decides: a signature of one sharp is G major or
  /// A dorian (or E minor, or D mixolydian), and old-time and folk tunes are
  /// often the modal one. A mode is taken when the tune ends on its tonic
  /// and its tonic triad's notes are clearly more of the melody, by
  /// duration, than the major tonic triad's ([_modeMargin]). Cold Frosty
  /// Morning (one sharp, ends on A, Am 62% against G 37%) is A dorian.
  static KeyMode melodyMode(ParsedPiece piece) =>
      _modes[piece] ??= _melodyMode(piece);

  /// Widgets ask on every build; a piece is read once.
  static final _modes = Expando<KeyMode>();

  static KeyMode _melodyMode(ParsedPiece piece) {
    if (piece.keyMode != KeyMode.major) return piece.keyMode;
    final notes = [
      for (final m in piece.measures)
        for (final n in m.notes)
          if (!n.isRest && !n.isChord) n,
    ];
    if (notes.isEmpty) return piece.keyMode;
    final total = notes.fold<double>(0, (s, n) => s + n.units);
    double share(ChordSymbol c) {
      final pcs = c.pitchClasses!.toSet();
      return notes
              .where((n) => pcs.contains(n.midiNumber % 12))
              .fold<double>(0, (s, n) => s + n.units) /
          total;
    }

    final fifths = piece.keyFifths;
    final major = share(ChordSymbol.diatonicTriad(fifths, KeyMode.major, 0));
    final last = notes.last.midiNumber % 12;
    KeyMode best = KeyMode.major;
    var bestShare = major + _modeMargin;
    for (final mode in const [KeyMode.minor, KeyMode.dorian, KeyMode.mixolydian]) {
      final tonic = ChordSymbol.diatonicTriad(fifths, mode, 0);
      if (tonic.pitchClasses!.first != last) continue;
      final s = share(tonic);
      if (s >= bestShare) (best, bestShare) = (mode, s);
    }
    return best;
  }

  /// How much more of the melody a mode's tonic triad must hold than the
  /// major one's before [melodyMode] reads the tune as modal. Measured on
  /// the bundled tunes and the dev library: no major tune comes within it.
  static const _modeMargin = 0.1;

  /// The key's chords, each with a small prior and whether it is primary:
  /// I, IV, V (major, as accompaniments play it even where the mode's own v
  /// is minor) and a major ♭VII; then vi, ii and the mode's own v.
  ///
  /// Dorian and mixolydian tunes are played on their own chords: i (or I),
  /// ♭VII and IV, then the minor v, and ♭III in dorian (Am, G, D, then Em
  /// and C in A dorian). Their V is never made major: the melody's ♭7 (the G
  /// of A dorian) would clash with its raised third.
  static List<(ChordSymbol, double, bool)> _candidates(int fifths, KeyMode mode) {
    ChordSymbol triad(int d) => ChordSymbol.diatonicTriad(fifths, mode, d);
    bool usable(ChordSymbol c) =>
        c.quality == ChordQuality.major || c.quality == ChordQuality.minor;
    if (mode == KeyMode.dorian || mode == KeyMode.mixolydian) {
      return [
        (triad(0), 0.12, true),
        (triad(6), 0.08, true),
        (triad(3), 0.06, true),
        for (final d in mode == KeyMode.dorian ? const [4, 2, 1] : const [4, 5, 1])
          if (triad(d) case final c when usable(c)) (c, 0.0, false),
      ];
    }
    final five = triad(4);
    final dominant = five.quality == ChordQuality.major
        ? five
        : ChordSymbol(five.rootStep, rootAlter: five.rootAlter);
    return [
      (triad(0), 0.12, true),
      (dominant, 0.08, true),
      (triad(3), 0.06, true),
      // V7 where the melody has V's seventh (D over E in A): no prior, so a
      // melody without it gets the plain triad.
      (ChordSymbol(dominant.rootStep,
          rootAlter: dominant.rootAlter, quality: ChordQuality.dominant), -0.01, true),
      if (triad(6).quality == ChordQuality.major) (triad(6), 0.04, true),
      for (final d in const [5, 1, 4])
        if (triad(d) case final c
            when usable(c) && c != dominant && c != triad(3))
          (c, 0.0, false),
    ];
  }

  /// Where each beat-carrying note starts, in 32nds from the barline.
  static List<({int index, double at})> _onsets(Measure m) {
    final out = <({int index, double at})>[];
    var t = 0.0;
    for (var i = 0; i < m.notes.length; i++) {
      final n = m.notes[i];
      if (n.isChord) continue;
      out.add((index: i, at: t));
      t += n.units;
    }
    return out;
  }

  /// The share of the melody sounding between [from] and [to] (32nds) that
  /// is a note of [chord], by duration. A note's first moment counts double
  /// when it starts the span: the beat is where a chord is heard against.
  static double _coverage(Measure m, List<({int index, double at})> onsets,
      double from, double to, ChordSymbol chord) {
    final pcs = chord.pitchClasses!.toSet();
    var hit = 0.0, total = 0.0;
    for (final o in onsets) {
      final n = m.notes[o.index];
      if (n.isRest) continue;
      final start = o.at < from ? from : o.at;
      final end = (o.at + n.units) > to ? to : o.at + n.units;
      if (end <= start) continue;
      var w = end - start;
      if (o.at == from) w *= 2;
      // A chord sounds with its stem: any of its notes in the chord counts.
      final tones = [
        n.midiNumber % 12,
        for (var j = o.index + 1; j < m.notes.length && m.notes[j].isChord; j++)
          m.notes[j].midiNumber % 12,
      ];
      total += w;
      if (tones.any(pcs.contains)) hit += w;
    }
    return total == 0 ? 0 : hit / total;
  }
}
