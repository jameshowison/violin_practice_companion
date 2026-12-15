#!/usr/bin/env bash
# Build libverovio_flutter.so for Android from source, outside Gradle, the way
# the app's Gradle build does it (packages/verovio_flutter/src/CMakeLists.txt):
# a reproducibility check, and the fallback for an F-Droid recipe that keeps
# the hosted package (docs/fdroid.md, "Verovio from source").
#
#   bash scripts/build_verovio_android.sh [--abis "arm64-v8a x86_64"]
#        [--work DIR] [--jnilibs DIR] [--compare]
#
# It clones Verovio at the pinned commit and verovio_flutter at the tag of
# the vendored version into a scratch dir (default
# ~/Library/Caches/vpc_verovio_build, or $XDG_CACHE_HOME), checks that the
# vendored FFI sources match that tag, then builds each ABI with the NDK
# Flutter uses (flutter.ndkVersion). Results go to build/verovio_android/<abi>/
# (gitignored); --jnilibs DIR copies them into DIR/<abi>/ as well, e.g. a
# plugin's android/src/main/jniLibs. --compare checks the exported FFI symbols
# against the prebuilt .so of the published package in the pub cache.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
PKG="$ROOT/packages/verovio_flutter"

ABIS="arm64-v8a x86_64"
WORK="${XDG_CACHE_HOME:-$HOME/Library/Caches}/vpc_verovio_build"
JNILIBS=""; COMPARE=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --abis) ABIS="$2"; shift 2 ;;
    --work) WORK="$2"; shift 2 ;;
    --jnilibs) JNILIBS="$2"; shift 2 ;;
    --compare) COMPARE=1; shift ;;
    *) sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
  esac
done

# The pins, from the files that the Gradle build reads.
VRV_COMMIT="$(sed -n 's/^set(VEROVIO_COMMIT \([0-9a-f]*\))/\1/p' "$PKG/src/CMakeLists.txt")"
PKG_VERSION="$(sed -n 's/^version: *//p' "$PKG/pubspec.yaml")"
PKG_VERSION="${PKG_VERSION%%+*}"
[[ ${#VRV_COMMIT} == 40 && -n "$PKG_VERSION" ]] || { echo "✘ can't read the pins" >&2; exit 1; }

# The NDK Flutter's Gradle plugin gives an app (android/app: flutter.ndkVersion).
FLUTTER_ROOT="$(dirname "$(dirname "$(readlink -f "$(command -v flutter)")")")"
NDK_VERSION="$(sed -n 's/.*val ndkVersion: String = "\(.*\)".*/\1/p' \
  "$FLUTTER_ROOT/packages/flutter_tools/gradle/src/main/kotlin/FlutterExtension.kt")"
SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}"
NDK="$SDK/ndk/$NDK_VERSION"
[[ -d "$NDK" ]] || { echo "✘ NDK $NDK_VERSION not in $SDK/ndk (sdkmanager \"ndk;$NDK_VERSION\")" >&2; exit 1; }
CMAKE="$(ls -d "$SDK"/cmake/*/bin/cmake 2>/dev/null | sort -V | tail -1)"
[[ -x "$CMAKE" ]] || CMAKE="$(command -v cmake)"
NINJA="$(dirname "$CMAKE")/ninja"; [[ -x "$NINJA" ]] || NINJA="$(command -v ninja || true)"
HOST="$(ls "$NDK/toolchains/llvm/prebuilt" | head -1)"
LLVM="$NDK/toolchains/llvm/prebuilt/$HOST/bin"

echo "▶ Verovio $VRV_COMMIT, verovio_flutter v$PKG_VERSION, NDK $NDK_VERSION"
mkdir -p "$WORK"

fetch() {  # fetch <url> <ref> <dir>: a shallow checkout of one commit or tag
  local url="$1" ref="$2" dir="$3"
  if [[ ! -d "$dir/.git" ]]; then
    git init -q "$dir"
    git -C "$dir" remote add origin "$url"
  fi
  git -C "$dir" fetch -q --depth 1 origin "$ref"
  git -C "$dir" checkout -q --detach FETCH_HEAD
}
fetch https://github.com/rism-digital/verovio.git "$VRV_COMMIT" "$WORK/verovio"
[[ "$(git -C "$WORK/verovio" rev-parse HEAD)" == "$VRV_COMMIT" ]] \
  || { echo "✘ Verovio checkout is not $VRV_COMMIT" >&2; exit 1; }
fetch https://github.com/csa8820/verovio_flutter.git "refs/tags/v$PKG_VERSION" \
  "$WORK/verovio_flutter"
# The upstream tag's own pin must be ours.
PIN="$(git -C "$WORK/verovio_flutter" ls-tree HEAD third_party/verovio | awk '{print $3}')"
[[ "$PIN" == "$VRV_COMMIT" ]] \
  || { echo "✘ verovio_flutter v$PKG_VERSION pins Verovio $PIN, not $VRV_COMMIT" >&2; exit 1; }
for f in verovio_ffi.cpp verovio_ffi.h; do
  cmp -s "$PKG/src/$f" "$WORK/verovio_flutter/src/$f" \
    || { echo "✘ packages/verovio_flutter/src/$f differs from upstream v$PKG_VERSION" >&2; exit 1; }
done
echo "  vendored FFI sources match upstream v$PKG_VERSION"

JOBS="${BUILD_JOBS:-$(sysctl -n hw.ncpu 2>/dev/null || getconf _NPROCESSORS_ONLN)}"
OUT="$ROOT/build/verovio_android"
for ABI in $ABIS; do
  B="$WORK/build-$ABI"
  start=$SECONDS
  "$CMAKE" -S "$PKG/src" -B "$B" -G Ninja ${NINJA:+-DCMAKE_MAKE_PROGRAM="$NINJA"} \
    -DCMAKE_TOOLCHAIN_FILE="$NDK/build/cmake/android.toolchain.cmake" \
    -DANDROID_ABI="$ABI" -DANDROID_PLATFORM=android-21 -DANDROID_STL=c++_static \
    -DCMAKE_BUILD_TYPE=Release -DVEROVIO_SOURCE_DIR="$WORK/verovio" >/dev/null
  "$CMAKE" --build "$B" -j"$JOBS" >/dev/null
  mkdir -p "$OUT/$ABI"
  "$LLVM/llvm-strip" --strip-all -o "$OUT/$ABI/libverovio_flutter.so" "$B/libverovio_flutter.so"
  printf '  %-12s %s  %ss\n' "$ABI" "$(du -h "$OUT/$ABI/libverovio_flutter.so" | cut -f1)" \
    "$((SECONDS - start))"
  if [[ -n "$JNILIBS" ]]; then
    mkdir -p "$JNILIBS/$ABI"
    cp "$OUT/$ABI/libverovio_flutter.so" "$JNILIBS/$ABI/"
  fi
done
echo "✔ $OUT"

if (( COMPARE )); then
  # The FFI surface is every exported vrv_ffi_* function. Both builds link
  # libc++ statically, and a few of its typeinfo/vtable symbols stay exported
  # (_ZT*NSt6__ndk1...), which ones depending on the NDK (the prebuilt used
  # r26b); those are counted, not compared.
  PREBUILT="${PUB_CACHE:-$HOME/.pub-cache}/hosted/pub.dev/verovio_flutter-$PKG_VERSION/android/src/main/jniLibs"
  status=0
  syms() { "$LLVM/llvm-nm" -D --defined-only "$1" | awk '{print $3}' | sort; }
  for ABI in $ABIS; do
    pre="$PREBUILT/$ABI/libverovio_flutter.so" new="$OUT/$ABI/libverovio_flutter.so"
    [[ -f "$pre" ]] || { echo "  $ABI: no prebuilt in the pub cache to compare with"; continue; }
    if diff <(syms "$pre" | grep '^vrv_ffi_') <(syms "$new" | grep '^vrv_ffi_') >/dev/null; then
      echo "  $ABI: same $(syms "$new" | grep -c '^vrv_ffi_') vrv_ffi_* exports as the prebuilt"
    else
      echo "  $ABI: vrv_ffi_* exports differ from the prebuilt:"
      diff <(syms "$pre" | grep '^vrv_ffi_') <(syms "$new" | grep '^vrv_ffi_') | sed 's/^/    /'
      status=1
    fi
    d="$(diff <(syms "$pre" | grep -v '^vrv_ffi_') <(syms "$new" | grep -v '^vrv_ffi_') | grep '^[<>]' || true)"
    echo "  $ABI: other exports differing: $(grep -c 'NSt6__ndk1' <<<"$d" || true) libc++ typeinfo/vtables, $(grep -v 'NSt6__ndk1' <<<"$d" | grep -c . || true) else"
    ver="$(strings "$new" | grep -x -- "-${VRV_COMMIT:0:7}" || true)"
    echo "  $ABI: version suffix ${ver:-MISSING} (the prebuilt's: -${VRV_COMMIT:0:7})"
    [[ -n "$ver" ]] || status=1
  done
  exit $status
fi
