## Flutter iOS Simulator Dev Server Pattern

Do not use flutter-all:flutter-device-orchestrator to launch the app; it doesn't know the fifo pattern.

Treat `flutter run` as a persistent dev server for the session, not a one-shot command.

Simulators are referred to by name, never by UDID: **`dev-iphone-se`** (iPhone SE 3rd gen, 375×667, the user's own phone) is the primary compact target — check phone layouts there first; **`dev-iphone`** (iPhone 17) is the larger phone, **`dev-ipad`** (iPad Pro 11-inch M5) the tablet. Both `simctl` and `flutter -d` resolve these names. See the README "Simulator names" section. If a name doesn't resolve, the simulator hasn't been renamed on this machine — check `xcrun simctl list devices` rather than guessing a UDID.

**Start once:**
```bash
bash scripts/dev_run.sh dev-iphone-se   # kills the previous run on its pipe, boots the
                                     # device, syncs the dev library (--no-sync skips),
                                     # stamps the build, opens the control pipe
```

By hand, if you want to see the parts — note the **detached** pipe holder.
`exec 3>/tmp/flutter_ctl` holds the write end open only as long as the shell that ran
it, and each Bash tool call is a fresh shell, so a script or tool call that returns
takes the fifo's only writer with it:
```bash
rm -f /tmp/flutter_ctl && mkfifo /tmp/flutter_ctl
nohup sleep 86400 > /tmp/flutter_ctl 2>/dev/null &   # holds the write end open
nohup bash -c 'flutter run -d dev-iphone < /tmp/flutter_ctl > flutter_run.log 2>&1' \
  >/dev/null 2>&1 &
```

**After code edits:**
```bash
echo "r" > /tmp/flutter_ctl   # hot reload (preserves widget state)
echo "R" > /tmp/flutter_ctl   # hot restart (resets all state)
```

**Read output:**
```bash
tail -n 50 flutter_run.log | grep -v "◢\|◤\|════"
```

**Full restart only when necessary:** changes to `main()`, `pubspec.yaml`, a new file under `assets/`, or an asset that **native code** reads (below). Relaunch with `bash scripts/dev_run.sh <sim>`, which kills only this session's run and recreates its fifo — never `pkill -f flutter_tools.snapshot`, which kills every session's run.

> **Which asset edits need a full restart:** a hot restart re-syncs assets that Dart reads through `rootBundle` — measured 2026-11-17: an edit to `assets/engine/licenses/abcjs.txt` showed on the licence page after `R`, with no relaunch. It does NOT rebuild or reinstall the native `.app`, so anything native code reads from the bundle keeps the old copy, such as a file a plugin opens by path (the OMR models). Adding a new asset file is untested; relaunch for that.

**Before a full restart, regenerate build info** — `scripts/dev_run.sh` does this for
you, so a full relaunch is just:
```bash
bash scripts/dev_run.sh dev-iphone-se   # stamps, kills the old run, relaunches
```

The running git hash + timestamp is shown in the AppBar (debug builds only), so you can confirm which build is live without committing.

**Verify the build is live — do not trust the reload output.**

When a change appears to have no effect, suspect the build before the code.
`Reloaded 0 libraries`, or a sub-second `Restarted application` after an edit you can't
see on screen, means the tool did not compile your change. A `flutter run` inherited
from an earlier session can stop noticing file changes for the rest of its life — and
then every "verification" you do is against old code. This has cost a session ~40
minutes and produced two false bug reports.

The stamp is the only proof, and it only moves when you regenerate it, so re-stamp
before **every** reload or restart:
```bash
bash scripts/gen_build_info.sh   # prints e.g. "build_info.dart: 1271eba* 11:06:21"
echo "R" > /tmp/flutter_ctl
tail -n 5 flutter_run.log        # want "Restarted application"
```

Then read the stamp back off the device. `kBuildRef` renders as a plain `Text` in the
AppBar of the piece list and the piece detail screen (debug only; on a portrait phone
the piece screen runs it on after the title, inside the `piece_title` text), so
Marionette can read it without a screenshot:
```
mcp__marionette__get_interactive_elements   # look for Text: "1271eba* 11:06:21"
```

Stamp on screen ≠ stamp just printed → the build is stale. Nothing but a cold relaunch
reliably clears it (`bash scripts/dev_run.sh dev-ipad`). And since `build_info.dart`
changes on every stamp, `Reloaded 0 libraries` *right after stamping* is proof on its
own that the watcher is dead.

**Never spawn a new `flutter run` without killing the existing one first.**

**The device can lie too, not just the build.**

The simulator can desync from the app: **Device ▸ Orientation** showed Landscape Left
ticked while the app went on laying itself out at portrait dimensions, and further
menu clicks (and `Rotate Left`, and the Cmd-arrow keystrokes) all reported success
and did nothing.

Screenshot dimensions cannot tell you the app's orientation — `simctl io screenshot`
always captures in the device's **native** frame, so a landscape app comes out
portrait-shaped and rotated. Ask the app instead: `constraints.maxWidth`, or the `w=`
field of the `[auto]` debug line (`VerovioEngraver.debugLogging`). Measured: `w=358`
portrait and `w=706` landscape on `dev-iphone`, `w=790` portrait on `dev-ipad`.
When the menu and the app disagree, only a device reboot clears it:
```bash
xcrun simctl shutdown dev-iphone && xcrun simctl boot dev-iphone
```

**Worktrees: two traps.** They branch from `origin/main`, *not* your current HEAD, so
work based on an unmerged branch must `git checkout -b <name> <sha>` first and check
`git log --oneline -1` before touching anything. And a worktree has no
`pubspec_overrides.yaml` (it's gitignored), so it builds `homr_flutter` from the
pinned git tag, not from `../homr_flutter`; nor does it have the models, so run
`bash scripts/fetch_omr_models.sh` there before anything that scans. It also
lacks two more gitignored files: `lib/build_info.dart` (run
`bash scripts/gen_build_info.sh`, or nothing compiles) and the soundfont
`assets/engine/soundfonts/generaluser_gs.sf2` (`bash scripts/fetch_soundfont.sh`, or copy it from the main checkout,
or opening a piece throws "Unable to load asset" and the rendered-score tests
fail).

## Parallel Claude sessions

One worktree per session: `claude --worktree`, or `git worktree add ../vpc-<topic>
-b <topic>` (mind the two worktree traps above; plain `git worktree add -b`
branches from your current HEAD, so there only the overrides/models trap applies). Never two sessions editing the
main checkout: their diffs mix and a `git add -A` commits the other's half-done
work. A `SessionStart` hook (`.claude/hooks/parallel_session_check.sh`) warns when
another session is already in this checkout. If you get that warning, stop before
your first edit and offer a worktree.

The simulators, pipes and devices are shared, so each session running the app needs
**its own simulator and its own pipe**:
```bash
bash scripts/dev_run.sh dev-iphone-se                              # session A
FLUTTER_FIFO=/tmp/flutter_ctl_ipad bash scripts/dev_run.sh dev-ipad # session B
echo r > /tmp/flutter_ctl_ipad                                     # B reloads its own
```
`dev_run.sh` kills only the run and pipe holder on its own `FLUTTER_FIFO`, and
refuses if another run already holds the device (`--takeover` overrides). The log
is per-worktree (`flutter_run.log` is relative), and Marionette connects per VM
Service URL, so both are fine.

**`/clear` and exit clean up after the session.** `dev_run.sh` records each
launch against `$CLAUDE_CODE_SESSION_ID` in `/tmp/vpc_sim_claims/<id>.tsv`; a
`SessionEnd` hook (`.claude/hooks/session_end_sims.sh`) then runs
`scripts/dev_stop.sh`, which kills that session's `flutter run` and pipe holder
and shuts down any simulator its launches booted. A simulator is left up if it was
already booted before the session launched on it, if another live session claims
it, or if some other `flutter run` is on it. Log: `/tmp/vpc_sim_claims/stop.log`.
`bash scripts/dev_stop.sh --list` shows every claim; with no flags it stops
this session's runs by hand. Android emulators are tracked the same way when
booted with `scripts/emu_boot.sh` or run with `scripts/dev_run_android.sh`
(device `android:<avd>`, killed with `adb emu kill`); an emulator booted by
hand with `emulator -avd` is not. Still global, and still one session at a time:
`device_install.sh` and `sim_add_media.sh` (both kill every `flutter run`),
dev-library sync of a device the other session is on, and
`pkill -f flutter_tools.snapshot` by hand.

## Android emulator

Two AVDs, named like the simulators, both Pixel 8a profiles (1080×2400, 4 cores):
**`dev-android`** (8 GB, a 2024 mid-range phone) and **`dev-android-low`** (4 GB,
the budget floor — check scanning here). Don't trust a smaller or single-core AVD:
on 2 GB / 1 core an OMR scan swapped and sat on "Detecting staves…" forever with
the CPU idle, which looks exactly like an app hang. A scan peaks at ~1.7 GB PSS.

```bash
SERIAL=$(bash scripts/emu_boot.sh dev-android | tail -1)   # boots if needed, waits, mutes
```
Boot through `emu_boot.sh`, never a bare `emulator -avd … &`: it records the
boot against the session, so session end kills an emulator the session
started (an idle one still costs a core or two of host CPU, and two left over
from earlier sessions once made the Mac crawl, 2026-12-16). The serial is
emulator-5554 or -5556 by boot order, so read it, don't assume.
`avdmanager` needs Studio's JDK: `export JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"`.

**Dev server:** `bash scripts/dev_run_android.sh dev-android` (an AVD name, or
a physical device's adb serial): the same fifo pattern on its **own** pipe and
log, so it can't collide with an iOS run — `/tmp/flutter_ctl_android`,
`flutter_run_android.log` (`FLUTTER_FIFO`/`FLUTTER_LOG` for a second one). It
boots the emulator through `emu_boot.sh`, kills only the run on its own pipe,
refuses a device another run holds (`--takeover`), and passes `--` flags to
flutter run. It never syncs the dev library (two-way; run
`sync_dev_library.sh` yourself). Quit with `echo q > /tmp/flutter_ctl_android`,
or `bash scripts/dev_stop.sh`; never `pkill -f "sleep 86400"`, which also
kills other sessions' iOS pipe holders.

**Unlike iOS, an agent CAN drive native UI here** — the photo picker, the file
browser, uCrop. `uiautomator` dumps native views *and* Flutter's semantics nodes
with pixel bounds, and `adb shell input` taps them. `scripts/android_ui.sh` wraps
it as tap-by-label (`ui_tap "Choose from Photos"`, `ui_wait "Crop"`); set
`SERIAL` first. That makes the whole scan flow agent-testable on the emulator,
camera included: the Play Services scanner runs against the emulator's virtual
camera scene (the app refuses the camera only on the iOS Simulator). Photos for the picker:
`adb push x.png /sdcard/Pictures/` then broadcast `MEDIA_SCANNER_SCAN_FILE`.
The picker sorts by file time, and `adb push` keeps the Mac's mtime, so `touch`
the file on the device to make it the newest.

**The photo-library scan flow is one command**, on the emulator or PaperT:
`bash scripts/android_scan_flow.sh <serial|avd> <photo> --title T --measures N --fifths N`.
It goes Add a piece ▸ Scan ▸ Choose from Photos ▸ picker ▸ uCrop (full frame) ▸
recognition, prints each stage's time and the peak PSS, then reads the saved
score back through run-as and checks it. It deletes the test photo afterwards,
but the scanned piece stays in the library, so delete it before a dev-library
sync. `--reference <musicxml>` compares the result with a corrected copy (the
dev library's `scanned_pieces/<id>.musicxml`) bar by bar and voice by voice
(`scripts/compare_musicxml.py`), and reports the differences without failing.
Measured 2026-11-30 with a dev-library original of Go Tell Aunt Rhody, profile
build. **The first scan after an install is slow** (presumably the models being
copied out of the APK): dev-android took 166 s cold, then 26 s warm (staves 9 s,
notes 13 s). PaperT took 51 s cold (staves 12 s, notes 33 s, peak PSS 1.6 GB);
its warm time is unmeasured. Both read the title, 12 bars and three sharps,
and 11 of 12 bars match the reference. Bar 1 is wrong differently by
hardware: the fingering "2" above the first note was read as a half-note head.
The emulator, like the original iPhone scan, stretched that C#5 to a half note,
while PaperT added a B5 half in voice 2 at the same moment. So gate on bars,
key and title, never on exact notes. In scripts, launch with
`am start -n`: `monkey`'s launcher intent once did nothing on the emulator.

Two uCrop traps: the frame resizes **only by its corners**. They used to sit
inside the system back-gesture strip at the screen edge; since 2026-12-15 the
app insets the frame by 56dp (`ucrop_padding_crop_frame`,
`android/app/src/main/res/values/ucrop.xml`), but a drag that starts near the
edge can still fire Back, so drag purely vertically. And wait ~2s after the crop screen appears,
or the drag lands before the image loads and is silently lost.

**Store screenshots** for Play and F-Droid are taken on a third AVD,
**`shots-android`** (Pixel 8a, 8 GB, never synced with the dev library),
on its own pipe `/tmp/flutter_ctl_android_shots` and log
`flutter_run_android_shots.log`; procedure in the README, "Android store
screenshots". `scripts/emu_add_media.sh` attaches a recording to a piece
over `run-as` (the counterpart of `sim_add_media.sh`).

**Installing from Google Play** is tested on a fourth AVD, **`play-android`**
(Pixel 8a, 8 GB, created 2026-12-16). All four AVDs use the same
`google_apis_playstore` image, but only this one has `PlayStore.enabled=yes`
in its `config.ini`, so only this one has a working Play Store. Sign in with a
tester's Google account, by hand. Never sync it with the dev library or
`flutter run` on it, because a sideloaded debug build would replace the
Play-installed app. Boot it with `emu_boot.sh play-android`.

**Muting:** `cmd media_session volume --set 0` silently does nothing right after
boot. Use `adb shell cmd audio set-volume 3 0` and read it back with
`cmd media_session volume --stream 3 --get`.

**Integration tests on the emulator** can't read the host's disk, and `flutter test`
reinstalls the app (wiping its own dirs) and by default **uninstalls it afterwards**,
by an app id worked out before building: with a flavor whose APK didn't exist
yet, that was the base id, and it uninstalled Stringlings from PaperT, library
and all (2026-11-30). Pass `--no-uninstall` (`scripts/parity_test.sh` does).
Push corpora to `/data/local/tmp/…`,
`chmod -R a+rX` it, and pass that path (see `integration_test/title_recognition_test.dart`).

**What's native on Android** (`android/app/src/main/kotlin/…`, registered by hand
in `MainActivity.kt`): `MediaToolsPlugin` (video shrink, AAC encode), `ContentResolverPlugin`
(content:// scans), `IncomingSharePlugin` (a
file opened in or shared to the app: `.stringlings`, MusicXML, a PDF or photo to scan;
on iOS the Photos share sheet goes through `ios/ShareExtension` and an App Group), `BundledAssetPlugin` (a bundled asset as a
real file path, copied out of the APK), `AudioRoutePlugin` (the media output,
with iOS's port-type names, and the system output switcher) and
`AudioCalibrationPlugin` (the calibration's mic envelope, 2026-11-30),
`SecondScreenPlugin` (a Miracast/HDMI TV) and `VideoTransportPlugin` (one
ExoPlayer for a recording's sound and picture, as iOS's AVPlayer, 2026-11-30).
The decoder (MediaCodec) is the `packages/audio_decoder` plugin, registered by
Flutter's generated registrant. AirPlay itself can't exist on Android. **Parity** is tested by
`bash scripts/parity_test.sh <device>`, which runs
`integration_test/platform_parity_test.dart`; status and limits are in
`docs/android-parity.md`.
Scan titles are read in Dart on both platforms (homr_flutter's `TextReader`,
PaddleOCR on ONNX Runtime; `docs/title_ocr.md`); ML Kit text recognition was
removed as closed code. The document scanner (`flutter_doc_scanner`) is still
ML Kit via Play Services, and it still tries to send usage logs to
`firebaselogging.googleapis.com` (no images); there's no official opt-out.

`flutter doctor`'s "Android license status unknown" is stale: the new Android CLI
has no license step, and Gradle accepts what a build needs.

## Libraries and the pub workspace

The root `pubspec.yaml` is a pub workspace: the app plus its libraries under
`packages/` (`resolution: workspace`), with one `pubspec.lock`. The code is
being moved into libraries step by step, per `docs/libraries-migration.md`
(technique, checklist, progress) and `docs/family/libraries.md` (what goes
where). `flutter test` runs only the app's `test/`, so use
`bash scripts/test_all.sh` to run the libraries' tests too. The migration is
done (2026-11-22); follow-ups are in `docs/plan.md` §7.

**Build flavors.** `stringlings` is the default and the app that ships, with
every instrument (violin, viola, mandolin, recorder). The `mandolin`
(Mandolings) and `windlings` (Windlings) flavors are single-instrument apps
with their own bundle ids, kept so the family can be split later
(`instrumentsOffered` in `lib/services/instrument_setting.dart`;
`docs/family/mandolin-app.md`). A plain `flutter run`/`build` is
Stringlings. A new flavor's first device build needs
`xcodebuild -allowProvisioningUpdates -allowProvisioningDeviceRegistration`.

## homr_flutter dependency

The OMR package is a git dependency pinned to a release tag (`ref:` in
`pubspec.yaml`). **By default the main checkout builds what's pinned**: the local
override is parked as `pubspec_overrides.yaml.off` (gitignored). That is the
state for TestFlight builds, so leave it there unless you are actively editing
homr_flutter.

To work on both repos at once, `mv pubspec_overrides.yaml.off
pubspec_overrides.yaml && flutter pub get`. It points at
`../homr_flutter/packages/homr_flutter`, so edits there take effect at once,
and **what you build is not what's pinned** until you tag and bump. When done,
tag and bump, move it back to `.off`, and `flutter pub get` again.

While the override is active, `pubspec.lock` shows as modified (it records the
path instead of the tag). **Never commit `pubspec.lock` in that state**; a fresh
clone would then look for `../homr_flutter`. Commit lock changes only with the
override moved aside and `flutter pub get` re-run, as in the tag bump. The models
live in this app (`assets/engine/omr_models/`, gitignored, `scripts/fetch_omr_models.sh`),
never in the package. README "OMR" has the release procedure.

## Marionette MCP — Live UI Inspection

Marionette lets agents drive the running app on a simulator or emulator
(screenshots, taps, text input, scroll, debug extensions). **Load the
`marionette` skill** before using it: a shim that reads LeanCode's upstream
skill out of the pinned `marionette_flutter` package, then this project's
overrides (connecting through `dev_run.sh`, logs from `flutter_run.log`,
burst capture of short-lived UI, coordinates, troubleshooting). Upstream is
never vendored; re-sync steps are in the shim.

**Setup:** `marionette_flutter` (pubspec) and the global `marionette_mcp`
(`~/.pub-cache/bin/marionette_mcp`, registered in `.claude.json` as
`marionette`) must be the same version, now 0.7.0. The binding is initialised in
`lib/main.dart` via `MarionetteBinding.ensureInitialized()` (debug mode only).

**Marionette cannot touch native iOS UI.** Its taps go into the Flutter engine,
so anything the system draws — the document picker, the photo picker, a
permission alert — is invisible to `get_interactive_elements` and untappable.
Screenshots show it (they capture the framebuffer), which makes it easy to
think you can drive it. You can't. Either find a CLI route (below), or hand
that one tap to the user. The `flutter-ios-native-verification` skill maps
the other routes (simctl pre-set state, XCUITest, debug extensions, traces).

## Scan testing and UI testing

Keep them apart.

**Scan testing is headless.** That covers recognition, titles, chords and
lyrics. Never drive the picker and cropper to test a scan, and never hand
those taps to the user: they are native UI (above), and an untouched crop
is just the whole page. In the dev run, call the debug extension `scanFiles`:
```
mcp__marionette__call_custom_extension(extension: "scanFiles",
    args: {"paths": "/abs/a.pdf,/abs/b.png"})   # host paths; a simulator reads the Mac's disk
```
It runs `OmrService.recognise` (the scan's own pipeline after the crop),
saves each file as a scan does (`saveScan`), logs a `[scan-files]` line per
piece (bars, and every chord as `bar:chord@note`), and opens the last piece
on screen. Clean up with the extension `deletePieces` (`ids`, comma-separated,
from those log lines), the app's own full delete. For a batch that should leave the library alone, use
`integration_test/chord_scan_test.dart` (`CHORD_PAGES_DIR`). Scan pages
that can't be public live in the restricted checkout (`omr_eval/chords/`).

**UI tests start from a known position.** In an XCUITest, call
`startFresh(app)` (`ios/RunnerUITests/KnownStart.swift`), never a bare
`app.launch()`. It cancels any system dialog left on screen (an "Open in
…?" prompt, a permission alert), then relaunches the app. In a Marionette
session, call the extension `resetUi` first. It closes every dialog, sheet
and screen back to the piece list. It can't reach system alerts.

## Getting a media file onto the simulator

The in-app "Add audio or video…" route opens the **system document picker**, so
per the note above no agent can complete it. Use the script instead — it does
the same two things the importer does (copy the file into the medium's folder,
write the `PieceMedia` row), so the app's real load path runs unmodified:

```bash
bash scripts/sim_add_media.sh dev-iphone happy_farmer path/to/track.mp3 "Happy Farmer (mp3)"
bash scripts/dev_run.sh dev-iphone        # then pick it in the tray's media picker
```

This is how the native decoder was verified: a 320 kbps stereo mp3 decoded and
aligned to 42 anchors spanning 6.87–66.57s of a 71.4s file. **Check the anchor
span, not just the absence of a crash** — a wrong sample rate scales every
anchor and otherwise looks like success.

**Three traps the script encodes.** They cost real time to find:

1. **`defaults write <bundle>` does NOT reach the app.** On the simulator that
   writes to the *device's* shared preferences domain, while an iOS app reads
   NSUserDefaults from its own data container's
   `Library/Preferences/<bundle>.plist`. Edit that plist directly (via
   `plistlib` — the keys contain dots, which `plutil` reads as keypath
   separators). `shared_preferences` prefixes every key with `flutter.`.
2. **A `flutter run` reinstall RELOCATES the data container** — three different
   UUIDs in one session. `Documents/` and the prefs plist are carried across
   (hardlinked), so writing before a relaunch is safe, but never cache the
   container path across a launch. Always re-run
   `xcrun simctl get_app_container dev-iphone <bundle> data`.
3. **Stop the app before editing the plist.** A running app holds NSUserDefaults
   in memory and flushes over anything written underneath it on exit.

For the **Files app** route instead (so the picker's Browse ▸ On My iPhone can
see it), copy into the simulator's own local storage:
`.../Devices/<udid>/data/Containers/Shared/AppGroup/<group>/File Provider Storage/`,
where `<group>` is the container whose
`.com.apple.mobile_container_manager.metadata.plist` has
`MCMMetadataIdentifier = group.com.apple.FileProvider.LocalStorage`.
`xcrun simctl addmedia` is no help here — it only takes photos and videos, into
the Photos library, not Files.

## Sharing a piece (.stringlings)

AirDrop can't be driven on a simulator, but the import path can:
`xcrun simctl openurl <sim> "file:///abs/path/x.stringlings"`, then look for the
`[share] imported …` line in `flutter_run.log`. **But iOS gives the file to
whichever installed flavor claims the type**: with Windlings also on the
simulator it went there, and a debug build without `flutter run` sat on its
splash screen. Use the debug extension `openFiles` instead
(`call_custom_extension(extension: "openFiles", args: {"paths": "/abs/x.musicxml"})`),
which feeds host paths into the same handler; it never deletes them. A
MusicXML file the app sent to a chat app carries the piece id
(`PieceIdTag`), so opening an edited copy asks Update / Add as new. The share sheet itself is native
(Marionette can't tap it); the file it was handed is in the app's
`Library/Caches/share_out_*/`. Format, merge rules: README "Sharing a piece".

## Dev library (shared pieces and media across dev devices)

`bash scripts/sync_dev_library.sh <device>` syncs the private sibling repo
`../violin_dev_library` with a simulator or physical device, over the cable or
Wi-Fi. Full description in the README, "Dev library". What an agent needs to know:

- **Git on the Mac, a changeset on the device.** `scripts/dev_library_sync.py`
  keeps a branch per device (`device/<name>`, what it held at its last sync),
  copies only changed files off it, commits them there, merges into `main`
  three-way per file (device wins a conflict), and stages only the
  difference with a `changes.json`, which the app applies at launch
  (`DevLibraryApplier` in `lib/services/dev_library_io.dart`, via
  `devLibraryProvider`, awaited by `piecesProvider` and `libraryProvider`).
  The app decides nothing; Python alone does (exercises included). Tests:
  `python3 -m unittest scripts/test_dev_library_sync.py` and
  `test/dev_library_test.dart`. The library must be on `main` and clean.
- **Android devices go by a stable name** for their branch and mirror: an
  emulator's AVD name, or an alias of the hardware serial
  (`ANDROID_ALIASES` in `scripts/dev_library_android.sh`: `PaperT`), since
  over Wi-Fi adb's serial is an mDNS name.
- **Unapplied changes are safe:** if the app hasn't launched since the last
  sync, the next one sees `changes.json` still staged, starts from what the
  device still holds, and stages afresh.
- **Ids are preserved**, so ids the catalog keys on (e.g. an `audioOnly`
  entry in `assets/library/catalog.json`) hold on every synced device.
- **Only what changed travels, both ways**: one listing per device (size and
  time per file) against the mirror in
  `~/Library/Caches/vpc_dev_library/<name>/`; files the last push staged are
  known by their staged time, not copied back. `DEV_LIBRARY_FULL_PULL=1`
  clears the mirror and copies everything.
- **Confirm convergence by the dry run, not by eye:**
  `bash scripts/sync_dev_library.sh <device> --dry-run` after the app has
  relaunched should print `0 taken` and `0 item(s) to send`. The app logs one
  `[dev_library] applied: …` line at the launch that applies a changeset.
- **A wiped device stops the sync** (synced before, no prefs now);
  `DEV_LIBRARY_RESET_DEVICE=1` syncs it as a new device.
- **Don't sync a device someone is editing on** — the sync terminates the app.
  It also kills a `flutter run` on that simulator, then relaunches it itself with
  `dev_run.sh` on `$FLUTTER_FIFO` (default `/tmp/flutter_ctl`, so set it if that
  pipe is another session's); `--no-launch` leaves the app stopped instead.
- **Diagnosing a bad scan:** the recogniser's input is
  `scan_sources/<pieceId>/page_<n>_crop.jpg` (`ScanSourceStore`), re-encoded
  as JPEG 92 after the scan, so close to but not bit-exactly what OMR saw.
  Sync the device and read it from `../violin_dev_library/scan_sources/`.
  The plugins' own scratch copies (picker, cropper, scanner) are deleted once
  read, and `StorageCleanup` sweeps leftovers over a day old at launch, so
  don't expect to find any in `tmp/`.
- **Adding a YouTube recording to a piece:** `bash scripts/add_youtube_media.sh
  "<title or id>" <url> [label]` (`--video` keeps the picture, `--trim
  0:04-2:13` keeps a stretch, `--transpose auto` shifts it into the score's
  key, which it checks and warns about: the aligner can't follow a recording
  in another key). It installs yt-dlp if missing, downloads into the library
  (never this repo), adds the `pieceMedia` row, and commits there; then sync
  the device.
- **Exercises never sync** (plan.md Phase 5): everything of a piece whose
  score carries the exercise recipe is left out of the device's commit, in
  Python only. The sync prints "N exercise items left out".
- A device's first sync uploads everything on it; on `dev-ipad`, which holds
  its own copies of tunes under other ids, that means duplicates.

## Measuring Verovio headlessly

`tool/verovio/verovio-toolkit-wasm.js` (Verovio 6.2.0) drives from Node with no
simulator, so it can answer "what does this option actually do" in seconds — and
unlike the dev server it is safe to run while another agent holds the device.

```js
const vrv = require('./tool/verovio/verovio-toolkit-wasm.js');
// no ready callback — poll for the wasm runtime:
//   vrv.module.calledRun && vrv.module.cwrap('vrvToolkit_getVersion','string',[])
const tk = new vrv.toolkit();
tk.resetOptions();                 // options are CUMULATIVE — see below
tk.loadData(xml);
tk.setOptions({scale: 40, pageWidth: 1975, adjustPageHeight: true, svgViewBox: true});
const svg = tk.renderToSVG(1);
```

**Options are cumulative across `setOptions` calls.** Without `resetOptions()`
between measurements the numbers grow monotonically and look like a real trend.

**Trust it for option yields, not for layout.** It gave exact, reproducible figures
for `spacingSystem` (0.50 staff spaces/unit), `pageMarginTop` (1/18, and silently
reverting to the default above its max of 500) and `harmDist` (no effect on the
harm-to-fing separation). But the same `pageWidth` that gave six systems on the
device gave three headless, and that discrepancy is unexplained — so confirm any
LAYOUT conclusion on a real engrave.

## Content and copyright (this repo is PUBLIC)

The repo is public and GPL. The editions the app is used with are not. Full rule:
CONTRIBUTING.md, "Content and copyright". For an agent:

- **Never commit** scans or photos of printed pages, PDFs from books, recordings
  that aren't ours, downloaded scores, in-copyright lyrics (including in test
  assertions and code comments), or method/edition names and numbering in
  bundled content. The no-copyrighted-lyrics memory applies to the repo too.
- **Never name the Suzuki method — or any other method, edition or its
  numbering — anywhere in the repo:** code, comments, test data and names,
  docs, README, commit messages. Say "method book", "beginner repertoire",
  "first-year pieces"; use "Book 1" for a sample collection name; refer to a
  piece by its title only, never by its number in a book. The exceptions: the
  guard in `test/release_content_test.dart`, which has to spell the word to
  refuse it, and `assets/engine/licenses/onnxruntime.txt`, whose verbatim
  third-party notice lists a contributor of that surname (a person, not the
  method; licence text is never edited). `git grep -il suzuki` should list
  those two, this file, and nothing else.
- **What ships is `assets/` and nothing else:** `assets/engine/` (machinery) and
  `assets/library/` (pieces, each listed in `assets/library/catalog.json` with
  `source` and `license`). Add a piece with `scripts/clean_musicxml.py` + a
  catalog entry + a pubspec line; `test/release_content_test.dart` checks all
  three. `test/repo_content_policy_test.dart` refuses media and score files in
  the wrong places. Don't widen a guard to get a file in; move the file out.
- **Restricted material** lives in the private sibling checkout
  `../violin_practice_restricted` (or `$VPC_RESTRICTED_DIR`). Tests read it via
  `test/support/restricted_fixtures.dart` and skip without it. Run the suite both
  ways after touching one: `VPC_RESTRICTED_DIR=/nonexistent flutter test`.
- **Before a public release:** `VPC_PUBLIC_RELEASE=1 flutter test`. It refuses
  anything licensed `internal-testing-only` (today: nothing; the play-along
  tracks left the catalog in 490c03a).
- `bash scripts/content_audit.sh` lists every path, in HEAD or anywhere in
  history, that matches the private purge list. HEAD should always show 0.
- Dev-only entrypoints go in `dev/` (`flutter run -t dev/verovio_harness.dart`),
  never in `lib/`. Debug-only code that the normal app uses behind `kDebugMode`
  (e.g. `lib/debug/realign_all.dart`) stays in `lib/`.

## Fingering Label Format

Fingering labels are defined canonically in the piece asset files (e.g., `A1`, `A2L`, `E2H`). The L/H suffix indicates low/high finger position and is meaningful data — **never strip, transform, or replace it with ♭/♯ symbols**. Both the staff annotation view and the fingering view must render the full label verbatim as stored in `NoteEvent.fingerNumber`.

## Multi-Platform Posture

This is a solo "vibe coding" project. There is no PR workflow, no CI, no code review gate. 

### Smell check after every commit

After each commit, **agents should run this quick checklist and flag anything that fails**. It's a 30-second scan, not a review.

1. **No `dart:io` in shared code.** File-system and platform APIs belong in a `*_io.dart` file behind its façade (`playback_service.dart` exports `playback_service_io.dart`; see `lib/services/` for the 20-odd of them). The app ships on iOS and Android only — web was removed on 2026-11-17 — but the façades are the seams a future port would add a sibling to, so keep new platform code behind one.
2. **No `kIsWeb` or `Platform.is*` branching inside shared widgets or services.** That's the canonical smell — put the difference behind a façade, or in `lib/ui/adaptive/` (2a).
2a. **iOS-versus-Android UI differences live only in `lib/ui/adaptive/`.** Screens call its wrappers (`showAppActionSheet`, `appSelectionHaptic`, `isCupertino`) or Flutter's `.adaptive` constructors (`Switch.adaptive`, `SwitchListTile.adaptive`, `CircularProgressIndicator.adaptive`); no `TargetPlatform` or `Theme.of(context).platform` checks anywhere else. The module reads the platform from the theme, never `dart:io`, so a test can render either platform with `ThemeData(platform: …)`. Page transitions need nothing: Material's defaults are already Cupertino on iOS.
3. **New plugin dependencies must declare iOS and Android support** on pub.dev.
4. **No hard-coded desktop-browser pixel widths.** Layouts should be responsive / percentage-based so they survive a phone viewport.
5. **No whole-file reformatting.** This repo is not `dart format`-clean, so running it on a file rewrites hundreds of unrelated lines. `git diff --shortstat` against `git diff -w --shortstat` is the tell — if they diverge a lot, a formatter has been through. It has twice turned a small change into a huge diff: 582 lines for a 304-line change, and ~180 lines of churn for a 3-line edit in `piece_detail_screen.dart`. Edit surgically; to undo, `git checkout HEAD -- <file>` and re-apply the real change by hand.
6. **No content that can't be public.** `flutter test` must pass `release_content_test` and `repo_content_policy_test`, and `bash scripts/content_audit.sh` must report 0 paths in HEAD. Anything new under `assets/library/` needs a catalog entry with a real `source`.

Suggested phrasing when something fails: *"Multi-platform smell: `<file>:<line>` does `<thing>`. Suggest moving it behind a façade (see `playback_service.dart` / `playback_service_io.dart` for the pattern)."*

### Mobile build milestone (iOS and Android both on physical devices)

**iOS is done.** `flutter build ios --release` succeeds and installs on a physical
phone with no source changes (signed automatically, team `V8MB2893V6`), so the
`ios/Podfile` and `ios/Flutter/*.xcconfig` files already in the repo are now backed
by a verified build rather than being speculative pod-install side effects.

**Android** runs on the emulator (see "Android emulator" above; the Gradle
workarounds for old plugins are in `android/build.gradle.kts`), and since
2026-11-30 on a physical tablet too. `flutter build apk --release`
(`app-stringlings-release.apk`, ~308 MB, ~3 min) built with no source changes. It
installed on **PaperT** (TCL NXTPAPER 14, Android 15, adb serial
`987800972719184`) and opened to the library, with no crash in logcat. Release
builds are still signed with the debug key (`signingConfig` in
`android/app/build.gradle.kts`), which is fine for sideloading but not for a
store. A scan has since run on it (`android_scan_flow.sh`). Not yet exercised
there: playback, the tuner, calibration. Parity status: `docs/android-parity.md`.

**Google Play:** the Android package name is `app.stringlings` (iOS keeps
`name.howison.violinPracticeCompanion`, as does the Kotlin namespace, so
`am start` needs the activity's full name, `$ANDROID_ACTIVITY`). Build
uploads with `bash scripts/play_build.sh` (upload key from 1Password) and
send them with `uv run scripts/play_upload.py` (service account from
1Password; the first upload has to be by hand); all of it is in
`docs/google-play.md`.

iOS and Android are the only targets: web, macOS, Linux and Windows were
removed on 2026-11-17 (each would be a major port; reimplement from the Verovio
path if one is ever wanted).

### Installing on a physical device

**Android (PaperT):** `device_install.sh` is iOS-only. Build with
`scripts/android_build.sh`, never a bare `flutter build apk`, and install over the
top (`-r` keeps the app's data):
```bash
bash scripts/android_build.sh --profile --dart-define=TUNER_RECORDING=true \
  --install 987800972719184
```
**A bare `flutter build apk` can package stale Dart.** On 2026-11-30 Gradle's
merged and stripped copies of `libapp.so` stayed at the first build's for over
an hour, while Flutter compiled fresh ones next to them. Kotlin changes got in,
Dart changes didn't, so a new plugin worked and a new icon "didn't", and a
correct layout fix looked broken on the device. The script deletes those
copies first, then checks that the APK's `libapp.so` contains the new
`kBuildRef` stamp. A release build shows no stamp, so this check is the only
proof. Don't compare checksums: the APK's copy is stripped.

PaperT's standing build is that **profile** build with the tuner recording
compiled in. The dev library needs it: the sync uses `adb run-as`, which fails
on a release build, while a profile build is debuggable but still AOT, so
nearly as fast. It has the same signing key, so it installs over a release build
without losing data. Then run `bash scripts/sync_dev_library.sh PaperT`.
TCL traps, from setting the tablet up: Developer options isn't under
Settings ▸ System, so search Settings for "USB debugging". The "currently in
development mode — touch to close" notification turns developer mode **off** if
you tap it. The USB menu's "Diagnosis mode" is a vendor port, not adb. While USB
debugging is off, the Mac sees only an MTP interface and `adb devices` lists
nothing.

**iOS:**

Use `scripts/device_install.sh` (defaults to the phone, `JamzJamzJamzz`; `Jamz` is accepted as shorthand). Two traps it
exists to avoid — full reasoning in the README, "Installing on a physical device":

1. **`flutter install` does not rebuild.** It reuses `build/ios/iphoneos/Runner.app`
   as-is and exits 0, so it will cheerfully install a binary from hours ago. This
   has already happened once. Build explicitly, then check the artifact timestamp
   (`stat -f '%Sm' build/ios/iphoneos/Runner.app/Frameworks/App.framework/App`) —
   the exit code proves nothing.
2. **Install with `devicectl`, not `flutter install`.** flutter uninstalls the old
   copy first, and iOS drops the developer-trust record when the last app signed by
   that certificate leaves the device — which is why the phone demands a re-trust
   every time. `xcrun devicectl device install app` goes over the top and preserves
   it.

Two further facts worth not re-deriving: a **release** build does not render
`kBuildRef` (debug-only), so the stamp trick doesn't work on a device — confirm by
the feature instead. The team is now a paid Developer Program membership (needed for
TestFlight), but Xcode reuses a cached development profile until it expires, so a
device build can still carry the free team's `TimeToLive = 7` and stop launching a
week later. Check the profile, not the membership (README, "Builds expire with their
provisioning profile"). For TestFlight vs. dev builds and the upload steps, see README
"TestFlight and the dev loop".

**The iPad app on a Mac** (it is on the Mac App Store; not Flutter's macOS
target, which is gone) can be built and run here, as the store runs it. This
Mac is registered on the team (2026-12-17). Build the iPad app for "My Mac":
```bash
flutter build ios --config-only --release --flavor stringlings
PATH="$PWD/scripts/bin:$PATH" xcodebuild -workspace ios/Runner.xcworkspace \
  -scheme stringlings -configuration Release-stringlings \
  -destination 'platform=macOS,arch=arm64,variant=Designed for iPad' \
  -derivedDataPath build/mac_ipad -allowProvisioningUpdates build
```
`open` refuses a bare iOS `Runner.app` ("incorrect executable format"); wrap
it as the App Store does, in `X.app/Wrapper/Runner.app` plus a symlink
`X.app/WrappedBundle -> Wrapper/Runner.app`, and `open` X.app by full path
(old `build/` copies share the bundle id). Its data is
`~/Library/Containers/name.howison.violinPracticeCompanion/Data/`, shared with
any store copy and readable directly. NSLog from it never reached `log show`,
so have a probe write a file into `Documents/`. No `flutter run`, so no
Marionette. What differs there: no VisionKit document camera (its init
throws and kills the app), so the camera scan takes a plain photo with the
Mac's camera, which UIImagePickerController lists as front-only
(`_acquireFromCamera`).

**Flutter strips Finder attributes from the whole project before every iOS
build** (`xattr -r -d`, twice), which took ~25 s a pass here, `build/`
included. `device_install.sh` and `dev_run.sh` put `scripts/bin` on PATH,
whose `xattr` does the same with a native `find` in ~5 s. A bare
`flutter build ios` pays the full price. Worktrees under `.claude/worktrees`
are walked too: remove them once merged.

**A bare `flutter build ios --simulator` fails here whatever the code**
("Exited with status code 255"; with `-v`, `debug_unpack_ios` says
Flutter.framework "does not contain architectures arm64 x86_64" while `lipo`
lists exactly those). Its thinning step trips on its own fat binary. `flutter
run` and device builds are unaffected. For a compile check, build one arch:
`xcodebuild -workspace ios/Runner.xcworkspace -scheme stringlings
-configuration Debug-stringlings -sdk iphonesimulator ARCHS=arm64
ONLY_ACTIVE_ARCH=YES -derivedDataPath <scratch> build`.

**Watch it, don't wait on it.** The script copies everything to
`device_install.log` with a `▶` line per phase and a heartbeat every 30s while a
phase is quiet; the last line is `✔ done` or `✘ FAILED while <phase>`. Run it in
the background and tell the user to `tail -f device_install.log`. It checks the
device is reachable first, so a sleeping device fails in seconds, not after a build.

**Don't hand-roll `flutter run` on a device to get logs.** The iPads/phone are
usually on Wi-Fi only, where a debug `flutter run` on iOS 26 crawls and stalls; and
`flutter -d` wants the hardware UDID (`flutter devices --device-timeout 30`), not
the CoreDevice id `devicectl list devices` prints. Install a release build with the
script and have the feature write what you need to `Documents/` instead — as the
calibration trace does (`scripts/pull_sync_trace.sh <device>`).

**The tuner records sessions on request**, in builds made with
`--dart-define=TUNER_RECORDING=true` only (`kTunerRecording`; App Store and
TestFlight builds leave it out). `device_install.sh` adds it automatically for
Jamz and Hazel iPad — those two always get it — except with `--release-smoke`,
the pre-upload smoke test that must match what ships. **PaperT** (Android) always
gets it too, but by hand, since `device_install.sh` is iOS-only:
`flutter build apk --profile --dart-define=TUNER_RECORDING=true`. For any other device pass
`--dart-define=TUNER_RECORDING=true`; `dev_run.sh` passes the same flag through.
Its widget test runs only with `flutter test --dart-define=TUNER_RECORDING=true
test/tuner_test.dart`. In such a build a long press on the tuner's title
switches on a developer recording (● REC under the title, and a flag button to
mark a moment): each listening run's microphone audio as a WAV, plus a CSV of
what `TunerModel` did with every frame. `bash scripts/pull_tuner_sessions.sh
<device>` (an iOS name, or an Android adb serial or AVD name, via run-as, so a
debuggable build) copies them into the restricted checkout (never this repo) and
replays the newest with `dart run tool/replay_tuner_session.dart <wav>`, which
also takes `--set attack=150` etc. to try the model's settings on real audio,
and `--frames 12.0-14.5` for the frames round a mark.

### App Store listing and TestFlight text

`docs/app-store-listing.md` is the source of truth for every listing field: name,
subtitle, promotional text, description, keywords, support/privacy URLs, the
TestFlight beta description and feedback email, the build's What to Test, and
the version details (copyright, categories, content rights, age rating) and App
Review information (contact, sign-in, reviewer notes listing the bundled
public-domain pieces; written to both the App Store and the TestFlight beta-review
forms). External testers are the "First round testers" group; its public link (https://testflight.apple.com/join/1ZD2rVNa, on since 2026-12-14) is on the website.
Only App Privacy ("Data Not Collected") has no API and
is set on the web.
`scripts/push_listing.py` writes it to App Store Connect through the API:

```bash
uv run scripts/push_listing.py             # offline preview + length checks, no key
uv run scripts/push_listing.py --compare   # live vs. file, field by field
uv run scripts/push_listing.py --apply     # write what changed
```

- **The API key is in 1Password** (howison-ssh-stuff vault, item "App Store Connect API":
  `key_id`, `issuer_id`, the `AuthKey_<key_id>.p8` attachment), read with `op read`
  at run time — Touch ID prompts. Never copy the `.p8` to disk or into the repo.
  The review contact's `review_phone` and `review_email` live there too, never in
  the (public) listing file; the script prints them as "(from 1Password)".
- **Fields are plain text.** The script flattens the markdown (bold dropped, `- `
  becomes `•`, line breaks kept); ALL-CAPS lines stand in for headings.
- **`--apply` also releases that build to external testers:** it adds it to
  "First round testers" and submits it for Beta App Review (testers are emailed
  on approval). Run it only once the build has processed; before that it skips.
- **It never attaches the App Store build.** Choose it on the version page by
  hand before submitting (README, "Submitting to the App Store"); pricing,
  countries and compliance state are in the listing file's own section.
- **What to Test belongs to one build** — the number in its heading, `(build 1.0.0+4)`.
  Bump it when a new build is uploaded, or the text lands on the old build.
- **Subtitle and description/keywords are editable only while a version is in
  Prepare for Submission;** promotional text and the TestFlight fields any time.
- **Search rules behind the wording:** Apple combines words across name, subtitle
  and keywords, so no keyword repeats one already there (keywords: 100 chars,
  commas, no spaces needed). Subtitle words carry the most weight and should be
  ones parents type ("violin", "practice"), not feature words like "fingerings" or
  "scan". Guideline 2.3.8 reserves "for kids"/"for children" for the Kids category,
  so keep them out of the metadata. No method or brand names in keywords.

### Audio on iOS: one session, and players that don't follow the speaker

Two traps behind the 2026-11-10 "calibration volume drops to zero / woodblocks
silent" hunt; both looked like calibration bugs and were not:

1. **Something must configure `audio_session` before anything plays.** Otherwise
   just_audio's first `play()` applies audio_session's fallback (`.playback`),
   overriding the play-and-record session AppDelegate sets. That switch stops
   AVAudioEngines (it silenced the old live synth) and resets AirPlay volume. `lib/services/app_audio_session.dart`,
   called first in `main()`, prevents it. Its options must match
   `AudioCalibrationPlugin.applyAppSession` exactly, or it is itself a switch.
2. **A live synth on AVAudioEngines doesn't follow an output switch.** The
   score used to play through flutter_midi_pro, whose 16 engines were never
   restarted and stayed on the speaker they were built on (silent on AirPlay,
   with no notification). It needed rebuilding on every speaker change and
   its own delay calibration. It was removed on 2026-11-20
   (docs/rendered-score-plan.md, phase 6): the score is now rendered to a
   file and played by the recording player, and calibration measures that
   player only. Don't bring back real-time synthesis for playback without
   solving this first.

Four more, from making the rendered score (2026-11-19/20, Jamz + Kitchen). Each
looked like a timing or loop bug, and none shows on a simulator (no AirPlay):

3. **On AirPlay, don't seek an item that has played to its end and play at
   once.** A loop going round (or Play after a stop at the selection's end) did
   exactly that, and every few passes AVPlayer sat "playing" with its clock
   stopped for ~10 s, for a recording and the rendered score alike. Seeks
   nearby didn't free it. A start after a settled pause never stalled. The fix
   swaps in a fresh `AVPlayerItem` of the same asset for such starts
   (`seekFresh` in `VideoTransportPlugin.swift`, `MediaTransport.seekFresh`);
   the AVPlayer and its AirPlay stream stay. A short gap at the loop seam is
   accepted. Wrong turns on the way: the playback rate, then the file format
   (`AVAudioFile`'s iTunes-metadata .m4a; generated audio is now an
   `AVAssetWriter` .mp4 like a recording's anyway). A stall needs several
   passes to show, so a recording "looping fine" three times proved nothing.
4. **AVPlayer's `volume` is ignored on AirPlay.** A "muted" player plays aloud
   there. Silent is therefore a clock-only player (`SilentPlaybackService`), not a
   muted one.
5. **A native player event can arrive after a seek was asked for**, still saying
   "completed at the end"; taken as news it restarted a loop twice in 16 ms.
   `NativeTransport` drops events while a seek is in flight.
6. **A stale AirPlay speaker fails every Play until the speaker is re-picked.**
   After ~2 h idle (Jamz + Kitchen, 2026-11-20) each Play failed ~50 ms in
   (`failedToPlayToEndTime`, "The operation could not be completed"), for a
   recording and the rendered score alike; switching to the phone and back
   cured it. Apple gives an app no way to reconnect a route, so `itemFailed`
   in `VideoTransportPlugin.swift` tries a fresh item, then a new AVPlayer,
   then gives up and the tray offers the speaker picker
   (`MediaTransport.speakerFailures`). Neither retry wins when the receiver
   has closed the session (Jamz + the Pi receiver, 2026-11-23: shairport-sync
   dropped it after ~1¾ h idle, the phone kept the route). The fresh item and
   the new AVPlayer each failed within ~50 ms (`-11800 <- -71830`), and only
   re-picking cured it. The picker is the real cure; the retries stay for
   faults they might fix. To reproduce: leave the phone on the Pi for 2 h, or
   run the harness without `REPICK`.

7. **AVPlayer can stop itself on AirPlay with no error at all.** A receiver
   that refused or had dropped the connection (the Mac's own receiver, Jamz,
   2026-11-22) gave 6 s of "waiting", 5 ms of "playing", then "paused" at
   0 ms for good: no "failed to play to end", so nothing reacted and the
   transport sat on "playing" with the cursor on beat 1. `pausedItself` in
   `VideoTransportPlugin.swift` now treats 1.5 s of that, while Play is in
   force, like `itemFailed` (fresh item, new AVPlayer, then the picker); the
   retries then surfaced the real error (`-11800 <- -71830`). A seek clears a
   give-up on both sides, or every Play after one stopped at once. The same
   Mac session reproduced trap 6 on demand (the Mac cancelled the session,
   the phone kept the route), and re-picking the speaker cured it.

For anything audio-routing on a device, calibrate once and read the trace
(`bash scripts/pull_sync_trace.sh "Hazel iPad"`): every volume, category, route and
engine-configuration change, with the step it happened in. It is what found all
six. To tell a player bug from a file bug, run the same test on a recording,
and for long enough: the loop stall was blamed on the rate, then on the file,
until a recording stalled too on its second pass.
