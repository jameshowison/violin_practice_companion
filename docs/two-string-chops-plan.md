# Two-string chops in the chord bar (mandolin)

Status: built 2026-12-08 (style B), checked on dev-iphone-se. Code:
`lib/services/two_string_chop.dart` (the rule), `chordRunRegions(withChops:)`,
`paintChopBracket` / `chordBarFit` in `lib/widgets/chord_swatch.dart`
(`chopShowsRootName` flips to style A), `ChordSymbolSwitches` in the drawer.
Planned the same day. The design was settled on a
canvas mock-up (styles A and B of the "chop glyphs in the chord bar"
board, drawn for I IV V I in G, D, A and F); this document is the full
spec, so the board isn't needed to build it.

## What it is

A mandolin player comping a tune can "chop" each chord as a two-finger
shape on the G and D strings, muted on the off-beats. With the new
preference **Two-string chops** on, each chord bar above the staff says
which chord it is, what it does in the key, and where to put the two
fingers:

```
 ┌───────────────────────────────┐
 │ G (I)  ┌──────────┐           │   chord bar, filled in the degree's colour
 │        │ G [5]    │           │   G    the root's name, black, at its string's height
 │        │      +2  │           │   [5]  chip, D-string blue, white text
 │        └──────────┘           │   +2   G-string green, a few px lower
 └───────────────────────────────┘        white backing ("bracket")
```

Read as "G, the I chord: root G on fret 5, the other finger 2 frets
higher". Written out in text, `G (I) [G5+2]`; for C in the key of G,
`C (IV) [−3 C5]`.

### Shapes, named from the root

Every chop is two notes: the **root** (the note that names the chord) and
**one other chord tone**, on the G and D strings. A shape is named by the
fret step from the root's finger to the other finger. Naming from the root
avoids a real confusion: the root sometimes sits on the upper finger and
sometimes on the lower one.

The common ones:

| Shape | Root on | Other finger | Other tone | Example |
|---|---|---|---|---|
| **root +2** | D string, fret r | G string, fret r+2 | the 5th, below | G = D5 + G7 |
| **root −3** | G string, fret r | D string, fret r−3 | the major 3rd, above | C = G5 + D2 |
| **root −4** | G string, fret r | D string, fret r−4 | the minor 3rd, above | Cm = G5 + D1 |
| **root +0** | G string, fret r | D string, fret r (one finger barring both) | the 5th, above | B♭ = G3 + D3 |

Diminished and augmented chords use their own 5th or 3rd, which gives
steps of +1, +3 and −1 (see the table below). The bracket just prints the
step, so no extra cases are needed in the drawing.

### Choosing the shape: any chord

The app must produce a chop for **any chord a piece needs**, not a fixed
chart. Work in semitones. G string open = 55 (G), D string open = 62 (D);
`t` is the other tone's interval above the root (5th = 7, ♭5 = 6, ♯5 = 8,
major 3rd = 4, minor 3rd = 3). Both fingers must be fretted (fret ≥ 1):
an open string rings and can't be chopped.

1. **Root on the D string, with the 5th**, if the root's D-string fret
   `r = (root − 2) mod 12` is 1–7. The 5th goes below it on the G string at
   fret `r + t − 5` (step `t − 5`: +2 for a perfect 5th). This reaches
   fret 10 at most (A augmented). That is fine, since only numbers are
   shown, so ignore `maxFirstPositionFret` here.
2. Otherwise the root goes on the **G string** at `r = (root − 7) mod 12`,
   which always lands on 3–7 (B♭, B, C, C♯, D). Pair it with **the 3rd**
   above on the D string at fret `r + t − 7` (step −3 for major, −4 for
   minor), if that is ≥ 1 and the chord has a 3rd.
3. Otherwise **the 5th** above on the D string at `r + t − 7` (step +0 for
   a perfect 5th). This is always ≥ 1, so every root gets a chop.

Which tones count:

- **The 5th and 3rd come from the chord's triad.** 7ths, 6ths, 9ths and so
  on are ignored: D7 chops like D, Am7 like Am.
- **Suspended chords** have no 3rd, so step 2 is skipped and they use the
  5th.
- **A slash chord** (`G/B`) chops on its root (G), not its bass.
- **No chop** only when the chord's root or quality won't parse
  (`ChordSymbol.pitchClasses` is null). The bar then shows its label alone.

Every root, worked through. This is the unit test (shown as
root-string fret / other-string fret, with the step):

| Root | major | minor | dim | aug | sus4 |
|---|---|---|---|---|---|
| C | G5/D2 (−3) | G5/D1 (−4) | G5/D1 (−4) | G5/D2 (−3) | G5/D5 (+0) |
| C♯/D♭ | G6/D3 (−3) | G6/D2 (−4) | G6/D2 (−4) | G6/D3 (−3) | G6/D6 (+0) |
| D | G7/D4 (−3) | G7/D3 (−4) | G7/D3 (−4) | G7/D4 (−3) | G7/D7 (+0) |
| D♯/E♭ | D1/G3 (+2) | D1/G3 (+2) | D1/G2 (+1) | D1/G4 (+3) | D1/G3 (+2) |
| E | D2/G4 (+2) | D2/G4 (+2) | D2/G3 (+1) | D2/G5 (+3) | D2/G4 (+2) |
| F | D3/G5 (+2) | D3/G5 (+2) | D3/G4 (+1) | D3/G6 (+3) | D3/G5 (+2) |
| F♯/G♭ | D4/G6 (+2) | D4/G6 (+2) | D4/G5 (+1) | D4/G7 (+3) | D4/G6 (+2) |
| G | D5/G7 (+2) | D5/G7 (+2) | D5/G6 (+1) | D5/G8 (+3) | D5/G7 (+2) |
| G♯/A♭ | D6/G8 (+2) | D6/G8 (+2) | D6/G7 (+1) | D6/G9 (+3) | D6/G8 (+2) |
| A | D7/G9 (+2) | D7/G9 (+2) | D7/G8 (+1) | D7/G10 (+3) | D7/G9 (+2) |
| A♯/B♭ | G3/D3 (+0) | G3/D3 (+0) | G3/D2 (−1) | G3/D4 (+1) | G3/D3 (+0) |
| B | G4/D1 (−3) | G4/D4 (+0) | G4/D3 (−1) | G4/D1 (−3) | G4/D4 (+0) |

The user's original chop chart (G 7/5, C 5/2, D 7/4, Em 4/2, F 5/3,
A 9/7, B♭ 3/3, written G string / D string) agrees with this table
everywhere. Also pin `D7` = D, `Am7` = Am, `G/B` = G, and a nonsense name
(no chop).

## The display

Everything is drawn inside the existing chord bar, at its current height,
so there is no new row and no reflow.

1. **Label: name first, then degree, for everyone.** The label becomes
   `G (I)` instead of today's `I (G)`, on every instrument, whether chops
   are on or off. The user is learning the chord names, so the name
   leads. Today's label is built at `lib/models/chord_palette.dart:130` as
   `'${a.roman} (${r.label})'`; change it to `'${r.label} (${a.roman})'`
   and update the `"I (A)"` comment on the record. A chord that won't
   analyse shows just its name, as now. Use the full chord name
   (`Em (vi)`, `D7 (V)`): the bracket only ever shows the root letter.
   Grep the tests for degree-first labels (`'I (`, `'V (` and so on) and
   update them. This label change can ship as its own first commit.
2. **Bracket.** After the label comes a white rounded backing (radius ≈
   0.2 × bar height, hairline edge `rgba(0,0,0,0.18)`). It is about 0.92 ×
   bar height tall, centred on the bar. The backing is what keeps the
   string colours readable on red (IV), yellow (V) and the dimmed blue
   (vi) bars.
3. **Root chip.** A rounded square about 0.67 × bar height (radius about
   0.17 ×). It is filled in the root string's colour
   (`ViolinStringPalette`: G `#1B5E20`, D `#1565C0`) and holds the root's
   fret in bold white, at about 0.46 × bar height.
4. **Root name (style B, the default).** Before the chip, the root's
   letter (`G`, `C`, `B♭`) in black (`#1A1A1A`), w800, about 0.54 × bar
   height, at the same height as the chip. It is black on the white
   backing, not in a string colour: the colour belongs to the fret. Build
   it behind a parameter of the bracket painter (e.g. `showRootName`),
   because style A, the same bracket without the letter (`[5+2]`), is still
   in the running; flipping between them must be a one-line change.
5. **Step tag.** `+2`, `−3`, `−4` or `+0`, using a real minus sign (U+2212).
   It is bold, about 0.5 × bar height, in the *other* string's colour, with
   no fill.
6. **Fretboard offset (slight, like the fingering lane).** Whatever is on
   the D string is lifted ≈ 0.125 × bar height (3 px at 24), and whatever is
   on the G string is dropped by the same amount. A **negative** step sits
   *before* the root name and chip, because that finger is lower on the
   neck: `[−3 C5]`. `+2` and `+0` sit after the chip: `[G5 +2]`,
   `[B♭3 +0]` (the +0 is on D, so it is raised). The root name rides with
   the chip, raised or lowered with it.
7. **Order on the bar:** label, a gap of ≈ 0.25 × bar height, then the
   bracket, all from the bar's left inset (`chordLabelInsetFraction`).
8. **Too narrow.** The current rule drops the label when it won't fit the
   segment (`_paintSegment`). Extend it in this order: drop the bracket
   first, then the degree (`G`), then everything. Colour alone carries a
   short run, as now.
9. **Wrapped runs.** Repeat label and bracket on every segment of a run
   that wraps onto the next system, as the label already does.

Mock-up values at a 24 px bar, for checking proportions:

| Element | Value |
|---|---|
| Label | 16 px, w700 |
| Backing | 22 px tall |
| Chip | 16 px, 11 px text |
| Tag | 12 px, w800 |
| Root name | 13 px, w800, black |
| Lift | ±3 px |

### Worked examples: I IV V I in four keys

These are only the progressions the design board was drawn with. The app
handles any chord (above). They show what the bars should read with chops
on (style B). Use them as a test of the whole label-and-bracket text, and
as a checklist when looking at the screen.

| Key | I | IV | V | I |
|---|---|---|---|---|
| G | G (I) [G5+2] | C (IV) [−3 C5] | D (V) [−3 D7] | G (I) [G5+2] |
| D | D (I) [−3 D7] | G (IV) [G5+2] | A (V) [A7+2] | D (I) [−3 D7] |
| A | A (I) [A7+2] | D (IV) [−3 D7] | E (V) [E2+2] | A (I) [A7+2] |
| F | F (I) [F3+2] | B♭ (IV) [B♭3+0] | C (V) [−3 C5] | F (I) [F3+2] |

E in the key of A is `[E2+2]`, the same shape as E minor, because a chop
has no 3rd.

## The preference

- **Name:** "Two-string chops". Stored per piece with the other display
  preferences: `pieceDisplayPref<bool>('twoStringChops', false, …)` in
  `lib/services/providers.dart`, next to `showChordsPrefProvider` (around
  line 963).
- **Effective value:** a `Provider<bool>` that is true only when
  `showChordsProvider` is true, the instrument offers it, and the stored
  pref is on. Follow the `showChordsPrefProvider` / `showChordsProvider`
  split, which keeps the saved choice for when it applies again.
- **Instrument gate:** add `final bool twoStringChops` to
  `InstrumentFeatures` (`lib/services/instrument_setting.dart`), true for
  `InstrumentSet.mandolin` only. Don't key it off `chordMelody`, which is a
  different feature that happens to be mandolin-only today.
- **Drawer:** in `lib/screens/piece_detail_screen.dart`, inside the
  `if (features.chords) ...[` block (around line 645), put a
  `SwitchListTile` titled "Two-string chops" directly under "Chord
  symbols". Indent it as a child (e.g. `contentPadding:
  EdgeInsets.only(left: 16)`), and disable it (`onChanged: null`) while
  chord symbols are off. Give it `key: ValueKey('two_string_chops_tile')`
  for Marionette. Show it only when `features.twoStringChops`.

## Where the code goes

1. **The shape rule:** a pure function in a new
   `lib/services/two_string_chop.dart`, e.g. `TwoStringChop? chopFor(ChordSymbol chord)`,
   returning `{rootString, rootFret, otherFret, step}`.
   - Take the root and quality from `ChordSymbol`
     (`packages/musicxml_tools/lib/src/models/chord_symbol.dart`), as
     `ChordVoicer.voicings` does (`chord.pitchClasses`, `chord.quality`).
     Take the 3rd and 5th from the quality's intervals, the way the voicer
     finds its third.
   - Use the open-string MIDI from `ChordVoicer.gdae` (G 55, D 62).
   - No Flutter imports, so it unit-tests headless. It's mandolin theory,
     not drawing, so it doesn't belong in the painter.
2. **The run model:** `ChordRunRegion` (`lib/models/chord_palette.dart`) is
   a record. Add `String name` (the plain chord name, so the painter can
   drop the degree on a narrow bar and keep the name) and
   `TwoStringChop? chop`.
   - `chordRunRegions` fills `chop` only when asked, via a
     `withChops: bool` parameter, so nothing changes for violin or with
     the pref off.
   - `label` becomes name-first for everyone (display item 1). Grep for
     `.label` on runs, including `score_printer.dart`, and check that
     every reader is happy with the new order.
3. **Plumbing:** `lib/services/staff_overlays.dart:68` builds the runs with
   `read(showChordsProvider)`. Read the new effective provider the same
   way and pass `withChops`.
4. **Painting:** `_ChordLanePainter._paintSegment`
   (`lib/widgets/staff_view_verovio.dart`, around line 3111). Paint the
   label as now (it is already name-first), then the bracket when
   `run.chop != null`.
   - Put the bracket's drawing in a top-level function next to
     `paintChordSwatch` in `lib/widgets/chord_swatch.dart`, e.g.
     `paintChopBracket(canvas, origin, barHeight, chop)`. Sizes are
     fractions of the bar height, as the label's are, so the same function
     can serve a footer pill or a print later.
   - Add `chop` to `shouldRepaint`, through whatever already compares
     runs.
5. **Print:** the lane painter is shared with printing ("onto any canvas",
   around line 1745). Check that a printed PDF of a mandolin piece with
   chops on shows the brackets too. If the print path builds its own runs,
   pass `withChops` there as well.

## Traps to respect

- **Toggling must be a repaint, never a re-engrave.** Read the long comment
  above the harmony-stripping predicate in `providers.dart` (around line
  1140): a chord toggle that reaches an engrave `FutureProvider` drops the
  staff to a spinner and reflows the page. Don't watch the new provider
  anywhere an engrave or xml provider is built. Check that the stamp,
  scroll position and layout survive a toggle.
- **Key shift.** `pieceKeyShiftProvider` can transpose a piece. Confirm the
  chord symbol the runs are built from is the shifted one, so the chop
  follows the transposition. If it isn't, take the shifted name from
  wherever the label gets it.
- **Labels verbatim.** The fingering-label rule (never rewrite `A2L` and
  the like) doesn't apply to chord names. Don't touch
  `NoteEvent.fingerNumber` here.
- **No platform branching.** This is all Dart painting, identical on iOS
  and Android.

## Tests

- `test/two_string_chop_test.dart`: the every-root table (12 roots × 5
  qualities), the original chart, and the 7th, slash and nonsense cases.
- `chordRunRegions`: `withChops: false` leaves every field as it is today.
  `withChops: true` fills `chop` and `name`.
- A text-level test of the worked-examples table: for each key, the
  label plus bracket, flattened to text, matches the table. Keep the
  text-building separate from the drawing so this needs no canvas.
- Painter or widget test: the G bar's label is `G (I)` with chops on and
  with them off (and on violin). A narrow segment drops the bracket before
  the label.
- Drawer widget test: the tile appears for mandolin and not for violin.
  It is disabled when chord symbols are off. Toggling it doesn't rebuild
  the engrave provider (the existing chord-toggle tests may have a pattern
  to copy).
- Run `bash scripts/test_all.sh` and
  `VPC_RESTRICTED_DIR=/nonexistent flutter test`.

## Verifying in the app

1. `bash scripts/dev_run.sh dev-iphone-se`, with the instrument set to
   mandolin. Open a bundled piece with chord symbols. Turn on Chord symbols,
   then Two-string chops.
2. Re-stamp before every reload (`bash scripts/gen_build_info.sh`). Read
   the stamp back with Marionette before trusting what's on screen
   (CLAUDE.md).
3. Screenshot the staff, annotated and tab views. Check the following:
   - the string colours on every degree colour present (red IV and
     yellow V especially);
   - a piece in each of G, D, A and F, checked against the worked
     examples, and one with minor or 7th chords;
   - the lift reads;
   - −3 sits before the chip;
   - a wrapped run repeats its bracket;
   - a short mid-bar run drops the bracket cleanly.
4. Toggle the pref with the page scrolled. There should be no spinner and
   no reflow.
5. Then the same on `dev-android`, per the iOS-then-Android habit.

## Decided

- Shapes past fret 7 (A = G9) are fine: the bracket shows numbers, not a
  fretboard picture, so there is no position limit to respect.
- The "New chords" footer pills stay as they are for now.
- Chops for any chord the piece needs, by the rule above; the board's
  I IV V I progressions were only for the mock-up.
- The name-first label (`G (I)`) is the default for everyone, not tied to
  the chops pref.
- The bracket includes the root's name in black (style B) unless the user
  picks style A before this is built.

## Open questions for the user (don't block on them)

- Style A or B: the user was still comparing `[5+2]` with `[G5+2]` when
  this was written. B is the default; check before starting.
