# F-Droid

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
