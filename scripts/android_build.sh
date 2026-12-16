#!/usr/bin/env bash
# Build an Android APK that really contains the current Dart code, and
# optionally install it over the top on devices.
#
#   bash scripts/android_build.sh --profile [--install SERIAL]... [flutter args]
#   bash scripts/android_build.sh --release --install 987800972719184
#
# Why not plain `flutter build apk`: Gradle's merge of the compiled Dart
# (libapp.so) can miss a new one. On 2026-11-30 every profile APK for over an
# hour carried the first build's libapp.so, even though Flutter had written a
# fresh one under build/app/intermediates/flutter/<variant>/jniLibs. The
# merged, stripped copies were never refreshed. Native Kotlin changes did get
# in, so the app looked half-updated (a new plugin worked, a new icon didn't).
# So this deletes those merged copies first, and afterwards checks that the
# libapp.so inside the APK holds the build stamp just generated (kBuildRef,
# compiled in by main()'s engraveCacheStamp). A release build has no
# on-screen stamp, so that check is the proof. (Don't compare checksums: the
# APK's copy is stripped, so it never matches Flutter's.)
#
# Flavor: stringlings unless --flavor is passed (it goes to flutter too).
# `install -r` keeps the app's data.
set -uo pipefail
cd "$(dirname "$0")/.."

MODE=""; FLAVOR="stringlings"; INSTALL=(); ARGS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --debug|--profile|--release) MODE="${1#--}"; shift ;;
    --flavor) FLAVOR="$2"; ARGS+=(--flavor "$2"); shift 2 ;;
    --install) INSTALL+=("$2"); shift 2 ;;
    *) ARGS+=("$1"); shift ;;
  esac
done
[[ -n "$MODE" ]] || { sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }

cap() { echo "$(echo "${1:0:1}" | tr a-z A-Z)${1:1}"; }
VARIANT="$FLAVOR$(cap "$MODE")"   # e.g. stringlingsProfile
INT=build/app/intermediates
for d in merged_jni_libs merged_native_libs stripped_native_libs; do
  rm -rf "$INT/$d/$VARIANT"
done

bash scripts/check_flutter_version.sh
bash scripts/gen_build_info.sh >/dev/null
STAMP="$(sed -n "s/.*kBuildRef = '\(.*\)';.*/\1/p" lib/build_info.dart)"
echo "▶ flutter build apk --$MODE ${ARGS[*]:-}"
flutter build apk "--$MODE" ${ARGS[@]+"${ARGS[@]}"} 2>&1 | grep -E '✓ Built|FAILURE|Error|error:' \
  || { echo "✘ build failed" >&2; exit 1; }
APK="build/app/outputs/flutter-apk/app-$FLAVOR-$MODE.apk"
[[ -f "$APK" ]] || { echo "✘ no $APK" >&2; exit 1; }

if [[ "$MODE" != debug ]]; then   # a debug build is JIT: no libapp.so
  tmp="$(mktemp -d)"
  unzip -q -o "$APK" lib/arm64-v8a/libapp.so -d "$tmp"
  if ! grep -a -q -F "$STAMP" "$tmp/lib/arm64-v8a/libapp.so"; then
    rm -rf "$tmp"
    echo "✘ $APK does not contain the Dart just compiled (no stamp '$STAMP')" >&2
    exit 1
  fi
  rm -rf "$tmp"
  echo "✔ $APK carries this build's Dart ($STAMP)"
fi

ADB="${ANDROID_HOME:-$HOME/Library/Android/sdk}/platform-tools/adb"
status=0
for s in ${INSTALL[@]+"${INSTALL[@]}"}; do
  out="$("$ADB" -s "$s" install -r "$APK" 2>&1 | tail -1)"
  echo "  $s: $out"
  [[ "$out" == Success* ]] || status=1
done
exit $status
