# F-Droid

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
