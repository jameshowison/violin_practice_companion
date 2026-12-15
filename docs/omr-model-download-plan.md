# Plan: download the scanning models on first open

Status: plan, 2026-12-15. Replaces the 2026-11-12 "download on first scan"
plan; what still holds from it is kept below. Nothing is built. Hosting is
settled in [`model-hosting.md`](model-hosting.md): a GitHub release on
`jameshowison/homr_flutter`, tag `models-homr-308-367`, with immutable releases
on, under CC BY-SA 4.0 (homr weights) and Apache-2.0 (PaddleOCR). homr_flutter
v0.7.2 carries the mirror-aware `fetch_models.py` for builds.

**Confirmed** means a cited document or a measurement says so. **Inference** is
our reading. Decisions for the user are at the end.

## Why first open, not first scan

The App Store build is **211.1 MB**, over the 200 MB line where iOS asks
before a cellular download, and the models are 148.6 MB of it (70%).
Downloading them after install brings the app to about 74 MB (model-hosting.md
§4). The first-scan plan had one flaw, which the user raised: a person who
installs at home and first scans at a lesson, offline or on poor signal, finds
scanning unavailable. Starting the download **at first open**, and again at
every launch until it has finished, means it is almost always done before the
first scan. People usually open a new app soon after installing it, often on
the same Wi-Fi (inference).

## What gets downloaded

One **model set**, pinned by the app version, of five files (162 MB):

| File | Size | Used by |
|---|---|---|
| `segnet_308-…_fp16.onnx` | 28.7 MB | staff detection |
| `encoder_pytorch_model_367-…_fp16.onnx` | 26.5 MB | note recognition |
| `decoder_pytorch_model_367-…_fp16.onnx` | 94.1 MB | note recognition |
| `ch_PP-OCRv5_det_mobile.onnx` | 4.8 MB | title, chords, lyrics (text) |
| `latin_PP-OCRv5_rec_mobile.onnx` | 7.9 MB | title, chords, lyrics (text) |

All five are used only while scanning. The OCR files save only 11.8 MB more,
but downloading them as well gives one set, one store and one code path
instead of a split between bundled and downloaded models (recommendation; a
decision below).

The set's manifest (file name, size, SHA-256, set id `homr-308-367`) is
**compiled into the app**, from `OmrModels.sha256` and the OCR pins in
homr_flutter. There is no remote manifest: it would be one more thing to host,
and something that could change under a shipped app. The release is immutable,
so the URLs and hashes a given app version knows are good for as long as the
release exists.

**Mirror order in the app:** our release only, then Zenodo once that record
exists (on hold). Upstream (homr's `onnx_checkpoints`, ModelScope) is left out
of the app's list. homr ships zips that the app would have to unpack, homr has
already deleted a pinned file, and every extra host is one more party that sees
the device's IP. Build-time `fetch_models.py` keeps upstream as its last resort
(recommendation; a decision below).

## Flow

1. **Every launch**, after the first frame (never before the UI), the app
   calls `ModelStore.ensure()`. If the pinned set is complete, that costs one
   directory listing and a size check per file, with no hashing. Otherwise it
   starts or resumes the download in the background and returns at once.
2. **The rest of the app never waits.** The library, score views, playback,
   recordings, tuner, calibration and sharing need no model.
3. **Network policy** (see "Consent and cellular"): on Wi-Fi the download
   starts by itself; on cellular, or in Low Data Mode, it waits for Wi-Fi
   unless the user has said yes to cellular.
4. **Each file** downloads to `<name>.part`. When it is complete, its SHA-256
   is checked; only a match is renamed to its final name (an atomic rename
   within one directory). A mismatch deletes the part file and tries the next
   mirror, then retries later. When all five are in place, a `complete` marker
   is written (written to a temp name, then renamed).
5. **Resume:** interrupted files continue with HTTP `Range`. Our host supports
   it. Measured 2026-12-15 on a homr release asset: `github.com/…/releases/download/…`
   answers `302` to a signed `release-assets.githubusercontent.com` URL, which
   answers `Range: bytes=0-99` with `206`, `Accept-Ranges: bytes` and an
   `ETag`. **Confirmed.** The signed URL carries an expiry, so a resume must
   start again from the `github.com` URL, not reuse the old redirect target
   (inference). If the server ignores the Range (a `200`), start that file
   again.
6. **Retry:** on failure, retry with backoff while the app runs (for example
   30 s, 2 min, 10 min), and on the next launch. A background transfer
   (Phase 3) also continues while the app is suspended or closed.
7. **Scanning before the set is ready:** the Scan sheet shows the state
   instead of the camera and picker buttons (UX outline below). Files shared
   into the app ("Open in", the share sheet) while the set isn't ready are kept
   and scanned once it is.
8. **At use**, `omr_service_io.dart` and `title_recognizer_io.dart` get file
   paths from the store. homr_flutter needs **no change** for this: both
   `OmrModels.inAssetDir` and `OcrModels.inAssetDir` already take a
   `resolvePath` callback (today `bundledAssetPath`), and `openModelSession`
   opens whatever path it returns with `OnnxRuntime().createSession(path)`.
   The store supplies a resolver that maps each asset key to its downloaded
   file. **Confirmed** (`omr_models.dart`, v0.7.1). If ONNX Runtime fails to
   open a file that passed its size check, the store deletes it and downloads
   it again.

## Where the files live

| | Location | Why |
|---|---|---|
| iOS | `Library/Application Support/<bundle id>/models/`, the directory marked `isExcludedFromBackup` | Not `Caches`: Apple says "the system periodically purges" `tmp` and `Library/Caches`, and "Don't use these directories to exclude nonpurgeable data from iCloud Backup". Large files that can be fetched again belong in Application Support with `isExcludedFromBackup`, which has to be set again whenever a file is recreated. **Confirmed** ([Optimizing your app's data for iCloud Backup](https://developer.apple.com/documentation/foundation/optimizing-your-app-s-data-for-icloud-backup)). A purge of `Caches` would silently undo the whole point: scanning offline. |
| Android | `Context.getNoBackupFilesDir()/models/` | Auto Backup "excludes files in directories returned by `getCacheDir()`, `getCodeCacheDir()`, and `getNoBackupFilesDir()`", and backs up at most 25 MB per app; over that, "the system calls `onQuotaExceeded()` and doesn't back up data". **Confirmed** ([Auto Backup](https://developer.android.com/identity/data/autobackup)). The manifest sets no `allowBackup`, so backup is on. Models in `filesDir` would stop the user's library from being backed up at all. `cacheDir` can be cleared by the system, as on iOS. |

`path_provider` has no getter for `noBackupFilesDir`, so the Android side
needs one line of Kotlin, for example a `noBackupDir` method on the existing
`BundledAssetPlugin` channel (inference). The alternative is
`getApplicationSupportDirectory()` plus `<exclude>` rules in
`dataExtractionRules` / `fullBackupContent`, which is two XML files to keep
right instead of one call.

**Layout:** files are stored by content, `models/blobs/<sha256>.onnx`, plus
`models/sets/<set id>/complete` naming the hashes. A later set that keeps
segnet 308 and the OCR files (as a 617 set would) then downloads only what
changed (see "Upgrades").

## Consent and cellular

**App Store 4.2.3(ii)**, current wording: "If your app needs to download
additional resources in order to function on initial launch, disclose the size
of the download and prompt users before doing so." **Confirmed**
([App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/), fetched
2026-12-15). Stringlings works on initial launch without the models (bundled
library, playback, tuner), so a background download for one feature is
arguably outside the rule's letter (inference). But a silent 162 MB download,
possibly over cellular, is what the rule's spirit is about, and App Review
judges spirit. So **disclose it in-app, and ask before using cellular**:

- **First open, on Wi-Fi:** the download starts. A small, dismissible notice
  in the library says what and how big: "Getting the music-reading models for
  scanning (162 MB) over Wi-Fi. [Pause]". No modal, no blocking.
- **First open, on cellular or in Low Data Mode:** nothing downloads. The
  notice asks: "Scanning needs a one-time download (162 MB). [Wait for Wi-Fi]
  [Download now]". The choice is remembered ("Download over cellular" in
  Settings, off by default).
- **2.5.2** forbids downloading code that "introduces or changes features or
  functionality". Model weights are data that an unchanged, reviewed code path
  reads (the old plan's reading, still ours; inference). Downloading ML models
  after install is common.
- **App Review notes** (`docs/app-store-listing.md`) should say that scanning
  downloads its models on first open, and how big they are, so a reviewer on a
  slow network isn't surprised.

**iOS networking switches** (confirmed, Apple's `URLSessionConfiguration`
docs): `allowsCellularAccess` controls cellular. `allowsConstrainedNetworkAccess
= false` makes a session wait during Low Data Mode, and Apple asks apps to
"put off discretionary tasks until a nonconstrained interface becomes
available". `isDiscretionary` lets the system defer a background transfer
"until the device is plugged in and connected to the network via Wi-Fi";
transfers started while the app is in the background are always treated as
discretionary. **We don't set `isDiscretionary`**: we want the files soon,
and a start from the foreground at launch isn't deferred.

**Google Play:** the Device and Network Abuse policy forbids downloading
executable code ("dex, JAR, .so files") from outside Play
([policy](https://support.google.com/googleplay/android-developer/answer/9888379)).
ONNX weights are data (confirmed policy wording; application inference). Play
has no rule like 4.2.3. Use the same notice and cellular choice on Android, by
the parity rule. On Android, "metered" stands in for cellular.

**F-Droid stays bundled.** A runtime download would carry NonFreeNet (a
maintainer said so; `docs/fdroid.md` on branch `fdroid`). So model delivery is
a **build-time switch**, like the document scanner's:

- `lib/services/omr_model_source.dart` exports either
  `omr_model_source_download.dart` (the default: App Store, Play, dev builds)
  or `omr_model_source_bundled.dart` (F-Droid, today's `bundledAssetPath`
  route). Both give the same API: `ready`, a progress stream, and a resolver.
- `scripts/fdroid_prepare.sh` re-points the export, puts
  `assets/engine/omr_models/` and `ocr_models/` back into `pubspec.yaml`,
  drops the download dependency from `pubspec.yaml`/`pubspec.lock` (as it
  already does for `flutter_doc_scanner`), and deletes the download file.
  `fetch_omr_models.sh` already runs in F-Droid's prebuild.
- Flutter's flavor-conditional assets can't do this: F-Droid builds the same
  `stringlings` flavor as Play (inference from the recipe draft).

## Effect on sizes

| | Today (bundled) | Downloaded | Notes |
|---|---|---|---|
| App Store download | 211.1 MB | **~63 MB** with all five, ~74 MB with the OCR bundled | model-hosting.md §4(a), reconstructed within 0.7 MB of Apple's figure. Under the 200 MB prompt either way |
| Play download (arm64) | ~176–180 MB | **~28–32 MB** with all five, ~40–44 MB with the OCR bundled | **Inference**: today's figure minus the models' compressed size (136.8 + 11.8 MB, gzip). Measure with `bundletool get-size total` |
| Android storage | ~149 MB in the APK + 162 MB cache copy ≈ 311 MB | **162 MB** | The `BundledAssetPlugin` copy disappears, since the downloaded file is read in place |
| iOS storage | 162 MB in the bundle | 162 MB in Application Support | unchanged |
| Data used, first open | 0 | 162 MB, once | At 25 Mbit/s about 52 s; at 10 Mbit/s about 2 min 10 s |

## Upgrades (a new model set, such as 617)

- **The app version pins the set.** A new set means a new immutable release
  (for example `models-homr-308-617`), new pins in a homr_flutter tag, and an
  app update.
- After the update, launch starts the new set's download as above. Stored by
  content, only the files that changed come down: for 617, the encoder and
  decoder, about 24 + 86 MB zipped upstream, so about 120 MB of `.onnx`
  (inference from homr's asset sizes).
- **The old set is deleted once the new set verifies**, and never before.
  The new code can't use the old set: 617 needs a different vocabulary in the
  Dart port (`model-617-evaluation-plan.md`), so homr_flutter would have to
  carry both vocabularies to keep scanning on the old files. Recommended:
  don't. Until the new set lands, scanning shows the same "getting ready"
  state as a first install. The old set is only reclaimed space.
- A set the app no longer names (left over from a downgrade or reinstall) is
  deleted at launch.

## Failure modes and copy outline

| Situation | What the user sees |
|---|---|
| Downloading, scan tapped | Scan sheet: "Getting scanning ready… 64% (104 of 162 MB)". "You can pick your pages now; they'll be read when it's done" (if pages are queued) or simply wait |
| Waiting for Wi-Fi | "Scanning needs a one-time 162 MB download. It will start on Wi-Fi. [Download now over cellular]" |
| Offline, never downloaded | "Scanning needs a one-time download (162 MB). Connect to the internet and it will start by itself." No error tone |
| Checksum mismatch from every mirror | "The download didn't check out. We'll try again later. [Try now]" (logged with the URL and the hash it got) |
| Mirror gone (404 everywhere) | Same copy; this needs an app update (or the Zenodo mirror) |
| Disk full | "Not enough space: scanning needs 162 MB free." Retry once space appears |
| Settings ▸ Scanning models | Status (Ready, 162 MB / Downloading 64% / Waiting for Wi-Fi), [Download over cellular] switch, [Delete] (frees the space; scanning downloads again when next needed), [Download now] |

Copy should say "music-reading models" or "scanning", never "AI".

## Privacy

- The app collects no data ("Data Not Collected"; `docs/privacy.md`; listing
  description "Stringlings collects no data"). The download is an anonymous
  GET with no identifiers, but **GitHub sees the device's IP address** and
  may log it.
- **Apple:** "collect" means data sent off the device that "you and/or your
  third-party partners" can access longer than needed to serve the request.
  Third-party partners are "analytics tools, advertising networks, third-party
  SDKs, or other external vendors whose code you've added to your app".
  **Confirmed** ([App privacy details](https://developer.apple.com/app-store/app-privacy-details/)).
  GitHub is a file host, not code in the app, and we receive nothing, so the
  label can stay "Data Not Collected" (inference).
- **Play Data safety:** "collect" means "transmitting data from your app off a
  user's device", including by libraries; IP addresses are to be disclosed
  "based on their particular usage" ([Data safety](https://support.google.com/googleplay/android-developer/answer/10787469)).
  A plain download from a public host, with nothing retained by us, is in
  practice not declared (inference; a decision below).
- **Either way, say it** in `docs/privacy.md` (and the site's privacy page):
  "To scan music, the app downloads its music-reading models once from GitHub
  (162 MB). GitHub sees your IP address, as with any download; nothing about
  you or your music is sent." Mention the same next to homr's credit on the
  Thanks screen, with the CC BY-SA 4.0 attribution.

## Implementation outline

**Store core (pure Dart, `lib/services/model_store*.dart`).** Manifest,
content-addressed layout, part files, verify (`package:crypto`, streamed, on
an isolate: hashing the 94 MB decoder takes on the order of a second on a
phone, inference), atomic rename, the `complete` marker, cleanup of other sets,
and a state stream (`absent`, `waitingForWifi`, `downloading(bytes, total)`,
`ready`, `failed(reason)`). The store talks to a `ModelTransport` interface,
so its logic is tested headlessly.

**Transport, two choices:**

1. **Dart `HttpClient`** with `Range`. No new dependency, and it works on
   both platforms. But iOS suspends an app ~30 s after it leaves the
   foreground, so the download makes progress only while the app is open
   (inference). It resumes at the next launch.
2. **Native background transfer:** an iOS background `URLSession` and an
   Android WorkManager job, which carry on while the app is suspended or
   closed. That fits "download on first open" best: someone who opens the app
   once and leaves still gets the files. The candidate is
   [`background_downloader`](https://pub.dev/packages/background_downloader)
   9.8.0 (verified publisher bbflight.com, BSD-3-Clause, Android and iOS;
   native `URLSession` on iOS, WorkManager with UIDT jobs on Android 14+;
   pause/resume, progress, `applicationSupport` as a base directory; 511 likes).
   Its README doesn't mention checksums (we verify ourselves), and its
   per-task Wi-Fi requirement needs checking in its parameter docs. Our own
   Swift/Kotlin plugin is the fallback, about a day more.

Recommendation: build the store on transport 1 first (also the test
transport), then add transport 2 for device builds. The F-Droid switch
removes both.

**Wiring.** `omr_service_io.dart` and `title_recognizer_io.dart` take their
resolver from `omr_model_source.dart`. `pubspec.yaml` drops the two model
asset lines. `main.dart` calls `ensure()` after the first frame.

**Dev and tests.**
- Unit tests with a local `HttpServer` and a `file://` mirror: checksum
  mismatch (nothing renamed, next mirror tried); interrupted download then
  resume (`206`); server ignoring `Range` (`200`); 404 on the first mirror;
  disk-full error; an old set deleted only after the new one verifies; a size
  mismatch at launch makes the file download again.
- Dev runs and integration tests must not download 162 MB. A debug-only
  `--dart-define=OMR_MODELS_DIR=<abs path>` makes the store a read-only view of
  that folder: a simulator reads the Mac's disk, and the emulator gets a
  folder pushed to `/data/local/tmp/` (as the title corpus is). `dev_run.sh`
  passes the main checkout's `assets/engine/omr_models` and `ocr_models`.
  `chord_scan_test`, `title_recognition_test`, `lyric_scan_eval_test` and the
  parity test switch from `OmrModels.inAssetDir(..., bundledAssetPath)` to the
  same resolver. `omr_models_in_place_test.dart` keeps testing the bundled
  route under the F-Droid switch.
- Device checks (Phase 5): first open on Wi-Fi; first open on cellular (the
  notice, no download); airplane mode, then a scan tap; kill the app at 50%
  and relaunch (resume, no restart from zero); Low Data Mode; Settings ▸
  Delete then rescan; an app update that changes the set (a test set id).
  On `dev-iphone-se`, `dev-android-low` (memory while downloading and then
  scanning), and PaperT. Then measure the real sizes: App Store Connect's
  processed size on TestFlight, and `bundletool get-size total` for Play.

## Phases and estimates

| Phase | Work | Estimate |
|---|---|---|
| 0 | Mirror release `models-homr-308-367` and homr_flutter v0.7.2 (model-hosting.md next steps) | in progress; prerequisite |
| 1 | Store core, `HttpClient` transport, unit tests | 1 day |
| 2 | Wiring, `omr_model_source` façade, pubspec, `OMR_MODELS_DIR` for dev and integration tests, `fdroid_prepare.sh` switch | 1 day |
| 3 | Background transport (iOS and Android), cellular and Low Data Mode policy, backup exclusion, Android `noBackupFilesDir` | 1–1.5 days |
| 4 | UX: library notice, Scan sheet states and page queue, Settings row; privacy policy, Thanks screen, listing and App Review notes | 1 day |
| 5 | Device checks on both platforms, TestFlight and Play size measurements | 1 day |
| | **Total** | **about 5–6 days** of agent sessions, plus the user's device and store checks |

Phases 1–2 alone already shrink the stores' downloads (with a foreground-only
download). Phase 3 is what makes "first open" reliable.

## Decisions for the user

1. **Consent on Wi-Fi:** start by itself with a visible notice (recommended),
   or always ask with one tap at first open?
2. **Cellular:** wait for Wi-Fi by default, with a "Download now over
   cellular" button and a Settings switch (recommended)? Or allow cellular by
   default?
3. **OCR models:** download them too (recommended: one set, ~63 MB iOS app),
   or keep them bundled (~74 MB)?
4. **Transport:** `background_downloader` (recommended), own small plugins, or
   foreground-only `HttpClient`?
5. **App mirror list:** our release only (plus Zenodo later; recommended), or
   also upstream ModelScope for the OCR files?
6. **Upgrade gap:** accept that scanning is unavailable after an app update
   until the new set has downloaded (recommended), rather than carry two
   vocabularies in homr_flutter?
7. **Play Data safety:** declare nothing and explain it in the privacy policy
   (recommended), or declare the IP address as shared with a service provider?

## Sources

- Apple: [App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/) 4.2.3, 2.5.2 (fetched 2026-12-15);
  [Optimizing your app's data for iCloud Backup](https://developer.apple.com/documentation/foundation/optimizing-your-app-s-data-for-icloud-backup);
  `URLSessionConfiguration`: [allowsCellularAccess](https://developer.apple.com/documentation/foundation/urlsessionconfiguration/allowscellularaccess),
  [allowsConstrainedNetworkAccess](https://developer.apple.com/documentation/foundation/urlsessionconfiguration/allowsconstrainednetworkaccess),
  [isDiscretionary](https://developer.apple.com/documentation/foundation/urlsessionconfiguration/isdiscretionary);
  [App privacy details](https://developer.apple.com/app-store/app-privacy-details/).
- Android: [Auto Backup](https://developer.android.com/identity/data/autobackup) (25 MB, excluded directories).
- Google Play: [Device and Network Abuse](https://support.google.com/googleplay/android-developer/answer/9888379);
  [Data safety](https://support.google.com/googleplay/android-developer/answer/10787469).
- [`background_downloader`](https://pub.dev/packages/background_downloader) on pub.dev (9.8.0, read 2026-12-15).
- Range support: `curl -I -r 0-99` on a homr release asset, 2026-12-15 (302, then 206 with `Accept-Ranges: bytes`).
- In this repo: `docs/model-hosting.md`; `lib/services/omr_service_io.dart`,
  `title_recognizer_io.dart`, `bundled_asset_path_io.dart`; homr_flutter v0.7.1
  `lib/src/inference/omr_models.dart`; `docs/fdroid.md` on branch `fdroid`.
