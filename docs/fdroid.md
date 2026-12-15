# F-Droid

Getting Stringlings into the main F-Droid repository. Started 2026-12-15.
Other sections ("Building without Play Services", "Verovio from source") are
written on their own branches.

Throughout, **confirmed** means an F-Droid document or an fdroiddata recipe
says so (linked); **inference** is our reading where nothing says it outright.
fdroiddata was read at master `201f928` (2026-12-15).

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
  v0.7.1's `tool/fetch_models.py`). The ONNX files are not flagged by the
  scanner: Mobile Maia had to *drop* a `scanignore` for its `.onnx`, because
  an unused `scanignore` fails the build ([forum](https://forum.f-droid.org/t/34788), post 8).
- **Our licences:** homr and its released weights are AGPL-3.0 (`liebharc/homr`);
  RapidOCR's PP-OCRv5 ONNX conversions are Apache-2.0. Both free (inference:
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
  policy (confirmed). Ours: **Flutter 3.44.1** (Dart 3.12.1), pinned as
  `flutter@3.44.1` in the draft.
- **Pub cache:** every recent recipe sets `export PUB_CACHE=$(pwd)/.pub-cache`,
  runs `flutter config --no-analytics` and `flutter pub get
  --enforce-lockfile` in prebuild, and puts `.pub-cache` under `scandelete`
  (confirmed: Immich, Saber, LocalSend, Mobile Maia). The scan runs after
  prebuild, so anything pub fetched is scanned.
- **Pub git dependencies** (homr_flutter at tag v0.7.1, a public repo) are
  fetched by `pub get` like hosted ones. The lockfile pins the commit
  (`df3de98…`), so `--enforce-lockfile` keeps it fixed (inference; nothing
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
  changelogs/10.txt       first F-Droid release, ≤500 characters
```

It is adapted from `docs/app-store-listing.md`: no store or pricing talk, all
six instruments, free software and the licences named, and a line saying the
F-Droid build has no Google document scanner. Like every file in this repo it
names no method or edition (CLAUDE.md, "Content and copyright").

**Changelog file name vs versionCode.** F-Droid looks changelogs up by *its*
versionCode, and with `--split-per-abi` the arm64 APK's is 2000 + N (2010 for
build 10). Pick one:
1. Write each release's changelog as `changelogs/20NN.txt`, or both files.
2. Make the build single-ABI without the split. Add a Gradle property that
   sets `ndk { abiFilters }` in `android/app/build.gradle.kts` (Flutter
   respects an app's own abiFilters), so the versionCode stays N, the
   changelog stays `N.txt`, and the recipe drops `VercodeOperation`. This is
   the cleaner option, but it's a code change for whoever owns the Gradle files.

**Images: not committed, because the content guard refuses them.**
`test/repo_content_policy_test.dart` allows images only under
`android/app/src/main/res/`, `ios/Runner/Assets.xcassets/` and `docs/images/`,
so `fastlane/metadata/android/en-US/images/*.png` would fail `flutter test`.
Proposed change (not applied), one line in `_mediaAllowed`:

```dart
  'fastlane/metadata/android/', // store icon and screenshots of the app itself
```

Then:
- **Icon** (512×512, opaque): `sips -z 512 512
  ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-1024x1024@1x.png
  --out fastlane/metadata/android/en-US/images/icon.png`. That's the full
  artwork from `scripts/gen_app_icons.sh`, the same as Android's legacy
  `ic_launcher.png`. Without a file F-Droid takes the icon from the APK, so
  this is optional.
- **Screenshots: TODO.** The only phone screenshots in the repo
  (`docs/images/site/shot-*.jpg`, 552×1200) are captioned iPhone frames with
  the Dynamic Island and iOS controls, and one shows the iOS cropper. They
  would misrepresent the Android app, so they're not reused. Capture a set on
  `dev-android` (1080×2400) following the table in `docs/app-store-listing.md`
  (bundled public-domain pieces only; Marionette `resetUi` first), into
  `images/phoneScreenshots/1.png` … . The F-Droid client's Latest tab shows
  only apps with at least one screenshot or feature graphic.

## Recipe

Draft: [`docs/fdroid/app.stringlings.yml`](fdroid/app.stringlings.yml),
annotated line by line. It goes to fdroiddata as
`metadata/app.stringlings.yml` once the open items below are settled.
fdroiddata's `rewritemeta` strips the comments.

What it does, in order:
1. **srclib** `flutter@3.44.1`; `rm: ios`; `ndk: r28c`.
2. **prebuild:** pub cache inside the build dir, `flutter config
   --no-analytics`, `scripts/fdroid_prepare.sh` (drops `flutter_doc_scanner`),
   `flutter pub get --enforce-lockfile`, a constant `lib/build_info.dart` (the
   dev script stamps the clock time), `scripts/fetch_omr_models.sh`, the
   soundfont, and CMake 3.22.1.
3. **scandelete** `.pub-cache`: prebuilt `.so`/`.jar` files in plugin
   packages are removed. That includes `verovio_flutter`'s bundled library,
   so **the Verovio-from-source step must run in `build:`**, after the scan,
   or its output gets deleted too. The placeholder is there.
4. **build:** `flutter build apk --release --flavor stringlings
   --split-per-abi --target-platform android-arm64`, output
   `app-arm64-v8a-*release.apk`.
5. **Updates:** `UpdateCheckMode: Tags ^v[0-9.]+\+[0-9]+$` (our tags look like
   `v1.2.1+10`), version from `pubspec.yaml`, `VercodeOperation: 2000 + %c`.

**`fetch_omr_models.sh` on the build server (checked by reading it):** it
needs no `../homr_flutter` sibling. Without one it downloads from homr's
GitHub release (`liebharc/homr`, tag `onnx_checkpoints`) and from RapidOCR on
`modelscope.cn`. Every file is checked against the SHA-256 that
homr_flutter v0.7.1 pins, and any mismatch fails the build. It needs
`python3` (standard library only) and `flutter` on `PATH`. It runs its own
`flutter pub get` (a no-op after the locked one). Both hosts answered on
2026-12-15. `modelscope.cn` is the less certain of the two, and a mirror
(RapidOCR on Hugging Face) would be a change in homr_flutter's
`fetch_models.py`.

**Soundfont:** upstream (`github.com/mrbumpy409/GeneralUser-GS`) has no tags
or release assets. The recipe pins commit `97049183…` ("Update SoundFont to
v2.0.3", 2026-02-23) and the file's SHA-256 `9575028c…`, which matches the
copy in `../GeneralUser-GS`. `scripts/subset_soundfont.py` is deterministic:
run on that download with the README's `--keep` list, it gives exactly the
bundled bank (`61ec6045…`, 3.9 MB), so the recipe checks that too.

**Open items before submitting:**
- `commit:` must name the first tagged release that has
  `scripts/fdroid_prepare.sh` and the Verovio step. v1.2.1+10 has neither, so
  the first F-Droid build will be a later version.
- The Verovio build (other branch) fills the placeholder.
- Run `fdroid build`, `fdroid lint` and `fdroid scanner` on it (a fork of
  fdroiddata's CI does all three), and check the APK scanner finds no
  `play/core`, `gms` or `mlkit` classes.
- Decide the changelog/versionCode question above.
- `flutter_js`'s prebuilt QuickJS runtime from JitPack may need a
  from-source answer if a reviewer asks.
- A snackbar in `lib/widgets/alignment_rating.dart` tells the user that
  "TestFlight will offer to send" a screenshot. That's wrong on Android
  (cosmetic; not an F-Droid rule).
