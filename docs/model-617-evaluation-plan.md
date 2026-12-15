# Plan: evaluating homr's newer transformer (617) before switching

Status: plan, 2026-12-15. Nothing has been run against 617. The app pins
segnet 308 and transformer 367; homr `main` loads segnet 308 and transformer
**617** (`python3 scripts/check_homr_models.py`, run today: "transformer fp16
[396, 509, 617] (pinned 367)"; 367 is gone upstream). **Confirmed** means read
in homr's source at the named commit; **inference** is our reading.

## 1. It is not a file swap: the vocabulary moved

homr_flutter's `lib/src/inference/vocabulary.dart` (v0.7.1) is a port of
homr's vocabulary as of model 367 (homr commit `27982014`, 2026-05-29). Since
then, by homr's `homr/transformer/vocabulary.py` and `configs.py` at each
model's commit (confirmed):

| Model (homr commit) | Change to the decoder's vocabulary |
|---|---|
| 367 (`27982014`) | What the port has: five branches (rhythm, pitch, lift, articulation, position); slurs and ties live in the articulation tokens; positions `.`, `upper`, `lower` |
| 396 (`3a912257`, PR #86) | **A sixth branch, slur**: `num_slur_tokens`, so a new decoder input and output head. The articulation list is rebuilt without slurs |
| 455 (`a4865663`) | `clef_TAB5` inserted after `clef_G2`, which **shifts every later rhythm index** |
| 509 (`03682db6`) | Rhythm gains `dynamic_*` tokens; articulation adds `accentStrong` combinations and `dynamic_<modifier>`; **positions become `upper`, `upper2`, `lower`, `lower2`** (second voice per staff, PR #156) |
| 588 / 617 (`b99098ed`, `0d47667d`) | The slur branch gains **beams** (`beamStart`, `beamContinue`, `beamStop`, alone or with a slur); rhythm gains **octave clefs** (`clef_G2_8vb`, `clef_G2_8va`, `clef_F4_8vb`, `clef_F4_8va`) and **octave shifts** (`octaveShift_8va`/`_8vb`, `octaveShiftStop`), appended last |

The encoder's input is unchanged (1×256×1280, patch 16, `max_seq_len` 608,
dim 512, depth 8; confirmed in both configs). So **396, 455 and 509 are no
easier than 617**: each already breaks the port. 617's vocabulary is 509's
plus appended tokens, so port straight to 617's.

### Code changes this implies in homr_flutter (inference, from reading the port)

- `vocabulary.dart`: regenerate all six tables from homr's `vocabulary.py` at
  `0d47667d`. Better, generate them with a script and add a test that the
  Dart tables equal Python's, token for token, so the next model can't drift.
- `transformer_runner.dart`: feed and read the slur branch (a new decoder
  input next to `rhythms`/`pitchs`/`lifts`/`articulations`, a new
  `out_slurs` head). First check the 617 ONNX graph's actual input and output
  names and its KV-cache tensors (`cache_in*`, `cache_len`) against what the
  runner assumes.
- `EncodedSymbol` and `musicxml_assembler.dart`: slurs and ties come from the
  slur branch, not the articulation string (the assembler's
  `slurStart`/`tieStart` cases). Beams become `<beam>` elements; homr derives
  secondary beams from the durations (`Vocabulary.md`, "Beams"). Today
  `upper2` would be lumped with `upper` (`s.position != 'lower'`), so map
  `upper2`/`lower2` to voice 2. Octave clefs become `<clef-octave-change>`,
  with written pitches converted to sounding, as homr's
  `music_xml_generator.py` does. Dynamics become `<direction>`s or are dropped
  (decide). Port only what the app's MusicXML consumers need.
- App side: check that beams and the new second voices go through
  `musicxml_tools`, the fingering pass, Verovio, `ChordReader` and the lyric
  aligner unharmed. The lyric aligner reads homr_flutter's slurs.
- Out of scope: homr 1.0's new small models (`numbers_v1`, the multi-rest
  digit reader; `staff_pieces_h1`; `staff_relations_pdmx2`) and its pipeline
  changes (system detection, time signature per page). They are separate
  ports, to judge after 617.

## 2. A cheap go/no-go first (Python, no port)

Before any Dart work, compare the two models in Python homr on the same
pages, on the Mac: homr at `27982014` (367) and at current `main` (617), each
in its own `uv` environment. Both are full pipelines, so this measures "homr
then" against "homr now", not weights alone; treat it as a signal, not the
verdict. Compare each output with `scripts/compare_musicxml.py` against the
references (below). If 617 isn't clearly better on our kind of music
(single-staff beginner string parts, phone photos), stop there. About half a
day.

## 3. The evaluation corpus and suite

All headless (CLAUDE.md "Scan testing"). Restricted pages are read where they
are, from the **main checkout's siblings**:
`/Users/jlh5498/Documents/git_root/violin_practice_restricted/omr_eval/`
(`homr/`, `chords/`, `lyrics/`) and `../violin_dev_library` resolved from the
main checkout. Worktrees don't see them (memory: worktree sibling paths). Never
copy restricted pages, outputs or lyrics into this repo. Results go to the
scratchpad or the restricted checkout, and reports print metrics only.

| Set | What it is | Reference |
|---|---|---|
| Dev library scans | `violin_dev_library/scan_sources/<id>/page_<n>_crop.jpg` (30 pieces): the exact recogniser input of real phone scans (JPEG 92 re-encode) | the corrected `scanned_pieces/<id>.musicxml` |
| Restricted homr pages | `omr_eval/homr/` (14 files) | gold MusicXML in `docs/omr_evaluation/homr/` and the bundled library scores |
| Chords | `omr_eval/chords/` (2 PDFs) | chord names per bar from the current pin |
| Lyrics | `omr_eval/lyrics/` (1 page) | the user's answer key (metrics only) |
| Titles | `TITLE_CORPUS_DIR` = the dev library | the library's titles |
| homr_flutter's own | its `integration_test/`: end-to-end, benchmark, and the first-year-pieces sweep | its committed expectations |

Runs, each for 367 (baseline) and 617, from scratch asset dirs, never the
app's `assets/` (with `HOMR_MODELS_MIRROR` / `--from`, or the
`OMR_MODELS_DIR` define from `omr-model-download-plan.md` once it exists):

1. homr_flutter `integration_test/` on `dev-iphone-se`, plus a new
   vocabulary-parity unit test. `tool/homr_oracle.py` checks staff detection
   (segnet), which doesn't change, so run it only as a guard. For the
   transformer, add an oracle mode: Python homr's token lines for the same
   staff crops compared with the Dart runner's, which separates porting bugs
   from model behaviour.
2. The app's `integration_test/chord_scan_test.dart` (`CHORD_PAGES_DIR`),
   `title_recognition_test.dart` (`TITLE_CORPUS_DIR`) and
   `lyric_scan_eval_test.dart` (`LYRIC_PAGES_DIR`). Titles and lyrics are
   OCR, which doesn't change, but they depend on where homr puts staves and
   notes.
3. The `scanFiles` debug extension over the dev-library crops in a dev run,
   then `compare_musicxml.py` per piece; clean up with `deletePieces`. (Or a
   batch integration test modelled on `chord_scan_test`, to leave the library
   alone.)
4. Android: `scripts/android_scan_flow.sh dev-android-low <photo> --reference
   <musicxml>` on two or three pieces, for time and peak PSS.

## 4. Metrics and pass criteria

Per piece, from `compare_musicxml.py` (pitch and rhythm per bar and voice):

- **Bars:** matching bars / reference bars. **Key, time signature, bar count
  and title** right or wrong.
- **Per-voice note accuracy:** notes matching in start, pitch and type, per
  voice. Count separately the "fingering read as a notehead" second-voice
  extras the Android notes describe (617's `upper2` may help or hurt there).
- **Chords:** bar:chord pairs equal to the baseline. **Lyrics:** the eval
  test's syllable placement score.

**Switch only if all hold:** on the whole corpus, total matching bars at
least the baseline's, and better on the dev-library photos. No piece loses
more than one bar against 367. Key, time signature and title are kept on every
piece where 367 had them right. No chord or lyric regression. No new crash or
empty result. Ties and slurs that the lyric aligner relies on still come
through.

**Performance** (`ios-flutter-timing` skill; `android_scan_flow.sh`): scan
time within +20% of 367's on `dev-iphone-se` and `dev-android-low`. Peak PSS
on `dev-android-low` within the ~1.7 GB measured today, +10%. A scan must
never swap on the 4 GB AVD. The decoder runs one step per token and 617's has
the same depth and width, so expect similar times (inference).

**Size:** homr's fp16 zips are 24 MB (encoder) and 86 MB (decoder) for 617,
the same as 367's family. The set stays at about 162 MB, give or take a few MB
(inference; measure the unzipped `.onnx` files).

## 5. Rollout, if it passes

1. A **new immutable release**, `models-homr-308-617`, on homr_flutter with
   all five files, `SHA256SUMS`, the licence texts and the attribution note
   (as for `models-homr-308-367`). Never edit the old release. Add a Zenodo
   version if that record exists by then. 617 is published under
   CC BY-SA 4.0 only (homr's `LICENSE_WEIGHTS.md`).
2. homr_flutter: the vocabulary, runner and assembler changes, the new pins
   and `OWN_RELEASE` in `fetch_models.py`, `OmrModels` constants. A **minor
   version bump** (v0.8.0): the vocabulary change is breaking.
3. App: bump `ref:` (override parked, per CLAUDE.md), `fetch_omr_models.sh`,
   the credits (`assets/engine/licenses/homr.txt`, Thanks screen), the README
   "OMR" section. With the first-open download, the new set downloads after
   the update, and only the two changed files come down (about 110–120 MB).
4. F-Droid: a new app tag; the recipe needs no change if it runs
   `fetch_omr_models.sh` (the pins come with the homr_flutter tag). Update
   `docs/fdroid.md` (model host and set).
5. `check_homr_models.py` should then report "pinned 617" and "ours: HTTP 200".

## 6. Effort

| Step | Estimate |
|---|---|
| Python go/no-go (§2) | 0.5 day |
| Port: vocabulary generator and parity test, runner slur branch, assembler (slurs, beams, voice 2, octave clefs, dynamics) | 2–3 days |
| Transformer oracle mode, corpus runs, comparison tables (§3–4) | 1 day |
| Device performance on `dev-iphone-se` and `dev-android-low` | 0.5 day |
| Rollout (§5) | 0.5 day, plus store builds |
| **Total** | **about 4.5–5.5 days**, or 0.5 day if §2 says no |

## Decisions for the user

- Run the Python go/no-go now, or after the first-open download ships?
- Dynamics: put them in the MusicXML (`<direction>`), or drop them as today?
- Beams: write homr's beams into the MusicXML, or keep letting Verovio beam
  by the time signature? (A layout change on every scanned piece; check on
  the SE first.)
- Accept a homr_flutter v0.8.0 with a breaking vocabulary, with no support
  for the 367 set left (pairs with the "upgrade gap" decision in
  `omr-model-download-plan.md`)?
