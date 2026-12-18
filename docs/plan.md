# Plan — Remaining Work

Open work only. Finished work has been pruned from this file. For how it was
built, see `docs/explore.md` and this file's git history. The 2026-10-08
cleanup removed the done scan flow (§1.1–1.3), measure selection (§2) and
note editor (§6) write-ups.

Items marked **(decision)** need a call from the project owner before anyone
builds anything.

For the longer view — a family of practice apps for other instruments, and the
libraries to spin off for it — see `docs/family/approach.md` and
`docs/family/libraries.md`.

---

## 0. Play-along backing tracks (built 2026-12-18)

Teachers' play-along sets are the thing to practise with: a melody track,
and a backing track (a count-in, then the accompaniment with no melody,
the tune two or three times through), often at 60, 80 and 100 bpm. The
melody track aligns by DTW like any recording. The backing track can't:
there is no melody to match, and DTW stretched one pass of the score over
two of the track's three (Billy in the Lowground, 2026-12-17).

**Built: the backing track takes its timing from the melody track**
(`PieceMedia.timingFrom`, `lib/services/stem_timing.dart`). The sets
measured are studio stems, recorded to one clock and exported from one
start, so the melody's alignment is the backing's first pass as it
stands, and each later pass is the same moved on by one pass:
- **In the score**, a pass is the whole tune: the plan's passes
  (`PlayingPlan.passes`) replay the pickup after the last bar.
- **In the recording**, a pass is the tune less its pickup, which the
  band plays inside the last bar, over the held note; at the melody
  track's tempo. A tune whose last bar is written short loses nothing.
- The anchors are laid out at every load, never cached, so they follow a
  realign of the melody. Realign on a backing track realigns its melody.
- **The Align recording screen** has a Timing section: "Same session as"
  another recording of the piece, and how many times the backing plays
  the tune, suggested from the two files' lengths. Shares carry the link,
  remapped when an id is renamed and dropped when the melody isn't sent.
- **Other tempos** come from the app's speed control (pitch kept) on the
  one backing track: the 60 bpm melody sped to 100 by AVFoundation's
  spectral stretch sat on the teacher's real 100 bpm backing. The set's
  other tempos need no alignment.

**Measured on three sets (2026-12-18).**
- Offset 0 between melody and backing every time. By ear on two sets;
  sample-exact on the third, whose "Together" mixes contain the backing.
- Passes start a whole number of bars apart, to within ~25 ms on average.
- Inside a pass the band wanders, ±60–90 ms on the first two sets and up
  to ~60 ms on the third, ahead in one section and behind in another. No
  single stretch fixes that. A cursor doesn't show it, though you can
  hear it as a flam if you play the two stems together.
- On the iPhone SE simulator, Billy's backing came out 63.98 s a pass
  (64.01 measured from the audio) and followed the score three times
  round.

**Why not find the grid in the audio** (the abandoned `backing-tracks`
branch did, by onset comb and chord-symbol matching). It worked only with
chord symbols, and blind searches on chop accompaniment are fooled by its
self-similarity: half a bar out on the offset, two bars short on the
period, a quarter out on a 100 bpm level. The score and the melody track
set the grid. Audio should only refine it.

**Left:**
- **A melody with a tag.** Timed from a level that adds a two-bar ending
  over the backing's next pass (an 18-bar level over a 16-bar backing),
  the passes would be two bars too long each. The backing's pass would
  have to come from its own form, not the melody's score.
- **Backing tracks that aren't stems of the melody's session** (someone
  else's, or recorded separately): mark one point in each recording that
  should line up, probably the start, and take the tempo from the score
  or the melody. Deal with it when one turns up.
- **The band's wander**, if a cursor ever shows it: align each later pass
  to the first, bar by bar (onset cross-correlation of the backing against
  itself; same band, same arrangement, so it matches far better than
  melody against chords).
- Detecting "this is a backing track" at import from its name or a lack
  of melody, to offer the link unasked.

Test material is in the restricted checkout, never in this repo. Name no
teacher or source in code, tests or docs. Each set's README has its
timings: `fixtures/audio/billy_in_the_lowground/`,
`cold_frosty_morning/`, `will_the_circle/` (six levels of one tune over
one backing). Tests read them through `test/support/restricted_fixtures.dart`
and skip without them (`test/stem_timing_test.dart`).

### 0.1 Show which ending plays next (noted 2026-12-18)

While the score plays, nothing says which of a repeat's endings comes
next: with three passes of a tune with 1st and 2nd endings, the player
has to keep count. Fade the ending that won't be played this time round
(or mark the one that will), switching as the cursor enters the repeat.
The timeline already knows: `MidiData.passOfSlot` / `writtenIndexOfSlot`
say which written bar each performed slot is. Noticed playing Billy in
the Lowground's backing track, three passes.

### 0.2 Optionally send the original page in a share (noted 2026-12-18)

A `.stringlings` bundle carries the score, the recordings and the
sections, but not the photos a scan was read from (`scan_sources/`,
`ScanSourceStore`), so a received piece has no "Original page" to check
the score against. Offer it as a choice when sharing, as a video is now
(`ShareMediaChoice.includeVideo`): "Include the original page". Off by
default, since the page may be someone else's printed edition, and it
adds a JPEG a page. On import, write it back through `ScanSourceStore`
so the menu item appears. Noticed checking a chord on a piece received
as a bundle, against the teacher's own PDF.

### 0.3 Android decoder runs out of memory on long recordings (bug, found 2026-12-18)

On `dev-android`, opening the Align recording screen for a 200 s stereo
48 kHz mp3 (Billy's 60 bpm backing track) killed the app:
`java.lang.OutOfMemoryError` in `AudioDecoderPlugin.toFloats`
(`packages/audio_decoder/android/…/AudioDecoderPlugin.kt`), a 77 MB
allocation on a 192 MB heap. The decoder holds the file about four times
over: the PCM bytes in a `ByteArrayOutputStream` (which doubles as it
grows), its `toByteArray()` copy, the interleaved floats, then the mono
mixdown. That peaks near 190 MB here. So any recording over roughly 2½
minutes probably crashes the Align screen's loudness strip, and DTW
alignment too, since it decodes the same way. iOS isn't affected: its
decoder asks AVAssetReader for mono float and appends each chunk.

**Fix:** mix each output chunk to mono floats as it arrives, into one
array sized from `KEY_DURATION`, as iOS does. That peaks near 77 MB,
the mono array plus the final trim. **Trap found writing it:** two
versions of that loop sent the Kotlin compiler (K2, in its diagnostics
pass, `PendingDiagnosticsCollectorWithSuppress`) into a loop at full CPU
for 20 minutes or more, where the unchanged module compiles in 33 s. So
start from a minimal snippet and compile it alone
(`./gradlew :audio_decoder:compileDebugKotlin`) before building the app,
and time-box each attempt. Both attempts were reverted.

**Then:** check backing tracks on Android (§0). Put Billy's bundle and
60 bpm backing track on the emulator: push the bundle to
`/data/local/tmp` and open it with `openFiles`, then `emu_add_media.sh`.
Link them on the Align screen, play all three passes, and delete the
piece afterwards (patron material).

## 1. Sections: detection with lead-ins, and note-level markers (next)

The staff can lay a piece out by section: each section starts its own line,
and a bar is split where a section starts on a lead-in (the Sections layout in
the app bar's size and layout menu). How good that
looks depends entirely on where the section markers sit.

### 1.1 Lead-ins as part of section detection

Landed: `SectionDetector.detect` finds strain boundaries from part labels,
repeats, the author's ABC lines (new), then 8/4-bar blocks. A boundary the
author put mid-bar is kept exactly. That covers a `[P:X]` before a lead-in,
and an ABC line that starts on one (Amazing Grace's `…| D4` / `D2 | G4…`).
The converter now writes both as positional `<direction>`s, which the parser
reads as `Measure.partLabelNote` / `lineStartNote`. Downbeat starts then move
back onto their lead-in: the first sounding note after the previous bar's
phrase end (a rest, a held-over note, a note of half a bar or more), falling
back to the opening pickup's length. A bar that ends on its phrase end has
none. The first section starts on the opening pickup itself, its lead-in; when
that pickup sits outside a `|:`, `sectionRuns` starts the replay on the `|:`
bar, so A still plays as A¹ and A². Existing pieces get this through "Re-detect sections" in the display
drawer. It re-converts the stored ABC source for the line hints, and asks
before it replaces anything.

Still open:

- **Lyrics.** Not used. The plan's "first syllable of a `w:` line marks
  the lead-in" is wrong for Gundagai, whose lead-in words ("Where the",
  "There's my") end the previous `w:` line while its lines open on the
  downbeat. A usable signal would be a sung word starting after a held note
  or extend.
- **Lines in a repeat tail.** A straight-through tail after the last `:|`
  is still tiled into 8/4-bar blocks; the author's lines could split it.
- **Marker drift.** The measure editor rebuilds a bar's notes in one run,
  so a mid-bar marker ends up after them. Detection ignores a marker past the
  bar's last note; re-detection takes fresh positions from the ABC source
  when the bars still line up.

### 1.2 Section markers on specific notes

`Section` already carries `startNote`, and everything downstream honours it:
tints, bar splits, the engraved measure map and `resolveSectionRanges`. The
measure editor can already put a marker on a note: select it, then use "Mark
section start" (`measure_edit_panel.dart` `_editSectionMarker`). But that is
buried. It means opening the editor bar by bar, and moving a marker onto a
lead-in means removing it in one bar and adding it in another.

Already note-level, ahead of this: a section run (`SectionRun.startNote` /
`endNote`) shares a split bar with its neighbour. Selecting it from the minimap
(`MeasureSelection.ofRun`) highlights exactly its tint on the Verovio staff,
and plays and loops from its lead-in to the next one, with the count-in
treating a mid-bar start as a pickup. Still whole-bar: the jianpu and
fingering views' selected cells.

Make marker placement at the note level a first-class part of working with
sections:

- From the score itself, tap a note to start a section there.
- Drag or nudge an existing marker onto a lead-in, or back to the downbeat,
  without deleting and recreating it.
- Show where a marker sits when it is mid-bar, so a lead-in start is visible
  as one.

Constraints already in the code: `startNote` counts visible, non-grace notes,
including rests and chord members. A marker always sits on a chord's primary
note (`ChordEditor.primaryIndexOf` in the editor, and `sectionBarSplits`), so
the UI should only offer primary notes.

### 1.3 Lead-ins across repeats

Landed for the plain case. Devil's Dream is written `e2 |: agae … A2 e2 :|
|: ceAe …`, and Galopede has the same shape (`d c |: … A4 A2 dc :| [P:B] …`).
The tail of the `:|` bar leads back into A and then on into B. When that tail
is the same music as the lead-in before the `|:`, detection starts B on it
(`B@9:5`). In "Layout by section", where that tail opens B's line, the staff
engraves the equivalent `|: e2 | … A2 :| e2 |: ceAe …` so each pass reads its
own lead-in (`movedRepeats`, `moveRepeatsOntoLeadIns`). The written score is
unchanged elsewhere. The tail belongs to the run it leads into: A² on the pass
that jumps back (and the cursor draws it on the pickup), B on the pass that
falls through. A run selection carries its pass (`MeasureSelection.startPerf`
/ `endPerf`), so playing B no longer starts on the first pass of bar 9.

Still open:

- **Endings.** A lead-in at the end of a first ending (Devil's Dream's
  `|1 … A2 e2 :|2`, leading back into B²) stays as written, before the `:|`.
  B² replays from its `|:`, and that `e2` stays with B¹. Moving it would mean
  dropping it from ending 1 and moving B's `|:` onto 9's tail, which is itself
  a split slice.
- **Voltas** are now honoured by `performanceOrder` (`Measure.endings`).

### 1.4 Offer to fold a written-out restatement into a repeat

Happy Farmer writes its A strain out twice (A A B C A) instead of `|: A :|`.
The bundled score stays as written, so the screen matches the printed sheet.
Since 2026-10-09 a thin white gap separates every pair of section washes
(`_UnderlayPainter.sectionGap`), so the seam between the two As shows.

For an imported or scanned tune there is no printed original to match. After
detection there (`PieceRepository.savePiece`), when two back-to-back sections
share a label, offer: *"A is played twice in a row. Write it as a repeat?"*
Detection already decides that the two are the same music; that is why both
are labelled A. Accepting rewrites the MusicXML with `|:`/`:|`, and
`performanceOrder` is unchanged. The same check could back a later action on
the minimap or the Re-detect button, but import is where it fits the workflow.

Two shapes:

- **Identical strains** (Happy Farmer's two As end alike) fold into a plain
  `|: A :|`.
- **Strains that differ only at the end** are a repeat with first and second
  endings, `|: A |1 … :|2 … |`. This needs detection to report "same up to
  the last bar or two" rather than only "same" (voltas are already in
  `performanceOrder`). Lead-ins at the end of ending 1 then
  carry the open problem in §1.3.

Never fold a bundled fixture. And keep the fold reversible (unfold back to
written-out) before offering it on existing pieces.

---

## 2. Note editor gaps

The measure editor (`measure_edit_panel.dart`) is built and in use. What it
still can't do:

- **Add a note to an empty measure.** homr sometimes emits an empty measure
  (e.g. `<measure number="9"/>` in `homr_minuet_b.xml`). It gets
  flagged, but insert works only after a selected note, so there is nothing
  to insert after.
- **Still out of scope:** cross-measure ties and multi-voice measures.
  (Edited bars are rebeamed: `MusicXmlBeamer` runs in
  `PieceRepository._repair`.)

---

## 3. Verovio renderer follow-ups

The native Verovio + jovial_svg renderer is the only renderer (see
`docs/explore.md` §10). Still open:

- **ABAA cursor bug.** In an unfolded performance order the cursor maps a
  repeated measure number to its first rendered copy.
  `EngravedMeasureMap.locate` and `firstIndexOf` resolve a number to its
  first copy. Fix by keying the lookup on the performance occurrence rather
  than the measure number.
- **Zoom is a menu now (2026-11-18), to verify on devices.** A magnifier in
  the piece screen's app bar opens a non-modal panel of three modes: Fit
  whole piece (the app picks size and layout, Sections where the piece has
  them); Custom (Small / Medium / Large, fixed staff heights in mm, and
  Flowing / Sections, remembered while another mode is on); and, for scans,
  Like original scan (the printed lines exactly). Pinch, the measures-per-line slider and Lock exactly are
  gone; the size is per piece, no longer per orientation. Check the mm values
  by eye on the SE and an iPad (`staff_zoom.dart`, "The size control").
  Each size also sets Verovio's note spacing (`spacingLinear`: Small 0.15,
  Medium 0.2, Large 0.25; 0.2–0.25 in the annotated view), and Fit tightens
  or loosens it (0.15–0.3) to fill 90% of the screen. Still to watch: Fit's
  first open costs three or four extra engraves (disk-cached after), and
  the annotated view's width barely responds to spacing, so it squeezes less.
- **App bar overflow on small screens (decision).** Print moved into the
  gear drawer to make room for the view menu on a phone. The bar will keep
  gaining actions, so pick a folding rule rather than moving one at a time:
  e.g. a single overflow (⋮ or hamburger) holding the gear's drawer and Print
  on compact widths, with the tablet bar showing them inline. Research the
  platform patterns first (Material's top app bar overflow and adaptive
  actions, iOS toolbar/`UIMenu` overflow, how reading apps such as Books and
  forScore fold their bars) before choosing.
- **The `fit-to-screen` branch is parked** (PR #1, closed unmerged
  2026-11-18; the branch is kept on purpose). Its plain, scannable page for
  sharing a tune to another device has errors, and sharing a `.stringlings`
  file does the job better, so the feature itself is not coming back. The
  branch stays as prior art for page turning (below). It is far behind
  `main`: rebase before reusing anything, and rename its "Fit to screen"
  switch, which clashes with the View menu's "Fit whole piece". Delete it
  if page turning is dropped too.
- **Page turning for long pieces (idea, probably out of scope).** A piece
  too long for one screen even at Small's note size now scrolls (Fit falls
  back to Small and says so; on a phone in portrait that is anything much
  over ~30 bars). The alternative is pages: lay the piece out in
  screen-sized pages and turn them, by tap or swipe, or automatically as
  playback reaches the last line, the way page-turner apps for performers
  work. It would keep every note still while reading, where scrolling moves
  the music under the eye. But it leaves the brief: first-year pieces are
  short and mostly fit, and page turning matters most for the longer
  repertoire of more advanced players. Costs to weigh if it is ever taken
  up: page breaks that respect systems and sections, a half-page turn
  (bottom half shows the next page early), autoscroll's cursor tracking
  rewritten for pages, and the no-swap rule (a layout must not change
  under the reader once shown). The `fit-to-screen` branch's PageView of
  screen-sized pages is prior art, but with the errors noted above.
- **Platforms: iOS and Android only** (decided 2026-11-17). Web was never
  finished (Verovio's WASM build drew no staff lines or stems), and macOS
  had no Verovio build (`verovio_flutter` has no macOS target) and is
  blocked by the mobile-only plugins (`homr_flutter`, `flutter_doc_scanner`,
  `image_cropper`). Both, with Linux and Windows and the OSMD WebView
  renderer that existed only for macOS, were removed. A port would be
  reimplemented from the Verovio path, adding siblings behind the existing
  `*_io.dart` façades.
- **Licensing review.** Reviewed 2026-11-17 (an agent's reading, not legal
  advice). Settled:
  - Verovio (LGPL-3.0) is linked *dynamically*: `VerovioFFI.framework` on
    iOS, a `.so` on Android. In a GPL-3.0 app whose whole source is public,
    it owes notices and source pointers, nothing more.
  - The homr models are AGPL, and none of their training data carries
    non-commercial terms.
  - Verovio's Liberation Serif 1.04 is "GPL v2 with font exception", not
    OFL. Reviewed and accepted as bundled font data.
  - Every component that the pub LICENSE files don't cover now has its
    notice on the licence page (`lib/services/bundled_licenses.dart`,
    `assets/engine/licenses/`): Verovio with its libraries and fonts,
    FluidSynth and the Android LGPL-2.1 synth libraries with source URLs,
    ONNX Runtime's third-party notices, the iOS pods, the Android Gradle
    libraries, and the GPL text itself.

  **Decided 2026-11-17: Android goes cleanly GPL.** The Android build
  currently puts AGPL homr in one APK with two proprietary Google
  components, and both have to go:
  - **Title recognition**, `com.google.mlkit:text-recognition`
    (`android/app/build.gradle.kts`, `TextRecognitionPlugin.kt`). This is
    the *bundled* variant: Google's closed library and the Latin model are
    compiled into our APK, and it runs without Play Services, so it is not
    a system service. The unbundled variant
    (`play-services-mlkit-text-recognition`) moves the model into Play
    Services but still links a closed client library. Neither is clean.
    Plan: build title recognition back into `homr_flutter` as open code
    with open models, on both platforms, and retire the ML Kit plugin.
    iOS Vision is a genuine OS framework, so it is a GPL-3 §1 System
    Library, but one engine on both platforms is simpler to keep
    consistent.
    **Done 2026-11-18:** homr_flutter 0.5.0's `TextReader` (PaddleOCR
    PP-OCRv5 mobile, Apache-2.0, on ONNX Runtime) reads titles on both
    platforms, and the ML Kit plugin and dependency are gone. It is more
    accurate than ML Kit and Vision on the corpus, but slower on a low-end
    Android phone (about 2 s; accepted for now). Results and the speed-up
    brief: `docs/title_ocr.md`, `docs/title_ocr_speed_brief.md`. The iOS
    Vision plugin went too, so there is one engine; both platform plugins
    are in git history at 8b18b5a.
  - **The document scanner**, `play-services-mlkit-document-scanner`
    (via `flutter_doc_scanner`). Its UI and processing run inside Google
    Play Services, but a closed client library is still in our APK, and
    Play Services is a Google app, not part of Android (AOSP). It is absent
    on de-Googled and Huawei phones. Calling it a System Library is
    arguable, not settled. Replace it on Android with the camera,
    photo-picker and cropper path that already exists.
    **Assessed 2026-12-15, not merged:** branch `doc-scanner-design`
    (pushed) holds `docs/document-scanner-plan.md` and the spike's
    scripts (`tool/scan_quality/`). It recommends our own Dart capture
    screen on the `camera` plugin, with focus and exposure locked, the
    torch and a post-capture quality check. Page-edge detection matters
    less than expected: homr read real photos unchanged up to Gaussian
    sigma 4 and 15% keystone, but failed on shake of 13 px or more and on
    underexposure. Use it in the F-Droid build first, and on Play once it
    beats the system camera on PaperT and dev-android-low. Keep VisionKit
    on iOS.
  - Once both are gone, F-Droid's rules (which reject any proprietary
    dependency) are met too.
  - ML Kit also tries to send usage logs to Firebase. The document scanner
    still brings that in (`mlkit/common` and the Firebase transport are
    still in the APK after text recognition was removed); replacing the
    scanner ends it.
- **Cleanup:** `flutter_svg` is now used only by `verovio_engraver.dart`.
  (OSMD and `webview_flutter` went on 2026-11-17.)

---

## 4. Code hygiene

- **`StateNotifier` → `Notifier`** (Riverpod v2). These are on the
  deprecated base:
  - in `lib/services/providers.dart`: `MeasuresPerLineNotifier`,
    `StringLabelStyleNotifier`, `CountInNotifier`, `RecordingLeadInNotifier`,
    `TempoSettingsNotifier`, `PiecePerformanceOverrideNotifier`
  - `PieceActivityNotifier` (`piece_activity_store.dart`) and
    `MeasureEditController` (`measure_edit_session.dart`)
- **Move `MeasureSelection`** out of `providers.dart` into
  `lib/models/measure_selection.dart`. It's a plain value type.
- **Provider and widget test coverage.** Missing for:
  - `PieceLayout.compute` row grouping, including a pickup measure
  - the `parsedPieceProvider` chain against a mocked `PieceRepository`
  - `SectionMinimap` taps
  - `MediaControls` button state
- **`_hasPeeked`** on `_CompactPieceLayoutState` is a `static bool`, so it is
  shared across instances. Low priority; leave it unless it causes a bug.

---

## 5. Stale artifacts and housekeeping (decision)

- **`docs/omr_evaluation/`** (`homr/`, `oemer/`) is superseded by
  `homr_flutter/docs/omr_evaluation/`. It's a candidate for deletion.
- **Upstream `abc-music` patches**, prepared in
  `../homr_flutter_private_archived/docs/omr_evaluation/abc_bug_{10,14,15}*.patch`
  (they were not carried over to the public `homr_flutter`), are not yet
  filed. This is user-owned.

---

## 6. Device checks still owed

- **Scan flow:**
  - Cancel at the scan step and at the crop step returns cleanly, with no
    orphaned files.
  - A scanned page's note count matches the gold standard.
- **Section layout:**
  - portrait and `dev-ipad`
  - Lightly Row, Old Joe Clark and happy_farmer, for repeats and a section
    that starts on a pickup
- **Stale AirPlay speaker recovery** (233347b, untested; deferred 2026-11-20
  when Jamz ran out of battery). After ~2 h idle, every Play on Kitchen failed
  ~50 ms in until the speaker was re-picked. The app now retries on a fresh
  item, then a new AVPlayer, then stops and offers the speaker picker
  (`itemFailed` in `ios/Runner/VideoTransportPlugin.swift`; CLAUDE.md "Audio
  on iOS", item 6). To test: play to Kitchen from Jamz, leave it idle for a
  few hours, press Play once, note what's heard and whether the "speaker
  didn't respond" message appears, then `bash scripts/pull_sync_trace.sh Jamz`
  and read the "item failed" / "retrying on a fresh item" / "rebuilding the
  player" / "giving up" lines to see which step, if any, brought it back.

---

## 7. Instrument family and libraries: follow-ups

The libraries migration is done (`docs/libraries-migration.md`;
`docs/explore.md` §11). Stringlings is one app offering violin, viola,
mandolin and recorder, and the `mandolin` and `windlings` flavors are kept
for a later split.

### 7.1 Splitting into separate apps (decision, when wanted)

Nothing here is needed while there is one app. Each becomes real only if an
instrument moves into its own app:

- **Which shape:** all in one; a violin family plus mandolin plus winds; or
  one app per instrument. The change itself is the `instrumentsOffered` table
  in `lib/services/instrument_setting.dart`.
- **Users of a moved instrument:** they need a migration. Tell them, point
  them at the new app, perhaps carry their pieces over.
- **Shared data:** separate apps have separate containers, so pieces,
  recordings and players are not shared. Sharing would need an App Group on
  iOS and a content provider on Android.
- **`.stringlings` files:** every flavor declares itself Owner of the same
  document type. Should each get its own extension?
- **App Store and Play:** each app needs its own record, listing,
  screenshots, privacy answers and TestFlight group. `push_listing.py`
  knows one app.
- **Dev library:** the sync scripts hard-code Stringlings' bundle id.
- **A real `apps/` Runner** (step 5b as first planned) only if the apps must
  differ natively: see `family/mandolin-app.md`, "What a real apps/mandolin
  target would still need". Step 4b, the `score_view` widget without
  Riverpod, goes with it.

### 7.2 Recorder and winds

- **(decision) Written or concert pitch in `NoteEvent`.** Today the parsed
  notes are written pitch and the schedule adds the transposition. The
  family plan said concert pitch. Settle it before any B♭ instrument.
- **Check the upper register** (B♭5, C♯6, D6) against a real recorder or a
  method-neutral chart. C♯6's stopped bell needs a mark on the diagram.
- **(decision) Hole naming:** "left 1–3 / right 1–4", as now, or 0–7.
- **Mini diagrams above each note, and note-name labels:** not built.
- **The lane's room:** with tight system spacing, a dash can crowd the next
  system.
- **The recorder plays a flute sound.** `midi_patch.json` gives it
  program 73, which is GeneralUser GS's Flute; its Recorder is 74 (read
  from the .sf2's preset headers, 2026-11-23). The fix: `"recorder": 74`,
  add `--keep 0:74` to `subset_soundfont.py`, regenerate the subset in the
  main checkout (the .sf2 is gitignored, so each worktree copies it), and
  listen. The Irish flute stays on 73, so keep that too.
- **Real audio:** listen to the recorder sound on a device (after the fix
  above). Try the chromatic tuner, and the alignment profile (400–4000 Hz,
  first guesses), on a real recorder.
- **Range:** the octave search aims at C4–D6, a beginner's range.
- **The picker is in rows by family** (2026-11-23): Strings, Strumming,
  Woodwinds, a row of chips each, with a line under them on the chosen
  instrument (`InstrumentPicker`, `familyOf`). Checked on `dev-iphone`;
  check it on the 375-pt SE.

### 7.3 Stringlings UI (mock first)

- **Annotate,** as a player-layer feature (deferred in layers step 2).
- **(decision) A chromatic mode in the string tuner:** `pitch_tuner` has
  it; there is no UI. The drone is done.
- ~~**Players:**~~ Done 2026-12-01:
  - ~~the tray collapsed once after a player switch~~ It was the opening
    peek retreating while the switcher was open: the peek's 3 s start once
    the score is laid out, which on a slow engrave is many seconds after
    the piece opens. A player switch now cancels a pending peek.
  - ~~there is no way to change a take's "only this player" limit after
    recording~~ A person/group icon on each user take in the media picker,
    when there is more than one player (`MediaActions.setPlayerLimit`)
- **(decision) Fit vs Large on Song of the Wind:** Fit still draws smaller
  than Large because of `sectionFitMaxSpread` (1.25). Loosen it, or accept
  it?
- **A cached alignment is not invalidated** when the instrument (and so the
  `AlignmentProfile`) changes.

### 7.4 Libraries housekeeping

- **(decision) `verovio_bbox_test` and `verovio_svg_shim_test`** can move to
  `score_view` only if `repo_content_policy_test` allows SVG fixtures under
  `packages/`. Widen it for that, or leave them in the app.
- **Step 6, parts, staves and voices:** not started; scope it first.
- **The tuner advice interface:** `tuner_advice.dart` is the strings'
  words. Cut an interface when a wind writes its own advice.
- **HE-AAC (SBR) decode on a physical Android phone** (step 5a), to rule
  out a doubled anchor span.
- **The bigger soundfont** (recorder included) ships in every flavor.
  Flavor-specific assets would need a split bundle.

### 7.5 More instruments: Irish flute and cello (proposed 2026-11-23)

Asked for by a tester (the flute) and by the owner (the cello). The flute
is built (2026-11-23); the cello is under way (below). Each adds an instrument no
real player has tried yet, like the recorder.

**Irish flute: built, in Stringlings** (not Windlings, whose tests assume
the recorder alone). On the recorder's wind path, about 400 lines with the
tests (`test/irish_flute_test.dart`).
- **Which flute (decided):** the keyless six-hole flute in D, the most common.
  A keyed flute would need its own chart.
- **Fingering chart:** `HoleFingeringChart.irishFluteKeyless`, D4–D6, checked
  against Margaret Fleck's two keyless charts
  (mfleck.cs.illinois.edu/flute-fingerings.html and -simple.html), which
  agree on the D scale, D♯ and F. G♯, B♭ and C natural differ between them
  and are `verified: false` with alternates. C natural is cross-fingered
  (`oxx ooo`). **Still to do:** check the chart with a real player, the
  tester first.
- **Octaves:** the same fingers blown harder, so `ChartEntry.overblown`, a
  "High octave" lane group (the thumb-off magenta), and "Blow harder" /
  "Blow softer" in the panel on an octave leap.
- **Hole diagram:** six holes, the embouchure hole on top. The landscape
  panel is widget-tested only; look at it on a device.
- **Sound:** program 73, GeneralUser's Flute, already in the subset (it is
  what the recorder has been playing too, §7.2). Listen on a device.
- **Alignment profile:** 250–4000 Hz, little ring, a first guess; tune it on
  a real recording.
- **Violin tunes below D4** (the Gavotte's last line goes down to G3) show
  with no lane dash. The octave search keeps 95% of every bundled tune in
  range, but the low notes are unplayable. Decide whether to move such a
  tune up, or leave it to the flute's own tunes below.
- **Ornaments** (cuts, taps, rolls): out of scope at first.

**Tunes for the flute.** Transcribe from O'Neill's *Music of Ireland* (1903),
which is public domain, and give each a catalog entry with that source.
Don't take settings from thesession.org, where the copyright of each user's
setting is unclear. Candidates, all in D or G and within D4–D6:
- **Beginner:** Britches Full of Stitches (polka), The Rakes of Mallow,
  Egan's Polka, Lannigan's Ball, Londonderry Air.
- **Next step:** The Kesh (jig), Out on the Ocean, The Butterfly (slip jig),
  Drowsy Maggie (reel), The Silver Spear, Planxty Irwin (Carolan).
- **Leave out:** Inisheer. It sounds traditional but was composed in the
  1970s and is in copyright.
- **(decision)** Which three or four to start with.

**Cello.** Follows the viola (Viola 3a–3c): transcription by any interval
and a clef of its own are already built. **Started 2026-11-23** (Cello 1,
the tuner's frame; Cello 2, the instrument: profile, Settings, fingering
table, tuner, sound). Not yet seen on a device, and no real cellist or
cello recording has checked any of it.
- **Strings and clef:** C2 G2 D3 A3, bass clef, an octave below the viola.
  Violin pieces transcribe down an octave and a fifth.
- **Fingering:** first position spans 1–2–3–4 over a minor third, with
  backward and forward extensions, so the finger mapper needs a cello rule.
  Labels keep the same form (`D1`, `A3`), suffixes verbatim as ever.
- **Tuner:** has to reach C2 (65 Hz). **Checked 2026-11-23:** YIN hears it
  (no octave errors, a clean tone within a cent), but the floor a fifth
  under C2 (43 Hz) needs a longer frame than the 2048 samples every tuner
  used, which threw. The frame now follows the range
  (`PitchTracker.frameSizeFor`): 4096 for the cello, as bass tuners do,
  2048 for everything else. That reads C2 within 0.3 cents (p90) at
  about 34 dB SNR; at 20 dB it reads 1–3 cents sharp, against 6–8 at
  2048 (`packages/pitch_tuner/tool/low_register_probe.dart`). Still to try
  on a real cello's C string, whose fundamental may be weak.
- **Alignment profile:** a low-register band, tuned on a real recording.
- **Sound:** the soundfont's cello (GM 43).
- **The picker:** it joins the Strings row (`familyOf`).

### 7.6 Ukulele (explored 2026-12-17; not started)

Next fretted instrument after the mandolin, as `family/approach.md` §2.2
proposes: melody plus chords fits today's model, unlike guitar.

**Why it is not the mandolin again.** The mandolin was nearly free because
it is tuned exactly like the violin (G3 D4 A4 E5). It takes the violin's
range, takes its string from the violin fingering
(`GdaeTuning.resolve(fingerString: …)`), and shares one hard-coded tuning:
`GdaeTuning`, `ChordVoicer.gdae`, `ChordShapeLibrary`. The ukulele (G4 C4
E4 A4) shares none of that, and it is **re-entrant**: the high g string
means its strings don't rise in pitch order.

| Area | Mandolin today | Ukulele needs |
|---|---|---|
| String for a note | The violin fingering's string | Its own rule. G4 is the open g or fret 3 on E; "highest string that keeps frets low" has no sensible order on a re-entrant tuning |
| Range | The violin's, G3–B5 | About C4–C5 in the first frets. Violin tunes go to G3, so move notes below C4 up an octave (the wind path's `InstrumentView` octave search). Low-G (G3) as a setting would avoid it |
| Chord shapes | 10 GDAE shapes | A library per tuning (C 0003, G 0232, F 2010, Am 2000, …). `ChordVoicer` already takes `openMidi`, but `_score`'s "lowest note is the root" bonus uses string 0, the high g on a ukulele: score by lowest pitch instead |
| Chord diagram | 4 rows, horizontal | 4 rows still fits. Ukulele charts are usually vertical, nut on top: a design choice, mock first |
| Tab view | 4 lines, GDAE string numbers | Same 4 lines; string numbering from the tuning |
| Tuner | Headstock, course unison check | No courses. `InstrumentTuning.detectionRange` takes `strings.first`/`last`. Lowest first: G4/1.5 = 261 Hz, so a flat C4 falls out. Sort by pitch. Needs a ukulele headstock; the unison check stays gated on the mandolin (`_mandolin` in `tuner_screen.dart`) |
| Extras | Chord-melody panel, two-string chops | Chord-melody panel fits (campanella); chops are mandolin technique, leave off |
| Sound | GS bank 16 program 25 | GM 24 (nylon guitar), or a GS ukulele variation if GeneralUser has one (unchecked); re-run `scripts/subset_soundfont.py` |
| Alignment | The violin's profile | A plucked nylon string decays fast: shorter `ringSeconds`. No recording to tune it on, as for the mandolin |

**The work, in order:**
1. Replace `GdaeTuning` with a fretted tuning built from
   `InstrumentProfile.openMidi`, re-entrant aware. Its callers are four:
   `fingering_annotation_builder`, `tab_score_generator`,
   `chord_melody_providers`, and `ChordVoicer.gdae` (also used in
   `chord_melody`, `two_string_chop`, `providers`). This is the "N-string
   tuning" gap in `family/approach.md` and is groundwork for guitar and
   banjo too. The mandolin must come out unchanged: its tests are the check.
2. `InstrumentProfile.ukulele`, `InstrumentSet.ukulele` in the Strumming
   row (`familyOf`), `InstrumentFeatures` with `tabView`, `chords`,
   `chordMelody`; `InstrumentTuning.ukulele` (equal temperament) in
   `pitch_tuner`.
3. Chord-shape library per tuning; fix the voicer's bass-note scoring.
4. Tuner: pitch-sorted detection range, ukulele headstock.
5. The octave move below C4; decide on low-G.
6. Sound and soundfont re-cut; start it in `experimentalInstruments`.

**Decisions owed before building:** the string-choice rule on a
re-entrant tuning; low-G as a setting or not; vertical or horizontal chord
diagrams (mock the diagram and headstock in an artifact first). Then build
in a worktree.


---

## 8. Tester notes, 2026-11-30 (phased)

From the owner's detailed testing (21 notes), checked against the code and
the plans above, with the owner's answers folded in. **Standing rule: iOS
and Android ship at parity.** A phase is done only when it works on both:
native work gets a case in `integration_test/platform_parity_test.dart`, and
every UI change is checked on `dev-iphone-se` and then on `dev-android`.

### Phase 0: Bugs and quick fixes (one session)

**Status (2026-12-01):** 0.1–0.6 built, tested, and checked on `dev-ipad`
and `dev-android`. Still open from this phase:
- ~~the two §7.3 player items~~ done 2026-12-01 (§7.3)
- 0.1 checked by ear on a device: the paused video moves to bar 1 when it
  is selected, but nobody has listened to a loop yet
- ~~At phone width, Verovio engraves Gossec's `pizz.` and `D.C. al Fine`
  on one baseline, overlapping.~~ Done 2026-12-01: where two direction
  texts overlap (width estimated from the characters), a technique word
  goes under the notes and a jump or tempo stays. The same pass now moves
  signs over a note (fermata, breath mark, trill, turn, mordent) out of
  the lane too: above it where there's room, otherwise under the notes, a
  fermata turned over (the Andantino's bar 16). Verovio's own clash of a
  breath mark with a fermata on one note (book2 chorus, bar 4) is left.

Decisions taken:
- 0.6 recomputes the flag on load (`ScoreAligner.looksCompressed`, from the
  stored anchors and the score), so no medium is realigned. The aligner
  version is unchanged.
- 0.3 moves the tempo and direction words out of the flat lane in the SVG
  (`VerovioEngraver.liftDirections`): above the stack where there is room,
  below it on a first system. All of a system's words move together.

0.1 **A selection starting at bar 1 plays the recording's intro.**
`_seekTargetAudioSec` (`lib/services/media_playback_service.dart:898-901`)
returns 0.0 when `startOffsetSeconds <= 0`. The count-in path has the same
check at `:849` (`fromBeginning:` → `recordingLeadIn` `:678`). So a bar-1
selection, and every pass of its loop, seeks to the start of the file. Fix:
play from the top only when there is no selection. Otherwise seek to
`_audioSecForScoreSec(0)` (the first anchor), as every other bar does. Add
a unit test that loops bar 1 against anchors that start at 6.9 s.

0.2 **The original page for a piece that came in from a file.** The piece
screen has an "Original photo" entry (`piece_detail_screen.dart:443`),
which opens `scan_photo_screen.dart`. It is gated on
`ScanSourceStore.originalCount` (`providers.dart:495`). A PDF's pages are
rendered and saved as `page_<n>_original` too
(`scan_source_store_io.dart:14`), so the page images should exist. But the
entry and the screen title both say "photo", which reads as missing for a
PDF. Steps:
1. On a simulator, import a PDF from Files and confirm the entry appears
   and shows every page. If it doesn't, find out why (a piece scanned
   before scan sources existed has none).
2. Record the source kind (camera, photo or file) with the scan sources,
   and use it for the label: "Original photo", or "Original page" or
   "Original PDF".
3. Keep the PDF file itself next to the rendered pages, so it can be
   opened at full quality or shared. This is cheap, since the bytes are
   already in hand in `_acquireFromFile`.

0.3 **Tempo and direction words overlap the fingering labels.** Verovio
reserves only a one-digit `<fing>` placeholder
(`fingering_xml_injector.dart:24-39`). The app then paints a taller lane on
top (`staff_view_verovio.dart:2175`, `channelHeight` in
`staff_zoom.dart:689`), so the lane runs into the `<tempo>`/`<dir>` row
Verovio stacks just above. Fix options, tried in this order:
1. Make Verovio reserve the lane's real height: a taller placeholder, or
   Verovio's `fingeringScale`. Measure it headlessly first with
   `tool/verovio`.
2. Otherwise lift tempo and direction words above the lane.

Check Gossec (it has D.C. al Fine) and a piece with Allegretto.

0.4 **On iPad, dock the video just left of the title.** The dock position
is fixed at the top-left (`floating_video_overlay_io.dart:340-353`), over
the back button. When the screen isn't thin (`!thin`,
`piece_detail_screen.dart:283`), render the docked surface inside the title
`Row` just before `_FoldingTitle` (`:318-348`). Phones keep the current
corner.

0.5 **Rename players.** `PlayersNotifier.rename` already exists
(`lib/services/players.dart:100`), but no UI calls it. Add Rename to the
player badge or menu, with the same dialog as renaming a piece
(`piece_actions.dart:410`). Also fix the two player items already in
`plan.md` §7.3 while there.

0.6 **False "alignment may be off" warning on a recording with a real
pause.** The case is Sounds of Hanukkah on Hazel iPad, medium
`media:sounds_of_hanukkah_1794317830110:import_1794920175383`. The amber
triangle (`media_controls.dart:1136-1142`) comes from
`MediaPlaybackService.alignmentLooksUncertain`, which reads the stored
`hasCompressedAnchors`. The user played the recording and confirmed the
alignment is correct.

The video pauses for a long time at about 76–88 s (around bar 43; bars are
1481 ms at 81 bpm). `ScoreAligner.restsAbsorbPauses` (b87be4a) moves that
pause into the rests, as it should. But
`audio_score_auto_aligner.dart:242` runs `hasCompressedRun` (~:672) on the
barline anchors from before that pass (`placed`). There, the pause falls
across a barline, so two consecutive segments come out about 8× slower
than their neighbours. That is outside 0.6–1.67, so the run is flagged.

The check was built for runs that are too fast, as in Salt Creek's wrong
score with duplicated bars.

- **Change:** `restsAbsorbPauses` reports which segments it absorbed a
  pause into a rest for. `hasCompressedRun` leaves those segments out.
  Squeezed (fast) runs are still flagged anywhere. A slow run that no rest
  absorbed (a pause DTW couldn't place) is still flagged too. No
  anchor-count threshold.
- **Stored alignments (a deliberate choice):** first check what the stored
  entry holds. If it keeps enough (the anchors and the score's rests) to
  re-run the check, **recompute only the flag on load**, so no device
  realigns anything. Otherwise bump `MediaAlignmentStore.alignerVersion`
  and accept that every medium on every device realigns once. Say which
  one was chosen, and why, in the commit.
- **Tests (score_sync):**
  - this recording's anchors, copied out of the dev library's `state.json`
    (`alignments`), must not be flagged
  - a squeezed run must still be flagged
  - a slow run with no rest must still be flagged
  - Merry Christmas (talking intro, pizzicato) must align no worse than now
    (compare its anchors before and after)
- **Don't** install on Hazel iPad or sync it as part of this.

### Phase 1: Getting music in and out

**Status (2026-12-01):** 1.1–1.3 built. Checked on `dev-iphone-se`: a
`.musicxml` opened in the app (`simctl openurl`) is imported and opened;
a batch in the App Group inbox (what the Share Extension writes) opens the
crop screen, at launch and when the app comes to the front; the chat share
offers the MusicXML and the briefing (also on the clipboard). Not yet seen:
- the Share Extension itself in the Photos share sheet (native UI: a tap by
  hand), and on a device (its App Group needs provisioning: the first
  device build per flavor needs `-allowProvisioningUpdates`)
- Open in for a PDF or image on iOS: Preview and Photos own those types, so
  `simctl openurl` never reaches the app; Files ▸ Share ▸ Stringlings does
- Android, below

Decisions taken:
- Incoming files are routed by extension (`IncomingFileKind`); the native
  halves name every copy, and make HEIC and other images JPEG (the Share
  Extension only copies: ~120 MB can't decode a 48 MP HEIC, so the app
  converts when it drains the inbox).
- A MusicXML import keeps the first part, and in it the top staff's first
  voice (`MusicXmlFileReader`), and says what it left out.
- The briefing is `assets/engine/agent_briefing.md`, sent as the share's
  text and put on the clipboard (some chat apps drop text sent with files).
  `test/agent_briefing_test.dart` fails if it names an element no import
  code handles.
- **An agent's edit comes back as an update** (2026-12-12, from an agent
  session's feedback). The MusicXML sent out carries the piece id as a
  `miscellaneous-field` named `stringlings-piece-id` (`PieceIdTag`);
  `MusicXmlFileReader` takes it out again, so a stored score never holds
  one. A file whose id is in the library with different music asks
  **Update** or **Add as new**. Update keeps the title, recordings,
  practice and scanned pages, keeps the sections unless their bars are
  gone, and offers Undo (`ScoreUndo`), as a `.stringlings` Replace now
  does too. Like any in-app edit it leaves recordings' alignments alone:
  realign if bars were added or removed. The agent is told not to send
  the scan back, since the piece keeps its own. Rejected: an `.mxl` with
  the scan as extra rootfiles (agents would have to round-trip photos), and
  sending the agent a `.stringlings` (few phone chat agents can rebuild a
  zip; one that does is still imported, by its manifest's id).

1.1 **Open a PDF or photo in Stringlings to scan it.** It should work from
Files, Mail and Drive, and from the Photos share sheet.

On iOS:
- `CFBundleDocumentTypes` for `com.adobe.pdf` and `public.image` (Open in).
- A **Share Extension** target for the Photos share sheet. It hands the file
  to the app through an App Group container and a URL scheme. Each flavor
  needs its own extension bundle id and provisioning
  (`-allowProvisioningUpdates` on its first build).

On Android:
- `VIEW`, `SEND` and `SEND_MULTIPLE` intent filters for `application/pdf`
  and `image/*`, handled by extending `IncomingSharePlugin`.

The incoming pages enter the scan flow after acquisition, at the crop step:
add a fourth source next to camera, photos and file in
`omr_service_io.dart` `_acquire`. PDFs reuse `_rasterizeAllPdfPages`.
Parity test: `simctl openurl` and `adb am start -a VIEW` with a PDF should
both land on the crop screen.

1.2 **Import MusicXML** (`.musicxml`, `.xml`, `.mxl`) from the file picker
and through Open in (the same plumbing as 1.1). Imports go through
`PieceRepository.savePiece`, so they get repair, rebeaming and section
detection the way ABC imports do (`abc_import_screen.dart` is the model).

1.3 **Send a piece to a chat app.** A share action sends:
- the MusicXML, and the ABC if there is any
- the scan pages if the piece has them
- a context prompt

The prompt is not a cleanup recipe. The user will ask an agent many
different things ("fix bar 9", "add the chords", "make the B section
easier", "why does the fingering say E2H here") and will say them in the
app's terms. So the prompt is a **briefing on how the app uses MusicXML**,
which lets an agent map the app's words onto the data:
- **App terms to MusicXML:** bars and measure numbers (pickups included);
  sections and lead-ins (part labels, and the positional section and
  line-start `<direction>`s the parser reads); repeats, endings and
  D.C./Fine; chords (`<harmony>`); lyrics (`<lyric>`, verses); fingering
  labels (`NoteEvent.fingerNumber`, A1/E2H with L/H suffixes kept
  verbatim); the instrument and its transcription; printed line breaks
  (`<print new-system>`, behind "Like original scan").
- **What the app reads and what it ignores or rewrites:** single part,
  single voice, rebeaming on save, and what repair does.
- **The rules of a valid reply:** return complete MusicXML; keep measure
  numbering and section markers unless asked; never strip fingering
  suffixes.
- **How the result comes back:** Open in or import (1.2), and what the
  import will repair.

The briefing lives as one maintained asset (`assets/engine/`). It is
generated from, or tested against, the parser so that it can't drift: a
test checks that every element it names is one `musicxml_parser.dart`
handles. The piece's title, instrument, key and section list are filled
in at share time. The user's question goes after it, in the chat. The app
gets no network code. Add a line to `docs/privacy.md`.

### Phase 2: Chords

**Status (2026-12-01):** 2.1–2.4 built, tested, and checked on
`dev-iphone-se` and `dev-android` (3c79783, c84d9d1). What was decided on
the way:
- **2.1:** a chord starts at a note, not a free beat: MusicXML's
  `<harmony>` stands before the note it applies to. A beat with no note
  starting on it can't take one (that would need `<offset>`). The editor's
  CHORD NAME group picks, moves (◀ ▶, a note at a time) and removes it.
  Save now writes each bar's `<harmony>`s from its notes. That fixed a bug
  in the old Save, which pushed mid-bar chords behind the last note,
  where nothing read them.
- **2.2:** the suggestion is per bar, or per half bar when the halves want
  different chords. It prefers I, IV, V (always major, so E in A
  mixolydian), V7 where the melody has V's seventh, and a major ♭VII; vi,
  ii and a minor v win only by a clear margin. On the bundled tunes it
  agrees with the written chords in 16 of 16 bars (Lightly Row) and 14 of
  18 (Old Joe Clark). "Suggest chords…" in the piece drawer lists every
  bar; ticked to start are those with no chord of their own where the
  suggestion would change what is heard. Accepting writes `<harmony>` only.
- **2.3:** the fiddle is its own instrument (`InstrumentSet.fiddle`,
  in the Strings row), so the violin stays plain (decided 2026-12-01; an
  option on the violin came first). It is the violin's profile, sound,
  tuning and fingering, plus chords. Shapes are worked out
  from the chord's pitches (`ChordVoicer`), which also gives the mandolin
  every chord, sevenths included. Fiddle shapes use two to four
  neighbouring strings in first position, and only stops one hand can
  make: each finger has its own two places, and one finger stops two
  strings only as a fifth. Labels come from the first-position table, so
  they match the fingering view.
- **2.4:** tap a diagram in the New chords block for its palette; the
  choice is kept per piece, per chord and per instrument.
- **Still open:** whether chords also sound in the rendered score. They
  stay visual only for now.

Priority is the owner's, in order. Reconcile with
`docs/chord-fingering-exploration-plan.md`: diagrams are app-drawn now
(`chord_diagram.dart`, `new_chords_block.dart`), and its Verovio gates no
longer apply.

2.1 **Add and edit chords on a song.** Tap a beat and pick a chord (root,
quality). It is written as `<harmony>` through
`packages/musicxml_tools/.../chord_xml_injector.dart` and shows wherever
chords show today. Removing and moving a chord are included.

2.2 **Suggested chords.** Use the key and the melody notes per bar or half
bar to rank I, IV, V (then vi, ii) by chord-tone coverage. Offer one
suggestion for the whole piece, which the player can accept bar by bar and
edit with 2.1. Write it as pure Dart in `musicxml_tools` with unit tests on
the bundled tunes.

2.3 **Fiddle chord diagrams.** The violin's GDAE tuning matches the
mandolin's, so the shapes come from the same chord pitches. But each
string is labelled with the app's **finger-position labels** (`2L`, `1`,
`3H`, `0` for open), never with fret numbers. The diagram still draws the
strings as labelled horizontal lines in tab order, like the mandolin's,
with each label on its string. Labels are rendered verbatim, L/H suffixes
included, and are worked out by the same finger mapper as the fingering
view, so a chord reads exactly as its notes would. The labels go in a
`ChordShape` variant or sibling, beside the frets. A fiddle option on the
violin shows them (the `InstrumentSet` comment already expects a
`fiddle`).

2.4 **Voicing palette.** For each chord, pick one of its shapes from a
palette of diagrams, and remember the choice per piece and per chord.

**Open decision:** whether chords also sound in the rendered score (a
strummed or block part), or stay visual only.

2.5 **Research the chord suggestions (mode detection done 2026-12-02; split rate open).** The
owner asked for this after trying the chord-melody panel on Cold Frosty
Morning. The tune has no chords of its own, so the panel leads with
2.2's suggestions, and they read as wrong: the opening E is shown under a
C chord. The owner has said this is partly a matter of style, and wasn't
sure how the suggester decides. Work it out, then improve it.

- **How it decides today** (`ChordSuggester`,
  `packages/musicxml_tools/.../chord_suggester.dart`). It takes the key
  from the signature and `keyMode`, and offers only that key's I, IV, V,
  V7 and ♭VII, then vi and ii. vi and ii win only by a 30% margin. For each
  bar it picks the chord whose tones cover the most melody duration, and
  splits the bar in half when the halves fit 15% better apart. It leans to
  I in the first and last bars.
- **What goes wrong on Cold Frosty Morning** (measured 2026-12-02, dev
  library `scanned_pieces/cold_frosty_morning_….musicxml`). The signature
  is one sharp and the parser reads it as G major, but the tune ends on
  A: it is modal (A dorian or A minor), as many old-time tunes are. The
  suggester gives `1:C 1:D 2:D7 2:C 3:G 5:C 5:D 6:D7 6:C …`. That is half
  a bar per chord almost everywhere, mostly C and D, and never Am, which
  is presumably the tonic. The margins that keep a major-key tune to
  three chords are what keep the minor chords out here.
- **Research:**
  1. Look up the usual chords for Cold Frosty Morning in old-time and
     fiddle-tune sources, and compare bar by bar. Do the same for a few
     other modal tunes (dorian and mixolydian ones).
  2. Read how others suggest chords: harmonization rules for folk and
     fiddle tunes, and chord-tone coverage against the strong beats.
  3. Decide how to find the mode from the melody (final note, tonic
     emphasis, the notes the tune uses) rather than trust a signature
     that only says "one sharp".
- **Likely changes:**
  - detect the mode, and offer that mode's chords (for A dorian: Am, G,
    D, Em, and C);
  - weight strong beats and long notes above passing notes;
  - make the half-bar split rarer in quick tunes (2/2 and reels);
  - keep the bundled tunes' agreement figures from 2.2 as a regression
    test (Lightly Row 16/16, Old Joe Clark 14/18), and add any tune whose
    accepted chords are found as a fixture. Restricted material stays out
    of the repo: chords are facts, but a transcription isn't.
- **What the research found (2026-12-02).** The published charts agree
  that the tune is A dorian on Am and G. Pete Showman's slow-jam
  arrangement (Santa Cruz Valley Fiddlers, "30 More Chestnuts" vol. 2)
  gives A: Am Am G G Am Am G Am, and the same for B. Other charts add Em,
  C and D (a Cambridge NY tune page, Carl Butler's flatpick tab), and a
  guitar arrangement uses an E at the end of B. No source found used C
  or D7 as the opening chord. Published work on folk harmonization (an
  ISMIR 2023 rule-based model, AutoHarmonizer) weights strong beats, but
  none of it addresses mode, so the rule below was measured here.
- **Done:** `ChordSuggester.melodyMode`. A score whose mode is major (what
  scans and editors write when they don't know) is read as minor, dorian
  or mixolydian when two things hold. The tune must end on that mode's
  tonic, and that tonic triad must hold at least 0.1 more of the melody's
  duration than the major tonic triad does. Across the bundled tunes and
  the 60-odd dev-library pieces, it switches only Cold Frosty Morning
  (Am 0.62 against G 0.37) and two scans that read as plausibly dorian.
  Major tunes that end on their 3rd or 5th stay major (Lightly Row, and
  a G piece that ends on D at 0.69 against 0.63). Dorian and mixolydian
  keys are offered i/I, ♭VII and IV, then the minor v (and ♭III in
  dorian), never a major V or V7. The chord-melody candidates, the roman
  numerals and the degree colours (footer, panel, chord picker,
  suggestion sheet, palette) all use the same mode.
  - Cold Frosty Morning now reads `Am Am G G Am Am Am|G Am | Am Am Am|G
    Am|G Am G|Am Am|G Am` (`|` marks a half-bar split). That matches
    Showman's chart at 13 of 16 bar starts, and every chord in it
    appears in some published chart.
  - Lightly Row (16/16) and Old Joe Clark (14/18) are unchanged.
- **Split rule (done 2026-12-02).** The scanned page itself prints
  chords (a mandolin arrangement with chord symbols over the notation):
  A: Am . G . | Am . Am·G Am, and B the same. Those are 16 bars with two
  mid-bar changes, in bars 7 and 15 (G at the B eighth). A larger
  `_splitMargin` doesn't help: at 0.3 it dropped both of the page's
  splits and kept a wrong one. The wrong splits were halves made of
  scale runs (E D E F♯ up to a long G), which Am covers only 50–60%. A
  half now gets its own chord only when that chord covers at least 0.75
  of it (`_splitFit`). Cold Frosty Morning now matches the page in 15 of
  16 bars. The one miss is bar 14 (D D E), which still goes G→Am where
  the page holds Am. Across the library, split bars fell from 232 to 188
  of 1336.
- **Chords printed on a scan (done 2026-12-02).** The lyric pass read only
  below each staff and threw chord-only lines away, so a scan never had the
  chords printed above its staves. `ChordReader` (`lib/services/chord_reader.dart`)
  now runs after recognition, as the "Reading chords…" stage:
  - **Reading:** it OCRs a band 2.5 staff heights above each staff, in
    overlapping tiles taken from a contrast-stretched copy. Read whole, the
    detector's 960 px limit lost a photo's thin grey letters: Salt Creek
    gave 4 names of 15, and 13 once tiled and stretched.
  - **What counts as a chord line:** every word is a chord name, a section
    word ("Chorus G" counts), or a number.
  - **Barlines:** columns dark across the staff, found on the stretched
    image. A looser search (columns dark over 80% of the staff) is used only
    where the strict one finds too few, as on a curved photo.
  - **Placing** (`ScannedChords` in musicxml_tools): it reads the lines'
    bars from homr's `<print new-system>`. From the candidates it chooses
    the barlines whose bars are most even for their length, skipping the
    clef, key and time signature. Each name then goes on the note printed
    nearest its x, with notes spaced by the square root of their length and
    a pull towards the downbeat and the half bar.
  - **Refused:**
    - a page with under 2 names, such as The Wagoner's Lad's version label
      "A";
    - a page where fewer than half the lines of words within 1.6 staff
      heights above the staves are chords, which rules out beginner
      fingering labels ("D1", "AL2", "REST"), open-string names and
      rehearsal letters;
    - words left of the clef, such as rehearsal letters and bar numbers.
  - **Measured on the 24 dev-library pages** (`integration_test/chord_scan_test.dart`
    on dev-ipad, 0.5–4 s a page):
    - Cold Frosty Morning: all 10 chords exact, including G on bar 7's B
      eighth.
    - Along the Road to Gundagai: 36 chords, correct bar by bar.
    - Salt Creek (a photo): 12 of its 15 placed. Three of them are a note
      or two off in the second line, where homr misread durations (bars of
      20 and 28 32nds), so the even-bar choice goes wrong there.
    - The other 21 pages get none, including the three whose annotations
      look like chords (Sounds of Hanukkah, a two-part violin piece,
      Concerto).
  - **Scanned whole** (2026-12-03, dev-iphone-se; now headless, with the
    `scanFiles` debug extension), two mandolin-arrangement PDFs from the
    restricted checkout (`omr_eval/chords/`): Cripple Creek in A, 9 of 9,
    and Billy in the Lowground, 15 of 15. Every mid-bar change landed on
    the note it is printed over, the last bar's C included (printed over
    the E eighth, not the C after it).
  - **Not yet:** chords printed below the staff, and a second staff per
    system (piano) where barlines span both.
- **Why it matters beyond suggestions:** the chord-melody panel
  (`lib/services/chord_melody.dart`) leads with the chord in effect.
  Better suggestions therefore mean better default shapes for every piece
  without written chords.

### Phase 3: Transpose by key

**Status, 2026-12-01: done** on `dev-iphone-se` and `dev-android`.

- "Transpose…" in the piece drawer offers every key from five flats to six
  sharps, in the piece's mode. Up or down is chosen for you: the direction
  that keeps the most notes in the instrument's first-position range, and
  the nearer one on a tie. You can change it, and the sheet counts the
  notes that would fall outside. A ⇅ mark after the key in the header shows
  the piece is moved.
- The move is a per-piece, per-player pref (`pieceKeyShiftProvider`). It is
  composed into `InstrumentView`, so the source is never rewritten. Notes,
  key, fingering, tab, chord symbols, print and the rendered score all
  follow. Edits on a moved view go back to the source key, chord names
  included. The chord names going back were missing for the viola's fifth
  down too; that is fixed. Suggested chords also go back.
- String choices are kept per key (layer `violin_key<steps>_<semitones>`),
  since a choice made for one key's notes doesn't fit another's.
- **One pathway for every key move (2026-12-01).** The viola's and cello's
  "Music written for violin" setting is now the default key move for music
  in another clef, stored as the same `Interval` (`lib/models/key_shift.dart`)
  under its old pref keys and values. `Transcription` is gone. A piece's
  own key replaces the default rather than adding to it, so the Transpose
  sheet always starts from the score's written key and marks the default's
  key ("your setting for violin music"). Where the octave is chosen for
  the instrument (another clef, the recorder), the sheet offers no up/down
  and counts the notes outside the range on what will be shown. String
  choices made under a default that moves the key now have that key's own
  layer; the plain layer's old choices are copied across once per piece.
- **Alignment, decided differently from the plan below:** a cached
  alignment holds only times (score ms to audio s), so a key change
  doesn't make it wrong. What can be wrong is a fresh alignment that
  compares a recording in the source key against moved notes. When the view
  is in another key than the source (a key change, or the viola's fifth
  down), the aligner now tries both keys and keeps the lower DTW cost. The
  §7.3 instrument-change item stays open as a quality question, not a
  correctness one.

Move a piece by key, for example A major to D major. There are two uses:
an easier key for the learner, and the key a recording or teacher plays
in. Fiddle is the driving case, because the Twinkle variations in D have
better double stops.

- It is a per-piece setting, reversible, and the original is kept.
- Notes, key signature, fingerings, tab and chords (Phase 2) are all
  recomputed.
- It builds on `musicxml_tools` `Transpose` (read-only today) and the
  viola/cello transcription path (`instrument_setting.dart`
  transcription prefs).
- A cached alignment must be invalidated when the key changes. That is the
  same gap as `plan.md` §7.3's instrument-change item, so fix both
  together.

Phase 3 comes after Phase 2 so that chords transpose with the notes.

### Phase 4: Lyrics, editing and scanning together

**Status (2026-12-02):** the editor (4.1) is built, tested, and checked on
`dev-iphone-se` and `dev-android` (09ba511). The scan half (4.2–4.7) is
built (homr_flutter 0.6.0) and measured on `dev-iphone-se`, and the
scan flow runs end to end on `dev-android` (`android_scan_flow.sh`, a
profile build): Wagoner's Lad scanned in 38 s, reading the lyrics took
1.2 s, and the editor opened on verse 1, "22 syllables on 22 notes, line
by line", with no line marked short. It also read a one-syllable "verse
2" of stray text, for the player to delete. The phone-photo and low-end
timings are still owed (4.7). The emulator itself can stall: one launched
from an agent's sandbox, starved of memory, sat on "Detecting staves…"
for 15 min, while a fresh boot (`-no-snapshot-load`) took 23 s.

**Measured (2026-12-02)** with `integration_test/lyric_scan_eval_test.dart`
(homr's staves, the bands read under them, the verses laid; counts only,
`LYRIC_EVAL_DETAIL=true` adds a word-free line per band). Verse 1, in
order against the keys: Barbara Allen and Wagoner's Lad 100%, Frog 97%,
Gundagai 77%; 275/337 (82%) over the keyed pages. Single Girl and
Sourwood (64%, 63%) lose a whole system because homr finds 2 of their 3
staves, and a missed staff's words are left out. Lines marked short:
6 of 7 really lacked a word in Gundagai, and every line that lacked one
was marked; Barbara Allen has one false mark (a melisma no slur marks).
Reading the bands takes 0.2–1.1 s a page on the simulator. The first
rules read 58%; three fixes from the per-band diagnostics made the
difference: OCR returns one printed line in pieces at slightly different
heights (rows are pieces that overlap vertically), stems and low notes
read as text just under the staff (nothing within 0.15 staff heights
counts), and chord names over the next staff or stanzas after the music
were taken as later verses (verses must be stacked within a row's height
of each other).

**The approach for scans (decided 2026-12-01):** the scan only has to get
the words into the editor's text box, one line per system. The player
deletes what isn't lyrics (chord names, credits, dynamics) and the
aligner the editor already uses lays out the rest. Extra text is easy to
see and delete; a missing word is not, so the work goes into keeping the
damage of one inside its system and pointing at where it is.

4.1 **Editor (done).** "Add lyrics…" / "Edit lyrics…" in the piece drawer
opens a screen per verse (`lib/screens/lyrics_editor_screen.dart`).
- The words are typed or pasted in ABC's `w:` convention: `-` between
  syllables, `_` holds a note, `*` leaves one unsung. A paste is split
  into syllables at once ("Split syllables" does it on demand) by
  `Syllabifier`, a heuristic with no bundled patterns, so the player sees
  and corrects every hyphen.
- Below, each bar's notes with the syllable each gets: tap a syllable and
  then a note, drag it, or nudge it ◀ ▶. The words after it follow; moved
  later, the gap opens just before it. Save writes that verse's `<lyric>`s
  only (`LyricXmlInjector.setVerse`); an empty box removes the verse.
- **Alignment** (`LyricAligner`, `musicxml_tools`): a monotone DP, one
  token to a note. Tied-into notes, rests and stacked notes are never
  slots. Starting a syllable on a note a slur carries on to costs; leaving
  a note unsung costs, less off the beat and for short notes. Notes after
  the text are free, so a verse typed in part lands at the start and plain
  words go one to a note. That is deliberate: taking a long text for the
  whole verse and spreading it misplaced a verse that ends before the
  tune. With the transcribers' `_` holds, the public-domain fixtures
  (Amazing Grace, Will the Circle) land exactly; without them, a melisma
  no slur marks has to be nudged (`test/lyrics_editor_align_test.dart`).
- Works on the source score, so a transposed view's edits need no mapping.

**Measured (9faa465)** with `integration_test/lyric_ocr_probe_test.dart`
on `dev-iphone-se`, counts only: TextReader over the whole page, lines
kept when they sit just under a staff, scored against the spike's keys as
syllables in order. Sourwood, Single Girl and Wagoner's Lad 100%, Barbara
Allen 94%, Gundagai 77%, Frog 58%; 0.6–1.3 s a page. Every page also
picks up extra text under a staff (5–54 syllables).

**Out of scope: treble/bass systems** (decided 2026-12-01). homr_flutter
reads every staff alone and joins them as one melody (no brace or
grand-staff detection), so a piano-vocal page's music is wrong before its
words. Lyrics scanning targets one staff per system; grand staff is OMR
future work (Later). The Ballgame page in the restricted checkout
(`omr_eval/lyrics/`) is the example to keep for then.

4.2 **Staff positions from homr_flutter (done, 0.6.0).** `recognise()` returns MusicXML
only; the staves it found (lines, crop regions) stay inside the
orchestrator. Return each staff's top and bottom (normalised to the page)
with the MusicXML, so OCR lines are matched to the staves homr actually
read, with no second staff search in the app. A package change: tag and
bump the pin (CLAUDE.md, "homr_flutter dependency").

4.3 **Lyric lines per system and verse (done, `lib/services/lyric_reader.dart`).** Read the bands between staves
with `TextReader` (by region, not the whole page). A line is lyrics when
a staff is the first thing above it, as in the spike; lines stacked close
under one system are verses 1, 2, …. A page counts as having lyrics only
when at least half its systems have a row of words
(`LyricOcrCleanup.looksSung`), so an instrumental scan opens no editor. Text with staff
lines through it is noteheads misread and is dropped. Plain stanzas
printed after the music are left out (later: offer them as extra verses).

4.4 **Clean up the OCR's habits (done, `LyricOcrCleanup`)** before the text reaches the box:
- spaced hyphens ("pea - nuts") joined into `pea-nuts`; today `LyricText`
  drops a lone `-`, splitting the word;
- a printed extender line becomes a `_` hold;
- the spike's repairs: a bullet read as a hyphen, a verse number ("1.")
  kept on the first syllable, look-alike glyphs.

4.5 **Line breaks are system breaks (done, `LyricAligner.alignBySystem`).** The scan fills the box with one
line of text per system. While the number of lines matches the piece's
systems, the aligner starts each line on its system's first note
(`LyricSlot.systemStart`), so a missing or extra word moves only its own
line (the spike: 96% per system against 56% as one stream). A soft rule:
once lines are joined or deleted and the counts differ, it falls back to
the plain layout. Typed lyrics are unaffected: they have no system map.

4.6 **Point at the gaps (done, `LyricAligner.shortfalls`; "Line 2 · 3 short" over the system's bars).** A line with fewer syllables than its system
has notes, beyond what its slurs and ties explain, is marked ("2 short")
in the editor, since OCR drops one-letter words ("I", "a") silently.
Later, if needed: the spike's "?" placeholders found from ink gaps.

4.7 **Wire it into the scan flow (built; checked on `dev-android`; photo and low-end timings owed).** After `scan()` in
`lib/screens/scan_screen.dart`, with the page crops in hand: read the
lyrics, write them as a suggestion, and open the editor on verse 1.
Built: every verse that fits is written into the score
(`ScannedLyrics.writeInto`), and the editor opens on verse 1 with the
text as read, so OCR's extra text is in the box to delete. An existing
verse reopens one line per system. No
lyrics found: the scan comes out as it does today. Then measure phone
photos (`lyrics_eval/print_for_photos.pdf` printed and photographed),
and the time on `dev-android-low` and PaperT. Parity: the same Dart path
on both platforms, checked on `dev-iphone-se` and `dev-android`.

**Copyright:** lyrics stay on the device. Tests use public-domain or
synthetic words, and evaluations print metrics only.

This also opens §1.1's "Lyrics" lead-in signal.

### Phase 5: Exercises, generated per instrument

**Status (2026-12-02): built.** Checked on `dev-iphone-se` and `dev-android`.

These are ordinary pieces built from a recipe (key, range, pattern), so
fingerings, tab, playback, loops and the tuner come free on every
instrument.

- **The generator** (`ExerciseGenerator`, `ExerciseRecipe`, `ExerciseRhythm`
  in `musicxml_tools`) writes the MusicXML. A scale or arpeggio starts on
  the lowest tonic whose octaves fit the instrument's WRITTEN range (and,
  for a wind, its chart), goes up and back down (a melodic minor comes
  down natural), and ends on a long tonic. "One note" is four bars of the
  rhythm on an open string, or on a natural for a wind. The score is in
  the instrument's clef and at sounding pitch, like every score, so the
  recorder's is chosen written and stored an octave up. Beams are written
  by the beat, because the generic beamer joins a whole 2/4 bar.
- **Scales and arpeggios:** major, and minor in three forms (natural by
  default; harmonic and melodic in the builder). The tonics run to six
  sharps and five flats, the major and minor lists matched as relatives,
  so switching mode keeps the signature.
- **Rhythms**, named by the words a child says while playing, one syllable
  to a note, so the words are the rhythm; the note values come second:
  - Twinkle rhythms: "Mis-sis-sip-pi hot dog", "Run po-ny, run po-ny",
    "Ap-ple, ap-ple", "Walk, walk" (the plain "One note each" too).
  - Fiddle rhythms, bowed strings only: "Shuf-fle a-long" (long,
    short-short) and "Chug-ga chug-ga" (train, off-beats accented).
  - Mandolin only: picking ("Down-up, down-up", sixteenths) and strums on
    one note ("Strum, strum-ming", the island strum).
- **Marks:** bowed strings change direction at every stroke (a slurred
  note continues one), shown for the first pattern, or the first two when
  a pattern has an odd number of strokes so that both starting directions
  show. The mandolin's pick is down on its grid (eighths, or sixteenths
  where the rhythm has them) and up between, on every note for picking and
  strums. Winds have no marks. The shuffle slurs two eighths of one pitch
  (one bow, two pulses); the score is marked as keeping its slurs, so
  "Ties or slurs?" (below) never asks about an exercise.
- **Lyrics:** a rhythm's words are its verse 1, a syllable on each note of
  every pattern (`Run` `po-` `ny`), the closing tonic silent; a plain
  scale has none.
- **Tempo and count-in:** a rhythm exercise is written at 55 bpm
  (`ExerciseGenerator.rhythmTempo`, a `<sound tempo>`), so 110% is the
  ~60 bpm that 60% of the usual 100 was; a plain scale keeps the default.
  An exercise counts exactly one bar, two beats in 2/4 (`countInPlan`'s
  `floor`), and its rendered score has one bar of woodblock before it
  (`RenderedScoreCache.exerciseIntroBars`), so there is no "Intro…"
  before the count. The drawer's readout says "(one bar)".
- **Where they live:** an Exercises tab (the phone's fourth segment, the
  sidebar's fourth view). All Pieces and its search leave exercises out;
  Recents and books show them. An exercise is recognised by its recipe,
  carried in the score as `<miscellaneous-field
  name="stringlings-exercise">` (read into `PieceMeta.exercise`), so it
  stays an exercise through a share or a dev-library sync.
- **Making one:** Add a piece ▸ Make an exercise, or New exercise on the
  tab (`lib/screens/exercise_builder_screen.dart`). An empty tab offers "Add
  a few to start" (`starterRecipes`: two one-octave scales in the
  instrument's easiest keys and, for strings, two rhythms on the
  second-highest open string) or "Make your own". "Change exercise…" in the
  piece's drawer reopens the builder on its recipe and rebuilds it (its
  notes and any edits are replaced). Exercises skip section detection.
- **Generator upgrades:** the recipe records the generator's version
  (`ExerciseRecipe.currentGenerator`, `gen` in the JSON; 2 since lyrics,
  slurs and the slow tempo). When the list loads, every exercise made by an
  older one is rebuilt from its recipe for the instrument it was made for
  (`upgradeExercises`), on every device; their edits are replaced. Bump
  `currentGenerator` whenever a recipe would come out differently.
- No copyright or catalog entry: they are generated on the device, never
  bundled.
- **Not in the dev library** (decided 2026-12-02): exercises are app
  content, not library content. The sync leaves out every key of a piece
  whose score carries the recipe (`exercise_ids`/`belongs_to` in
  `scripts/dev_library_sync.py` since §9; Dart and Python before), so each
  device keeps its own and none is deleted by a sync. A rebuild sets the piece's own stored title, not a
  library rename, which would travel.

**Ties or slurs? (2026-12-02).** `PieceRepository.repair` used to turn
every slur between two notes of one pitch into a tie
(`MusicXmlNormalizer.slursToTies`), silently, on every save and load. That
is right for a scan, which reads every tie as a slur, but wrong where the
slur is meant. Now nothing is changed on its own: when a piece opens with
such slurs (`slurTieCount`), the piece screen asks "Ties or slurs?"
(`lib/widgets/slur_tie_prompt.dart`): "Make them ties" converts them (a
held note drops its accidental), "Keep slurs" marks the score
(`keepSlurs`, a `stringlings-slurs-kept` miscellaneous field) so it isn't
asked again, and dismissing it asks again next launch. No bundled piece
has such slurs (`test/slur_tie_candidates_test.dart`). Pieces scanned
before this were already converted. A new scan now opens with the
question, and `android_scan_flow.sh --reference` may count its unanswered
slurs as differences.

### Phase 6: New views, an instrument and a look

6.1 **Fingering-over-rhythm view.** The annotation line (A1, E2H …,
verbatim) above a staff with no pitches, using slash or rhythm noteheads.
It is added as another view now and is meant to replace the lane view
eventually; decide that once it has been used.

6.2 **Piano as an instrument.** Right-hand melody only, with note names
under the notes. The keyboard follows the recorder's pattern: a panel
showing the current note, which lights the key to play, the way the hole
diagram shows the current fingering. Unlike the recorder's landscape side
panel, it probably belongs along the **bottom in portrait**, since a
keyboard is wide and short. Mock both placements in an artifact and choose
before building. It joins the picker with an `InstrumentProfile`, its own
sound (GM 0) and an alignment profile.

6.3 **Look: a third option, "Playful with handwritten".** It sits beside
the existing look choices and switches the score to Verovio's bundled
Petaluma font (SIL OFL), plus a friendly text font. Anything more
cartoonish comes later and gets mocked in an artifact first.
**Done (2026-12-02):** `AppSkin.handwritten`, the third tile in
Settings ▸ Appearance ("Handwritten", its name set in the score's text
font). The theme is Playful's; the score changes through
`scoreFontsProvider` → `ScoreFonts.handwritten`, which the staff view and
the title bar's preamble pass to `VerovioEngraver.engrave` (keyed in the
memory and disk caches and in the staff view's calibration, since
Petaluma's bars are wider):

- **Petaluma** for the music (`font`), with Verovio's `handwrittenFont`
  set: its time-signature digits are twice Leipzig's height, so without it
  a 4/4 or 3/4 overlapped into one glyph.
- **Rough lines** (`ScoreFonts.rough`, `VerovioEngraver.roughenLines`):
  staff and ledger lines 1.8× thicker and gently wavy (~4% of a space),
  stems and barlines 1.7×, round ends. Seeded by each line's coordinates,
  so an engrave is reproducible.
- **Comic Neue** for words (SIL OFL, `assets/engine/fonts/`), written into
  the SVG ahead of Times. Its lowercase is within 2% of Times' width,
  which Verovio spaces lyrics by; lyrics are not yet checked on a device.
- **A stringling for every open string** in the fingering row's underline
  style (`openStringStringlingsProvider`, `_FingeringLanePainter`): the
  "0" is drawn as the icon's peeker over its string's rule, and a rule
  always reaches 1.3 head-widths past its stringlings. A stringling is
  several digits wide, so it takes only the room its neighbours leave
  (`fitStringlingScales`): it shrinks to fit, down to 60%, and below that
  is drawn as a plain "0", so it never pushes a neighbour's number out.
  The chips style is unchanged.

The app's other score text (fingering digits, chord and name rows) stays
in the UI font; the volta "1."/"2." follow the text font. Print keeps the
standard look. Chosen from the "Cartoony score looks" canvas artifact
(option 2b); Petaluma Script, the first text font, was replaced.

### Phase 7: Scanning engine

7.1 **Quantize the ONNX models.** Evaluate fp16 and int8 dynamic
quantization of the SegNet encoder and decoder against homr_flutter's OMR
corpus: note accuracy, speed on `dev-android-low` and PaperT, and size.
Watch for the FP16 non-determinism already noted in
`homr_flutter/docs/pipeline_investigation.md`. Pair this with
`docs/omr-model-download-plan.md`, since smaller models change its
numbers. The work is in homr_flutter: tag it and bump the app.

### Later (parked)

- **Grand staff and piano-vocal scores** in homr_flutter: group braced
  staves into systems and read the vocal (upper) staff as the melody.
  Today each staff is read alone and appended, so a treble/bass page
  comes out as one part with the bass bars as extra melody. Lyrics
  scanning ignores such pages until then (Phase 4).

- **Read printed fingerings from scans.** Today homr mistakes them, for
  example a "2" read as a half-note head (CLAUDE.md, the Android scan
  notes).
- **Flash cards, fingering to notes:** effectively a bundled reference
  sheet with our own content. Not scheduled.
- **Replace the lane view** with 6.1.

---

### Verification (each phase)

- `bash scripts/test_all.sh`, plus `VPC_RESTRICTED_DIR=/nonexistent flutter
  test`. `release_content_test` and `repo_content_policy_test` must pass.
- On the live app: `dev_run.sh dev-iphone-se`, check the stamp, drive it
  with Marionette. Then the same on `dev-android`.
- Native phases (1, and the share extension): `bash scripts/parity_test.sh`
  on both.
- Phase 0.1: loop bar 1 on a piece with a talking intro (Merry Christmas)
  and check that the cursor and the sound start on bar 1.
- Phase 0.3: a headless Verovio measurement first, then an on-device
  engrave.
- After each commit, the CLAUDE.md smell check, including its method-name grep, whose list must
  show only the known exceptions.

---

## 9. Dev library sync: send only what changed, merge with git on the Mac (built 2026-12-08)

**Status: built, all four phases at once** (`scripts/dev_library_sync.py`,
`DevLibraryApplier`). Where it differs from the design below:

- Both-changed files are a whole-file conflict (device wins), never a git
  line merge: a line-merged MusicXML or JSON file can come out invalid. The
  merge is done in Python on the three trees, so the library's working tree
  only ever fast-forwards.
- No manual migration. The first sync splits `state.json` into `state/`
  (one commit), and a device's first sync in git rebuilds its base from the
  old `devLibrary.base` fingerprints (per path: the device's blob if it
  still matches, else the library's, else a placeholder that makes it a
  conflict), so it merges exactly as the old sync would have. The app drops
  the old prefs with its first changeset.
- Android devices are named by AVD or by an alias of the hardware serial
  (`PaperT`), not the adb serial, which over Wi-Fi is an mDNS name. The sync
  now launches the Android app afterwards, like an iPhone's.
- Files the last push staged are recognised at the next pull by their
  staged size and time (the app's move keeps them), so they are not copied
  back.
- Verified 2026-12-08 on Jamz (first sync via the old base; dry run after
  launch 5.6 s, 0 taken, 0 to send, 27 pushed files known without copying)
  and PaperT over Wi-Fi: the first sync took 2 min (no mirror yet, every
  folder copied whole, once); a sync with nothing new now takes 3.3 s,
  against about 2½ min before.


**Why.** Syncing PaperT over Wi-Fi on 2026-12-08 took about 2½ minutes to
carry 3 changed items. The pull streamed a tar of the whole app folder (about
2 min). The push sent the whole library, 340 MB, in 29 s. Only the iOS
device pull copies just what changed (`4168557`). And the sync carries its
own version control: a three-way merge per item, written twice (Python in
`pull_dev_library.sh`, Dart in `dev_library_io.dart`), whose fingerprints
must match byte for byte (`test/dev_library_test.dart`), plus a per-device
base in the `devLibrary.base` pref. `../violin_dev_library` is already a git
repo, so git can do that job.

**Not git on the device.** That would mean libgit2 in the app through FFI
(thin mobile support, and a dev-only flavor to keep it out of store builds).
It would also need a network path from the device to a git server on the
Mac, which `adb reverse` gives Android but a cabled iPhone lacks. And the
titles, media rows, alignments and library blob live in prefs, not files.
The slow part is the transfer, not the bookkeeping, so the device stays
plain and git runs on the Mac.

### 9.1 The design

- **Each device has a branch** in `../violin_dev_library`: `device/<name>`
  (`device/PaperT`, `device/dev-iphone-se`), holding exactly what that device
  held at its last sync. Its tip replaces `devLibrary.base`: it is the merge
  base, so the device keeps no sync state of its own.
- **Prefs-held items become files** in the library, one per item:
  `state/titles/<pieceId>`, `state/media/<pieceId>/<mediaId>.json`,
  `state/alignments/<key>`, `state/display/<name>.<pieceId>`,
  `state/pieceLibrary.json`. Then git merges every item per path, as it
  already would a score. One big `state.json` would merge line by line,
  which is fragile even sorted.
- **A sync, step by step** (the app stopped, as today):
  1. *List* the device's synced folders with size and modification time per
     file. iOS device: `devicectl device info files` (done). Android: one
     `run-as … find … -exec stat -c '%s %Y %n'`. Simulator: the disk.
  2. *Copy the changed files* into the per-device mirror
     (`~/Library/Caches/vpc_dev_library/<device>/`, as the iOS pull does
     now). Android: one tar of just the changed paths. Read the prefs file
     (small) and write its items out as the `state/` files above.
  3. *Commit the mirror* onto `device/<name>`, parent its previous tip.
     Exercises are filtered out here, in Python only.
  4. *Merge* `device/<name>` into `main`. A conflict is resolved for the
     device (today's rule), logged as `CONFLICT`, and the library's version
     stays in history. Binary media conflicts take `--theirs`.
  5. *Push the difference*: `git diff --name-status device/<name> main` is
     exactly what the device lacks. Only those files travel, with a small
     `changes.json` listing deletions and the prefs items to set or remove.
     They are staged in `Documents/dev_library/`, and the app moves them
     into place at launch (9.3).
  6. *Move `device/<name>` to `main`* once the push has landed. If the
     device has not yet applied `changes.json`, the next listing shows it,
     so the next sync still sees the right base.
- **The app's part shrinks** to applying `changes.json`: no merge, no
  fingerprints, no base, no manifest, no staged copy of the whole library.
  `DevLibraryIngester` goes down from about 550 lines to a changeset
  applier, and the Dart/Python parity test goes. Only Python decides what
  is an exercise.
- **Nothing changed means nothing sent.** With no change on either side,
  steps 2 to 5 do nothing; the sync costs one listing and one prefs read.

### 9.2 Phases

1. **Android pull copies only what changed.** It stands alone, uses the iOS
   pull's mirror and plan, and is the biggest single saving on PaperT.
2. **Branches, per-item state files and git merge on the Mac**, with the
   push still staging the whole library and the app still merging it. The
   library's layout changes, and the Python pull now reads and writes it.
   A one-time migration: sync each device to convergence the old way (dry
   run, `0 taken`), split `state.json` into `state/`, and start every
   `device/<name>` at `main`.
3. **Push the difference and apply `changes.json`.** The app's three-way merge, `devLibrary.base`, `manifest.json`
   and the fingerprint pair are removed.
4. **Docs**: README "Dev library", CLAUDE.md "Dev library", and the
   comments in the scripts.

### 9.3 Decisions

- **Decided 2026-12-08: stage only the difference** (the second option
  below). How the difference lands on the device; either way, only changed
  files travel.
  - *Mac writes into Documents* while the app is stopped. The device is
    up to date at once and no copy is kept twice. But the Mac edits the
    app's live folders, deletions included, so a sync bug can damage the
    app's own data. Files and prefs also land at different moments (the
    files now, the prefs at launch).
  - *Stage only the difference* (chosen): the changed files and
    `changes.json` go into `Documents/dev_library/`, and the app moves them
    into place at launch, prefs at the same moment, then empties the
    staging folder. The app stays the only writer of its own data, and a
    move within one disk costs nothing. Deletions are listed in
    `changes.json` for the app to do. Today's staging was slow only
    because it held the whole library.
- **Decided 2026-12-08:** the `device/*` branches are pushed to the private
  GitHub repo with the library, so another Mac can sync too.
- Keep today's conflict rule (device wins, library version in history)
  unless there is a reason to change it.

### 9.4 Traps already known, to keep

- A copy that failed must stop the sync, never read as "the user deleted
  it" (the current `copy_from` and `android_pull_docs` rule).
- A device with no prefs file but synced before has been wiped: stop
  (today's check, 2026-11-03).
- Never `devicectl copy to --remove-existing-content` (it emptied a whole
  container on iOS 27).
- `adb push` keeps the Mac's file times, so compare the device's listing
  with the one from its own last pull, never device time with Mac time.
- A file changed at the same size within the same second is missed by a
  size-and-time listing; `DEV_LIBRARY_FULL_PULL=1` stays as the way out.

### 9.5 Verification

- Script tests for listing → plan (changed, gone, new) and for the merge
  rules on a scratch repo: device change, library change, both (conflict),
  delete against edit.
- A Dart test that applies a `changes.json` to the prefs.
- End to end on two simulators: edit on one, sync, sync the other, check;
  then a dry run on each says `0 taken`.
- Timed on PaperT over Wi-Fi: nothing changed (target a few seconds), and
  one edited score (target well under 30 s, against about 2½ min today).

---

## 10. Recordings that don't match the score's length (decided 2026-12-09)

The trigger: a YouTube recording of the round *I Love The Mountains* plays
the 16-bar tune about six times (129 s), while the score plays it twice
(one `:|`). The aligner guesses its starting tempo from the score's length
against the recording's, so it came out about a third too slow, and the
alignment was useless. Two studies looked at it: trimming interfaces (five
options, mocked up), and repeat-aware alignment.

### 10.1 Building

Built on branch `repeats-and-trim` (2026-12-09):

- **A playing plan per recording** (`PlayingPlan` on `PieceMedia`): how many
  times the recording plays each repeat (1 skips it, 2 as written, more adds
  passes), plus a whole-piece count for scores with no repeat. The aligner
  and its tempo guess follow it. MusicXML's `<repeat times="N"/>` is read as
  the score's default. Changing the plan realigns.
- **A trimmer** in the style of the Photos trimmer: a bracket over a loudness
  strip, grab tabs below the strip and the time readout above it, so the
  finger covers nothing; dragging an edge seeks there and plays. It sets the
  content window.

Measured on I Love The Mountains (129 s, the tune about six times): trimmed
to its first two passes it aligns cleanly (32 bars at a steady 1.2 s each).
The whole recording with "repeat 6×" gets the tempo right but slips about
two lines in the thick middle of the round, where every line has the same
chords. Rounds stay on hold (§10.2).

Next (decided 2026-12-09; built headlessly on branch `alignment-screen`,
`PlayingPlan.practiceTimes` and `PracticeSeams`, with the simulator and
AirPlay checks below still to do):

- **One alignment screen.** The trimmer replaces the realign dialog: the
  bracket, then what the recording plays ("Bars 1–16: 1×"), then Realign.
  The tune icon opens it; the separate Trim icon goes.
- **Practice follows the score; a recording's pass is reused.** When the
  recording plays a repeat fewer times than the score, the screen adds:
  "The score plays these bars 2×. When practising: play this recording 2×,
  as the score does (preselected) / play it as recorded." It is set there
  only: no option in the tray, nothing else in playback changes for the
  user. The plan keeps two counts per repeat: what the recording holds
  (all the aligner uses) and what practice plays. When the recording plays
  more than the score, practice follows the recording.
- **How playback does it.** The cursor follows the practice order (for
  reuse, the score as written). Each bar of it maps to the recording's pass
  of that bar: the k-th time through to the recording's k-th pass, or its
  last if it has fewer. Where the map jumps back (at the `:|`), the player
  seeks, the same seam as a looping selection (AirPlay's fresh-item restart
  included). A short gap there is accepted; an upbeat before the `:|` may
  be clipped until note-level lead-ins (§1.3).
- **Reuse is offered only when every bar practice needs is in the
  recording.** A recording that plays a repeat with endings once holds only
  the last ending, so there is no first ending to replay; the screen says so.
  The same rule covers D.C. and D.S.
- **Checks:** mapping tests (one pass played twice; a skipped repeat in a
  piece with two; missing endings refused; 6 recorded against 2 written, no
  reuse); the seam on a fake clock; I Love The Mountains at 0–21.6 s,
  recorded 1×, practised 2×, on the iPhone SE simulator; then several loops
  round the seam over AirPlay on Jamz, since a stall shows only after a few
  passes.

### 10.2 Considered, on hold if needed

None of these is wanted until a real recording needs it.

- **Pass tiles (Option 3).** Find the length of one pass from the audio's
  self-similarity, show the recording as tiles for passes 1…N, and offer
  "use passes 1–2" (the score's length) in one tap.
- **A magnifier and slow scrubbing for the trimmer.** A loupe of about 8 s
  above the finger, and sliding down to scrub at ½ or ¼ speed, as the iOS
  scrubber does. It needs a looser seek in both native players, which today
  only seek to an exact time.
- **The other trimmer designs:** mark start and end while it plays (Option
  1); drag the score's bars along the recording and stretch them to its
  tempo (Option 4); a waveform scrolled under a fixed line at three zoom
  levels (Option 5).
- **Suggesting a pass count.** Warn when a recording's length doesn't fit
  the score's, and pre-fill the count from the audio's repeat period, checked
  by aligning nearby counts on coarser frames. Compare candidates by the full
  path cost: the average cost leaves out the step and skip penalties, so a
  degenerate path can win.
- **A skipped-repeat check.** After aligning, a pass through a repeated
  section at about twice or half the tempo around it suggests the recording
  skipped or added that repeat; ask before realigning with the count changed.
  Teacher recordings usually play the repeats as written, or skip one when
  hurried, so this would be the case to handle first.
- **Whether a D.C. or D.S. is taken**, per recording.
- **An aligner that jumps back at repeats (JumpDTW, Fremerey et al., ISMIR
  2010).** Only at marked section ends, or a tune whose lines share chords
  slips by a line. It barely helps a round, where overlapping voices make
  every line sound alike.
- **Rounds as rounds:** counting the voices as they enter, or following one
  voice through the others. Unlikely ever to be built.

Out of scope: sections played out of order, partial passes, and a change of
key between passes.

### 10.3 Ask what's different, and hand the hard ones to an agent (approved 2026-12-10)

Design: the "Align recording — repeat questions & agent hand-off" design
canvas (artifact, four phone screens, a question bank, the agent prompts).
Approved as designed. The trigger: Galopede on Jamz showed "Bars 2–9 2×"
under "What this recording plays", which read as a setting someone had made
when it was only the score's own count.

**Phase A: fold the repeats.** The alignment screen's bottom shows one
line, "Plays the repeats as the score does" (or what the recording plays
instead), then "Custom repeat structure…", which opens its own screen:
"What's different about this recording?", choices that can be combined,
each opening only its follow-up:

- It skips the repeats: every repeat 1×.
- It plays the whole tune more than once: the passes stepper.
- It plays one part more or fewer times: today's per-repeat steppers, and
  the practice choice when one is shortened.
- It starts or stops partway: start and stop bars, kept as a hint for now
  (aligning to part of the score is later work).
- It plays the parts in another order: free text, a hint.
- Something else: free text, a hint.

The choices and the text are `AlignmentHints` on `PieceMedia`, a fact a
person supplied, like the window and the plan.

**Phase B: ask an agent.** "Still not lining up? Ask an agent to align it…"
opens a sheet that asks the sound questions (who's playing, same key,
introduction, steady speed, a gap between passes, where it goes wrong) and
shares, through the share sheet: the MusicXML, the trimmed recording as
mono AAC, `timeline.csv` (bars in playing order), `app_alignment.csv` (the
app's bar times, when aligned) and the briefing
(`assets/engine/alignment_briefing.md`) as the message, also on the
clipboard. The video is never sent.

**Phase C: the agent's reply.** A `.stringlings-align.json` (format on the
canvas) opened in the app shows what the agent found and its sure and
guessed bars; Use it stores the trim, the plan (when the order fits one)
and the bar starts as the alignment's anchors. An order no plan can
describe is refused with a message for now.

**Built 2026-12-10** (A e0fb6f3, B ccc8706, C next), checked on the iPhone
SE simulator with Galopede's teacher demo: the export (a 54 s mono AAC of
449 KB, both tables), the share sheet, and a reply opened through
`simctl openurl` whose 33 bars became the stored anchors. The reply names
its recording by a `"for": "pieceId/mediaId"` line the briefing asks the
agent to copy; without it, a piece's title with one recording of its own
is enough. A JSON file is now taken by "Open in" on both platforms
(`public.json`, `application/json`). Not built from the design: playing or
comparing the reply before Use it (Use it, then Realign, is the way back).
Not yet tried: a real agent's reply, and the Android emulator.

**Later:** aligning to part of the score; any order of bars; the sound
answers as aligner inputs (melody weighting, a key search, a looser path
for free tempo).

---

## 11. Piece-screen settings: one ⋮ menu of sections (decided 2026-12-14)

Design: the "Piece menu settings organizer" design canvas (artifact), whose
"Your layout as text" panel is the agreed layout. The aim is fewer choices
in front of parents. Today the piece screen's settings are spread over the
⚙ end drawer (~35 items), the ⋮ bar menu, the app Settings screen, the
add-player sheet and the player tray.

**Shape.** The ⚙ drawer and `PieceBarMenuButton` give way to six sections.
On a portrait phone they are the rows of the ⋮ menu, and each opens its
items with a folded **Advanced** below them. On a tablet each section is an
icon-only app-bar button (names as tooltips) opening the same panel.

**Table-driven, so items move in code by one line.** One file (e.g.
`lib/ui/piece_menu/menu_layout.dart`) lists the sections in order (name,
icon) and, per section, two lists of item ids: up front and Advanced. A
registry maps each id to its widget and its visibility rule (view,
instrument features, media selected, piece kind), moved over unchanged from
the drawer. Moving an item between front and Advanced, or between sections,
is moving one id. A test fails on an id that is missing, listed twice or
has no widget. Two per-item rules live in the table too: "up front for
chord instruments" and "up front for exercises".

| Section (icon) | Up front | Advanced (folded) |
|---|---|---|
| Player (the player's avatar) | Who's playing; Instrument | Name; Colour (new: changeable after adding); Music written for violin (viola/cello); Copy to all players…; Add, rename or remove players |
| Layout (`Icons.zoom_in`) | Original page (scans); View; Fit / Custom / Like original scan; Small · Medium · Large; Lyrics verse | Chord symbols*; Flowing / Sections; Staff spacing; Two-string chops |
| Fingerings (the open-string stringling, as `_paintStringling` draws it in Playful) | Fingering detail; String colour; Note names; Prefer Open / Auto / 4th finger (violin family) or Fret positions (mandolin) | Which fingerings matter; Colour notes by string |
| Play & practice (`Icons.play_circle`) | Practice mode; Count-in | Count-in with a recording; Highlight lead; Fade on each loop pass; Keep fading after a peek; Highlight every note |
| Edit (`Icons.edit`) | Change exercise… (exercises only); Transpose…; Lyrics…; Rename… | Suggest chords…*; Sections (re-detect, delete all); Keywords…; Export as ABC…; Hide from list; Delete… |
| Share (`Icons.ios_share`) | Share piece and recordings…; Print or PDF… | Ask a chat app about it… |

\* Up front when `InstrumentFeatures.chords` (mandolin, fiddle, a future
ukulele). Violin, viola and recorder don't see them at all, as before
(decided 2026-12-14, below).

**Decisions behind it:**

- **String labels merge into String colour:** Chips · Underline · Letters ·
  Numbers only. Letters is today's colour-off with letters on every note;
  Numbers only is colour-off with String labels Never. `StringLabelStyle`
  was never saved (a plain `StateNotifier`), and String colour is saved per
  piece and per player, so the merge also fixes that.
- **Note names move from Layout to Fingerings:** like fingering detail and
  string colour, it shows only in the Annotated view.
- **Stays where it is:** speaker, audio sync calibration and Show on a TV
  stay in the player tray, on the right of the playing bar. Add audio or
  video and Record a demo stay in the tray's media picker. Tuner settings
  stay on the tuner's ⚙ (one tap).
- **Practice-mode fades** (Fade on each loop pass, Keep fading after a
  peek) move from the Settings screen to Play & practice ▸ Advanced. They
  are still per player.
- **Tempo is set in one place,** the playing bar's tempo menu: it already
  picks a preset and sets or releases the piece's performance tempo, and
  its "Change Slow and Medium…" opens a sheet with the Slow and Medium
  percentages and the performance tempo for a piece with nothing else to go
  by. Tempo presets and Performance tempo are not in the ⋮ menu.
- **The Settings screen keeps** appearance, the privacy note, thanks, and
  players and instruments too (a family sets those up before opening any
  piece).
- **Player colour** gets an editor (today it is set only in the add-player
  sheet).

**Checks:** iPhone SE simulator first (the ⋮ menu), then iPad (the icon
bar), then the dev-android emulator. Existing widget tests that open the
drawer by `ValueKey` will need their paths updated. Keep the keys.

**Not in scope:** the views themselves (§12), and a chromatic-tuner ⚙
(recorder has no reference-pitch setting; ask first).

**Built (2026-12-14),** on a branch for review: `lib/ui/piece_menu/`
(`menu_layout.dart` the table, `menu_items.dart` the registry,
`piece_menu.dart` the ⋮ menu and the tablet bar), checked on the SE, the
iPad and dev-android. The panel is Flutter's `MenuAnchor` with the section
as its one child (no cascading submenus). It was first the app's own
anchored overlay, because a `MenuAnchor` closes on any tap outside it,
including a tap on a dialog opened from inside it; once tempo and sections
stopped opening popups from inside a panel, every item that opens a dialog
or sheet closes the menu first (`PieceMenuContext.act`), and the standard
widget fits. A tap on the score closes the panel and still reaches the
score (it selects the bar tapped); a rotation closes it. What the app adds:
Back closes it first (a `PopScope`), an 8pt margin from the screen's right
edge, a height cap that keeps it on screen (it scrolls under a pinned
heading), and the panel's own scroll views kept off the menu's primary
scroll controller. Phones in
landscape get the ⋮ too (the icon bar is for tablets). Tempo presets and
Performance tempo left Play & practice ▸ Advanced for a sheet from the
tempo menu ("Change Slow and Medium…", `showTempoPresetsSheet`).

- **Chord symbols and Suggest chords for violin, viola and recorder** stay
  hidden, as today (owner's decision, 2026-12-14). Showing them would have
  needed more than a menu entry: those instruments
  strip `<harmony>` before engraving (`_stripHarmonyFor`), so the switch
  would have no row to paint into, and making it re-engrave would break the
  "a chord toggle never reflows" rule; and the per-piece default (on) would
  turn chords on for every violin piece that has them.

## 12. Fingering-first view: spike a one-line rhythm staff (proposed 2026-12-14; not pursued)

**Decided 2026-12-14, after the spike: not implementing it.** The owner saw
the rhythm line with and without fingering chips and found it no simpler
or less intimidating than the fingerings alone, so it doesn't earn a view.
The Fingering and Combined views stay as they are, and nothing below is
to be built. The proposal and the spike's findings are kept for the record.

**What the spike found** (headless, Verovio 6.2, the app's engrave options
at iPhone SE portrait / Medium; images in the private "Rhythm line spike"
artifact): beams, ties (across a break too), dots, rests, repeats and
pickups all render on a one-line staff. Verovio turns every stem down
(`<stem>up</stem>` per note flips them); grace notes collide with their main
note on the line; chords would too. Staff space is unchanged, so the chip
channel's sizes hold, but stems-down leaves less room between systems
(+2–3 `spacingSystem` units of reserve). The wind colour lane
(`_NoteLanePainter`) assumes five lines. Estimated build: 400–700 lines in
8–10 files, as a variant of the Annotated view.

**Why.** A fingering-only view is a good starting point for parents and
children put off by the staff, but today's Fingering view
(`lib/widgets/fingering_view.dart`) barely shows rhythm. Each note's slot
is whole 4, dotted half 3, half 2, everything shorter 1
(`NotationLayout.noteWidth`), so quarters, eighths and dotted quarters look
the same, and there are no beams, ties or flags. Combined
(`DisplayMode.combined`) is the same row with the Jianpu number above it,
so its rhythm is just as weak. Hiding the staff of the Annotated view
doesn't fix it: Verovio's spacing, measured headlessly 2026-12-14, gives
an eighth 1.0, a quarter 1.5, a dotted quarter 1.9, a half ~2.5 and a
whole ~3.4, and justification stretches each system differently. Longer
notes look longer, but they can't be counted.

**The idea.** A one-line rhythm staff: every note on a single line, as in
percussion music, keeping stems, beams, flags, dots, ties and rests, and
dropping pitch. The fingering chips go above it, as in the Annotated view.
It is the same engraved pipeline, so chips, string colours, practice mode,
bar selection and the playback highlight should come for free. It also
gives a progression: fingerings on the rhythm line, then the full staff
with fingerings, then fingerings faded to Off.

**The spike (headless first, no app changes):**

1. Rewrite a public-domain library piece's MusicXML for a one-line staff
   (`<staff-lines>1</staff-lines>`, a percussion clef, every note given one
   `display-step`/`display-octave`), and render it with
   `tool/verovio/verovio-toolkit-wasm.js` beside the normal staff. Check
   beams, ties, dots, rests, repeats and pickups.
2. Check whether the fingering channel's geometry holds. `staff_overlays.dart`
   and `staff_view_verovio.dart` place chips from the five-line staff (staff
   space, the register Verovio engraved), so a one-line staff may need its
   own channel height.
3. Report with images for both, and what the app change would take. Remember
   CLAUDE.md: confirm any layout conclusion on a real engrave before
   building.

**Then (decision):** if the rhythm line works, the views could fold to
**Staff** (fingering detail Off · Least · Fewer · All, Off being today's
Staff view), **Rhythm + fingerings** (the new line), **Jianpu**, and **Tab**
for fretted, chord-centric instruments. The custom Fingering and Combined
renderers would be retired. A saved choice of Fingering or Combined would
open on the new view, and a saved Staff would open with fingering detail
Off. Don't retire them before the owner has seen the spike.

**Jianpu and alignment, for that decision:** Jianpu follows playback,
recordings and their alignment included, through the same
`notifierForMeasure` as the other views. But its painter
(`jianpu_view.dart:372`) highlights only a bar's first note and notes
longer than a quarter, ignoring Highlight every note.

## 13. Website: no `www` (decided 2026-12-15)

The site is `https://stringlings.app` and nothing else: never use or promote
`www.stringlings.app` (site, stores, emails, printed material).

`www` today is a CNAME to `jameshowison.github.io` with no certificate of its
own (GitHub Pages certified only the apex, and removing and re-adding the
domain, or re-ticking Enforce HTTPS, didn't change that), so a browser shows a
certificate error there. Not worth fixing. If it ever matters, delete the
`www` DNS record so the name simply doesn't exist, rather than making `www`
work.

## 14. Android screenshots for Google Play and F-Droid (taken 2026-12-15)

The six-shot Android set is made: captured on the `shots-android` emulator,
framed at 1440×2880 (`frame_screenshots.py android`), committed for F-Droid
under `fastlane/metadata/android/en-US/images/phoneScreenshots/`. How it's
done: README, "Android store screenshots".

**Left:**
- **Play:** the Android set was committed to the listing on 2026-12-16
  (after granting the store-listing permission) and is in Play's review.
  Check it shows on the listing; `uv run scripts/push_play_images.py`
  should then print "already matches".
- **F-Droid:** done. Since 2026-12-16 the recipe on
  [fdroiddata!62549](https://gitlab.com/fdroid/fdroiddata/-/merge_requests/62549)
  builds `d4233f0`, which contains the screenshots (`9144a44`), so they
  come with the first listing. The MR waits on linsui (likely next asks:
  docs/fdroid.md, "What the reviewer is likely to ask next").
- **Website, once F-Droid accepts the app** (fdroiddata!62549 merged and
  the app live on f-droid.org): edit `site/index.html`'s Android section so
  F-Droid reads as a clear route of its own: free, no Google account, no
  tester sign-up. Link `https://f-droid.org/packages/app.stringlings.fdroid/`
  (the F-Droid build's own id, not Play's `app.stringlings`).
  Keep the Play testing route and its 12-testers favour beside it while
  that test runs.
- **Title OCR on Android** didn't read "Song of the Wind" from the photo
  the iOS scan named its piece from (`song_of_the_wind_…` on `shots-iphone`; both the picker route and `scanFiles` on the
  full photo, 2026-12-15); the shot's piece was renamed by hand. Worth a
  look with `integration_test/title_recognition_test.dart` on the emulator.

**Optional, later:** tablet sets for Play's 7" and 10" slots (PaperT or a
tablet AVD); a 1024×500 feature graphic for Play and F-Droid
(`fastlane/.../images/featureGraphic.png`).


## 15. Towards full availability (2026-12-16)

Where each store stands, and how we get people onto the app without
asking teachers and young families to do any testing chores.

**Principle: teachers and families install from the public store, never
through a test.** TestFlight and Play's closed test each take an extra app
or a group, an opt-in and (on Play) a code, which is too much for busy,
non-technical users. Evidence: three TestFlight invites sent on 2026-11-16
were still unopened a month later. Testing tracks are for people who want to
report back, invited when there's a fix for them to try. The iOS side of
this is in `docs/app-store-listing.md`, "Who gets TestFlight".

**iOS.** Version 1.2.1 (build 11) was approved and released on the App
Store on 2026-12-17, tagged `v1.2.1`. Still to do: check a real App Store
install shows only the string instruments. Next version: put the photo-of-
the-music screenshot first (`docs/app-store-listing.md`, "Screenshots"). It's free until
2027-01-10, and an App Store download before then keeps it free; a
TestFlight install doesn't count. So tell teachers about it once it's on
the App Store, not before.

**Android: Play.** A personal account has to run a closed test with **12+
testers opted in at once, continuously for 14 days**, then apply for
production access (a questionnaire about how testers engaged and what
changed; up to ~a week), then the production release goes through review
(docs/google-play.md, "Getting to production"). The closed release 1.2.1+10
is live (approved by 2026-12-16).
- **Who the 12 are:** friends, colleagues and family with Android phones,
  doing a favour, never teachers. Opting in is what counts; they don't
  have to install or pay. Recruit 14–15 so one dropping out doesn't reset
  the clock.
- **Testers come by email, not a Google Group** (decided 2026-12-16).
  Tested on the `play-android` emulator, the group's "Ask to join" page
  opens on a "You don't have permission to access this content" error,
  and a sent request is shown only by the button turning into "Cancel join
  request", so it reads as broken. Instead, people email
  support@stringlings.app; their Play account's address goes on an email
  list in Play Console ▸ Closed testing ▸ Testers, and the reply carries
  the opt-in link and a code. A track takes email lists *or* Google
  Groups, never both, so the switch took the `stringlings-testers` group
  off the track; anyone in it had to be copied onto the email list first.
- **Codes only for people who'll actually use it:** a few real users
  give honest answers for the production questionnaire. Promo codes:
  "Closed test: code check" (2) and "Closed test: testers batch 1" (20),
  paid-app, single-use, valid 2026-12-16 20:00 to 2027-03-31; the CSVs
  are downloaded from Play Console ▸ Promo codes, never committed. Quota:
  500 a quarter.
- **Sending them:** a single message to a closed list of friends with all
  the codes numbered is fine ("if one says already redeemed, take
  another"; ask people to reply with the number they used). Forwarding
  costs at most a free $1.99 app. Who redeemed which code isn't needed;
  Play Console's tester stats show opt-ins and installs.
- **Promo codes do redeem for a closed-track app** (tested 2026-12-16 on
  the `play-android` emulator, personal account, a "code check" code via
  `https://play.google.com/redeem?code=…`): the sheet showed Free with
  $1.99 struck through. The first Install failed straight away ("Can't
  download", Play's log: `Delivery received non-OK response 2`, status
  1010), presumably the new ownership not yet reached Play's download
  servers; a retry a minute later downloaded and installed 1.2.1 (11),
  which opened to the library. Tell testers: if it says it can't
  download, wait a minute and tap Install again. The code CSVs live in the
  restricted checkout, `play_promo_codes/`.
- **PaperT** keeps the sideloaded profile build: Play's copy is signed by
  Play App Signing and can't install over it, and the dev-library sync
  needs a debuggable build. A code redeems against the Google account, so
  it can be tested there without installing Play's copy.
- **Timing:** about 14 days of testing plus up to a week of review after
  the 12th tester opts in, so early January at the soonest.

**Android: F-Droid.** No tester rule; waiting on review of
fdroiddata!62549 (§14). It's free, but installing the F-Droid store is
its own chore, so point only the more technical parents there.

## 16. Open bugs (2026-12-16)

- **First alignment after a cold start can fail: "Call init() before
  generate()".** Seen on `dev-iphone-se` (debug), picking a recording in
  the tray a few seconds after launch: `MediaPlaybackService: alignment
  failed for …` with `MidiGenerator.generate`'s `_initialized` assertion.
  Realign on the Align recording screen then worked. Likely cause: the
  `load()` path reaches `_runAlignment` (`media_playback_service.dart`,
  ~line 568) without `await generator.init()`, which
  `recomputeAlignment` does; it gets away with it once something else has
  initialised the generator. In a release build the assertion is gone, so
  check what `generate` does there uninitialised (a wrong alignment rather
  than a failure would be worse). Fix: `await generator.init()` before
  `_runAlignment` in `load()`, with a test that loads a medium on a fresh
  service.
