import 'dart:convert';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/services.dart' show rootBundle;
import 'package:score_sync/score_sync.dart';
import 'package:musicxml_tools/musicxml_tools.dart';

class ScheduledNote implements TimedNote {
  @override
  final double onsetSeconds;
  @override
  final double offsetSeconds;
  @override
  final int midiNote;

  const ScheduledNote(this.onsetSeconds, this.offsetSeconds, this.midiNote);
}

class HighlightEvent {
  final int measureNumber;   // 1-indexed
  final int noteIndex;       // 0-indexed within Measure.notes (includes rests)
  final bool isLong;         // whole, half, or dotted-quarter — false for rests
  final double onsetSeconds; // absolute from piece start (BPM-dependent)
  final double offsetSeconds;
  final double beatPosition; // absolute beats from piece start (BPM-independent)
  // Position in the expanded performance order AS WRITTEN (which unfolded
  // measure-slot this note plays in). On a repeat, the SAME measure plays at a
  // LATER performance index, so the minimap can light the exact pass (1st vs
  // 2nd A). Folded notation keys off measureNumber; the unfolded minimap keys
  // off this. Under a recording's [PlayingPlan] the timeline can hold more
  // passes than the score writes; each is folded back onto the written order
  // (see [MidiData.writtenIndexOfSlot]), so this always indexes
  // `ParsedPiece.performanceOrder(measures)`.
  final int performanceIndex;
  // The measure-slot of THIS timeline ([MidiData.measureNumbers]' index):
  // the same as [performanceIndex] unless a plan changed the order. What
  // playback resumes from.
  final int slot;
  // This note continues a tie: it is held, not struck — its sound belongs to
  // an earlier [ScheduledNote]. Kept as an event all the same (it has its own
  // notehead, and a bar that opens with one would otherwise have no event to
  // light the bar by); a consumer that wants only struck notes can skip it.
  final bool isTieContinuation;
  // A rest of two or more beats is highlighted beat by beat, so it can be
  // counted (an opening run of rest bars, a pickup's half rest): one event
  // per counted beat, all with the rest's [noteIndex]. [restBeat] is the
  // beat's place in its BAR (0-based; the number shown is one more), and
  // [restSlice] of [restSlices] its place in the rest, which is where it is
  // drawn. Null/0 for every other note and rest.
  final int? restBeat;
  final int restSlice;
  final int restSlices;

  const HighlightEvent({
    required this.measureNumber,
    required this.noteIndex,
    required this.isLong,
    required this.onsetSeconds,
    required this.offsetSeconds,
    required this.beatPosition,
    this.performanceIndex = 0,
    this.isTieContinuation = false,
    this.restBeat,
    this.restSlice = 0,
    this.restSlices = 0,
    int? slot,
  }) : slot = slot ?? performanceIndex;
}

class MidiData implements TimedScore {
  @override
  final List<ScheduledNote> notes; // sorted by onset ascending
  @override
  final List<double> measureOnsetSeconds; // index i → onset of measures[i]
  // measureNumbers[i] is the Measure.number whose onset is measureOnsetSeconds[i],
  // in document order. NOT i+1: a pickup makes measures[0].number == 0, so callers
  // must map a measure number → index via this list rather than assuming number-1.
  @override
  final List<int> measureNumbers;
  @override
  final double totalDurationSeconds;
  // Per measure (0-indexed), per note (0-indexed): absolute (onsetSecs, offsetSecs)
  final List<List<(double, double)>> measureNoteTimings;
  final List<HighlightEvent> highlightEvents; // sorted by onset, one entry per note/rest (per beat of a long rest)

  /// Under a [PlayingPlan] that changes the order, each slot's index in the
  /// order as written (`ParsedPiece.performanceOrder(measures)`, what the
  /// staff, the section bar and a selection's `startPerf` index), or -1 for
  /// a bar the written order never plays. The k-th time a bar is played
  /// maps to its (k mod n)-th written occurrence, n the times it is written
  /// to play: a round written twice and sung six times goes 1st, 2nd, 1st...
  /// Null when the order is the one written, so every index is its own.
  final List<int>? writtenIndexOfSlot;

  /// With [writtenIndexOfSlot], the plan pass each slot is in, from 0: a new
  /// pass starts wherever a bar comes round again that the current pass has
  /// already played. How a seek or a selection picks which time round to
  /// play a bar (see `PlaybackServiceBase.play`).
  final List<int>? passOfSlot;

  const MidiData({
    required this.notes,
    required this.measureOnsetSeconds,
    required this.measureNumbers,
    required this.totalDurationSeconds,
    required this.measureNoteTimings,
    required this.highlightEvents,
    this.writtenIndexOfSlot,
    this.passOfSlot,
  });

  /// Whether a [PlayingPlan] changed this timeline from the written order.
  bool get isPlanned => writtenIndexOfSlot != null;

  /// [slot]'s index in the written order (itself when not [isPlanned]).
  int writtenIndexOf(int slot) {
    final w = writtenIndexOfSlot;
    return w == null || slot < 0 || slot >= w.length ? slot : w[slot];
  }

  /// Array index of the FIRST occurrence of [measureNumber], or -1 if absent.
  /// With repeats a measure can appear more than once in performance order.
  int indexOfMeasure(int measureNumber) => measureNumbers.indexOf(measureNumber);

  /// Array index of the LAST occurrence of [measureNumber], or -1 if absent.
  /// Used as a range end-bound so a selection spanning a repeated measure plays
  /// through every occurrence rather than stopping at the first.
  int lastIndexOfMeasure(int measureNumber) =>
      measureNumbers.lastIndexOf(measureNumber);
}

class MidiGenerator {
  int _tpb;
  bool _initialized;

  /// Added to every note's pitch in the schedule: the instrument's
  /// transposition (`InstrumentProfile.transposition`), so a written part
  /// plays, and is aligned, at the pitch the instrument sounds. 0 for the
  /// strings; 12 for the soprano recorder, written an octave below.
  final int soundingSemitones;

  /// Production constructor — reads tpb from midi_patch.json on first [init].
  MidiGenerator({this.soundingSemitones = 0})
      : _tpb = 480,
        _initialized = false;

  /// Test constructor — skips asset loading and uses [ticksPerBeat] directly.
  MidiGenerator.forTest({int ticksPerBeat = 480, this.soundingSemitones = 0})
      : _tpb = ticksPerBeat,
        _initialized = true;

  MidiGenerator._copy(this._tpb, this._initialized, this.soundingSemitones);

  /// The same schedule [semitones] higher: the aligner's reference in a key
  /// other than the one shown.
  MidiGenerator transposed(int semitones) =>
      MidiGenerator._copy(_tpb, _initialized, soundingSemitones + semitones);

  Future<void> init() async {
    if (_initialized) return;
    final j = jsonDecode(
          await rootBundle.loadString('assets/engine/lookup_tables/midi_patch.json'),
        ) as Map<String, dynamic>;
    _tpb = j['ticksPerQuarterNote'] as int;
    _initialized = true;
  }

  /// Converts [piece] at [bpm] to scheduled note events with absolute times.
  ///
  /// Repeats are honored: the measures are played in an *expanded performance
  /// order* (a `|: A B :|` span yields A B A B). Onset/offset times advance off
  /// a monotonic performance cursor (so audio + the playback time→event pointer
  /// stay correct), while each highlight's [HighlightEvent.beatPosition] is
  /// anchored to the measure's position in the ORIGINAL score — so on a replay
  /// the beat value drops back to the repeat start. With no repeats the
  /// expanded order is identity and every value matches the un-repeated output.
  ///
  /// Ties are honoured in performance order: a [NoteEvent.tieStop] note whose
  /// pitch matches a [NoteEvent.tieStart] note ending exactly where it begins
  /// is folded into that note's [ScheduledNote] — one note-on, held through the
  /// chain, across barlines and around repeats alike. A tie whose partner isn't
  /// there (the repeat sent playback elsewhere, an edit changed one end's
  /// pitch, a rest in between) is just struck again. Time itself is untouched:
  /// every note still advances the cursor, so measure onsets, the total length
  /// and every highlight are exactly what they were without ties — which is
  /// what keeps a saved audio alignment, keyed to measure onsets, valid.
  ///
  /// [plan] is a recording's own reading of the repeats ([PlayingPlan]): the
  /// timeline then follows the planned order, as the aligner's reference
  /// does, while [HighlightEvent.performanceIndex] stays an index into the
  /// written order (see [MidiData.writtenIndexOfSlot]).
  MidiData generate(ParsedPiece piece, int bpm, {PlayingPlan? plan}) {
    assert(_initialized, 'Call init() before generate()');
    final secsPerTick = 60.0 / (bpm * _tpb);
    final notes = <ScheduledNote>[];
    final measureOnsets = <double>[];
    final measureNumbers = <int>[];
    final measureNoteTimings = <List<(double, double)>>[];
    final highlightEvents = <HighlightEvent>[];
    double cursor = 0.0;
    // The cursor in ticks, in performance order, so "ends where it begins" is
    // an exact comparison rather than a float one.
    int perfTick = 0;
    // Open ties by MIDI number: the [notes] entry still sounding, and the tick
    // its written note ends at. Pitch-keyed, so each voice of a double-stop
    // ties on its own.
    final openTies = <int, ({int noteIndex, int endTick})>{};

    // Pre-pass: cumulative score ticks at each measure's document start
    // (including hidden lead/pickup notes), used to anchor beatPosition.
    final scoreStartTicks = <int>[];
    int acc = 0;
    for (final measure in piece.measures) {
      scoreStartTicks.add(acc);
      for (final hidden in measure.hiddenLeadNotes) {
        acc += _ticks(hidden);
      }
      for (final note in measure.notes) {
        // Chord members share the primary note's onset and add no time.
        if (!note.isChord) acc += _ticks(note);
      }
    }

    final meters = piece.meters;
    final order = ParsedPiece.performanceOrder(piece.measures, plan: plan);
    final written = plan == null || plan.isAsWritten
        ? null
        : _foldOntoWritten(order, ParsedPiece.performanceOrder(piece.measures));
    for (var oi = 0; oi < order.length; oi++) {
      final wi = written == null ? oi : written[oi];
      final idx = order[oi];
      final measure = piece.measures[idx];
      // Counted beats, as the count-in counts them (a 6/8 bar in two), for
      // numbering long rests (see [HighlightEvent.restBeat]).
      final meter = meters[idx];
      final counting = barCounting(meter.beats, meter.beatType);
      final beatTicks = counting.unit * _tpb ~/ 8;
      var barTick = 0; // ticks into the bar, hidden lead rests included
      measureOnsets.add(cursor);
      measureNumbers.add(measure.number);
      int scoreTick = scoreStartTicks[idx];
      for (final hidden in measure.hiddenLeadNotes) {
        final t = _ticks(hidden);
        cursor += t * secsPerTick;
        scoreTick += t;
        perfTick += t;
        barTick += t;
      }
      final noteTimings = <(double, double)>[];
      // A chord member reuses the primary note's onset/duration/beat and does
      // not advance the cursor, so the whole chord sounds together in one slot.
      double chordOnset = cursor;
      double chordDur = 0.0;
      int chordScoreTick = scoreTick;
      int chordPerfTick = perfTick;
      for (int ni = 0; ni < measure.notes.length; ni++) {
        final note = measure.notes[ni];
        final isChordMember = note.isChord && ni > 0;
        final double onset;
        final double dur;
        if (isChordMember) {
          onset = chordOnset;
          dur = chordDur;
        } else {
          onset = cursor;
          dur = _ticks(note) * secsPerTick;
          chordOnset = onset;
          chordDur = dur;
          chordScoreTick = scoreTick;
          chordPerfTick = perfTick;
        }
        final offset = onset + dur;
        noteTimings.add((onset, offset));

        var continuesTie = false;
        if (!note.isRest) {
          final midi = note.midiNumber + soundingSemitones;
          final open = openTies[midi];
          if (note.tieStop && open != null && open.endTick == chordPerfTick) {
            final held = notes[open.noteIndex];
            notes[open.noteIndex] = ScheduledNote(held.onsetSeconds, offset, midi);
            continuesTie = true;
          } else {
            notes.add(ScheduledNote(onset, offset, midi));
          }
          if (note.tieStart) {
            openTies[midi] = (
              noteIndex: continuesTie ? open!.noteIndex : notes.length - 1,
              endTick: chordPerfTick + _ticks(note),
            );
          } else {
            openTies.remove(midi);
          }
        }

        // A rest of whole counted beats, two or more, starting on a beat.
        final restTicks = _ticks(note);
        final slices = note.isRest &&
                !isChordMember &&
                beatTicks > 0 &&
                barTick % beatTicks == 0 &&
                restTicks % beatTicks == 0
            ? restTicks ~/ beatTicks
            : 0;
        if (slices >= 2) {
          for (var b = 0; b < slices; b++) {
            highlightEvents.add(HighlightEvent(
              measureNumber: measure.number,
              noteIndex: ni,
              isLong: false,
              onsetSeconds: onset + dur * b / slices,
              offsetSeconds: onset + dur * (b + 1) / slices,
              beatPosition: (chordScoreTick + beatTicks * b) / (_tpb * 4),
              performanceIndex: wi,
              slot: oi,
              restBeat: (barTick ~/ beatTicks + b) % counting.perBar,
              restSlice: b,
              restSlices: slices,
            ));
          }
        } else {
          highlightEvents.add(HighlightEvent(
            measureNumber: measure.number,
            noteIndex: ni,
            isLong: !note.isRest && _isLongerThanQuarter(note),
            onsetSeconds: onset,
            offsetSeconds: offset,
            beatPosition: chordScoreTick / (_tpb * 4),
            performanceIndex: wi,
            slot: oi,
            isTieContinuation: continuesTie,
          ));
        }
        if (!isChordMember) {
          cursor += dur;
          scoreTick += _ticks(note);
          perfTick += _ticks(note);
          barTick += _ticks(note);
        }
      }
      measureNoteTimings.add(noteTimings);
    }

    return MidiData(
      notes: notes,
      measureOnsetSeconds: measureOnsets,
      measureNumbers: measureNumbers,
      totalDurationSeconds: cursor,
      measureNoteTimings: measureNoteTimings,
      highlightEvents: highlightEvents,
      writtenIndexOfSlot: written,
      passOfSlot: written == null ? null : _passes(order),
    );
  }

  /// [MidiData.writtenIndexOfSlot] for [order] against the [written] order;
  /// null when they are the same.
  static List<int>? _foldOntoWritten(List<int> order, List<int> written) {
    if (listEquals(order, written)) return null;
    final at = <int, List<int>>{};
    for (var k = 0; k < written.length; k++) {
      (at[written[k]] ??= []).add(k);
    }
    final seen = <int, int>{};
    final out = <int>[];
    for (final d in order) {
      final occ = at[d];
      if (occ == null) {
        out.add(-1);
        continue;
      }
      final k = seen[d] ?? 0;
      seen[d] = k + 1;
      out.add(occ[k % occ.length]);
    }
    return out;
  }

  /// [MidiData.passOfSlot] for [order].
  static List<int> _passes(List<int> order) {
    var pass = 0;
    final inPass = <int>{};
    final out = <int>[];
    for (final d in order) {
      if (!inPass.add(d)) {
        pass++;
        inPass
          ..clear()
          ..add(d);
      }
      out.add(pass);
    }
    return out;
  }

  int _ticks(NoteEvent note) {
    final base = switch (note.noteValue) {
      NoteValue.whole => _tpb * 4,
      NoteValue.half => _tpb * 2,
      NoteValue.quarter => _tpb,
      NoteValue.eighth => _tpb ~/ 2,
      NoteValue.sixteenth => _tpb ~/ 4,
      NoteValue.thirtySecond => _tpb ~/ 8,
    };
    final ticks = note.dotted ? (base * 3) ~/ 2 : base;
    // A tuplet note lasts normal/actual of its written value: a triplet
    // eighth is 2/3 of an eighth (160 ticks at 480 per quarter).
    final t = note.tuplet;
    return t == null ? ticks : (ticks * t.normal / t.actual).round();
  }

  static bool _isLongerThanQuarter(NoteEvent note) {
    if (note.noteValue == NoteValue.whole || note.noteValue == NoteValue.half) return true;
    if (note.noteValue == NoteValue.quarter && note.dotted) return true;
    return false;
  }
}
