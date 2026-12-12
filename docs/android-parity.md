# Android feature parity

What the Android build does that the iOS build does, how that is shown, and
what can't be had. Started 2026-11-30, alongside the first physical Android
device (PaperT, a TCL NXTPAPER 14 tablet, Android 15).

## How parity is tested

Most of the app is shared Dart: library, engraving, fingering, chords,
sections, measure editing, tempo, ABC import and export. The host suite
(`bash scripts/test_all.sh`) covers it on any platform, and widget tests can
render either look with `ThemeData(platform: …)`. Parity is about the parts
that go through native code. Each of those has a test in
`integration_test/platform_parity_test.dart`, which runs the real feature on
a real platform and checks what came out: a file that decodes, a clock that
moves at the right rate, a pitch that's heard. Passing on both platforms is
the parity claim.

```bash
bash scripts/parity_test.sh dev-android          # emulator
bash scripts/parity_test.sh dev-iphone-se        # simulator
bash scripts/parity_test.sh 987800972719184 --flavor windlings --hear   # hardware
```

The runner makes a 1080p test clip with ffmpeg, puts it where the device can
read it, and grants the microphone and camera first. On iOS it grants once,
because a grant that changes anything terminates the app. `flutter test`
reinstalls the app and wipes its data. On a device whose library matters, use
`--flavor windlings`, a separate app id. Flutter also uninstalls after a run
by default, and on a flavor's first run it picked the base id and
uninstalled Stringlings from PaperT. The runner now always passes
`--no-uninstall` and removes only the flavor's app itself.
`--hear` asks hardware to prove the speaker reaches the microphone (the tuner
hears the drone; a full calibration succeeds). Emulators and simulators can't.
**The simulator plays through the Mac's speakers**, so don't run it during a
call.

The scan flow is driven through the native UI on Android by
`scripts/android_scan_flow.sh` (photo picker, uCrop, recognition, the saved
score checked against a corrected one). See CLAUDE.md, "Android emulator".

## Results (2026-11-30)

| Feature (native part) | iOS sim | Android emulator | PaperT | Notes |
|---|---|---|---|---|
| AAC encode → decode (rendered score, recordings) | ✔ | ✔ | ✔ | 3 s, 440 Hz in, same length and pitch out |
| Rendered score: render, then play by the player's clock | ✔ 320 ms | ✔ 1.4–3.5 s | ✔ 2.0 s | Clock at 0.935 for 100/107 bpm on all three |
| Tuner mic at its sample rate, and (`--hear`) the drone heard | ✔ 1.035 | ✔ 1.007 | ✔ 1.011, 351/357 at 440 Hz | mic clock / wall clock. The simulator hears through the Mac's speaker and mic. PaperT first heard 9/357: see the audio-focus fix below |
| Full calibration (`--hear`) | — | — | ✔ 61 ms, 10/10 clicks, spread 0.0 ms | The tablet's own speaker, through the new plugins |
| Teacher demo: camera + mic → decodable video | skipped (no camera) | ✔ 8 kHz | ✔ 48 kHz | The 8 kHz was the emulator's virtual mic only |
| Video shrink to 720p, sound intact | ✔ HEVC | ✔ H.264 | ✔ HEVC 1.5 s | Android had been falling back to 512×288. Fixed below |
| Loudness levelling: gain + peak limiter, timing kept (2026-12-10) | ✔ in step first time | ✔ after one remake (448 frames late) | not yet | `levelAudio`; +14 dB on noise with bursts: 13.7–13.9 dB louder, peaks −0.7 dBFS, 4.5 dB limited. See below |
| Recording slowed: clock at speed, end reached (2026-12-11) | ✔ 0.750 at 0.75×, 0.500 at 0.5× (spectral) | ✔ 0.749, 0.501 | ✔ 0.749, 0.493; player thread ~25–48% of one core, no underruns | Rubber Band R3 on Android, AVPlayer `.spectral` on iOS (below). 12 s of struck chords; the last second at 0.75× completes |
| Speaker route reported (speaker button shows) | ✔ | ✔ new | ✔ new | `AudioRoutePlugin.kt` |
| Calibration mic envelope on the wall clock | ✔ | ✔ new | ✔ new | `AudioCalibrationPlugin.kt`, hardware timestamps; PaperT has no UNPROCESSED source, so MIC |
| Scan from photos (native picker + crop + OMR) | — | ✔ | ✔ | `android_scan_flow.sh`; PaperT 51 s cold, emulator 26 s warm |
| Open a `.stringlings` (SEND from the share sheet; VIEW from Downloads, warm and cold) | (earlier, `simctl openurl`) | ✔ | All three imported (`[share] imported …`); checked by hand with adb |
| Links (`url_launcher`, privacy policy) | ✔ | ✔ | Opens Chrome; `launchUrl` needs no `<queries>` entry |
| Speaker button → sheet → Change… | AirPlay sheet | ✔ | Android's system output switcher ("Media") opens |

PaperT ran with `--flavor windlings` (its Stringlings library untouched; the
test app is uninstalled afterwards). Keep the tablet awake and unlocked: on
2026-12-11 a locked PaperT stalled the run for ~25 minutes after the slowed
tests, until it was unlocked. Still to do with sound: PaperT with
`--hear` (the drone heard, a full calibration), a Bluetooth speaker, and the
iPhone.

## Fixed while getting here

- **Levelled copies on Android came out 10 ms late** (2026-12-10). Media3's
  AAC encoder delays the sound 2048 frames, but the file's edit list
  declares 1600, so the copy plays 448 frames late, in ffmpeg and to the
  app's decoder alike. `LoudnessNormalizer` now checks every copy's timing
  with the app's decoder and makes it once more, moved by what it found
  (`advanceFrames`); a copy that still doesn't match is thrown away. A first
  copy more than 25 ms off is a different problem: a source whose sound starts
  after an empty edit (the Book 1 video, 80 ms), which Android's decoder skips
  and players don't. "Correcting" that moved the sound 48 ms against the
  picture, so such a file is left as it is on Android.
- **Media3 lost the export's end when a processor gave out frames at end of
  stream.** The limiter holds 5 ms back while it looks ahead; handing those
  over in `onQueueEndOfStream` cut the copy by ~116 ms (3.91 s for 4.03 s).
  The Android limiter lets those last 5 ms go instead.
- Still open: an Android-encoded AAC file decodes 2112 frames early through
  AVFoundation, against ffmpeg and Android. It matters only if such a file
  reaches an iPhone (a dev-library sync, a shared piece); it predates the
  levelling (it is how Media3 marks the priming).

- **Video shrink fell back to 288p on Android.** It chose HEVC whenever any
  HEVC encoder existed. With Media3's encoder fallback on, it then took the
  largest size that encoder supported. Android's software HEVC encoder (all an
  emulator has, and some phones) gave 512×288 for a 720p target, and verify
  passed it. Now HEVC is chosen only if an encoder takes the target size,
  else H.264, and verify refuses a picture smaller than asked
  (`VideoShrinker.kt`).
- **No speaker button, no calibration on Android.** Ported both iOS-only
  plugins:
  - `AudioRoutePlugin.kt` reports the media output with iOS's port-type names
    (`Speaker`, `BluetoothA2DPOutput`, `BluetoothHFP`…), so per-speaker
    calibration keys and the call-mode check work unchanged. Route changes are
    pushed: device callbacks, plus a 1 s poll, since switching between
    connected devices has no public callback. `showPicker` opens the system
    output switcher (Android 14+), SystemUI's media-output dialog (11–13), or
    Bluetooth settings.
  - `AudioCalibrationPlugin.kt` is the mic half of calibration. It produces
    the same envelope as iOS: squared first difference over 1 ms hops, from
    the UNPROCESSED source where available, preferring the built-in mic. Its
    wall-clock start comes from `AudioRecord.getTimestamp`. Dart's just_audio
    calibration path was already there.

  A route also matters beyond the button. `AudioOutput.recordStartDelay` keys
  on it, so before this Android never learned a speaker's start-up delay, and
  the count-in's last beat ran early on slow speakers.

Found by driving the Android UI (all fixed, 2026-11-30):

- **Stale APKs.** A bare `flutter build apk` kept packaging the first build's
  compiled Dart for over an hour (Gradle's merged `libapp.so` was never
  refreshed). Use `scripts/android_build.sh`, which clears those copies and
  checks that the new build stamp is in the APK (CLAUDE.md, "Installing on a
  physical device").
- **Action sheets clipped on a landscape phone.** A piece's long-press menu
  ran past the sheet's 9/16 cap, leaving Share… under the gesture bar and
  Hide or Delete unreachable. Sheets scroll now (`test/app_action_sheet_test.dart`).
- **iOS words on Android:** the AirPlay glyph on the speaker button, "AirDrop
  works nearby" in the share sheet, and the iOS settings path in the
  calibrator's microphone error. The first two are now
  `audioOutputIcon`/`nearbyShareName` in `lib/ui/adaptive`; the third is
  neutral wording.

- **The tuner paused other audio, and could be paused by a notification.**
  `record`'s default `audioInterruption: pause` asks Android for media audio
  focus. Starting the tuner paused whatever was playing (in the test, the
  drone, which then read as "not heard"), and any app that took focus for a
  notification sound paused the tuner's microphone until it gave focus back.
  On Android the tuner now records with `none`, as iOS already effectively
  did (`manageAudioSession(false)`); iOS keeps the default, because there
  `none` also sets an app-wide session preference.

## What can't be had

- **AirPlay.** Apple's protocol, and Android has no AirPlay sender, so the
  Kitchen speaker, the Pi receiver and AirPlay-only use of a Sonos are out of
  reach. The iOS AirPlay work (one-stream limit, `seekFresh`, stale-speaker
  recovery, CLAUDE.md "Audio on iOS" 3–7) has nothing to apply to.
- **Sonos on Android:** only over Bluetooth, on models that have it (mainly
  the portable ones), or line-in. Sonos isn't a Google Cast target from
  Android, removed local-file playback from its Android app, and only
  integrated music services can send to it. Relay apps (AirMusic) capture the
  output with an unmeasurable delay.
- **Google Cast:** possible in principle, but the Cast sender SDK is
  proprietary Play Services. That goes against the goal of a GPL-clean Android
  build (`docs/plan.md`, "Android goes cleanly GPL"), so it isn't planned.

## Different, but equivalent

- **Video playback: one player, as on iOS** (2026-11-30). Every recording
  that is a file plays through one native player, sound and picture
  together: AVPlayer on iOS, ExoPlayer on Android (`VideoTransportPlugin.kt`,
  the same `vpc/video_transport` channel and `NativeTransport`). The picture
  goes to a Flutter texture. The calibration measures that same player.
  Android used to play the sound through just_audio, with a muted second
  player steered after it for the picture. Bundled assets still play through
  just_audio. A video that isn't the sound's own file (old two-file demos)
  still gets the steered second player.
- **Slowed recordings** (2026-12-11). iOS: AVPlayer's `.spectral`
  time-stretch. Android: Rubber Band 4.0.0's R3 engine in real-time mode with
  its short window (GPL-2.0-or-later, vendored in
  `android/app/src/main/cpp/rubberband/`), as a Media3 audio processor
  (`TimeStretchAudioProcessor.kt`) in place of ExoPlayer's default Sonic.
  Chosen by blind A/B listening on piano, bowed violin and orchestra at 50%
  and 75% (8 stretchers, then the top 3). Sonic, built for speech, made a
  piano backing track sound stretched and fuzzy; SoundTouch, tried next, lost
  every pair it was in; `.timeDomain` (the iPad's old setting) was the worst
  on piano at 50%. R3 short and `.spectral` tied for best on piano at 50%; at
  75% all three finalists were nearly indistinguishable; on orchestra at 50%
  R3 short edged both Apple settings. Rubber Band's R2 engine won offline but
  fell to the bottom in real-time mode, the only mode a player can use.
  Rubber Band can't ship on the App Store under its GPL licence (its authors
  say so; a commercial licence exists), so iOS keeps AVPlayer's own stretch.
  At 100% the processor is off, so the decoder's samples play untouched.
  Bundled assets on just_audio still go through Sonic. The full story, test
  method and results: `docs/time-stretch.md`.
- **Video on a TV.** iOS: choosing an AirPlay screen (Apple TV, Roku, AirPlay
  TV) in the speaker picker sends picture and sound there through the one
  player (`allowsExternalPlayback`), while the score stays on the device.
  Android: a Miracast, HDMI or USB-C screen is a presentation display.
  `SecondScreenPlugin.kt` opens a window on it, and the same ExoPlayer draws
  its picture there instead of in the texture. Over Miracast, picture and
  sound then leave one player together and the TV keeps them in step. The
  mirror switch keeps the picture in the app, so the TV mirrors the whole
  screen. Either way the video window says "Playing on <TV>".
- **Calibration and playback trace** (`scripts/pull_sync_trace.sh`) is an iOS
  diagnostic. The Android plugin accepts the trace calls and records nothing.
- **Audio session.** iOS needs one app-wide session set before anything plays
  (`app_audio_session.dart`). Android has no equivalent to get wrong.
- **Document scanner.** iOS uses VisionKit. Android uses Play Services ML
  Kit, to be replaced with the camera app plus uCrop (`docs/doc_scanner_brief.md`).
  On iOS the app pins its orientation while the scanner is up (AppDelegate's
  "Orientation lock"), so turning the phone mid-scan doesn't rotate it. ML
  Kit's scanner is Play Services' own activity with no orientation option,
  so on Android it rotates with the device. The Scan page asks for one
  orientation throughout on both. Neither scanner's on-screen wording
  ("Position the document in view") can be changed: no API offers it.

## Still to check

- **Miracast to the Roku (PaperT, 2026-11-30):** works. The TV shows just the
  video, or the whole screen with the mirror switch. Miracast sound is
  Android's `remote-submix` device, so the route takes the TV's name ("Roku
  Streaming S-359") and each TV keeps its own calibration; it measured
  235 ms, 10/10 clicks. "Show on a TV…" opens TCL's cast picker (an app
  can't start Miracast itself). With a second, muted player for the TV's
  picture, the picture lagged the sound and needed a hand-set offset. That
  is why the picture now comes from the sound's own player (above).
  With one player (PaperT, 2026-11-30), the TV's picture and sound are in
  lip sync with no offset, and the score is in step with them. The
  calibration through the new player gave 306 ms on the Roku (10/10 clicks;
  235 ms before, through just_audio) and 32 ms on PaperT's own speaker
  (10/10). One earlier Roku attempt heard only 1/10. Still to check: lip
  sync after a reconnect, and how much the Roku's delay varies between
  sessions.
- **AirPlay video from iOS (Jamz) doesn't work as built:** the app's
  play-and-record session allows only mirrored AirPlay (Apple QA1803), so the
  sound went to the Roku and the picture stayed on the phone. The plan, on
  hold: Screen Mirroring plus an external-display scene showing the same
  AVPlayer's picture. `allowsExternalPlayback` (e5d16e3) should then go
  back to false.

- A Bluetooth speaker on PaperT: calibrate it, and check the cursor against
  the sound.
- HE-AAC decode on hardware (`docs/plan.md`), and the decoder's anchor span on
  a real recording (`docs/audio-sync-next-steps.md`).
- The rule-2a smell `floating_video_overlay_io.dart:164`, which checks
  `TargetPlatform` outside `lib/ui/adaptive/`. It predates this work.
