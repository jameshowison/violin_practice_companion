import 'package:musicxml_tools/musicxml_tools.dart';

import '../models/chord_shape.dart';
import 'chord_voicer.dart';
import 'fingering_annotation_builder.dart' show stackVoiceIndex;

/// Chord melody: a chord or double stop under a melody note, with the melody
/// note the highest one sounding (the mandolin side panel; fiddle later).
///
/// Shapes are four-course GDAE ([ChordVoicer.gdae]) in first position. The
/// melody string sounds the melody, every string above it is left out, and
/// the strings below take chord tones, one after another downward: the
/// sounding strings are always neighbours, because on a strummed mandolin a
/// silent string in the middle of a strum can't be done.

/// One shape under a melody note. [shape] is named by [chord] (null for a
/// double stop no candidate chord holds); [melodyString] is the index (0 G
/// … 3 E) of the string playing the melody.
class MelodyVoicing {
  final ChordShape shape;
  final String? chord;
  final int melodyString;

  /// Semitones from the lower note up to the melody, for a two-note shape;
  /// null for a chord of three or more.
  final int? interval;

  const MelodyVoicing(this.shape, this.chord, this.melodyString, this.interval);

  bool get isDoubleStop => interval != null;

  /// The voicing as stored ([voicingKey]-style frets, `x` for silent).
  String get key => [for (final f in shape.frets) f ?? 'x'].join(',');

  /// The double stop's interval in words ("5th", "major 6th"); null for a
  /// chord.
  String? get intervalName => interval == null ? null : intervalWord(interval!);

  @override
  String toString() => '${chord ?? '-'}:$key';
}

String intervalWord(int semitones) => switch (semitones) {
      1 => 'minor 2nd',
      2 => 'major 2nd',
      3 => 'minor 3rd',
      4 => 'major 3rd',
      5 => '4th',
      6 => 'tritone',
      7 => '5th',
      8 => 'minor 6th',
      9 => 'major 6th',
      10 => 'minor 7th',
      11 => 'major 7th',
      12 => 'octave',
      _ => 'double stop',
    };

class ChordMelodyVoicer {
  ChordMelodyVoicer._();

  /// Shapes with [melodyMidi] on top, best first: up to three of
  /// [inEffect] (the chord the score has here), then the best of each other
  /// [candidates] chord (passing chords), [maxChords] in all, then up to
  /// [maxDoubleStops] two-note shapes. A candidate that doesn't hold the
  /// melody note offers nothing. [preferredString] (0 G … 3 E) is where
  /// the score's fingering puts the melody, so the hand needn't move.
  ///
  /// Easiest first, for a strummed mandolin: open strings, and a strum
  /// that reaches an outer string (the G or the E) — it starts at one end,
  /// or at the melody and goes outwards. One that has to stop short at
  /// both ends (only the D and A) ranks last.
  static List<MelodyVoicing> under(
    int melodyMidi, {
    required List<ChordSymbol> candidates,
    String? inEffect,
    List<int> openMidi = ChordVoicer.gdae,
    int maxFret = 7,
    int? preferredString,
    int maxChords = 6,
    int maxDoubleStops = 3,
  }) {
    final best = <String, (MelodyVoicing, double)>{};
    final strings = openMidi.length;
    final melodyPc = melodyMidi % 12;
    final inEffectRoot = inEffect == null
        ? null
        : ChordSymbol.parse(inEffect)?.pitchClasses?.first;

    for (final chord in candidates) {
      final pcs = chord.pitchClasses;
      if (pcs == null || !pcs.contains(melodyPc)) continue;
      final name = chord.label;
      final root = pcs.first;
      final third = [
        for (final i in chord.quality!.intervals)
          if (i == 3 || i == 4) (root + i) % 12,
      ].firstOrNull;

      void consider(List<int?> frets, int melody) {
        final sounded = [
          for (var i = 0; i < strings; i++)
            if (frets[i] != null) (string: i, fret: frets[i]!),
        ];
        if (sounded.length < 2) return;
        final pitches = [for (final s in sounded) openMidi[s.string] + s.fret];
        final tones = {for (final p in pitches) p % 12};
        final full = sounded.length >= 3;
        if (full) {
          if (!tones.contains(root)) return;
          if (third != null && !tones.contains(third)) return;
        }
        final stopped = [for (final s in sounded) if (s.fret > 0) s.fret];
        if (stopped.isNotEmpty) {
          final lo = stopped.reduce((a, b) => a < b ? a : b);
          final hi = stopped.reduce((a, b) => a > b ? a : b);
          if (hi - lo > 4) return;
          if (ChordVoicer.fingersNeeded(sounded) > 4) return;
        }

        var score = 0.0;
        if (name == inEffect) {
          score += 3;
        } else if (inEffectRoot == root) {
          score += 2; // E7 for a written E whose melody note is the 7th
        }
        score += tones.length * 1.0;
        if (full) score += 0.5;
        for (final s in sounded) {
          if (s.fret == 0) score += 0.8; // rings, and needs no finger
          score -= s.fret * 0.15;
        }
        score -= ChordVoicer.fingersNeeded(sounded) * 0.3;
        if (melody == preferredString) score += 1;
        if (pitches.first % 12 == root) score += 0.5;
        // The strum: from an outer string, or out to one. Stopping short at
        // both ends is the hard one.
        final reachesEdge =
            sounded.first.string == 0 || sounded.last.string == strings - 1;
        score += reachesEdge ? 1.5 : -3;

        final shape = ChordShape(name, [...frets]);
        final v = MelodyVoicing(shape, name, melody,
            full ? null : melodyMidi - pitches.first);
        final prev = best[v.key];
        if (prev == null || prev.$2 < score) best[v.key] = (v, score);
      }

      for (var s = strings - 1; s >= 0; s--) {
        final mf = melodyMidi - openMidi[s];
        if (mf < 0 || mf > maxFret) continue;
        final frets = List<int?>.filled(strings, null);
        frets[s] = mf;
        // Downward from the melody string; stopping anywhere leaves every
        // lower string silent, so the sounding strings stay neighbours.
        void walk(int j) {
          consider(frets, s);
          if (j < 0) return;
          for (var f = 0; f <= maxFret; f++) {
            final p = openMidi[j] + f;
            if (p >= melodyMidi || !pcs.contains(p % 12)) continue;
            frets[j] = f;
            walk(j - 1);
            frets[j] = null;
          }
        }

        walk(s - 1);
      }
    }

    final ranked = best.values.toList()..sort((a, b) => b.$2.compareTo(a.$2));
    final perChord = <String?, int>{};
    final chords = <MelodyVoicing>[];
    for (final (v, _) in ranked) {
      if (v.isDoubleStop || chords.length >= maxChords) continue;
      final n = perChord[v.chord] = (perChord[v.chord] ?? 0) + 1;
      if (n <= (v.chord == inEffect ? 3 : 1)) chords.add(v);
    }
    final doubles = [
      for (final (v, _) in ranked)
        if (v.isDoubleStop) v,
    ].take(maxDoubleStops);
    return [...chords, ...doubles];
  }
}

/// A note this long (32nd-note units, ties included) is a chord spot by
/// default: a half note.
const chordMelodyLongUnits = 16;

/// The chord-melody spots of [parsed], as (measure number, note index of
/// the top note): where the panel says "Chord here".
///
/// By default, each bar's long notes ([chordMelodyLongUnits] or more, a
/// tied note counting the notes it is tied to), and for a bar with none,
/// its downbeat. A rest or a tied-over note is never a spot, and a pickup
/// (bar 0) has none by default. [overrides] (the player's own choices,
/// true to add a spot and false to take one away) are applied last.
Set<(int, int)> chordMelodySpots(ParsedPiece parsed,
    {Map<(int, int), bool> overrides = const {}}) {
  // The struck top notes in document order, for following ties across bars.
  final struck = <({int measure, int index, NoteEvent note})>[];
  for (final m in parsed.measures) {
    for (var j = 0; j < m.notes.length; j++) {
      final k = stackVoiceIndex(m.notes, j);
      if (k == null || m.notes[k].isRest) continue;
      struck.add((measure: m.number, index: k, note: m.notes[k]));
    }
  }
  final out = <(int, int)>{};
  final barsWithLong = <int>{};
  for (var i = 0; i < struck.length; i++) {
    final s = struck[i];
    if (s.note.tieStop || s.measure == 0) continue;
    var units = s.note.units;
    for (var j = i;
        j + 1 < struck.length &&
            struck[j].note.tieStart &&
            struck[j + 1].note.tieStop &&
            struck[j + 1].note.midiNumber == s.note.midiNumber;
        j++) {
      units += struck[j + 1].note.units;
    }
    if (units >= chordMelodyLongUnits) {
      out.add((s.measure, s.index));
      barsWithLong.add(s.measure);
    }
  }
  for (final m in parsed.measures) {
    if (m.number == 0 || m.notes.isEmpty || barsWithLong.contains(m.number)) {
      continue;
    }
    if (stackVoiceIndex(m.notes, 0) case final k?) {
      if (!m.notes[k].isRest && !m.notes[k].tieStop) out.add((m.number, k));
    }
  }
  overrides.forEach((at, on) => on ? out.add(at) : out.remove(at));
  return out;
}

/// The notes of bar [measure] a chord can go under, in order: each stack's
/// top note, leaving out rests and tied-over notes. The panel's note chips.
List<({int index, NoteEvent note})> chordMelodyBarNotes(
    ParsedPiece parsed, int measure) {
  final m = parsed.measures.where((m) => m.number == measure).firstOrNull;
  if (m == null) return const [];
  return [
    for (var j = 0; j < m.notes.length; j++)
      if (stackVoiceIndex(m.notes, j) case final k?)
        if (!m.notes[k].isRest && !m.notes[k].tieStop) (index: k, note: m.notes[k]),
  ];
}

/// The chord sounding at note [noteIndex] of bar [measure]: the latest
/// `chordSymbol` at or before it in document order, else the latest of
/// [suggested] (from `ChordSuggester`), else null.
String? chordInEffect(ParsedPiece parsed, int measure, int noteIndex,
    {List<ChordSuggestion> suggested = const []}) {
  final at = parsed.measures.indexWhere((m) => m.number == measure);
  if (at < 0) return null;
  for (var i = at; i >= 0; i--) {
    final notes = parsed.measures[i].notes;
    final last = i == at ? noteIndex.clamp(0, notes.length - 1) : notes.length - 1;
    for (var j = last; j >= 0; j--) {
      if (notes[j].chordSymbol case final c?) return c;
    }
  }
  String? found;
  for (final s in suggested) {
    final i = parsed.measures.indexWhere((m) => m.number == s.measureNumber);
    if (i > at || (i == at && s.noteIndex > noteIndex)) break;
    found = s.chord.label;
  }
  return found;
}

/// The chords to try under a melody note in [parsed] at bar [measure]: the
/// chord in effect ([inEffect]) first, then the key's major and minor
/// triads and its V7, the passing chords a chord melody borrows. The
/// diminished triad is left out: it is rarely what a beginner wants.
List<ChordSymbol> chordMelodyCandidates(ParsedPiece parsed, int measure,
    {String? inEffect}) {
  final at = parsed.measures.indexWhere((m) => m.number == measure);
  final fifths = at < 0 ? parsed.keyFifths : parsed.keyAt(at);
  final mode = ChordSuggester.melodyMode(parsed);
  final out = <ChordSymbol>[];
  final seen = <String>{};
  void add(ChordSymbol? c) {
    if (c == null || c.pitchClasses == null || !seen.add(c.label)) return;
    out.add(c);
  }

  if (inEffect != null) add(ChordSymbol.parse(inEffect));
  // I, IV, V, then vi, ii, iii (as the suggester orders a key's chords);
  // ♭VII where the mode has a major one (G in A dorian).
  for (final d in const [0, 3, 4, 5, 1, 2, 6]) {
    final t = ChordSymbol.diatonicTriad(fifths, mode, d);
    if (t.quality == ChordQuality.diminished) continue;
    add(t);
  }
  // V7, except in dorian and mixolydian, whose v is minor: its major third
  // would clash with the tune's ♭7.
  if (mode != KeyMode.dorian && mode != KeyMode.mixolydian) {
    final v = ChordSymbol.diatonicTriad(fifths, mode, 4);
    add(v.withQuality(ChordQuality.dominant));
  }
  return out;
}
