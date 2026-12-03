// Pure Dart, so tool/replay_tuner_session.dart says exactly what the screen does.
import 'dart:math' as math;

import 'package:pitch_tuner/pitch_tuner.dart';

/// The tuner's status line for [r]: which way to turn and, from the
/// model's [TunerReading.trend], whether the last turn went the right way. "Wrong
/// way" is the commonest mistake there is, so it is said first and plainly,
/// with the way to go instead.
///
/// While [hearing] (a note just begun, [TunerModel.listening]) it says so
/// instead: advice taken from a pluck's first moments would change under the
/// player's hands.
String tunerStatus(TunerReading? r,
    {required bool listening, required bool playing, required bool fineTuners, bool hearing = false}) {
  if (listening && hearing) return 'Listening…';
  if (r == null) return listening ? 'Play a string' : '';
  final c = r.cents, a = c.abs();
  if (r.inTune) {
    if (playing) return '';
    // One in tune may be luck: the celebration waits for a run of them.
    final more = TunerModel.celebrateAfter - (r.inTuneRun ?? TunerModel.celebrateAfter);
    return more >= 2
        ? 'In tune! Play it again to check'
        : more == 1
            ? 'In tune! Once more'
            : 'In tune!';
  }
  final flat = c < 0;
  if (!fineTuners) return _mandolin(r, flat: flat, very: a > 40);
  final peg = a > 40;
  final way = peg
      ? (flat ? 'the peg up' : 'the peg down')
      : (flat ? 'clockwise' : 'anti-clockwise');
  final half = fineTunerHalfTurn(c);
  switch (r.trend) {
    case TunerTrend.wrongWay:
      return half ? 'Wrong way! Half a turn $way' : 'Wrong way! Turn $way instead';
    case TunerTrend.overshot:
      return half ? 'Too far! Half a turn back, $way' : 'Too far! Back a little, $way';
    case TunerTrend.closer:
      return half ? 'Closer! Another half turn $way' : 'Closer! Keep turning $way';
    case TunerTrend.none:
      break;
  }
  if (peg) {
    return flat ? 'Very flat · the peg needs a turn up' : 'Very sharp · the peg needs a turn down';
  }
  if (half) return flat ? 'Flat · half a turn clockwise, no more' : 'Sharp · half a turn anti-clockwise, no more';
  return flat ? 'Flat · turn the fine tuner clockwise' : 'Sharp · turn the fine tuner anti-clockwise';
}

/// Close enough that a fine tuner wants only half a turn before listening
/// again. A teacher's rule ("half turn only") for a student who kept turning
/// past the note: the screen says it, and the arrow turns half a turn, slowly,
/// and stops.
const fineTunerHalfTurnCents = 15.0;

bool fineTunerHalfTurn(double cents) => cents.abs() <= fineTunerHalfTurnCents;

/// A mandolin's tuners stick out of the headstock's two edges, G and D on the
/// side nearer the player's eye, A and E on the far side, and their gears
/// run opposite ways: seen end-on, clockwise loosens on both. So the advice
/// is how the top of the button rolls, as the player looks down at it: to
/// tighten, toward the headstock end on G and D, toward the body on A and E.
/// It holds for a left-handed (mirror-image) mandolin too. There are no pegs,
/// so a long way out is the same roll, said louder.
String _mandolin(TunerReading r, {required bool flat, required bool very}) {
  final towards = 'toward ${mandolinRollsToEnd(r.string.name[0], tighten: flat) ? 'the headstock end' : 'the body'}';
  switch (r.trend) {
    case TunerTrend.wrongWay:
      return 'Wrong way! Roll top $towards';
    case TunerTrend.overshot:
      return 'Too far! Roll back $towards';
    case TunerTrend.closer:
      return 'Closer! Keep rolling $towards';
    case TunerTrend.none:
      break;
  }
  final what = very ? (flat ? 'Very flat' : 'Very sharp') : (flat ? 'Flat' : 'Sharp');
  return '$what · roll top $towards';
}

/// Whether, to [tighten] (or loosen) a string of [course] (`'G'`, `'D'`,
/// `'A'` or `'E'`), the top of its tuner button rolls toward the headstock's
/// end (true) or toward the body (false). Tested by hand on a mandolin.
bool mandolinRollsToEnd(String course, {required bool tighten}) =>
    (course == 'G' || course == 'D') == tighten;

/// Before a pluck, with both strings of a mandolin course to be played
/// together: a down stroke through one and an up stroke through the other,
/// the way a player found works ("that should be the instruction").
const unisonPrompt = 'Both strings: down on one, up on the other';

/// With one string of a mandolin course picked: left ringing, the other can
/// sound along with it and pull the reading toward its own pitch.
const dampNote = 'A light touch, just to dampen the other string';

/// What to say once a pluck of both strings of a course has been judged
/// ([UnisonMeter]): [v] is null when it rang too briefly to say, [r] is the
/// course's reading, the pair's pitch together. Only "together, and in tune"
/// passes; [unisonPassed] says whether it did. Anything else says to tune
/// each string, and the player goes there by tapping: the screen stays on
/// both until they do ("the user must say when we come out of two string
/// mode").
String unisonStatus(UnisonVerdict? v, TunerReading? r) {
  if (v == null) return 'Let both strings ring a little longer';
  if (!v.together) return 'They beat, ${v.cents.round()}¢ apart · tap to tune each';
  if (!_pairInTune(r)) return 'Together, but both ${r!.cents < 0 ? 'flat' : 'sharp'} · tap to tune each';
  return 'Together! Both strings in tune';
}

bool unisonPassed(UnisonVerdict? v, TunerReading? r) => v != null && v.together && _pairInTune(r);

/// Each string has been tuned by then; the pair is a check that they
/// match. So its pitch fails only when clearly out (past
/// [TunerModel.outOfTuneCents]), not on the edge of in tune: an E pair 3 to
/// 5 cents flat, each string just "In tune!" alone, was sent back three
/// times (a short-ringing E never settles long enough to say "In tune!").
bool _pairInTune(TunerReading? r) => r == null || r.cents.abs() <= TunerModel.outOfTuneCents;

/// Said when turning the tuner seems to do nothing: the string can catch in
/// its slot in the nut, so the tension doesn't reach the part that sounds,
/// until it jumps all at once. Pushing on the strings between the nut and
/// the tuners lets it through.
const stuckStatus = 'Maybe stuck on the nut · push on the strings behind the nut';

/// Watches the settled readings of one string for a run of notes that were
/// each told to turn, yet stayed put: [stuckAfter] notes in a row, all
/// between [stuckFrom] and [stuckWithin] cents out the same way, within
/// [stuckSpread] cents of each other. Then
/// [stuck] is true until a reading moves, comes into tune, or the string
/// changes.
///
/// Fed one reading per note, as it settles ([add]), by the screen and the
/// replay tool alike.
class StuckWatch {
  static const stuckAfter = 2;
  static const stuckSpread = 1.5;

  /// Only notes this far out count, and no further than [stuckWithin].
  /// Nearer, a turn is small enough to be lost in a pluck's 1–2 cents of
  /// wobble: four replayed sessions said "stuck" at +2.5 to +3.4, with the
  /// player only fussing at the edge of in tune.
  static const stuckFrom = TunerModel.outOfTuneCents;

  /// Further out than this is no string caught in the nut: a misread (an
  /// octave, a harmonic) or a string a long way off, still being brought up.
  static const stuckWithin = 30.0;

  final _run = <double>[];
  int? _midi;

  bool get stuck => _run.length >= stuckAfter;

  void reset() {
    _run.clear();
    _midi = null;
  }

  /// One note's settled reading. Only a note with a reading of its own
  /// ([TunerModel.noteRead]): one that never had one shows the last pose
  /// again, which would look like a string that didn't move.
  void add(TunerReading r) {
    if (r.cents.abs() > stuckWithin || (!r.inTune && r.cents.abs() <= stuckFrom)) {
      _run.clear();
      return;
    }
    if (r.inTune || r.string.midi != _midi) {
      _run.clear();
      _midi = r.string.midi;
      if (r.inTune) return;
    }
    if (_run.isNotEmpty && _run.first.sign != r.cents.sign) _run.clear();
    _run.add(r.cents);
    // From the newest back, the notes that sit within the spread.
    while (_run.length > 1) {
      final lo = _run.reduce(math.min), hi = _run.reduce(math.max);
      if (hi - lo <= stuckSpread) break;
      _run.removeAt(0);
    }
  }
}

/// The label of a mandolin pair's string being tuned: `'outside'`,
/// `'inside'`, with `' again'` the second time round, or matched to
/// [matching] (the first string, `'outside'` or `'inside'`) when it is.
String pairLabel(String which, {bool again = false, String? matching}) =>
    matching != null ? '$which · matching $matching' : again ? '$which again' : which;
