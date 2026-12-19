import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:score_sync/score_sync.dart';
import 'package:musicxml_tools/musicxml_tools.dart';
import 'midi_generator.dart';

/// Playing or stopped: there is no pause. Play always starts again from the
/// selection, so a pause was a stop that left the cursor behind, on a note
/// the next Play wouldn't start from.
enum PlaybackState { playing, stopped }

/// A play-through's range, for starting it again part-way
/// ([PlaybackServiceBase.resumePoint]).
/// [fromIndex]/[toIndex] are slots of the loaded timeline
/// ([MidiData.measureNumbers]' indices), not written-order indices.
typedef ResumePoint = ({
  int fromMeasure,
  int fromNote,
  int? toMeasure,
  int toNote,
  int fromIndex,
  int toIndex,
});

/// Shared timing and highlight-tracking logic for both platform implementations.
/// Subclasses handle the actual audio output.
abstract class PlaybackServiceBase {
  final MidiGenerator generator;

  MidiData? _data;
  ParsedPiece? _piece;
  int _bpm = 115;

  bool loopEnabled = false;

  bool _muted = false;

  /// Silences the sound only: the clock, cursor, count-off and loop run on,
  /// so the score can be played along with a silent cursor.
  bool get muted => _muted;
  set muted(bool v) {
    if (v == _muted) return;
    _muted = v;
    onMuteChanged(v);
  }

  bool _highlightDownbeatOnly = true;

  /// When true, only the first note of each measure (the beat the audio
  /// aligner actually anchors to — see docs/audio-sync-dtw-anchor-compression.md)
  /// is highlighted; the highlight then holds through the rest of the measure
  /// instead of stepping through every note. Intra-measure note timing is
  /// interpolated, not aligned, so per-note highlighting inside a measure can
  /// visibly drift from the audio — this trades that per-note detail for a
  /// highlight that's only ever as precise as what's actually been verified.
  /// Defaults on for the same reason: it's the only highlight granularity
  /// that's actually trustworthy, so it's the one worth showing by default.
  bool get highlightDownbeatOnly => _highlightDownbeatOnly;
  set highlightDownbeatOnly(bool value) {
    if (_highlightDownbeatOnly == value) return;
    _highlightDownbeatOnly = value;
    _resyncHighlightPointer();
  }

  double _highlightLeadSeconds = 0.06;

  /// How far ahead of a note's real onset the highlight fires. Alignment
  /// makes onset times exact, but exact isn't the same as "reads as in time" —
  /// a highlight that lands right on the beat tends to be perceived as late,
  /// since noticing + reacting to it both take time. Default of 60ms sits in
  /// the range the research points to: the ~80-110ms audiovisual
  /// simultaneity threshold, and the 20-100ms a player's own taps typically
  /// precede a beat by (negative mean asynchrony) when keeping time. 0 = old
  /// exact behavior.
  double get highlightLeadSeconds => _highlightLeadSeconds;
  set highlightLeadSeconds(double value) {
    if (_highlightLeadSeconds == value) return;
    _highlightLeadSeconds = value;
    _resyncHighlightPointer();
  }

  PlaybackState _state = PlaybackState.stopped;
  int _fromMeasure = 1;
  int? _toMeasure;
  // Note edges within those measures, for a section starting or ending mid-bar.
  int _fromNote = 0;
  int _toNote = -1;
  // Which pass of those measures, as performance-order indices; -1 = the
  // first occurrence at or after the start.
  int _fromIndex = -1;
  // Under a playing plan ([MidiData.isPlanned]), the plan pass a bar asked
  // for by number is played in: the pass last heard, or -1 for the first
  // occurrence. Kept through the Stop button ([stopKeepingPass]) and a
  // selection's end, dropped by [stop], a load and the end of the piece.
  int _passRef = -1;
  int _toIndex = -1;
  // [clockNow] reading at which [_startOffset] sounds.
  double? _t0;
  double _startOffset = 0.0;
  List<ScheduledNote> _schedule = const [];
  Timer? _timer;

  int _hlPointer = 0;
  int _lastEmittedMeasure = 0;

  // Count-in. Playback time runs from `_startOffset - _countInSeconds` up to
  // `_startOffset`, so the count is simply the stretch where the time cursor sits
  // BEHIND the first note — nothing else in the timing has to know it exists.
  // The plan supplies the numbers and their spacing; this only keeps the clock.
  CountInPlan? _countInPlan;
  double _countInSeconds = 0;
  double _countInBeatSeconds = 0;
  // The first note actually heard, which can be after [_startOffset]: a
  // pickup bar padded with hidden lead rests starts on its barline, a rest
  // before its note. The count's NUMBERS end on the barline (they are the
  // bar's beats); the dot and the display end here.
  double _countInLandingSeconds = 0;

  final Map<int, ValueNotifier<int?>> _measureNotifiers = {};
  final ValueNotifier<int?> currentMeasureNotifier = ValueNotifier(null);
  final ValueNotifier<HighlightEvent?> currentHighlightNotifier = ValueNotifier(null);

  /// The count-off in progress, or null when the music is playing (or stopped).
  /// Drives the "1 .. 2 .. 3" display above the time signature.
  final ValueNotifier<CountInTick?> countInNotifier = ValueNotifier(null);

  /// Counts the times a looped play-through has gone round. Practice mode
  /// fades a support on each (see `practice_mode.dart`); nothing else in the
  /// playback state says a pass is over, since looping stays [PlaybackState.playing].
  final ValueNotifier<int> loopPassNotifier = ValueNotifier(0);

  final _stateCtrl = StreamController<PlaybackState>.broadcast();

  Stream<PlaybackState> get state => _stateCtrl.stream;
  PlaybackState get playbackState => _state;
  int get currentBpm => _bpm;

  PlaybackServiceBase(this.generator);

  ValueNotifier<int?> notifierForMeasure(int n) =>
      _measureNotifiers.putIfAbsent(n, () => ValueNotifier(null));

  Future<void> loadPiece(ParsedPiece piece) => loadPieceAtBpm(piece, _bpm);

  /// Same as [loadPiece], but generates [_data] at an explicit [bpm] instead
  /// of the current tempo — for a subclass whose "tempo" isn't the metronome
  /// tempo slider at all (e.g. MediaPlaybackService's arbitrary internal
  /// generation scale, only known once its alignment has been loaded).
  Future<void> loadPieceAtBpm(ParsedPiece piece, int bpm) async {
    _stopInternal();
    _disposeAndClearNotifiers();
    await generator.init();
    _piece = piece;
    _bpm = bpm;
    _passRef = -1;
    _data = generator.generate(piece, bpm, plan: playingPlan);
  }

  /// How the loaded recording plays the score's repeats ([PlayingPlan]), or
  /// null for the score as written. The timeline is generated with it, so it
  /// matches the one the recording's anchors were aligned on.
  @protected
  PlayingPlan? get playingPlan => null;

  /// The loaded timeline, generated with [playingPlan]: what the cursor,
  /// selections and loops walk. Null before a piece is loaded.
  @protected
  MidiData? get timeline => _data;

  /// The loaded timeline's bars in the order played
  /// ([MidiData.measureNumbers]), which [HighlightEvent.slot] indexes: what
  /// the score asks which ending comes next (`NextEnding`). Null before a
  /// piece is loaded.
  List<int>? get playedMeasureNumbers => _data?.measureNumbers;

  /// Starts (or resumes) playback of measures [fromMeasure]…[toMeasure].
  /// [fromNote] starts part-way into [fromMeasure]; [toNote] stops before that
  /// note of [toMeasure] (`-1` plays all of it) — a section's mid-bar edges.
  /// [fromIndex]/[toIndex] pin those measures to one pass, as indices into
  /// the performance order (`MeasureSelection.startPerf`/`endPerf`); `-1`
  /// takes the first occurrence.
  ///
  /// Under a playing plan ([MidiData.isPlanned]) those indices are into the
  /// order as WRITTEN, while the timeline may go round more often, so the
  /// bar is placed by pass instead: [fromMeasure] plays in the plan pass being
  /// heard (the cursor's, or the last play's start, through a pause or a
  /// selection's end), and from a [stop] in the first pass that has it; the
  /// written pin decides only when that pass doesn't have the bar. The end is
  /// then the first [toMeasure] after the start, as for an unpinned range.
  ///
  /// [countIn], when given, is counted off before the first note sounds; null
  /// starts immediately. Only the Play buttons ask for a count — a loop
  /// repeat and a tempo change both re-enter [play] mid-practice, where counting
  /// in again would be an interruption rather than a service.
  void play({
    int fromMeasure = 1,
    int fromNote = 0,
    int? toMeasure,
    int toNote = -1,
    int fromIndex = -1,
    int toIndex = -1,
    CountInPlan? countIn,
  }) {
    final d = _data;
    if (d == null) return;
    if (d.isPlanned) {
      final heard = currentHighlightNotifier.value?.slot;
      final passes = d.passOfSlot!;
      if (heard != null && heard >= 0 && heard < passes.length) {
        _passRef = passes[heard];
      }
      fromIndex = slotForBar(d, fromMeasure, fromIndex, _passRef);
      toIndex = -1;
    }
    _playSlots(
        fromMeasure: fromMeasure,
        fromNote: fromNote,
        toMeasure: toMeasure,
        toNote: toNote,
        fromIndex: fromIndex,
        toIndex: toIndex,
        countIn: countIn);
  }

  /// Under a plan, the slot of [d]'s timeline that plays bar [measure]: in
  /// plan pass [pass] if it has the bar, else the first slot from that pass
  /// on that is the written occurrence [writtenIndex] (or, failing that,
  /// the bar), else the first anywhere; -1 when the bar never plays. See
  /// [play].
  @visibleForTesting
  static int slotForBar(MidiData d, int measure, int writtenIndex, int pass) {
    final passes = d.passOfSlot!;
    final n = d.measureNumbers.length;
    if (pass >= 0) {
      for (var s = 0; s < n; s++) {
        if (passes[s] == pass && d.measureNumbers[s] == measure) return s;
      }
    }
    final from = pass < 0 ? 0 : passes.indexWhere((p) => p >= pass);
    if (from >= 0) {
      for (var s = from; s < n; s++) {
        if (d.writtenIndexOf(s) == writtenIndex &&
            d.measureNumbers[s] == measure) {
          return s;
        }
      }
      for (var s = from; s < n; s++) {
        if (d.measureNumbers[s] == measure) return s;
      }
    }
    return d.measureNumbers.indexOf(measure);
  }

  /// [play] with [fromIndex]/[toIndex] as slots of the loaded timeline: the
  /// path a play-through re-enters by (a loop, a resume, a moved end), which
  /// already knows the slot it is on.
  void _playSlots({
    required int fromMeasure,
    required int fromNote,
    required int? toMeasure,
    required int toNote,
    required int fromIndex,
    required int toIndex,
    CountInPlan? countIn,
  }) {
    final d = _data;
    if (d == null) return;
    _stopInternal(silent: true);
    _fromMeasure = fromMeasure;
    _toMeasure = toMeasure;
    _fromNote = fromNote;
    _toNote = toNote;
    final pinned = _isPinned(d, fromMeasure, fromIndex);
    _fromIndex = pinned ? fromIndex : -1;
    _toIndex = pinned && toIndex >= fromIndex ? toIndex : -1;
    if (d.isPlanned && _fromIndex >= 0) _passRef = d.passOfSlot![_fromIndex];
    _startOffset = _startOffsetIn(d, fromMeasure, fromNote, _fromIndex);
    // A player that can't place a count (an unaligned recording has no entry
    // to count back from) starts as if none were asked for — rather than
    // showing a "1" that never advances.
    if (!supportsCountIn) countIn = null;
    _countInPlan = countIn;
    final unitSeconds = countInUnitSeconds(_bpm);
    _countInBeatSeconds = countIn == null ? 0 : countIn.unit * unitSeconds;
    _countInSeconds = countIn == null ? 0 : countIn.totalUnits * unitSeconds;
    // t0 goes into the FUTURE by the length of the count. Everything downstream
    // reads `_startOffset + elapsed`, so this makes playback time run *up to*
    // the first note instead of from it — no note sounds and no highlight
    // advances while the cursor is behind the start, so the count-in needs no
    // separate clock, no separate timer and no state machine.
    _t0 = clockNow() + startLookaheadSeconds + _countInSeconds;
    _schedule = scheduleFrom(d, _startOffset, _endSeconds(d));
    _countInLandingSeconds = _schedule.isEmpty ||
            _schedule.first.onsetSeconds < _startOffset ||
            _startsOnCountedRest(d)
        ? _startOffset
        : _schedule.first.onsetSeconds;
    prepareStart(_startOffset);
    countInNotifier.value = countIn == null
        ? null
        : (
            labels: countIn.labels,
            index: 0,
            startMeasure: fromMeasure,
            totalBeats: _countInTotalBeats,
            introProgress: introStartSeconds == null ? null : 0.0,
            perBar: _countInPerBar,
          );

    final events = _activeHighlightEvents;
    final initialSeconds = initialHighlightSeconds();
    _hlPointer = events.isNotEmpty && initialSeconds != null
        ? _findPointer(events, initialSeconds)
        : -1;
    if (_hlPointer >= 0) {
      final ev = events[_hlPointer];
      _lastEmittedMeasure = ev.measureNumber;
      currentMeasureNotifier.value = _lastEmittedMeasure;
      notifierForMeasure(_lastEmittedMeasure).value = ev.noteIndex;
      currentHighlightNotifier.value = ev;
    } else {
      _lastEmittedMeasure = 0;
      currentMeasureNotifier.value = null;
      currentHighlightNotifier.value = null;
    }

    _emitState(PlaybackState.playing);
    _timer = Timer.periodic(const Duration(milliseconds: 40), _tick);
    onPlayStarted(d, _startOffset);
  }

  /// The Stop button: stops, but remembers the plan pass being heard, so
  /// the next Play of a bar asked for by number stays in that pass.
  void stopKeepingPass() {
    if (_state != PlaybackState.playing) return;
    final d = _data;
    final heard = currentHighlightNotifier.value?.slot;
    if (d != null && d.isPlanned && heard != null && heard >= 0 &&
        heard < d.passOfSlot!.length) {
      _passRef = d.passOfSlot![heard];
    }
    _stopInternal();
  }

  void stop() {
    _passRef = -1;
    _stopInternal();
  }

  /// Rebuilds the player's audio after the session was reconfigured (the mic
  /// calibration switches it to play-and-record and back). Nothing by default.
  Future<void> restartAudio() async {}

  void setTempo(int bpm) {
    final resume = _state == PlaybackState.playing ? resumePoint() : null;
    _stopInternal(silent: true);
    _bpm = bpm;
    if (_piece != null) {
      _data = generator.generate(_piece!, bpm, plan: playingPlan);
    }
    if (resume != null) resumeAt(resume);
  }

  /// Where a play-through interrupted now would pick up again: the bar being
  /// played (from its first note, unless it is the start bar), to the same
  /// end. For a change that needs a fresh start mid-play, as [setTempo] does.
  @protected
  ResumePoint resumePoint() {
    final measure = _lastEmittedMeasure > 0 ? _lastEmittedMeasure : _fromMeasure;
    return (
      fromMeasure: measure,
      fromNote: measure == _fromMeasure ? _fromNote : 0,
      toMeasure: _toMeasure,
      toNote: _toNote,
      fromIndex: _lastEmittedMeasure > 0
          ? currentHighlightNotifier.value?.slot ?? -1
          : _fromIndex,
      toIndex: _toIndex,
    );
  }

  /// Plays from [p] at once, with no count: the practice is already going.
  @protected
  void resumeAt(ResumePoint p) => _playSlots(
      fromMeasure: p.fromMeasure,
      fromNote: p.fromNote,
      toMeasure: p.toMeasure,
      toNote: p.toNote,
      fromIndex: p.fromIndex,
      toIndex: p.toIndex);

  /// Moves where the current play-through ends — Play through switched on or
  /// off mid-play — without going back to the start: playback carries on from
  /// the bar (and pass) it is in, as [setTempo] does. Not playing, or the same
  /// end, does nothing; the next Play takes the new end from its caller.
  void setEnd({int? toMeasure, int toNote = -1, int toIndex = -1}) {
    if (_state != PlaybackState.playing) return;
    final d = _data;
    if (d == null) return;
    // A written-order index; under a plan the end is found by bar (see [play]).
    if (d.isPlanned) toIndex = -1;
    if (toMeasure == _toMeasure && toNote == _toNote && toIndex == _toIndex) {
      return;
    }
    var fromMeasure = _fromMeasure;
    var fromNote = _fromNote;
    var fromIndex = _fromIndex;
    CountInPlan? countIn;
    final pt = currentPlaybackSeconds();
    if (pt == null || pt < _startOffset) {
      // Still counting in: start where it was going to, counted again.
      countIn = _countInPlan;
    } else {
      // From the note being heard, on the pass being heard — not the bar's
      // start, which would set the player back by up to a bar.
      final onsets = d.measureOnsetSeconds;
      var idx = 0;
      while (idx + 1 < onsets.length && onsets[idx + 1] <= pt) {
        idx++;
      }
      fromIndex = idx;
      fromMeasure = d.measureNumbers[idx];
      final timings = d.measureNoteTimings[idx];
      fromNote = 0;
      for (var i = 0; i < timings.length && timings[i].$1 <= pt; i++) {
        fromNote = i;
      }
    }
    _playSlots(
        fromMeasure: fromMeasure,
        fromNote: fromNote,
        toMeasure: toMeasure,
        toNote: toNote,
        fromIndex: fromIndex,
        toIndex: toIndex,
        countIn: countIn);
  }

  void _stopInternal({bool silent = false}) {
    _timer?.cancel();
    _timer = null;
    _t0 = null;
    _schedule = const [];
    _countInPlan = null;
    _countInSeconds = 0;
    countInNotifier.value = null;
    if (!silent || _state != PlaybackState.stopped) {
      _emitState(PlaybackState.stopped);
      _clearNotifiers();
    }
    onStopped();
  }

  /// Current position on the playback timeline, in score-seconds, or null if
  /// playback hasn't truly started (nothing to advance to yet). Default:
  /// [clockNow] elapsed since [play]/[_t0]. Override to drive the cursor
  /// from a different clock — see MediaPlaybackService, which maps real
  /// audio file position through its alignment anchors instead.
  double? currentPlaybackSeconds() {
    final t0 = _t0;
    if (t0 == null) return null;
    return _startOffset + clockNow() - t0;
  }

  /// The clock everything in a play-through runs on — the highlight, the
  /// count-in, the loop end AND the notes — in seconds. Wall time by default,
  /// which is what a player that strikes notes from [onTick] needs. A player
  /// that schedules its notes ahead on its own clock (the web's AudioContext)
  /// overrides this with that clock, read as the moment now being HEARD, so
  /// the highlight can't drift from the sound.
  double clockNow() => DateTime.now().microsecondsSinceEpoch / 1e6;

  /// How long after [play] the start (or the count-in, if any) begins, for a
  /// player that needs time to schedule its first notes. 0 by default.
  double get startLookaheadSeconds => 0;

  /// How far ahead of the heard moment ([clockNow]) a player that strikes
  /// notes from [onTick] must strike them — its output latency. The base
  /// calls [onTick] that early in a count-in, and re-enters a loop that early,
  /// so those first notes aren't late. 0 by default.
  double get strikeAheadSeconds => 0;

  /// The [clockNow] reading at which [startOffsetSeconds] sounds — after the
  /// lookahead and any count-in — or null when not playing. A player that
  /// schedules ahead places note `n` at
  /// `playStartClock + n.onsetSeconds - startOffsetSeconds`.
  double? get playStartClock => _t0;

  /// What this play-through sounds, from [scheduleFrom]: set before
  /// [onPlayStarted] is called.
  List<ScheduledNote> get scheduledNotes => _schedule;

  /// The notes to sound when playing [d] from [start] to [end] (score-seconds),
  /// sorted by onset. A note already sounding at [start] — a tie held over the
  /// barline into the start bar is ONE note with an earlier onset — is struck
  /// at [start] for what is left of it, rather than leaving the bar silent
  /// until its next note; anything sounding past [end] is cut there.
  static List<ScheduledNote> scheduleFrom(
      MidiData d, double start, double end) {
    return [
      for (final n in d.notes)
        if (n.offsetSeconds > start && n.onsetSeconds < end && start < end)
          ScheduledNote(
            n.onsetSeconds < start ? start : n.onsetSeconds,
            n.offsetSeconds > end ? end : n.offsetSeconds,
            n.midiNote,
          ),
    ]..sort((a, b) => a.onsetSeconds.compareTo(b.onsetSeconds));
  }

  /// Score-seconds position used only to pick the "current" highlight event —
  /// [currentPlaybackSeconds] plus [highlightLeadSeconds] by default. Override
  /// (see MediaPlaybackService) when the real clock this runs on isn't
  /// score-seconds itself: looking ahead has to happen in that real clock's
  /// own units *before* it's mapped to score-seconds, not by padding the
  /// already-mapped score-seconds value, since a fixed score-seconds pad is a
  /// different amount of real anticipation wherever that mapping's local
  /// slope (real tempo vs. the generated score's tempo) isn't 1:1.
  double? highlightAdvanceSeconds() {
    final pt = currentPlaybackSeconds();
    return pt == null ? null : pt + _highlightLeadSeconds;
  }

  /// The playback-timeline position (score-seconds) the most recent [play]
  /// call was given — exposed read-only for a subclass that needs it without
  /// duplicating [play]'s own bookkeeping (see MediaPlaybackService).
  double get startOffsetSeconds => _startOffset;

  /// Score-seconds position used to seed the highlight the instant [play] is
  /// called, before the first tick has run. Default mirrors the steady-state
  /// highlight target: [startOffsetSeconds] plus the lead. Override when
  /// playback won't actually begin at [startOffsetSeconds]'s mapped real
  /// position — see MediaPlaybackService, which can seek earlier than
  /// that to let a recording's own intro play, so the initial highlight must
  /// reflect "nothing has sounded yet" (null) rather than jumping straight to
  /// the first note.
  double? initialHighlightSeconds() => _startOffset + _highlightLeadSeconds;

  /// The count-in being given by the current play-through, or null — for a
  /// subclass that has to place the count on a clock of its own.
  CountInPlan? get activeCountIn => _countInPlan;

  /// The current count-in's length in score-seconds (0 when there is none).
  double get countInSeconds => _countInSeconds;

  /// Score-seconds of the first note heard in this play-through — where the
  /// count-in lands. At or after [startOffsetSeconds]; later when the start
  /// bar opens with (hidden) rests.
  double get countInLandingSeconds => _countInLandingSeconds;

  /// The count's length to its landing, in counted beats: fractional for a
  /// sub-beat pickup, and past the last number when lead rests follow it.
  double get _countInTotalBeats => _countInBeatSeconds <= 0
      ? 0
      : (_countInSeconds + _countInLandingSeconds - _startOffset) /
          _countInBeatSeconds;

  /// Counted beats in a whole bar where playback starts, so the display can
  /// tell a count that ends on a barline from one a pickup cuts short.
  int get _countInPerBar {
    final p = _piece;
    if (p == null) return 0;
    final meter = p.meterAtNumber(_fromMeasure);
    return barCounting(meter.beats, meter.beatType).perBar;
  }

  /// Whether playback starts on a whole-bar rest, which the highlight counts
  /// beat by beat ([HighlightEvent.restBeat]). The count-in hands over to it
  /// at the barline rather than counting on to the first note heard — over
  /// an opening run of rest bars that sent the dot flying across the screen.
  bool _startsOnCountedRest(MidiData d) {
    for (final e in d.highlightEvents) {
      if (e.onsetSeconds < _startOffset - 1e-6) continue;
      return e.restBeat != null && e.onsetSeconds < _startOffset + 1e-6;
    }
    return false;
  }

  /// Whether this player can give a count-in at all. A recording that isn't
  /// aligned to the score has no first note to count back from.
  bool get supportsCountIn => true;

  /// Called by [play] once the start offset and count-in are settled, BEFORE
  /// [initialHighlightSeconds] is read and [onPlayStarted] runs — for a
  /// subclass whose start depends on both (a recording's lead-in).
  void prepareStart(double startOffsetSeconds) {}

  static bool _isPinned(MidiData d, int fromMeasure, int fromIndex) =>
      fromIndex >= 0 &&
      fromIndex < d.measureNumbers.length &&
      d.measureNumbers[fromIndex] == fromMeasure;

  static double _startOffsetIn(
      MidiData d, int fromMeasure, int fromNote, int pinnedIndex) {
    // fromMeasure is a Measure.number, not an array index — map it via the
    // document-order measureNumbers list so a pickup (number 0) and any
    // non-1-based numbering resolve correctly. Falls back to the start.
    final fromIdx =
        pinnedIndex >= 0 ? pinnedIndex : d.indexOfMeasure(fromMeasure);
    if (fromIdx >= 0 &&
        fromNote > 0 &&
        fromNote < d.measureNoteTimings[fromIdx].length) {
      return d.measureNoteTimings[fromIdx][fromNote].$1;
    }
    return d.measureOnsetSeconds[fromIdx >= 0 ? fromIdx : 0];
  }

  /// The score time [play] would start from for these arguments, without
  /// playing — so a paused video can be shown at a newly selected bar. Null
  /// before a piece is loaded.
  double? startOffsetFor(
      {required int fromMeasure, int fromNote = 0, int fromIndex = -1}) {
    final d = _data;
    if (d == null || d.measureOnsetSeconds.isEmpty) return null;
    if (d.isPlanned) {
      // Where [play] would put it, without moving the pass it remembers.
      final heard = currentHighlightNotifier.value?.slot;
      final passes = d.passOfSlot!;
      final pass = heard != null && heard >= 0 && heard < passes.length
          ? passes[heard]
          : _passRef;
      fromIndex = slotForBar(d, fromMeasure, fromIndex, pass);
    }
    return _startOffsetIn(d, fromMeasure, fromNote,
        _isPinned(d, fromMeasure, fromIndex) ? fromIndex : -1);
  }

  /// Score-seconds at which playback actually begins sounding when that is
  /// EARLIER than the count-in — a recording's intro — or null when there is
  /// no such intro. While the cursor is between this and the count's first
  /// beat the count-in notifier reports intro progress instead of a beat.
  double? get introStartSeconds => null;

  /// How far into the count-in playback is, in counted beats (fractional), or
  /// null when not counting in. Read per frame by the count-in display, which
  /// animates between the 40ms ticks. Negative during a recording's intro, and
  /// [CountInTick.totalBeats] at the first note heard.
  double? countInBeatPosition() {
    final plan = _countInPlan;
    if (plan == null || _countInBeatSeconds <= 0) return null;
    final pt = currentPlaybackSeconds();
    if (pt == null || pt >= _countInLandingSeconds) return null;
    // Led by the same [highlightLeadSeconds] as the note highlight, and for
    // the same reason: a frame reaches the eye a little after it is computed,
    // so a dot drawn at the heard moment lands visibly after the note.
    // Plus [countInDotExtraLeadSeconds]: by ear on the simulator the dot still
    // landed a touch after the note with the highlight's lead alone.
    final ahead = pt +
        (highlightLeadSeconds + countInDotExtraLeadSeconds) *
            scoreSecondsPerRealSecond;
    return (_countInSeconds - (_startOffset - ahead)) / _countInBeatSeconds;
  }

  /// How much further than [highlightLeadSeconds] the count-in dot leads.
  static const countInDotExtraLeadSeconds = 0.04;

  /// Score-seconds that pass per wall-clock second during the count-in — 1 for
  /// a player whose clock IS score time; a recording's local tempo times its
  /// playback speed otherwise. Converts the real-time [highlightLeadSeconds]
  /// into the score time [countInBeatPosition] works in.
  double get scoreSecondsPerRealSecond => 1.0;

  /// One tick of the play loop, without waiting on the 40ms timer.
  @visibleForTesting
  void debugTick() => _tick();

  void _tick([Timer? _]) {
    final d = _data;
    final pt = currentPlaybackSeconds();
    if (d == null || pt == null) return;

    // Still counting in: the time cursor is behind the first note, so nothing
    // sounds and nothing advances — only the count itself moves on. The
    // highlight already sits on the note we're counting towards (set in [play]),
    // which is what makes the count read as leading into it.
    final plan = _countInPlan;
    if (plan != null && _countInBeatSeconds > 0 && pt < _startOffset) {
      final elapsedInCount = _countInSeconds - (_startOffset - pt);
      final totalBeats = _countInTotalBeats;
      // Before the count proper: a recording's own intro is still playing
      // (see [introStartSeconds]). Say so, rather than parking on beat one
      // for however many bars the intro runs.
      final introStart = introStartSeconds;
      final countStart = _startOffset - _countInSeconds;
      if (elapsedInCount < 0 && introStart != null && introStart < countStart) {
        final progress =
            ((pt - introStart) / (countStart - introStart)).clamp(0.0, 1.0);
        // Quantised to 1% so the notifier doesn't rebuild on every tick.
        final q = (progress * 100).round() / 100;
        if (countInNotifier.value?.introProgress != q) {
          countInNotifier.value = (
            labels: plan.labels,
            index: 0,
            startMeasure: _fromMeasure,
            totalBeats: totalBeats,
            introProgress: q,
            perBar: _countInPerBar,
          );
        }
        return;
      }
      final index = (elapsedInCount ~/ _countInBeatSeconds)
          .clamp(0, plan.labels.length - 1);
      final current = countInNotifier.value;
      if (current?.index != index || current?.introProgress != null) {
        countInNotifier.value = (
          labels: plan.labels,
          index: index,
          startMeasure: _fromMeasure,
          totalBeats: totalBeats,
          introProgress: null,
          perBar: _countInPerBar,
        );
      }
      // A player striking ahead of the heard moment has to strike the first
      // notes while the count is still being heard.
      if (pt + strikeAheadSeconds >= _startOffset) onTick(pt, d);
      return;
    }
    // Past the barline but not yet at the first heard note (hidden lead
    // rests): the count stays up on its last number while the dot lands.
    if (countInNotifier.value != null &&
        (plan == null || pt >= _countInLandingSeconds)) {
      countInNotifier.value = null;
    }

    // Advance highlight pointer forward. _hlPointer starts at -1 whenever
    // [play] found nothing to highlight yet (see [initialHighlightSeconds])
    // — e.g. a real recording's own unmatched intro, still playing but with
    // no note of the score to show yet — and stays there until hlPt reaches
    // events[0]'s onset, exactly like every later step.
    //
    // Never onto a note at or past the end: the highlight runs ahead of the
    // sound, so near the end it reached the first note after the selection,
    // which lit up briefly as Play stopped without being heard.
    final end = _endSeconds(d);
    final events = _activeHighlightEvents;
    if (events.isNotEmpty) {
      final hlPt = highlightAdvanceSeconds() ?? pt;
      while (_hlPointer + 1 < events.length &&
             events[_hlPointer + 1].onsetSeconds <= hlPt &&
             events[_hlPointer + 1].onsetSeconds < end - 1e-6) {
        _hlPointer++;
      }
      if (_hlPointer >= 0) {
        final ev = events[_hlPointer];
        if (ev.measureNumber != _lastEmittedMeasure) {
          notifierForMeasure(_lastEmittedMeasure).value = null;
          _lastEmittedMeasure = ev.measureNumber;
          currentMeasureNotifier.value = ev.measureNumber;
        }
        notifierForMeasure(ev.measureNumber).value = ev.noteIndex;
        currentHighlightNotifier.value = ev;
      }
    }

    // Looping, re-enter [strikeAheadSeconds] early: [play] waits that long
    // (its lookahead) before the new pass is heard, so the seam stays tight
    // instead of gaining a gap the length of the output latency. The cost is
    // the highlight leaving the last note that much early.
    // A recording played to the piece's end runs on past the last note, to
    // its clip's end (an outro, a ring-out, notes the score doesn't have):
    // the player reports that end itself ([runsPastPieceEnd]).
    final runsOn = runsPastPieceEnd && !loopEnabled && !_end(d).beforePieceEnd;
    if (!runsOn && (loopEnabled ? pt + strikeAheadSeconds >= end : pt >= end)) {
      endReached();
      return;
    }

    onTick(pt, d);
  }

  /// Whether a play-through that runs to the piece's end (no selection
  /// ending earlier, Loop off) goes on past the last note until the player
  /// itself runs out and calls [endReached]. A recording does: whatever
  /// comes after the last aligned note is part of it.
  @protected
  bool get runsPastPieceEnd => false;

  /// The play-through has reached its end: go round again with the same
  /// bounds if [loopEnabled], otherwise stop. Called by the tick when the
  /// clock gets there, and by a player that knows first — a recording clipped
  /// at the selection's end reports its own completion.
  @protected
  void endReached() {
    if (_state != PlaybackState.playing) return;
    if (loopEnabled) {
      loopPassNotifier.value++;
      _playSlots(
          fromMeasure: _fromMeasure,
          fromNote: _fromNote,
          toMeasure: _toMeasure,
          toNote: _toNote,
          fromIndex: _fromIndex,
          toIndex: _toIndex);
    } else {
      // At the piece's own end the next Play starts over, on the first pass;
      // at a selection's end it replays the pass it was in.
      final d = _data;
      if (d == null || !_end(d).beforePieceEnd) _passRef = -1;
      _stopInternal();
    }
  }

  /// Where the current play-through ends, in score-seconds, when that is
  /// BEFORE the piece's own end — a selection with music after it, which a
  /// player that can be told an end in advance should be told. Null with no
  /// selection, or one running to the last note: there the recording's own
  /// ending (a ring-out, an outro) is part of what is wanted.
  @protected
  double? get selectionEndSeconds {
    final d = _data;
    if (d == null) return null;
    final end = _end(d);
    return end.beforePieceEnd ? end.seconds : null;
  }

  /// Where the current play-through stops (or loops), in score-seconds.
  /// End time = onset of the measure AFTER the selection end (toMeasure), or
  /// the piece end. Map toMeasure (a Measure.number) to its array index first,
  /// then advance one — never assume number == index. Bind to the FIRST
  /// occurrence of toMeasure at or after the play start, so a range inside a
  /// repeated strain stops after that pass (and, with loop on, repeats just
  /// the selection) instead of running on through every repeat pass.
  double _endSeconds(MidiData d) => _end(d).seconds;

  /// [_endSeconds], and whether that end has more of the piece after it.
  ({double seconds, bool beforePieceEnd}) _end(MidiData d) {
    final onsets = d.measureOnsetSeconds;
    final int toIdx;
    if (_toMeasure == null) {
      toIdx = onsets.length - 1;
    } else if (_toIndex >= 0) {
      toIdx = _toIndex;
    } else {
      final startIdx =
          _fromIndex >= 0 ? _fromIndex : d.indexOfMeasure(_fromMeasure);
      toIdx = d.measureNumbers.indexOf(_toMeasure!, startIdx >= 0 ? startIdx : 0);
    }
    final endIdx = (toIdx >= 0 ? toIdx : onsets.length - 1) + 1;
    var endT = endIdx < onsets.length ? onsets[endIdx] : d.totalDurationSeconds;
    var before = _toMeasure != null && endIdx < onsets.length;
    // A mid-bar end stops on the onset of the first note past it.
    if (_toMeasure != null &&
        toIdx >= 0 &&
        _toNote >= 0 &&
        _toNote < d.measureNoteTimings[toIdx].length) {
      endT = d.measureNoteTimings[toIdx][_toNote].$1;
      before = true;
    }
    return (seconds: endT, beforePieceEnd: before);
  }

  /// The highlight-event stream actually driving the notifiers — every note,
  /// or (with [highlightDownbeatOnly]) just each measure's first, per
  /// [noteIndex] `== 0` (a chord's members all share that first note's index,
  /// so a downbeat chord still highlights as one event).
  /// Every highlight event of the loaded piece, in playing order (repeats
  /// unfolded) — the order a wind's fingering panel reads "next" from.
  List<HighlightEvent> get highlightEvents => _data?.highlightEvents ?? const [];

  List<HighlightEvent> get _activeHighlightEvents {
    final events = _data?.highlightEvents ?? const [];
    if (!_highlightDownbeatOnly) return events;
    return [for (final e in events) if (e.noteIndex == 0) e];
  }

  /// Re-derives the highlight pointer/notifiers for the current playback
  /// position against [_activeHighlightEvents] — needed after
  /// [highlightDownbeatOnly] changes mid-playback, since [_hlPointer] is an
  /// index into whichever event list was active and doesn't carry over.
  void _resyncHighlightPointer() {
    final events = _activeHighlightEvents;
    if (events.isEmpty) return;
    final pt = highlightAdvanceSeconds() ?? (_startOffset + _highlightLeadSeconds);
    _hlPointer = _findPointer(events, pt);
    if (_hlPointer < 0) {
      _lastEmittedMeasure = 0;
      currentMeasureNotifier.value = null;
      currentHighlightNotifier.value = null;
      return;
    }
    final ev = events[_hlPointer];
    _lastEmittedMeasure = ev.measureNumber;
    currentMeasureNotifier.value = ev.measureNumber;
    notifierForMeasure(ev.measureNumber).value = ev.noteIndex;
    currentHighlightNotifier.value = ev;
  }

  /// Index into [events] of the last one at or before [fromSeconds], or `-1`
  /// if [fromSeconds] is before every event (nothing has happened yet — e.g.
  /// a recording's unmatched intro still playing before the score's first
  /// note; see [initialHighlightSeconds]).
  int _findPointer(List<HighlightEvent> events, double fromSeconds) {
    int lo = 0, hi = events.length - 1;
    int result = -1;
    while (lo <= hi) {
      final mid = (lo + hi) ~/ 2;
      if (events[mid].onsetSeconds <= fromSeconds) {
        result = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return result;
  }

  void _clearNotifiers() {
    for (final n in _measureNotifiers.values) n.value = null;
    currentMeasureNotifier.value = null;
    currentHighlightNotifier.value = null;
  }

  void _disposeAndClearNotifiers() {
    for (final n in _measureNotifiers.values) n.dispose();
    _measureNotifiers.clear();
    currentMeasureNotifier.value = null;
    currentHighlightNotifier.value = null;
  }

  void _emitState(PlaybackState s) {
    if (_state != s) {
      _state = s;
      _stateCtrl.add(s);
    }
  }

  // --- Overridden by platform implementations ---

  /// Called when play() begins, with [scheduledNotes] and [playStartClock]
  /// already set; subclass starts audio output.
  void onPlayStarted(MidiData data, double startOffsetSeconds);

  /// Called when playback stops or pauses; subclass silences audio.
  void onStopped();

  /// Called every 40ms while playing; subclass triggers note on/off as needed.
  void onTick(double playbackTime, MidiData data);

  /// Called when [muted] changes; subclass silences or restores its output.
  void onMuteChanged(bool muted) {}

  void dispose() {
    _timer?.cancel();
    for (final n in _measureNotifiers.values) n.dispose();
    currentMeasureNotifier.dispose();
    currentHighlightNotifier.dispose();
    countInNotifier.dispose();
    loopPassNotifier.dispose();
    _stateCtrl.close();
  }
}
