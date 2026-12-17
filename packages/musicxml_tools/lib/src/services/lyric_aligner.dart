import 'dart:math' as math;

import '../models/note_event.dart';
import '../models/parsed_piece.dart';
import 'syllabifier.dart';

/// What one token of typed lyrics asks for.
enum LyricTokenKind {
  /// A syllable, sung on a note of its own.
  syllable,

  /// `_`: the syllable before is held over one more note.
  hold,

  /// `*`: one note with nothing sung on it.
  skip,
}

/// One token of a verse's lyrics as the player typed them (plan.md §8,
/// Phase 4): a syllable, or a `_` hold or `*` skip that takes a note.
class LyricToken {
  final String text;
  final LyricTokenKind kind;

  /// Where the syllable sits in its word, MusicXML's `<syllabic>`.
  final String syllabic;

  const LyricToken(this.text,
      {this.kind = LyricTokenKind.syllable, this.syllabic = 'single'});

  bool get isSyllable => kind == LyricTokenKind.syllable;

  @override
  bool operator ==(Object other) =>
      other is LyricToken &&
      other.text == text &&
      other.kind == kind &&
      other.syllabic == syllabic;

  @override
  int get hashCode => Object.hash(text, kind, syllabic);

  @override
  String toString() => 'LyricToken($text, ${kind.name}, $syllabic)';
}

/// Typed lyrics to tokens and back.
///
/// The text is the convention of ABC's `w:` lines: words split by spaces,
/// syllables by `-`, `_` holds the syllable before over one more note, and
/// `*` leaves a note unsung. Line breaks are spaces.
class LyricText {
  /// [text]'s tokens, in order.
  static List<LyricToken> parse(String text) => [
        for (final line in parseLines(text)) ...line,
      ];

  /// [text]'s tokens line by line: one list per line of [text], empty lines
  /// included. A scan writes one line per printed system (plan.md §8, Phase
  /// 4.5), which [LyricAligner.alignBySystem] keeps to. A word broken
  /// across a line end ("beau-" then "ty") stays one word.
  static List<List<LyricToken>> parseLines(String text) {
    final lines = <List<LyricToken>>[];
    var joinNext = false;
    for (final line in text.split('\n')) {
      final out = <LyricToken>[];
      lines.add(out);
      joinNext = _parseLine(line, out, joinNext);
    }
    return lines;
  }

  /// Adds [line]'s tokens to [out]; returns whether its last syllable's word
  /// goes on past it. [joined]: the word before it went on.
  static bool _parseLine(String line, List<LyricToken> out, bool joined) {
    // Split on plain spaces only: a no-break space joins two words into one
    // syllable, as ABC's `~` does.
    for (final raw in line.split(RegExp(r'[ \t\r]+'))) {
      if (raw.isEmpty) continue;
      // Holds and skips may be typed against a word: "game_" or "*the".
      final parts = RegExp(r'[_*]|[^_*]+').allMatches(raw).map((m) => m[0]!);
      for (final p in parts) {
        if (p == '_' || p == '*') {
          out.add(LyricToken(p,
              kind: p == '_' ? LyricTokenKind.hold : LyricTokenKind.skip));
          continue;
        }
        final syll = [
          for (final s in p.split(RegExp(r'-+'))) if (s.isNotEmpty) s,
        ];
        if (syll.isEmpty) continue;
        // A hyphen at either end joins this piece to its neighbour's word.
        final joinedBefore = p.startsWith('-') || joined;
        final joinedAfter = p.endsWith('-');
        for (var i = 0; i < syll.length; i++) {
          final starts = i > 0 || joinedBefore;
          final goesOn = i < syll.length - 1 || joinedAfter;
          out.add(LyricToken(syll[i],
              syllabic: starts
                  ? (goesOn ? 'middle' : 'end')
                  : (goesOn ? 'begin' : 'single')));
        }
        joined = joinedAfter;
      }
    }
    return joined;
  }

  /// [text] with every word that has no hyphen split by [Syllabifier], so
  /// the player sees, and can correct, the split the aligner will use.
  static String hyphenate(String text) => text.replaceAllMapped(
      RegExp(r'[^\s_*]+'),
      (m) => m[0]!.contains('-') ? m[0]! : Syllabifier.split(m[0]!).join('-'));

  /// The text of [syllables], one per sung note in order: the inverse of
  /// [parse] for syllables alone.
  static String format(Iterable<Lyric> syllables) => formatLines([syllables]);

  /// [format] of each system's syllables, one line per system: a word that
  /// runs on into the next system ends its line with `-`.
  static String formatLines(Iterable<Iterable<Lyric>> systems) {
    final b = StringBuffer();
    Lyric? prev;
    var firstLine = true;
    for (final line in systems) {
      if (!firstLine) {
        if (prev != null && prev.wordGoesOn) b.write('-');
        b.write('\n');
      }
      firstLine = false;
      var lineStart = true;
      for (final s in line) {
        if (!lineStart) {
          b.write(prev!.wordGoesOn || s.continuesWord ? '-' : ' ');
        }
        b.write(s.text);
        prev = s;
        lineStart = false;
      }
    }
    return b.toString();
  }
}

/// A note a syllable can go on: struck, not a rest, not tied into, and the
/// stem note of a chord.
class LyricSlot {
  /// The bar's `number`, and the index into its `Measure.notes`: what
  /// [LyricXmlInjector.setVerse] takes.
  final int measureNumber;
  final int noteIndex;
  final NoteEvent note;

  /// The note's length in quarter notes.
  final double quarters;

  /// Under a slur that began on an earlier note: a melisma's note, so
  /// cheap to leave unsung.
  final bool inSlur;

  /// The first slot of a system: where a scanned line of lyrics starts.
  /// In a score that prints no systems of its own, the first slot of each
  /// authored ABC music line ([Measure.lineStartNote]) instead, so lyrics
  /// typed a line per ABC line are laid line by line too.
  final bool systemStart;

  /// Struck on a beat of the bar (a dotted quarter's in 6/8). A syllable
  /// held over notes no slur marks mostly runs over notes off the beat.
  final bool onBeat;

  const LyricSlot({
    required this.measureNumber,
    required this.noteIndex,
    required this.note,
    required this.quarters,
    this.inSlur = false,
    this.systemStart = false,
    this.onBeat = true,
  });

  (int, int) get key => (measureNumber, noteIndex);
}

/// Lays a verse's syllables on a piece's notes (plan.md §8, Phase 4).
///
/// A monotone dynamic programme, after the scan spike's
/// (`docs/lyrics_from_scans.md`): every token gets a note of its own, in
/// order, and notes left over are unsung. Leaving a note unsung costs, less
/// under a slur and more for a long note, and so does starting a syllable
/// on a note a slur carries on to (a melisma's); tied-into notes are never
/// slots, so a syllable is held across a tie for free. Pins are the player's corrections: a pinned token goes on
/// that slot, and the rest are laid round it.
class LyricAligner {
  /// The notes of [piece] a syllable can go on, in order.
  static List<LyricSlot> slots(ParsedPiece piece) {
    final out = <LyricSlot>[];
    final meters = piece.meters;
    var slurOpen = false;
    var systemPending = false;
    // Printed systems win; with none, the authored ABC lines stand in.
    final abcLines = !piece.measures.skip(1).any((m) => m.systemStart);
    for (var mi = 0; mi < piece.measures.length; mi++) {
      final m = piece.measures[mi];
      final meter = meters[mi];
      final compound = meter.beatType == 8 && meter.beats % 3 == 0;
      final beat = compound ? 12 : 32 / meter.beatType;
      // A short bar (a pickup) is the end of a full one.
      var total = 0.0;
      for (final n in m.notes) {
        if (!n.isChord) total += n.units;
      }
      var onset = total < meter.units - 0.5 ? meter.units - total : 0.0;
      // A line that opens on a bar of rest starts at its first note.
      if (m.systemStart) systemPending = true;
      for (var i = 0; i < m.notes.length; i++) {
        final n = m.notes[i];
        if (abcLines && m.lineStartNote == i) systemPending = true;
        if (n.isChord) continue;
        final starts = n.carriedNotations
            .any((s) => s.contains('<slur') && s.contains('type="start"'));
        final stops = n.carriedNotations
            .any((s) => s.contains('<slur') && s.contains('type="stop"'));
        if (!n.isRest && !n.tieStop) {
          final r = onset % beat;
          out.add(LyricSlot(
            measureNumber: m.number,
            noteIndex: i,
            note: n,
            quarters: n.units / 8,
            inSlur: slurOpen,
            systemStart: systemPending,
            onBeat: r < 0.01 || beat - r < 0.01,
          ));
          systemPending = false;
        }
        onset += n.units;
        if (starts) {
          slurOpen = true;
        } else if (stops) {
          slurOpen = false;
        }
      }
    }
    return out;
  }

  static double _skipCost(LyricSlot s) =>
      (s.inSlur ? 0.25 : 1.0) *
      (s.onBeat ? 1.0 : 0.6) *
      math.sqrt(s.quarters <= 0 ? 1 : s.quarters);

  /// Notes before the first token cost a little more to leave unsung than
  /// notes between syllables, so that words follow on from each other.
  static const _leadingFactor = 1.1;

  /// Notes after the last token cost next to nothing: the text may be only
  /// a verse's first lines, or still being typed, and its end says nothing
  /// of the piece's. So with no slurs and no pins, syllables simply go one
  /// to a note: predictable, which matters more than clever here, since the
  /// player sees the result and holds a syllable with `_` or a nudge.
  /// (Taking a long text for the whole verse, and spreading it, was tried:
  /// it misplaced a verse that ends before the tune does.)
  static const _trailingSkip = 0.001;

  /// A syllable on a note a slur has carried on to: a melisma's note, rare
  /// to start a syllable on. It is this, not cheap skips, that leaves such
  /// notes unsung, since notes after the text are free anyway.
  static const _slurPlace = 1.0;

  /// The slot index of each of [tokens], strictly increasing; null when
  /// there are more tokens than slots or [pins] can't all be kept, as when
  /// two pins are out of order.
  static List<int>? align(List<LyricToken> tokens, List<LyricSlot> slots,
      {Map<int, int> pins = const {}}) {
    final t = tokens.length, n = slots.length;
    if (t == 0) return const [];
    if (t > n) return null;
    const inf = double.infinity;
    // d[i][j]: tokens 0..i-1 placed within slots 0..j-1.
    final d = List.generate(t + 1, (_) => List.filled(n + 1, inf));
    final placed = List.generate(t + 1, (_) => List.filled(n + 1, false));
    d[0][0] = 0;
    for (var i = 0; i <= t; i++) {
      for (var j = 0; j < n; j++) {
        final here = d[i][j];
        if (here == inf) continue;
        // The last term breaks ties towards leaving later notes unsung, so
        // words before a pin stay where they were rather than slide up to it.
        final skip = here +
            (i == t
                ? _trailingSkip
                : _skipCost(slots[j]) * (i == 0 ? _leadingFactor : 1)) +
            1e-6 * (n - j);
        if (skip < d[i][j + 1]) {
          d[i][j + 1] = skip;
          placed[i][j + 1] = false;
        }
        final place = here + (slots[j].inSlur ? _slurPlace : 0);
        if (i < t &&
            (pins[i] == null || pins[i] == j) &&
            place < d[i + 1][j + 1]) {
          d[i + 1][j + 1] = place;
          placed[i + 1][j + 1] = true;
        }
      }
    }
    if (d[t][n] == inf) return null;
    final out = List.filled(t, 0);
    var i = t, j = n;
    while (i > 0) {
      if (placed[i][j]) {
        out[i - 1] = j - 1;
        i--;
      }
      j--;
    }
    return out;
  }

  /// The index of each system's first slot, in order: 0, then every slot
  /// that starts a printed line ([LyricSlot.systemStart]). Empty for no
  /// slots.
  static List<int> systemStarts(List<LyricSlot> slots) => [
        if (slots.isNotEmpty) 0,
        for (var j = 1; j < slots.length; j++)
          if (slots[j].systemStart) j,
      ];

  /// [lines] (one per printed system, from [LyricText.parseLines]) laid
  /// each on its own system's notes, so a word missing or extra in one line
  /// moves only that line's syllables (plan.md §8, Phase 4.5). The slot
  /// index of each token of the lines in turn, as [align] gives them.
  ///
  /// Null when it doesn't apply, for [alignRelaxed] over the whole text to
  /// take over: the piece has one system, the line count differs from the
  /// system count (lines joined or deleted, or typed lyrics), a line has
  /// more tokens than its system has notes, or a pin (keyed by token index
  /// over all the lines) is on another line's system.
  static List<int>? alignBySystem(
      List<List<LyricToken>> lines, List<LyricSlot> slots,
      {Map<int, int> pins = const {}}) {
    final starts = systemStarts(slots);
    if (starts.length < 2 || lines.length != starts.length) return null;
    final out = <int>[];
    var offset = 0;
    for (var l = 0; l < lines.length; l++) {
      final from = starts[l];
      final to = l + 1 < starts.length ? starts[l + 1] : slots.length;
      final line = lines[l];
      final local = <int, int>{};
      for (final e in pins.entries) {
        if (e.key < offset || e.key >= offset + line.length) continue;
        if (e.value < from || e.value >= to) return null;
        local[e.key - offset] = e.value - from;
      }
      final r = alignRelaxed(line, slots.sublist(from, to), local);
      if (r == null) return null;
      out.addAll(r.map((j) => j + from));
      offset += line.length;
    }
    return out;
  }

  /// For each of [lines] (one per system, as [alignBySystem] takes them),
  /// how many tokens it lacks: its system's notes, less those a slur
  /// carries on to, less its tokens. Ties are no slots, so they need no
  /// allowance. OCR drops one-letter words ("I", "a") silently, so a
  /// positive count points at where a word went missing (Phase 4.6). An
  /// empty line, a system sung to nothing, counts 0. Null when the line
  /// and system counts differ.
  static List<int>? shortfalls(
      List<List<LyricToken>> lines, List<LyricSlot> slots) {
    final starts = systemStarts(slots);
    if (lines.length != starts.length) return null;
    return [
      for (var l = 0; l < lines.length; l++)
        if (lines[l].isEmpty)
          0
        else
          math.max(
              0,
              slots
                      .sublist(starts[l],
                          l + 1 < starts.length ? starts[l + 1] : slots.length)
                      .where((s) => !s.inSlur)
                      .length -
                  lines[l].length),
    ];
  }

  /// For each of [lines] (one per system, as [alignBySystem] takes them),
  /// how many tokens it has beyond its system's notes: the ones that can't
  /// be placed. Null when the line and system counts differ.
  static List<int>? overflows(
      List<List<LyricToken>> lines, List<LyricSlot> slots) {
    final starts = systemStarts(slots);
    if (lines.length != starts.length) return null;
    return [
      for (var l = 0; l < lines.length; l++)
        math.max(
            0,
            lines[l].length -
                ((l + 1 < starts.length ? starts[l + 1] : slots.length) -
                    starts[l])),
    ];
  }

  /// A preview for words that don't fit: each token's slot, or null for
  /// those left over. Line by line when [lines] match the systems (a line
  /// that runs over loses its last tokens), otherwise as one stream (the
  /// last tokens of the verse are left over). Each fitted run is laid by
  /// [align]; nothing is pinned, and nothing here is fit to save.
  static List<int?> fitting(
      List<List<LyricToken>> lines, List<LyricSlot> slots) {
    final starts = systemStarts(slots);
    final segments = starts.length >= 2 && lines.length == starts.length
        ? [
            for (var l = 0; l < lines.length; l++)
              (
                lines[l],
                starts[l],
                l + 1 < starts.length ? starts[l + 1] : slots.length,
              ),
          ]
        : [([for (final l in lines) ...l], 0, slots.length)];
    final out = <int?>[];
    for (final (tokens, from, to) in segments) {
      final n = math.min(tokens.length, to - from);
      final fit = tokens.take(n).toList();
      final laid = align(fit, slots.sublist(from, to)) ??
          [for (var k = 0; k < n; k++) k];
      out.addAll(laid.map((j) => j + from));
      out.addAll(List<int?>.filled(tokens.length - n, null));
    }
    return out;
  }

  /// [align], loosening [pins] when they can't all be kept (after an edit
  /// that put more words between two of them than there are notes): first
  /// keeping only those before the first that fails, then none.
  static List<int>? alignRelaxed(List<LyricToken> tokens, List<LyricSlot> slots,
      Map<int, int> pins) {
    final full = align(tokens, slots, pins: pins);
    if (full != null || pins.isEmpty) return full;
    final keys = pins.keys.toList()..sort();
    for (var k = keys.length - 1; k >= 0; k--) {
      final kept = {for (final i in keys.take(k)) i: pins[i]!};
      final r = align(tokens, slots, pins: kept);
      if (r != null) return r;
    }
    return null;
  }

  /// The syllable each slot gets from [tokens] laid at [at] (from [align]),
  /// keyed by [LyricSlot.key]. A syllable is extended (`<extend/>`) when a
  /// `_` follows it, or when it ends its word and notes go unsung after it
  /// before the next token: a melisma.
  static Map<(int, int), Lyric> lyricsAt(
      List<LyricToken> tokens, List<int> at, List<LyricSlot> slots) {
    final out = <(int, int), Lyric>{};
    for (var k = 0; k < tokens.length; k++) {
      final tok = tokens[k];
      if (!tok.isSyllable) continue;
      final next = k + 1 < tokens.length ? at[k + 1] : null;
      final held = k + 1 < tokens.length &&
          tokens[k + 1].kind == LyricTokenKind.hold;
      final wordEnds = tok.syllabic == 'single' || tok.syllabic == 'end';
      // Unsung slots after it, up to the next token (or the end of the
      // piece's sung notes for the last one: not a melisma).
      final unsung = next != null && next - at[k] > 1;
      out[slots[at[k]].key] = Lyric(tok.text,
          syllabic: tok.syllabic, extend: held || (wordEnds && unsung));
    }
    return out;
  }

  /// The tokens and pins that reproduce verse [verse] of [slots] as it is
  /// written: every syllable pinned where it stands, so opening the editor
  /// changes nothing.
  static ({List<LyricToken> tokens, Map<int, int> pins}) existing(
      List<LyricSlot> slots, int verse) {
    final tokens = <LyricToken>[];
    final pins = <int, int>{};
    for (var j = 0; j < slots.length; j++) {
      final l = slots[j].note.lyrics[verse];
      if (l == null) continue;
      pins[tokens.length] = j;
      tokens.add(LyricToken(l.text, syllabic: l.syllabic));
    }
    return (tokens: tokens, pins: pins);
  }

  /// [pins] made for [before], carried to [after], the tokens after an edit
  /// of the text: the tokens they share at the start keep their pins, and so
  /// do those they share at the end, renumbered. The changed middle is laid
  /// afresh.
  static Map<int, int> carryPins(Map<int, int> pins, List<LyricToken> before,
      List<LyricToken> after) {
    var head = 0;
    while (head < before.length &&
        head < after.length &&
        before[head].text == after[head].text &&
        before[head].kind == after[head].kind) {
      head++;
    }
    var tail = 0;
    while (tail < before.length - head &&
        tail < after.length - head &&
        before[before.length - 1 - tail].text ==
            after[after.length - 1 - tail].text &&
        before[before.length - 1 - tail].kind ==
            after[after.length - 1 - tail].kind) {
      tail++;
    }
    final shift = after.length - before.length;
    return {
      for (final e in pins.entries)
        if (e.key < head)
          e.key: e.value
        else if (e.key >= before.length - tail)
          e.key + shift: e.value,
    };
  }
}
