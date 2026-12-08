import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:musicxml_tools/musicxml_tools.dart';
import 'chord_editor.dart';
import 'fingering_mapper.dart';
import 'instrument_layer_store.dart';
import 'string_choice_migration.dart';
import 'tuplet_editor.dart';
import 'providers.dart';

/// The bar being edited in place on the piece screen (open gaps:
/// `docs/plan.md` §2). Replaces the old full-screen `EditMeasureScreen`: the
/// piece stays on screen, the edit controls dock beneath it, and every edit is
/// engraved in the editor's one-bar preview ([measurePreviewXmlProvider])
/// before Save writes it to the piece.
///
/// Edits are ephemeral until [MeasureEditController.save], which re-serializes
/// just this measure into the piece's MusicXML file. Cancel discards.
class MeasureEditSession {
  final String pieceId;
  final int measureNumber;
  final List<NoteEvent> notes;

  /// The bar as it was opened, to tell when an edit has moved its lyrics and
  /// whether there is anything to save.
  final List<NoteEvent> originalNotes;
  final int? selectedIndex;
  final bool repeatStart;
  final bool repeatEnd;
  final bool originalRepeatStart;
  final bool originalRepeatEnd;

  /// The volta bracket(s) this bar sits under — `{1}` a first ending, `{2}` a
  /// second, empty for none ([Measure.endings]). Written on Save, not
  /// drafted: brackets span bars, so the whole part's endings are rewritten.
  final Set<int> endings;
  final Set<int> originalEndings;

  /// The whole piece's section start markers. They live outside the MusicXML
  /// (a sidecar), so they're tracked apart from the note/repeat edits.
  final List<Section> sectionStarts;
  final List<Section> originalSectionStarts;

  /// The time signature this bar starts, or null when it carries on in
  /// [meterBefore]. On the first bar it is the piece's opening meter and
  /// never null. Written on Save, not drafted: the draft re-engraves notes.
  final Meter? timeChange;
  final Meter? originalTimeChange;

  /// The meter in force just before this bar — what a bar with no
  /// [timeChange] is in. The opening meter for the first bar.
  final Meter meterBefore;

  /// The key (`<fifths>`) this bar starts, or null when it carries on in
  /// [keyBefore]. On the first bar it is the piece's opening key and never
  /// null. Drafted, unlike the meter: a key fix re-spells the notes of every
  /// bar it governs, and the score should show that before Save.
  final int? keyChange;
  final int? originalKeyChange;

  /// The key in force just before this bar. The opening key for the first.
  final int keyBefore;

  /// Whether this is the piece's first bar, whose meter and key can be
  /// changed but not removed.
  final bool isFirstMeasure;
  final bool saving;

  const MeasureEditSession({
    required this.pieceId,
    required this.measureNumber,
    required this.notes,
    required this.originalNotes,
    required this.selectedIndex,
    required this.repeatStart,
    required this.repeatEnd,
    required this.originalRepeatStart,
    required this.originalRepeatEnd,
    this.endings = const {},
    this.originalEndings = const {},
    required this.sectionStarts,
    required this.originalSectionStarts,
    this.timeChange,
    this.originalTimeChange,
    this.meterBefore = const Meter(4, 4),
    this.keyChange,
    this.originalKeyChange,
    this.keyBefore = 0,
    this.isFirstMeasure = false,
    this.saving = false,
  });

  /// The meter this bar is in, with any pending change.
  Meter get meter => timeChange ?? meterBefore;

  /// The key this bar is in, with any pending change.
  int get key => keyChange ?? keyBefore;

  NoteEvent? get selected =>
      selectedIndex != null && selectedIndex! < notes.length
          ? notes[selectedIndex!]
          : null;

  /// The index a section marker for the selection would occupy. Every note in
  /// a chord shares one onset, so a marker always sits on the stack's primary.
  int? get markerIndex {
    final i = selectedIndex;
    return i == null ? null : ChordEditor.primaryIndexOf(notes, i);
  }

  Section? get markerAtSelection {
    final i = markerIndex;
    if (i == null) return null;
    for (final s in sectionStarts) {
      if (s.startMeasure == measureNumber && s.startNote == i) return s;
    }
    return null;
  }

  bool get notesChanged => !_sameNotes(notes, originalNotes);
  bool get repeatsChanged =>
      repeatStart != originalRepeatStart || repeatEnd != originalRepeatEnd;
  bool get sectionsChanged => !_sameSections(sectionStarts, originalSectionStarts);
  bool get timeChanged => timeChange != originalTimeChange;
  bool get keyChanged => keyChange != originalKeyChange;
  bool get endingsChanged =>
      endings.length != originalEndings.length ||
      !endings.containsAll(originalEndings);
  bool get isDirty =>
      notesChanged ||
      repeatsChanged ||
      sectionsChanged ||
      timeChanged ||
      keyChanged ||
      endingsChanged;

  bool get lyricsMoved =>
      ChordEditor.lyricsMayBeMisaligned(originalNotes, notes);

  MeasureEditSession copyWith({
    List<NoteEvent>? notes,
    List<NoteEvent>? originalNotes,
    int? selectedIndex,
    bool clearSelection = false,
    bool? repeatStart,
    bool? repeatEnd,
    Set<int>? endings,
    List<Section>? sectionStarts,
    Meter? timeChange,
    bool clearTimeChange = false,
    int? keyChange,
    bool clearKeyChange = false,
    bool? saving,
  }) =>
      MeasureEditSession(
        pieceId: pieceId,
        measureNumber: measureNumber,
        notes: notes ?? this.notes,
        originalNotes: originalNotes ?? this.originalNotes,
        selectedIndex:
            clearSelection ? null : (selectedIndex ?? this.selectedIndex),
        repeatStart: repeatStart ?? this.repeatStart,
        repeatEnd: repeatEnd ?? this.repeatEnd,
        originalRepeatStart: originalRepeatStart,
        originalRepeatEnd: originalRepeatEnd,
        endings: endings ?? this.endings,
        originalEndings: originalEndings,
        sectionStarts: sectionStarts ?? this.sectionStarts,
        originalSectionStarts: originalSectionStarts,
        timeChange:
            clearTimeChange ? null : (timeChange ?? this.timeChange),
        originalTimeChange: originalTimeChange,
        meterBefore: meterBefore,
        keyChange: clearKeyChange ? null : (keyChange ?? this.keyChange),
        originalKeyChange: originalKeyChange,
        keyBefore: keyBefore,
        isFirstMeasure: isFirstMeasure,
        saving: saving ?? this.saving,
      );

  static bool _sameNotes(List<NoteEvent> a, List<NoteEvent> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!identical(a[i], b[i]) && a[i] != b[i]) return false;
    }
    return true;
  }

  static bool _sameSections(List<Section> a, List<Section> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      final x = a[i], y = b[i];
      if (x.label != y.label ||
          x.startMeasure != y.startMeasure ||
          x.startNote != y.startNote) {
        return false;
      }
    }
    return true;
  }
}

// Diatonic staff order; stepping ▲/▼ moves one position (octave wraps at B↔C).
const _steps = ['C', 'D', 'E', 'F', 'G', 'A', 'B'];
const _stepSemitone = {'C': 0, 'D': 2, 'E': 4, 'F': 5, 'G': 7, 'A': 9, 'B': 11};
// Explicit alter for each forced accidental; 'none' (null) instead follows the
// key signature via KeySignature.defaultAlter.
const _accidentalAlter = {'flat': -1, 'natural': 0, 'sharp': 1};

final measureEditProvider =
    StateNotifierProvider<MeasureEditController, MeasureEditSession?>(
        MeasureEditController.new);

/// The bar open in the editor, alone ([buildMeasureExcerptXml]) and as the
/// instrument reads it, with the session's [MeasureDraft] applied: what the
/// editor's preview engraves. Engraving one bar takes a fraction of the time
/// the whole piece does, which waits for Save. Two scores: the clef, key and
/// time in force at the bar ([buildPreambleXml]), drawn on their own to its
/// left, and the bar with them hidden. Null with no bar open.
final measurePreviewXmlProvider =
    FutureProvider<({String preamble, String bar})?>((ref) async {
  final number =
      ref.watch(measureEditProvider.select((s) => s?.measureNumber));
  final piece = ref.watch(selectedPieceProvider);
  if (number == null || piece == null) return null;
  final draft = ref.watch(measureDraftProvider);
  var xml = await ref.watch(pieceMusicXmlProvider.future);
  final view = await ref.watch(instrumentViewProvider.future);
  if (xml == null) return null;
  if (draft != null && draft.pieceId == piece.id) {
    try {
      xml = draft.applyTo(xml);
    } catch (_) {
      // A draft that can't be applied shows the bar as saved.
    }
  }
  if (view != null) xml = view.apply(xml!);
  xml = FingeringXmlInjector.stripFingerings(xml!);
  final excerpt = buildMeasureExcerptXml(xml, number);
  final bar = buildMeasureExcerptXml(xml, number, hidePreamble: true);
  if (excerpt == null || bar == null) return null;
  return (preamble: buildPreambleXml(excerpt), bar: bar);
});

class MeasureEditController extends StateNotifier<MeasureEditSession?> {
  final Ref _ref;
  Timer? _draftTimer;

  MeasureEditController(this._ref) : super(null);

  /// How long the bar waits after the last edit before re-engraving the piece
  /// with it. The cards update at once; a full engrave is ~1s on a phone, so
  /// tapping ▲ five times should cost one, not five.
  static const draftDelay = Duration(milliseconds: 250);

  // ── Session lifecycle ──────────────────────────────────────────────────

  /// Opens [measureNumber] for editing. Returns false when there's no parsed
  /// piece to edit.
  bool start(int measureNumber) {
    final piece = _ref.read(selectedPieceProvider);
    final parsed = _ref.read(parsedPieceProvider).valueOrNull;
    if (piece == null || parsed == null || parsed.measures.isEmpty) {
      return false;
    }
    _clearDraft();
    var index = parsed.measures.indexWhere((m) => m.number == measureNumber);
    if (index < 0) {
      index = (measureNumber - 1).clamp(0, parsed.measures.length - 1);
    }
    final measure = parsed.measures[index];
    final isFirst = index == 0;
    final timeChange =
        isFirst ? parsed.openingMeter : measure.timeChange;
    final keyChange = isFirst ? parsed.keyAt(0) : measure.keyChange;
    // Repair the chord invariant up front — OMR output can carry a stray
    // leading <chord/> or a member whose duration drifted from its primary.
    // The bar's string choices live in the instrument layer, not the score;
    // the editor holds them on its notes, as a 0 or 4 `scoreFinger`, while
    // the bar is open (see [save]).
    final notes = StringChoiceMigration.withChoices(
        ChordEditor.normalize(measure.notes),
        _choicesOf(measure.number));
    final sections = List<Section>.of(piece.sections);
    state = MeasureEditSession(
      pieceId: piece.id,
      measureNumber: measure.number,
      notes: notes,
      originalNotes: notes,
      selectedIndex: notes.isEmpty ? null : 0,
      repeatStart: measure.repeatStart,
      repeatEnd: measure.repeatEnd,
      originalRepeatStart: measure.repeatStart,
      originalRepeatEnd: measure.repeatEnd,
      endings: measure.endings,
      originalEndings: measure.endings,
      sectionStarts: sections,
      originalSectionStarts: List.of(sections),
      timeChange: timeChange,
      originalTimeChange: timeChange,
      meterBefore: isFirst ? parsed.openingMeter : parsed.meterAt(index - 1),
      keyChange: keyChange,
      originalKeyChange: keyChange,
      keyBefore: isFirst ? parsed.keyAt(0) : parsed.keyAt(index - 1),
      isFirstMeasure: isFirst,
    );
    return true;
  }

  /// Discards the session and its draft; the piece shows the file again.
  void cancel() {
    _clearDraft();
    state = null;
  }

  void _clearDraft() {
    _draftTimer?.cancel();
    if (_ref.read(measureDraftProvider) != null) {
      _ref.read(measureDraftProvider.notifier).state = null;
    }
  }

  void _update(MeasureEditSession next, {bool redraft = true}) {
    state = next;
    if (!redraft) return;
    _draftTimer?.cancel();
    _draftTimer = Timer(draftDelay, _publishDraft);
  }

  /// A key (in fifths) chosen on the instrument's view, as the source states
  /// it; null stays null (no key change).
  int? _keyToSource(int? fifths) => fifths == null
      ? null
      : _ref.read(instrumentViewProvider).valueOrNull?.keyToSource(fifths) ??
          fifths;

  /// Measure [measureNumber]'s string choices in the instrument layer, by
  /// note index.
  Map<int, int> _choicesOf(int measureNumber) {
    final all = _ref.read(stringChoicesProvider).valueOrNull ?? const {};
    return {
      for (final e in all.entries)
        if (InstrumentLayerStore.measureOf(e.key) == measureNumber)
          if (int.tryParse(e.key.substring(e.key.indexOf(':') + 1))
              case final i?)
            i: e.value,
    };
  }

  /// [notes], edited on the instrument's view, as they belong in the source.
  List<NoteEvent> _toSource(List<NoteEvent> notes) =>
      _ref.read(instrumentViewProvider).valueOrNull?.toSource(notes) ?? notes;

  void _publishDraft() {
    final s = state;
    if (s == null) return;
    final parsed = _ref.read(parsedPieceProvider).valueOrNull;
    final draft = _ref.read(measureDraftProvider.notifier);
    final rebuild = s.notesChanged || s.repeatsChanged;
    if (!rebuild && !s.keyChanged) {
      if (draft.state != null) draft.state = null;
      return;
    }
    draft.state = MeasureDraft(
      pieceId: s.pieceId,
      measureNumber: s.measureNumber,
      // The bar is edited on the instrument's view; the draft is applied to
      // the source, so it goes back first (docs/family/layers.md).
      notes: rebuild ? _toSource(s.notes) : null,
      key: s.keyChanged ? (fifths: _keyToSource(s.keyChange)) : null,
      divisions: parsed?.divisions ?? draft.state?.divisions ?? 1,
      repeatStart: s.repeatStart,
      repeatEnd: s.repeatEnd,
    );
  }

  @override
  void dispose() {
    _draftTimer?.cancel();
    super.dispose();
  }

  // ── Selection ──────────────────────────────────────────────────────────

  void select(int i) {
    final s = state;
    if (s == null) return;
    _update(s.copyWith(selectedIndex: i), redraft: false);
  }

  // ── Pitch math ─────────────────────────────────────────────────────────

  // This bar's own key, pending change included — not the piece's opening
  // key, which a bar after a key change doesn't follow.
  int get _keyFifths => state?.key ?? 0;

  static ({String step, int alter, int octave}) _parse(String pitch) {
    final m = RegExp(r'^([A-G])([#b]?)(\d)$').firstMatch(pitch);
    if (m == null) return (step: 'B', alter: 0, octave: 4);
    final alter = m.group(2) == '#' ? 1 : (m.group(2) == 'b' ? -1 : 0);
    return (step: m.group(1)!, alter: alter, octave: int.parse(m.group(3)!));
  }

  static String _pitchString(String step, int alter, int octave) =>
      '$step${alter > 0 ? '#' : (alter < 0 ? 'b' : '')}$octave';

  static int _midi(String step, int alter, int octave) =>
      (_stepSemitone[step] ?? 0) + (octave + 1) * 12 + alter;

  void stepPitch(int dir) {
    final s = state;
    final i = s?.selectedIndex;
    if (s == null || i == null) return;
    final p = _parse(s.notes[i].pitch);
    var idx = _steps.indexOf(p.step) + dir;
    var octave = p.octave;
    if (idx > 6) {
      idx = 0;
      octave += 1;
    } else if (idx < 0) {
      idx = 6;
      octave -= 1;
    }
    final step = _steps[idx];
    final alter = KeySignature.defaultAlter(_keyFifths, step);
    // ChordEditor.repitch drops the now-stale fingering but carries the
    // structural fields (chord membership, chord symbol, rhythm) through.
    _update(s.copyWith(
      notes: ChordEditor.replaceAt(
        s.notes,
        i,
        ChordEditor.repitch(
          s.notes[i],
          pitch: _pitchString(step, alter, octave),
          midiNumber: _midi(step, alter, octave),
          octave: octave,
        ),
      ),
    ));
  }

  void setAccidental(String? kind) {
    final s = state;
    final i = s?.selectedIndex;
    if (s == null || i == null || s.notes[i].isRest) return;
    final n = s.notes[i];
    final p = _parse(n.pitch);
    final alter =
        _accidentalAlter[kind] ?? KeySignature.defaultAlter(_keyFifths, p.step);
    final newMidi = _midi(p.step, alter, p.octave);
    // Keep the fingering only while the sounding pitch is unchanged (e.g.
    // clearing a courtesy natural); a real pitch change invalidates it.
    _update(s.copyWith(
      notes: ChordEditor.replaceAt(
        s.notes,
        i,
        ChordEditor.repitch(
          n,
          pitch: _pitchString(p.step, alter, p.octave),
          midiNumber: newMidi,
          octave: p.octave,
          displayAccidental: kind,
          keepFingering: newMidi == n.midiNumber,
        ),
      ),
    ));
  }

  // ── Open string / 4th finger ───────────────────────────────────────────

  /// Pins the selected note to the open string (0) or the 4th finger (4), or
  /// with null hands it back to the piece's setting. Stored as the note's
  /// `<fingering>` ([NoteEvent.scoreFinger]), which Save writes and
  /// [FingeringMapper] obeys, so the choice reaches every view.
  void setStringChoice(int? finger) {
    final s = state;
    final i = s?.selectedIndex;
    if (s == null || i == null || s.notes[i].isRest) return;
    final n = s.notes[i];
    if (!_ref.read(instrumentProfileProvider).hasFourthFingerChoice(
        n.midiNumber)) {
      return;
    }
    final notes = ChordEditor.replaceAt(
      s.notes,
      i,
      finger == null
          ? n.copyWith(clearScoreFinger: true)
          : n.copyWith(scoreFinger: finger),
    );
    _update(s.copyWith(notes: _refingered(s.measureNumber, notes)));
  }

  // ── Bowing ─────────────────────────────────────────────────────────────

  /// Marks the selected note down-bow or up-bow, or with null clears it.
  /// Setting the bowing it already has clears it, so a toggle can call this
  /// directly. A chord's bowing is its stem's: it goes on the primary, which
  /// is where MusicXML (and the engraver) look for it. Rests take none.
  void setBowing(Bowing? bowing) {
    final s = state;
    final sel = s?.selectedIndex;
    if (s == null || sel == null) return;
    final i = ChordEditor.primaryIndexOf(s.notes, sel);
    final n = s.notes[i];
    if (n.isRest) return;
    final next = bowing == n.bowing ? null : bowing;
    _update(s.copyWith(
      notes: ChordEditor.replaceAt(
        s.notes,
        i,
        next == null ? n.copyWith(clearBowing: true) : n.copyWith(bowing: next),
      ),
    ));
  }

  // ── Chord symbols ──────────────────────────────────────────────────────

  /// Starts chord [label] (`Am`, `D/F#`) at the selected note, or with null
  /// removes the one there. It goes on the stem: a `<harmony>` stands before
  /// a chord's first note. Saved as a `<harmony>` by
  /// [MeasureXmlEditor.replaceMeasureNotes].
  void setChordSymbol(String? label) {
    final s = state;
    final sel = s?.selectedIndex;
    if (s == null || sel == null) return;
    final i = ChordEditor.primaryIndexOf(s.notes, sel);
    final n = s.notes[i];
    if (n.chordSymbol == label) return;
    _update(s.copyWith(
      notes: ChordEditor.replaceAt(
        s.notes,
        i,
        label == null
            ? n.copyWith(clearChordSymbol: true)
            : n.copyWith(chordSymbol: label),
      ),
    ));
  }

  /// Moves the selected note's chord to the previous ([dir] −1) or next (+1)
  /// beat-carrying note of the bar, and selects that note. Stacked notes are
  /// stepped over. Does nothing at the bar's edge, or onto a note that has a
  /// chord of its own.
  void moveChord(int dir) {
    final s = state;
    final sel = s?.selectedIndex;
    if (s == null || sel == null) return;
    final from = ChordEditor.primaryIndexOf(s.notes, sel);
    final to = chordMoveTarget(s.notes, from, dir);
    if (to == null) return;
    final label = s.notes[from].chordSymbol!;
    final notes = [...s.notes];
    notes[from] = notes[from].copyWith(clearChordSymbol: true);
    notes[to] = notes[to].copyWith(chordSymbol: label);
    _update(s.copyWith(notes: notes, selectedIndex: to));
  }

  /// Where [moveChord] would take the chord at [from], or null.
  static int? chordMoveTarget(List<NoteEvent> notes, int from, int dir) {
    if (notes[from].chordSymbol == null) return null;
    var i = from + dir;
    while (i >= 0 && i < notes.length && notes[i].isChord) {
      i += dir;
    }
    if (i < 0 || i >= notes.length || notes[i].chordSymbol != null) return null;
    return i;
  }

  /// [notes] fingered as they will be once saved: the whole piece with this
  /// measure swapped in goes back through the mapper, so Auto sees the same
  /// neighbours (across the barlines too) as the piece view will.
  List<NoteEvent> _refingered(int measureNumber, List<NoteEvent> notes) {
    final parsed = _ref.read(parsedPieceProvider).valueOrNull;
    if (parsed == null) return notes;
    final k = parsed.measures.indexWhere((m) => m.number == measureNumber);
    if (k < 0) return notes;
    final measures = [...parsed.measures];
    measures[k] = measures[k].copyWithNotes(notes);
    final mapped = _ref.read(fingeringMapperProvider).map(
        parsed.copyWithMeasures(measures),
        preference: _ref.read(violinStringPreferenceProvider));
    return mapped.measures[k].notes;
  }

  // ── Rhythm and structure ───────────────────────────────────────────────

  void changeDuration({required bool longer}) {
    final s = state;
    final i = s?.selectedIndex;
    if (s == null || i == null) return;
    // Step from the PRIMARY, not the selected member, so a member that somehow
    // drifted can't propagate its value to the rest of the stack.
    final p = s.notes[ChordEditor.primaryIndexOf(s.notes, i)];
    final step = longer
        ? DurationStep.next(p.noteValue, p.dotted)
        : DurationStep.previous(p.noteValue, p.dotted);
    _update(s.copyWith(notes: ChordEditor.setDuration(s.notes, i, step)));
  }

  void toggleRest() {
    final s = state;
    final i = s?.selectedIndex;
    if (s == null || i == null) return;
    _update(s.copyWith(notes: ChordEditor.toggleRest(s.notes, i)));
  }

  /// Joins the selected note to the previous note's stem, or detaches it.
  void toggleStack() {
    final s = state;
    final i = s?.selectedIndex;
    if (s == null || i == null) return;
    final notes = ChordEditor.canUnstack(s.notes, i)
        ? ChordEditor.unstack(s.notes, i)
        : ChordEditor.stack(s.notes, i);
    // A marker on a note that just became a member has to follow its stack's
    // primary — a section can't begin mid-stem.
    _update(s.copyWith(
      notes: notes,
      sectionStarts: ChordEditor.normalizeMarkers(
          notes, s.sectionStarts, s.measureNumber),
    ));
  }

  /// Makes the selected note and the next two a triplet, or undoes the
  /// triplet it is in. See [TupletEditor].
  void toggleTriplet() {
    final s = state;
    final i = s?.selectedIndex;
    if (s == null || i == null) return;
    if (TupletEditor.blockedReason(s.notes, i) != null) return;
    _update(s.copyWith(notes: TupletEditor.toggle(s.notes, i)));
  }

  void insert() {
    final s = state;
    final i = s?.selectedIndex;
    if (s == null || i == null) return;
    final n = s.notes[i];
    final r = ChordEditor.insertAfter(
      s.notes,
      i,
      NoteEvent(
        pitch: n.pitch,
        midiNumber: n.midiNumber,
        octave: n.octave,
        noteValue: NoteValue.quarter,
        dotted: false,
        isRest: n.isRest,
      ),
    );
    _update(s.copyWith(notes: r.notes, selectedIndex: r.selectedIndex));
  }

  void delete() {
    final s = state;
    final i = s?.selectedIndex;
    if (s == null || i == null) return;
    final r = ChordEditor.deleteAt(s.notes, i);
    _update(s.copyWith(
      notes: r.notes,
      selectedIndex: r.selectedIndex,
      clearSelection: r.selectedIndex == null,
    ));
  }

  void toggleRepeatStart() {
    final s = state;
    if (s == null) return;
    _update(s.copyWith(repeatStart: !s.repeatStart));
  }

  void toggleRepeatEnd() {
    final s = state;
    if (s == null) return;
    _update(s.copyWith(repeatEnd: !s.repeatEnd));
  }

  /// Steps this bar's volta through none → first ending → second ending →
  /// none. A bar under some other bracket (`1, 2`, or a third ending) goes
  /// to none. Applied on Save, not drafted.
  void cycleEnding() {
    final s = state;
    if (s == null) return;
    final e = s.endings;
    final Set<int> next = e.isEmpty
        ? const {1}
        : (e.length == 1 && e.first == 1)
            ? const {2}
            : const {};
    _update(s.copyWith(endings: next), redraft: false);
  }

  /// Sets (or with an empty [label], clears) the section marker at the
  /// selected note. Applied on Save, not drafted: markers aren't MusicXML.
  void setSectionMarker(String label) {
    final s = state;
    final i = s?.markerIndex;
    if (s == null || i == null) return;
    final next = s.sectionStarts
        .where((m) => !(m.startMeasure == s.measureNumber && m.startNote == i))
        .toList();
    if (label.isNotEmpty) {
      next.add(Section(
          label: label, startMeasure: s.measureNumber, startNote: i));
    }
    _update(s.copyWith(sectionStarts: next), redraft: false);
  }

  /// Sets the time signature this bar starts — or with null, makes it carry
  /// on in the meter before it (not on the first bar, which always has one).
  /// Applied on Save, not drafted.
  void setTimeChange(Meter? meter) {
    final s = state;
    if (s == null) return;
    if (meter == null && s.isFirstMeasure) return;
    _update(
        meter == null
            ? s.copyWith(clearTimeChange: true)
            : s.copyWith(timeChange: meter),
        redraft: false);
  }

  /// Sets the key this bar starts — or with null, makes it carry on in the
  /// key before it (not on the first bar, which always has one). The bar's
  /// notes that were following the old key are re-spelt into the new one at
  /// once, as Save will re-spell them in the file ([KeySignature.rekeyBar]);
  /// the draft shows the rest of the bars it governs.
  void setKeyChange(int? fifths) {
    final s = state;
    if (s == null) return;
    if (fifths == null && s.isFirstMeasure) return;
    final notes = _rekeyed(s, fifths ?? s.keyBefore);
    // Untouched notes stay "unchanged" when only the key moved: the file is
    // re-spelt in place on Save, which keeps what rebuilding the bar drops
    // (`<stem>`, the printed beams — see [MeasureXmlEditor]).
    final untouched = !s.notesChanged;
    final keyed = fifths == null
        ? s.copyWith(clearKeyChange: true)
        : s.copyWith(keyChange: fifths);
    _update(keyed.copyWith(
      notes: notes,
      originalNotes: untouched ? notes : null,
    ));
  }

  /// [s]'s notes re-spelt from its key into [to], refingered: the same rule
  /// [MeasureXmlEditor.setKeyChange] applies to the file.
  List<NoteEvent> _rekeyed(MeasureEditSession s, int to) {
    if (s.key == to) return s.notes;
    // A tie into this bar continues the bar before's last note, which the
    // change doesn't touch.
    KeyCarry? carry;
    final parsed = _ref.read(parsedPieceProvider).valueOrNull;
    final k =
        parsed?.measures.indexWhere((m) => m.number == s.measureNumber) ?? -1;
    if (k > 0) {
      carry = KeySignature.unchangedCarry(parsed!.measures[k - 1].notes
          .map(KeySignature.keyedOf)
          .whereType<KeyedNote>()
          .lastOrNull);
    }
    final keyed = s.notes.map(KeySignature.keyedOf).toList();
    final (alters, _) =
        KeySignature.rekeyBar(keyed, s.key, to, carryIn: carry);
    var changed = false;
    final out = <NoteEvent>[];
    for (var i = 0; i < s.notes.length; i++) {
      final was = keyed[i], a = alters[i];
      if (was == null || a == null || a == was.alter) {
        out.add(s.notes[i]);
        continue;
      }
      changed = true;
      out.add(s.notes[i].copyWith(
        pitch: _pitchString(was.step, a, was.octave),
        midiNumber: _midi(was.step, a, was.octave),
      ));
    }
    return changed ? _refingered(s.measureNumber, out) : s.notes;
  }

  // ── Persistence ────────────────────────────────────────────────────────

  /// Writes the bar (and the section markers) and closes the session. Throws
  /// on failure, leaving the session open so nothing typed is lost.
  Future<void> save() async {
    final s = state;
    final piece = _ref.read(selectedPieceProvider);
    final parsed = _ref.read(parsedPieceProvider).valueOrNull;
    if (s == null || piece == null || parsed == null) return;
    if (!s.isDirty) {
      cancel();
      return;
    }
    state = s.copyWith(saving: true);
    try {
      final repo = _ref.read(pieceRepositoryProvider);
      var xml = await repo.loadMusicXml(piece);
      // The key first: it re-spells the notes of every bar it governs, this
      // one included, and a rebuilt bar then overwrites its own.
      if (s.keyChanged) {
        final f = _keyToSource(s.keyChange);
        xml = f == null
            ? MeasureXmlEditor.removeKeyChange(xml, s.measureNumber)
            : MeasureXmlEditor.setKeyChange(xml, s.measureNumber, f);
      }
      if (s.notesChanged || s.repeatsChanged) {
        // The score gets the notes without their string choices; the choices
        // go to the instrument layer below.
        xml = MeasureXmlEditor.replaceMeasureNotes(
            xml,
            s.measureNumber,
            _toSource(StringChoiceMigration.withoutChoices(
                s.notes, _ref.read(instrumentProfileProvider))),
            parsed.divisions);
        xml = MeasureXmlEditor.setMeasureRepeats(xml, s.measureNumber,
            start: s.repeatStart, end: s.repeatEnd);
      }
      if (s.endingsChanged) {
        xml = MeasureXmlEditor.setMeasureEndings(
            xml, s.measureNumber, s.endings);
      }
      if (s.timeChanged) {
        final m = s.timeChange;
        xml = m == null
            ? MeasureXmlEditor.removeTimeChange(xml, s.measureNumber)
            : MeasureXmlEditor.setTimeChange(xml, s.measureNumber,
                beats: m.beats, beatType: m.beatType);
      }
      // Materializes a writable copy on a bundled fixture's first edit, so the
      // returned piece is always file-backed.
      // The layer first: if the score write fails after it, the bar keeps
      // its old notes and a harmless choice, rather than losing the choice.
      if (s.notesChanged) {
        final layers = _ref.read(instrumentLayerStoreProvider);
        final layer = await _ref.read(instrumentLayerIdProvider.future);
        await layers.setStringChoices(
            piece.id,
            layer,
            InstrumentLayerStore.withMeasure(
                await layers.stringChoices(piece.id, layer),
                s.measureNumber,
                StringChoiceMigration.ofNotes(
                    s.notes, _ref.read(instrumentProfileProvider))));
        _ref.invalidate(stringChoicesProvider);
      }
      final updated = await repo.writeEditedMusicXml(piece, xml);
      await repo.saveSections(piece.id, s.sectionStarts);
      _draftTimer?.cancel();
      state = null;
      // The file now says what the draft did; drop the draft in the same
      // breath as the piece swap so the views re-read once.
      _ref.read(measureDraftProvider.notifier).state = null;
      _ref.read(selectedPieceProvider.notifier).state =
          updated.copyWith(sections: s.sectionStarts);
      _ref.invalidate(piecesProvider);
      _ref.invalidate(pieceMusicXmlProvider);
    } catch (_) {
      if (mounted && state != null) state = state!.copyWith(saving: false);
      rethrow;
    }
  }
}
