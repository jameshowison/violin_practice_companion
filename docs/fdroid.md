# F-Droid

Getting Stringlings into the main F-Droid repository. Started 2026-12-15.

Throughout, **confirmed** means an F-Droid document or an fdroiddata recipe
says so (linked); **inference** is our reading where nothing says it outright.
fdroiddata was read at master `201f928` (2026-12-15).

## Building without Play Services

F-Droid accepts no proprietary dependencies, and the Android app has exactly
one: `flutter_doc_scanner`, whose Android side depends on
`com.google.android.gms:play-services-mlkit-document-scanner` (and through it
ML Kit, `play-services-base`/`basement`/`tasks` and Firebase's component
libraries). It is used for one thing only, the Scan screen's camera button
(`OmrImageSource.camera`).

The seam is `lib/services/doc_scanner.dart`, which exports one of two files
with the same API, `scanDocumentPages()`:

- `doc_scanner_gms.dart` (Play, App Store, and every normal build): the system
  document scanner, ML Kit's on Android and VisionKit's on iOS. It is the only
  file that imports `flutter_doc_scanner`.
- `doc_scanner_none.dart` (F-Droid): a plain photo from the system camera app
  through `image_picker` (`ImageSource.camera`). `omr_service_io.dart` then
  crops it in uCrop exactly as it crops a photo picked from the library. The
  user loses the scanner's edge detection and perspective correction, and
  frames the music in the cropper instead. Photos, files and shared pages are
  unaffected.

`bash scripts/fdroid_prepare.sh` makes the switch. It deletes the
`flutter_doc_scanner` line from `pubspec.yaml` and its entry from
`pubspec.lock`, points `doc_scanner.dart` at the stub, deletes
`doc_scanner_gms.dart`, and runs `flutter pub get --enforce-lockfile`. F-Droid
resolves with that flag, which refuses a lock that doesn't match the pubspec
exactly, so the edited lock is checked and no other package's version can
move. (Left with the committed lock, it fails.) It is idempotent, and
F-Droid's recipe runs it in `prebuild`. Then build as usual
(`bash scripts/android_build.sh --release`). It edits tracked files; undo with
`git checkout -- pubspec.yaml pubspec.lock lib/services/ && flutter pub get`.

Check that nothing proprietary is left (needs a JDK; Android Studio's will do,
`export JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"`):

```bash
cd android && ./gradlew :app:dependencies \
  --configuration stringlingsReleaseRuntimeClasspath | grep -iE 'gms|firebase|mlkit'
```

That prints nothing after `fdroid_prepare.sh`. Before it, it lists
`play-services-mlkit-document-scanner`, `play-services-base`/`basement`/`tasks`,
`com.google.mlkit:common` and five `com.google.firebase` libraries. (Adding
`play` to the pattern also matches Media3's `exoplayer`, which is open source.)

One `gms` name is left in the merged manifest, and it isn't a dependency:
image_picker_android declares a disabled stub service,
`com.google.android.gms.metadata.ModuleDependencies`, to ask Play Services
for the backported photo picker on old Android versions. It has no code
behind it in the APK (the dex files have no `com/google/android/gms` class),
and it is in every build that uses image_picker.

## Verovio from source

F-Droid refuses prebuilt binaries in the source. The engraver,
`verovio_flutter` 0.3.1 (LGPL-3.0), ships its Android library prebuilt
(`android/src/main/jniLibs/{arm64-v8a,x86_64}/libverovio_flutter.so`) and
leaves out the Verovio sources it was built from. So the app vendors it, as
it does `jovial_svg`: `packages/verovio_flutter`, a path dependency of the app
and of `score_view`, with the jniLibs deleted and Gradle building the library
from source (`android/build.gradle` → `src/CMakeLists.txt`). Every Android
build does this, so F-Droid needs no extra step for it, and what developers
run is what F-Droid builds. The changes against upstream are listed in
`packages/verovio_flutter/CHANGELOG.md` (0.3.1+vpc.1).

**Which Verovio.** 6.2.1, commit `8d42439dc9231f6c87779287b542febcb3d609b3`
(tag `version-6.2.1`). Three sources agree: verovio_flutter's tag `v0.3.1`
pins its `third_party/verovio` submodule there, its CHANGELOG names that
commit since 0.1.1, and the prebuilt `.so` reports the version suffix
`-8d42439` (Verovio appends its git commit). The headless WASM toolkit in
`tool/verovio/` is 6.2.0; the device engraver never was.

**Where the sources come from.** Verovio's tree is 38 MB, so it isn't
committed. `src/CMakeLists.txt` takes, in order: `VEROVIO_SOURCE_DIR` (an
environment variable, or `-Pverovio.sourceDir=` to Gradle), upstream's
submodule path `third_party/verovio` if present, or else GitHub's archive of
the pinned commit (6 MB), checked against its SHA-256. A git submodule was
the alternative; it would make every clone and worktree run
`git submodule update --init` (another worktree trap) and fetch Verovio's
history, where the archive is one checked download per build directory.

**Build cost.** The first Android build compiles Verovio once per ABI
(arm64-v8a, x86_64; upstream's two) with ThinLTO, then Gradle keeps it in
`packages/verovio_flutter/android/.cxx/`: about 2½ minutes per ABI on this
Mac, measured outside Gradle. Only the ABIs Flutter is building for are
compiled (`--target-platform`, and `flutter run` sets it), so
`flutter build apk --target-platform android-arm64` compiles Verovio once.
Debug and profile builds are optimised too (the CMake file sets `-O3`
whatever the build type), as the prebuilt was.
`-Pverovio.abis=arm64-v8a,armeabi-v7a,x86_64` would add 32-bit ARM, which
upstream never shipped, so 32-bit devices have never engraved.

**iOS is unchanged**: still upstream's prebuilt `VerovioFFI.xcframework`.
It isn't committed either; the podspec runs `ios/fetch_framework.sh` at
`pod install`, which copies it from the pub cache or downloads the 0.3.1
archive (checked against pub's sha256).

**Checking it.** `bash scripts/build_verovio_android.sh --compare` builds the
same library outside Gradle, from fresh clones of Verovio at the pin and of
verovio_flutter at `v0.3.1` (it first checks that the vendored FFI sources
match that tag), with the NDK Flutter uses (`flutter.ndkVersion`), into
`build/verovio_android/<abi>/`. `--compare` then checks its exported FFI
symbols against the published prebuilt in the pub cache. `--jnilibs DIR`
copies the results into a plugin's jniLibs.

**The recipe.** Nothing Verovio-specific is required: the Gradle build
compiles it, downloading the checked archive at configure time. To build
without that download, add Verovio as a srclib (fdroiddata needs a
`srclibs/Verovio.yml` for `https://github.com/rism-digital/verovio`, if it
has none yet) and point the build at it, on the `flutter build` line itself
so that the variable reaches Gradle whatever shell runs it:

```yaml
srclibs:
  - Verovio@8d42439dc9231f6c87779287b542febcb3d609b3
build:
  - VEROVIO_SOURCE_DIR=$$Verovio$$ flutter build apk --release
    --target-platform android-arm64 ...
```

(or pass `-Pverovio.sourceDir=$$Verovio$$` to Gradle). Don't `scandelete`
anything for Verovio: no binary is left in the tree. If the app ever goes
back to the hosted package, the fallback is the recipe deleting its jniLibs
from the pub cache and running `scripts/build_verovio_android.sh --abis
arm64-v8a --jnilibs
<pub-cache>/hosted/pub.dev/verovio_flutter-0.3.1/android/src/main/jniLibs`
in `build:`, not `prebuild:`, since `scandelete` runs after `prebuild` and
would delete the result.

## Policy findings

### 1. APK size

- **No size limit in the policy** (confirmed). The
  [Inclusion Policy](https://f-droid.org/docs/Inclusion_Policy/) says nothing
  about size. The "100 MB" often quoted is Google Play's old APK limit, cited
  in F-Droid's [2017 OBB post](https://f-droid.org/2017/02/20/f-droid-supports-apk-expansion-files-aka-obb.html),
  not an F-Droid rule.
- **A maintainer on a bundled 150 MB model: "size is not an issue, maybe
  license"** (confirmed; Licaon_Kter, October 2026,
  [forum](https://forum.f-droid.org/t/34915)).
- **Precedent: Mobile Maia** (`com.dash1971.maia_chess`, Flutter, in
  fdroiddata) ships a universal APK of **552 MB** with a bundled ONNX model
  ([forum](https://forum.f-droid.org/t/34788), post 11; recipe
  `metadata/com.dash1971.maia_chess.yml`). Our 308 MB is smaller.
- **Per-ABI splits: usual, not required** (confirmed by practice). Many Flutter
  recipes build one ABI per Build entry with `--split-per-abi
  --target-platform …` and a `VercodeOperation` (LocalSend, Saber, Fractal
  Forge); Immich and Mobile Maia build universal APKs.
- **We should build arm64-v8a only** (inference, our constraint):
  `verovio_flutter` 0.3.1 ships `libverovio_flutter.so` for arm64-v8a and
  x86_64 only, so an armeabi-v7a APK could not draw a score. In the 1.1.0
  release APK the per-ABI native code is 50 MB (arm64), 37 MB (v7a) and
  56 MB (x86_64), and the assets ~170 MB, so an arm64 APK is about 215 MB.
  An x86_64 entry (Chromebooks) can be added later as `4000 + %c`.

### 2. Pretrained models (homr's ONNX, PaddleOCR's ONNX)

- **The policy doesn't mention models.** Its asset rule is that "all assets
  need to have valid legal licenses" ([Inclusion Policy](https://f-droid.org/docs/Inclusion_Policy/)).
  [NonFreeAssets](https://f-droid.org/docs/Anti-Features/#NonFreeAssets) is
  for assets under licences that restrict commercial use or derivatives
  (confirmed). In a 2025 thread a contributor reads it as: a model under a
  non-free licence is NonFreeAssets, a free one is no anti-feature
  ([forum](https://forum.f-droid.org/t/33279), post 9). There is no formal
  "libre AI" policy (same thread).
- **Bundled and freely licensed is accepted, with no anti-feature**
  (confirmed by precedent):
  - Mobile Maia bundles an **AGPL-3.0 ONNX model**, verifies its SHA-256 in
    prebuild, and carries no AntiFeatures (`com.dash1971.maia_chess.yml`).
  - MakeACopy (`de.schliweb.makeacopy`) bundles **PaddleOCR v5** models
    (converted to ncnn) and `scanignore`s `app/src/main/assets/paddleocr/v5`,
    with no AntiFeatures.
- **Downloading at runtime costs an anti-feature**: "most apps download models
  (you'll get NonFreeNet for that)" (confirmed,
  [forum](https://forum.f-droid.org/t/34915), post 2). We bundle, so this
  doesn't arise.
- **Fetched in prebuild vs committed: fetching is fine** (confirmed by
  precedent): Mobile Maia pulls its model with `git lfs pull` and checks a
  pinned SHA-256; Immich downloads a jar from Maven Central in prebuild. Our
  `scripts/fetch_omr_models.sh` already pins every SHA-256 (in homr_flutter
  v0.7.2's `tool/fetch_models.py`). The ONNX files are not flagged by the
  scanner: Mobile Maia had to *drop* a `scanignore` for its `.onnx`, because
  an unused `scanignore` fails the build ([forum](https://forum.f-droid.org/t/34788), post 8).
- **Our licences:** homr's code is AGPL-3.0 (`liebharc/homr`) and its model
  weights are now CC BY-SA 4.0 (we ship them unchanged, with attribution);
  RapidOCR's PP-OCRv5 ONNX conversions are Apache-2.0. All free (inference:
  no anti-feature).
- **ONNX Runtime from Maven Central** (`com.microsoft.onnxruntime:onnxruntime-android`,
  pulled in by `flutter_onnxruntime` 1.8.0): accepted in practice. Mobile
  Maia uses exactly this artifact (its `android/app/build.gradle.kts`). The
  policy allows prebuilt FLOSS binaries from Maven Central (confirmed). Many
  other recipes build ONNX Runtime from source (Ente, the sherpa-onnx apps),
  so a reviewer *could* ask for that (inference).

### 3. GeneralUser GS soundfont

- Its licence (`assets/engine/licenses/generaluser_gs.txt`) allows use
  "without restriction … private or commercial" and allows modifying the bank.
  So it isn't non-commercial or no-derivatives, the two cases
  [NonFreeAssets](https://f-droid.org/docs/Anti-Features/#NonFreeAssets)
  names (inference: **acceptable, no anti-feature**).
- The licence admits the author can't be "100% sure where all of the samples
  originated". A reviewer might raise that (inference). Contrast TiMidity AE
  (`com.xperia64.timidityae`), which got NonFreeAssets for a soundfont
  licensed "Distribute freely. Don't disassemble.", a no-derivatives term
  GeneralUser GS doesn't have (confirmed).
- It is not a standard SPDX licence. Fine for an asset: "non-functional assets
  … can utilize less restrictive licenses" ([Inclusion Policy](https://f-droid.org/docs/Inclusion_Policy/)).
- The licence asks people "not [to] link directly to my download files" when
  featuring it on a website. The recipe downloads from the author's own GitHub
  repository (`mrbumpy409/GeneralUser-GS`), pinned to a commit. That is a
  build input, not a web link (inference); ask the author if in doubt.

### 4. Flutter recipes in fdroiddata today

- **Flutter SDK:** the `flutter` srclib (`srclibs/flutter.yml`, a clone of
  github.com/flutter/flutter). Pin it either as `flutter@<tag>` (older Immich
  entries) or as `flutter@stable` plus a checkout of the version read from
  the source (`git -C $$flutter$$ checkout -f $flutterVersion`, as current
  Immich and Mobile Maia do). Some apps instead keep Flutter as a git
  submodule (LocalSend, Saber). The Flutter SDK's prebuilts are allowed by
  policy (confirmed). Ours: **Flutter 3.44.1** (Dart 3.12.1), pinned in the
  repo's `.fvmrc` (FVM's format) since 2026-12-16; see "Flutter version"
  below.
- **Pub cache:** every recent recipe sets `export PUB_CACHE=$(pwd)/.pub-cache`,
  runs `flutter config --no-analytics` and `flutter pub get
  --enforce-lockfile` in prebuild, and puts `.pub-cache` under `scandelete`
  (confirmed: Immich, Saber, LocalSend, Mobile Maia). The scan runs after
  prebuild, so anything pub fetched is scanned.
- **Pub git dependencies** (homr_flutter at tag v0.7.2, a public repo) are
  fetched by `pub get` like hosted ones. The lockfile pins the commit
  (`06a3498…`), so `--enforce-lockfile` keeps it fixed (inference; nothing
  special in any recipe).
- **Play Core / deferred components:** the F-Droid APK scanner rejects
  `com/google/android/play/core/...` classes, which Flutter's embedding
  references for deferred components (confirmed, Mobile Maia,
  [forum](https://forum.f-droid.org/t/34788), posts 8–11; Fractal Forge's
  MaintainerNotes). The accepted fix is **R8 minification in release**, which
  strips them. Our 1.1.0 release APK has no `play/core` classes left
  (checked with `strings` on its `classes.dex`). It does have
  `com/google/android/gms` and `com/google/mlkit`, all from
  `flutter_doc_scanner`, which the Play-Services-free branch removes.
- **JitPack:** `image_cropper` (uCrop `com.github.Yalantis:ucrop:2.2.11`) and
  `flutter_js` (`com.github.fast-development.android-js-runtimes:fastdev-jsruntimes-quickjs:0.3.6`)
  add `https://jitpack.io`. JitPack is on the policy's trusted list (confirmed),
  but "those binaries must still be freely licensed". uCrop is Apache-2.0.
  The QuickJS runtime AAR carries a prebuilt `libfastdev_quickjs_runtime.so`.
  No recipe in fdroiddata uses `flutter_js` or `fastdev`, so there's no
  precedent; a reviewer may ask for it to be built from source (inference,
  the main dependency risk after Verovio).
- **Gradle productFlavors:** build only `stringlings` with `flutter build apk
  --flavor stringlings` (Mandolings and Windlings stay out). There is no
  separate `gradle:` key for Flutter builds.
- **NDK:** pin it with `ndk:`. An unpinned `flutter.ndkVersion` broke Mobile
  Maia's reproducibility ([forum](https://forum.f-droid.org/t/34788), post 3).
  Flutter 3.44.1's default is 28.2.13676358 (`r28c`). Our own CMake build
  (Rubber Band) asks for CMake 3.22.1, installed with `sdkmanager` (as
  MakeACopy does).
- **Reproducible builds vs F-Droid signing:** by default F-Droid builds and
  signs with **its own key**. Reproducible builds let it publish the
  developer-signed APK instead, if its rebuild matches the one at `Binaries:`,
  restricted by `AllowedAPKSigningKeys`
  ([Reproducible Builds](https://f-droid.org/docs/Reproducible_Builds/),
  [Build Metadata Reference](https://f-droid.org/docs/Build_Metadata_Reference/#AllowedAPKSigningKeys)).
  That can't make the F-Droid APK update a Play install: Play re-signs with
  Google's app-signing key (docs/google-play.md). So it only matters if we also
  publish our own signed APKs (e.g. on GitHub). Recommendation: **start with
  F-Droid signing**, and consider reproducibility later.

### 5. Paid on Play, free on F-Droid

- Nothing in the [Inclusion Policy](https://f-droid.org/docs/Inclusion_Policy/)
  concerns price elsewhere (confirmed). It is common (e.g. Conversations,
  `eu.siacs.conversations`, is paid on Play and free on F-Droid).
- What does draw an anti-feature is **promoting** the paid Play version from
  inside the app: Key Mapper got `Ads` ("Promote paid version on Google
  Play"), Inure got `NonFreeAdd` for promoting its non-libre paid version (confirmed, their recipes). Stringlings has
  no store links in `lib/` (checked), so keep it that way.
- **Same package id on both stores is allowed**. The policy only requires an
  id that is unique *within F-Droid* and recommends one from a domain you own
  (confirmed). `app.stringlings` meets both. Installs from the two stores have
  different signers, so neither can update the other; users have to uninstall
  to switch. **Recommendation: keep `app.stringlings`.** A separate id
  (`app.stringlings.fdroid`) would let both be installed side by side, but it
  would split one app into two identities for no benefit to users.
- **Donations:** the recipe can carry `Donate:` (https, taler, bitcoin,
  litecoin URLs), `Liberapay:` or `OpenCollective:`
  ([Build Metadata Reference](https://f-droid.org/docs/Build_Metadata_Reference/#Donate)).
  The link must be one the developer publishes (README, FUNDING.yml,
  funding.json or the website). There is none today, so the draft leaves it out.

## Metadata

The store text lives in the source repo, where F-Droid reads it
(fastlane layout, [All About Descriptions, Graphics, and Screenshots](https://f-droid.org/docs/All_About_Descriptions_Graphics_and_Screenshots/)):

```
fastlane/metadata/android/en-US/
  title.txt               Stringlings
  short_description.txt   79 of 80 characters
  full_description.txt    ~2.7 of 4000 characters
  changelogs/11.txt       first F-Droid release, ≤500 characters
```

It is adapted from `docs/app-store-listing.md`: no store or pricing talk, all
six instruments, free software and the licences named, and a line saying the
F-Droid build has no Google document scanner. Like every file in this repo it
names no method or edition (CLAUDE.md, "Content and copyright").

**Changelog file name vs versionCode (decided).** F-Droid looks changelogs
up by the APK's versionCode. `--split-per-abi` would make the arm64 APK's
2000 + N, so the build doesn't use it: `fdroid_prepare.sh` sets
`stringlings.fdroid=true` in `android/gradle.properties`, and
`android/app/build.gradle.kts` then leaves the other ABIs' libraries out of
the APK (`packaging.jniLibs.excludes`; `ndk.abiFilters` doesn't work, since
Flutter's Gradle plugin clears it and puts its three ABIs back) and adds the
package id suffix `.fdroid`. Measured: 212 MB, `native-code: 'arm64-v8a'`. The versionCode stays pubspec's build
number, so build 11's changelog is `changelogs/11.txt`. F-Droid reads the
fastlane text from the commit it builds: the v1.2.1+11 commit still has the
same text as `changelogs/10.txt` (renamed after the tag), so the first
release may show no "what's new"; the description is the same either way.

**Instruments (decided 2026-12-15).** The recipe builds with
`--dart-define=EXPERIMENTAL_INSTRUMENTS=true`, so F-Droid offers the recorder
and Irish flute that App Store and Play production installs hide (README,
"Instruments still being tried out are TestFlight-only"). F-Droid users are
treated as a testing community, like TestFlight's and Play's testers: people
who expect some beta features. The description and changelog already list all
six, and say the newer instruments want feedback.

**Package id: `app.stringlings.fdroid` (decided 2026-12-15).** A separate id
from Play's `app.stringlings`, from the same Gradle switch, so the two install
side by side and neither claims to update the other (F-Droid signs with its
own key, Play with Google's). A user moving between them starts with an empty
library; a `.stringlings` export carries pieces across.

**Images.** `test/repo_content_policy_test.dart` allows
`fastlane/metadata/android/` (2026-12-15) for the icon and screenshots of the
app itself.
- **Icon (decided 2026-12-15):** the F-Droid build has its own launcher icon,
  the stringlings in Android green (`#3DDC84`) with two antennae, a nod to the
  Android robot (CC BY 3.0) without copying it. No "DROID" text: that word is
  a Lucasfilm trademark. `scripts/gen_app_icons.sh` renders it (the `droid`
  option of `scripts/app_icon/stringlings_icon.mjs`; `--fdroid-only` for just
  these) into `android/app/src/fdroid/res/` (legacy icon and adaptive
  foreground; background and launch images are shared), which
  `build.gradle.kts` lays over the stringlings flavor only when
  `stringlings.fdroid=true`, and into the 512×512 opaque listing icon
  `fastlane/metadata/android/en-US/images/icon.png`. Checked on PaperT, beside
  the Play app's icon.
- **Screenshots (2026-12-15):** six captioned phone screenshots of the
  Android app in `fastlane/metadata/android/en-US/images/phoneScreenshots/`,
  the same set as Play's, taken on the `shots-android` emulator (README,
  "Android store screenshots"). Not the iPhone frames in
  `docs/images/site/`: those show the Dynamic Island and the iOS cropper.
  The F-Droid client's Latest tab shows only apps with at least one
  screenshot or feature graphic, and F-Droid reads them from the commit it
  builds, so they arrive with the first tag after they're committed
  (`v1.2.1+12` or later). A feature graphic is optional and not made yet.

## Recipe

Draft: [`docs/fdroid/app.stringlings.fdroid.yml`](fdroid/app.stringlings.fdroid.yml),
annotated line by line. It goes to fdroiddata as
`metadata/app.stringlings.fdroid.yml` once the open items below are settled.
fdroiddata's `rewritemeta` strips the comments.

What it does, in order:
1. **srclibs** `flutter@stable` (checked out at `.fvmrc`'s version by the
   first prebuild lines; the submitted recipe still says `flutter@3.44.1`)
   and `Verovio@8d42439…` (version-6.2.1, the
   commit verovio_flutter 0.3.1 pins); `rm: ios`; `ndk: r28c`.
2. **prebuild:** pub cache inside the build dir, `flutter config
   --no-analytics`, `scripts/fdroid_prepare.sh` (drops `flutter_doc_scanner`,
   resolves with `--enforce-lockfile`, sets the Gradle switch), a constant
   `lib/build_info.dart` (the dev script stamps the clock time),
   `scripts/fetch_omr_models.sh`, the soundfont, and CMake 3.22.1.
3. **scandelete** `.pub-cache`: prebuilt `.so`/`.jar` files in plugin
   packages are removed. Verovio is no longer one of them: it is vendored
   (`packages/verovio_flutter`) and compiled by Gradle in `build:`.
4. **build:** `VEROVIO_SOURCE_DIR=$$Verovio$$ flutter build apk --release
   --flavor stringlings --target-platform android-arm64
   --dart-define=EXPERIMENTAL_INSTRUMENTS=true`, output
   `app-stringlings-release.apk`, package `app.stringlings.fdroid`, arm64-v8a
   only.
5. **Updates:** `UpdateCheckMode: Tags ^v[0-9.]+\+[0-9]+$` (our tags look like
   `v1.2.1+11`), version and versionCode from `pubspec.yaml` unchanged.
   `AutoUpdateMode` copies the last build entry, `--dart-define` included.

**`fetch_omr_models.sh` on the build server (checked by reading it):** it
needs no `../homr_flutter` sibling. Without one it downloads every model
(homr's three and PaddleOCR's two) from our own immutable GitHub release,
`jameshowison/homr_flutter`, tag `models-homr-308-367` (published
2026-12-15, with `SHA256SUMS` and the weights' licences). Only if a file
fails there does it fall back to the upstream hosts: homr's release
(`liebharc/homr`, tag `onnx_checkpoints`, which no longer has the pinned 367
encoder/decoder) and RapidOCR on `modelscope.cn`. Every file is checked
against the SHA-256 that homr_flutter v0.7.2 pins, and a file that doesn't
match is never kept; if no host serves the right bytes the build fails. It
needs `python3` (standard library only) and `flutter` on `PATH`. It runs its
own `flutter pub get` (a no-op after the locked one). A fresh fetch from our
release was checked on 2026-12-15.

**Soundfont:** upstream (`github.com/mrbumpy409/GeneralUser-GS`) has no tags
or release assets. `scripts/fetch_soundfont.sh`, which the recipe runs, pins
commit `97049183…` ("Update SoundFont to v2.0.3", 2026-02-23) and the file's
SHA-256 `9575028c…`, which matches the copy in `../GeneralUser-GS`.
`scripts/subset_soundfont.py` is deterministic: run on that download with the
README's `--keep` list, it gives exactly the bundled bank (`61ec6045…`,
3.9 MB), so the script checks that too. (Until 2026-12-16 these steps were
inline in the recipe; linsui asked for a script.)

**Submitted 2026-12-15:** [fdroiddata!62549](https://gitlab.com/fdroid/fdroiddata/-/merge_requests/62549),
"New app: Stringlings", from the fork `gitlab.com/jameshowison/fdroiddata`,
branch `app.stringlings.fdroid` (recipe plus `srclibs/Verovio.yml`). Its CI
passed every job: `fdroid build` made `app.stringlings.fdroid:11` from
`f132c82` (212 MB, ~18 min including the NDK download and Verovio). The
fork's CI ran only after the GitLab account was identity-verified. The token
for `glab` and pushes is in 1Password (howison-ssh-stuff, "GitLab API",
field `credential`); pass it as `GITLAB_TOKEN` per command, never
`glab auth login`. **rewritemeta trap:** CI fails on any formatting
difference, and the fold width depends on fdroidserver and ruamel.yaml
(2.4.6, master and CI's all differed). CI is master with Debian trixie's
ruamel.yaml 0.18.10, so check locally with
`uvx --with 'ruamel.yaml==0.18.10' --from git+https://gitlab.com/fdroid/fdroidserver.git fdroid rewritemeta`
in a scratch fdroiddata layout, and take its fold. (The first recipe kept
every line under 80 columns with one-use shell variables; linsui asked for
them to go, 2026-12-16.) Verovio stays a srclib unless a reviewer asks
for a submodule (decided 2026-12-15).

**Flutter version.** linsui asks Flutter apps, in almost those words, to
"pin the flutter version in your repo and extract it"
(`templates/build-flutter.yml`), and our first recipe pinned
`flutter@3.44.1` in fdroiddata, which auto-update would carry past a Flutter
upgrade. The pin is now `.fvmrc` (`{"flutter": "3.44.1"}`). Reading it is the
commonest form in fdroiddata (about 40 recipes):
`grep flutter .fvmrc | cut -d ":" -f2 | cut -d "\"" -f2`, then
`git -C $$flutter$$ checkout -f` that version of a `flutter@stable` srclib.
`scripts/check_flutter_version.sh` (run by `android_build.sh` and
`play_build.sh`) warns when the Flutter on PATH differs, so the stores and
F-Droid build from the same one. To move Flutter, upgrade and edit `.fvmrc`
in the same commit.

**In the merge request since 2026-12-16:** the recipe builds `d4233f0`, an
untagged commit whose pubspec is still `1.2.1+11`, so both changes (the
`.fvmrc` checkout and the ACCESS_NETWORK_STATE removal) went in without a new
release. A full hash is what reviewers ask for anyway. A reviewer's request
is answered the same way: make the change upstream, point `commit:` at it,
push to the same merge request (never a new one), and comment once CI is
green, rather than promising it for a later tag.

**What the reviewer is likely to ask next** (from linsui's 1,327 comments
on 400 recent new-app MRs, read 2026-12-16; inference, not policy):
- **Reproducible builds:** asked of nearly everyone (`Binaries` +
  `AllowedAPKSigningKeys`); a refusal is accepted only for a concrete
  technical reason. Ours ("Play re-signs") is weak, since the F-Droid build
  has its own id anyway. Decide before it's asked: commit to it for a later
  release, or name the real obstacle (Verovio's native build, the
  template's fixed build path, a 200 MB APK).
- **ABI split:** a stock note for Flutter apps. We explained arm64-only (no
  32-bit Verovio); an x86_64 entry could still be asked for.
- **Soundfont prebuild steps:** the longest, data-only part of the
  prebuild. linsui steered engender to "put data files in scanignore, no
  need to re-download them", so committing the 3.9 MB subset (gitignored
  today) or moving the steps into a script may be suggested.
- Already fine: R8 full mode, `--enforce-lockfile`, full commit hash,
  Fastlane metadata, Verovio as a srclib.
- Once satisfied, linsui posts "mostly ready… we'll test it later"; then
  the queue waits on volunteer testers.

**Updating the merge request** (a reviewer's change, before it merges):
clone the fork shallowly (`git clone --depth 1 -b app.stringlings.fdroid
https://gitlab.com/jameshowison/fdroiddata.git`), edit
`metadata/app.stringlings.fdroid.yml`, mirror the change in the annotated copy
here, and push without saving the token:
`T=$(op read 'op://howison-ssh-stuff/GitLab API/credential'); git -c
http.extraHeader="Authorization: Basic $(printf 'oauth2:%s' "$T" | base64)" push`.
Each push runs the fork's pipeline again (the build takes ~18 min); read job
logs with `GITLAB_TOKEN=$T glab api projects/<id>/jobs/<job>/trace`. Its
description and reviewer notes are on the merge request itself (edit with
`glab api -X PUT projects/fdroid%2Ffdroiddata/merge_requests/62549`). Don't
rebase unless there's a conflict (their template asks). Comments email the
owner (GitLab notifications: participating, subscribed). After it merges,
new `v*+N` tags are picked up automatically; the recipe needs editing only
when the build changes.

**Open items (some settled by the submission):**
- ~~`commit:`~~ done: v1.2.1+11 (`f132c82`), the build sent to App Review
  and Play's closed test on 2026-12-15, is the first tag with both
  `scripts/fdroid_prepare.sh` and the Verovio step.
- fdroiddata has no `srclibs/Verovio.yml` (checked 2026-12-15), so the merge
  request adds one, from [`docs/fdroid/srclib-Verovio.yml`](fdroid/srclib-Verovio.yml).
  Without the srclib, CMake downloads the pinned archive at configure time,
  which the build server may not allow.
- ~~Run `fdroid build`, `fdroid lint` and `fdroid scanner`~~ done: the fork's
  CI passed all three, and its `check apk` job too.
- `flutter_js`'s prebuilt QuickJS runtime from JitPack may need a
  from-source answer if a reviewer asks.
- **ACCESS_NETWORK_STATE** (flagged in the MR's code quality report) came
  from Media3 (ExoPlayer), for streaming bandwidth estimates. The F-Droid
  build removes it (`android/app/src/fdroid/AndroidManifest.xml`, added to
  the source set only when `stringlings.fdroid=true`); Media3 catches the
  `SecurityException` and reports an unknown network type (checked in the
  1.9.2 bytecode). The Play build keeps it: ML Kit's `datatransport` there
  calls `getActiveNetworkInfo()` unguarded. Tested
  2026-12-16: the F-Droid APK played a rendered score through ExoPlayer on
  dev-android (AudioTrack started, no SecurityException or ExoPlayer error).
- A snackbar in `lib/widgets/alignment_rating.dart` tells the user that
  "TestFlight will offer to send" a screenshot. That's wrong on Android
  (cosmetic; not an F-Droid rule).
