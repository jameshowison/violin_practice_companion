#!/usr/bin/env bash
# Run integration_test/platform_parity_test.dart on one device, with what it
# needs set up first: a 1080p test clip (ffmpeg, made once into build/parity/)
# where the device can read it, and the microphone and camera granted, so no
# permission dialog blocks the test (an integration test can't tap one).
#
#   bash scripts/parity_test.sh dev-iphone-se      # an iOS simulator, by name
#   bash scripts/parity_test.sh dev-android        # an emulator, by AVD name or serial
#   bash scripts/parity_test.sh <serial> --hear    # hardware: the tuner must hear the drone
#   bash scripts/parity_test.sh <device> --flavor windlings   # see below
#
# `flutter test` reinstalls the app, wiping its data, so never run this on a
# device whose library matters as the stringlings flavor. On such a device
# (PaperT), pass --flavor windlings: a separate app with its own bundle id.
# And flutter test UNINSTALLS after a run by default, by an app id it works
# out before building: on the first --flavor windlings run there was no
# windlings APK yet, so it fell back to the manifest's base id and
# uninstalled Stringlings, library and all (PaperT, 2026-11-30). So this
# always passes --no-uninstall, and removes only a flavor's own app itself.
# PARITY_TEST=<file> runs another integration test with the same setup (a
# one-off probe, say). Extra arguments go to flutter test. The log goes to build/parity/<device>.log;
# measurements are its `[parity]` lines.
set -uo pipefail
cd "$(dirname "$0")/.."
[[ $# -ge 1 ]] || { sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }
DEVICE="$1"; shift
FLAVOR=""; HEAR=""; EXTRA=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --flavor) FLAVOR="$2"; shift 2 ;;
    --hear) HEAR=1; shift ;;
    *) EXTRA+=("$1"); shift ;;
  esac
done

OUT=build/parity; mkdir -p "$OUT"
CLIP="$OUT/clip_1080p.mp4"
if [[ ! -s "$CLIP" ]]; then
  command -v ffmpeg >/dev/null || { echo "needs ffmpeg (brew install ffmpeg)" >&2; exit 1; }
  # 4 s of a test pattern with a 440 Hz tone: H.264 + AAC, as a phone records.
  ffmpeg -loglevel error -y -f lavfi -i testsrc2=size=1920x1080:rate=30 \
    -f lavfi -i sine=frequency=440:sample_rate=48000 -t 4 \
    -c:v libx264 -pix_fmt yuv420p -b:v 8M -c:a aac -b:a 128k -shortest "$CLIP" \
    || { echo "ffmpeg failed" >&2; exit 1; }
fi

SUFFIX=""
case "$FLAVOR" in
  ""|stringlings) ;;
  mandolin) SUFFIX=".mandolin" ;;
  windlings) SUFFIX=".windlings" ;;
  *) echo "unknown flavor $FLAVOR" >&2; exit 1 ;;
esac
BUNDLE="name.howison.violinPracticeCompanion$SUFFIX"   # iOS bundle id

source scripts/dev_library_android.sh
APP_ID="$ANDROID_PKG$SUFFIX"                           # Android applicationId
DEFINES=()
GRANTER=""
if android_resolve "$DEVICE"; then
  # The app can't read the host's disk: push the clip where its uid can.
  android_adb shell mkdir -p /data/local/tmp/parity
  android_adb push "$CLIP" /data/local/tmp/parity/clip_1080p.mp4 >/dev/null 2>&1
  android_adb shell chmod -R a+rX /data/local/tmp/parity
  DEFINES+=(--dart-define=PARITY_VIDEO=/data/local/tmp/parity/clip_1080p.mp4)
  # flutter test installs the app itself, so grant as soon as it exists.
  ( for _ in $(seq 1 600); do
      if android_adb shell pm grant "$APP_ID" android.permission.RECORD_AUDIO 2>/dev/null &&
         android_adb shell pm grant "$APP_ID" android.permission.CAMERA 2>/dev/null; then
        # A reinstall can revoke them again; keep granting for a while.
        sleep 2
      else
        sleep 0.5
      fi
    done ) &
  GRANTER=$!
  TARGET="$SERIAL"
elif xcrun simctl list devices | grep -q "^ *$DEVICE ("; then
  xcrun simctl boot "$DEVICE" 2>/dev/null || true
  DEFINES+=(--dart-define=PARITY_VIDEO="$PWD/$CLIP")
  # Once, beforehand: a grant that changes anything terminates the app, so a
  # loop like Android's kills the test it is trying to help. The grant
  # survives flutter test's reinstall. A never-installed app can't be granted
  # yet; its first run may stop at the prompt (tap Allow, or run again).
  xcrun simctl privacy "$DEVICE" grant microphone "$BUNDLE" 2>/dev/null \
    || echo "  (no mic grant yet: $BUNDLE isn't installed on $DEVICE)"
  xcrun simctl privacy "$DEVICE" grant camera "$BUNDLE" 2>/dev/null || true
  TARGET="$DEVICE"
else
  echo "$DEVICE: no such simulator or connected Android device" >&2; exit 1
fi
trap '[[ -n "$GRANTER" ]] && kill "$GRANTER" 2>/dev/null' EXIT

[[ -n "$HEAR" ]] && DEFINES+=(--dart-define=PARITY_HEAR=true)
[[ -n "$FLAVOR" ]] && EXTRA+=(--flavor "$FLAVOR")
LOG="$OUT/$(echo "$DEVICE" | tr ' /' '__').log"
echo "▶ flutter test integration_test/platform_parity_test.dart -d $TARGET ${FLAVOR:+--flavor $FLAVOR}  (log: $LOG)"
flutter test "${PARITY_TEST:-integration_test/platform_parity_test.dart}" -d "$TARGET" \
  --no-uninstall "${DEFINES[@]}" ${EXTRA[@]+"${EXTRA[@]}"} > "$LOG" 2>&1
status=$?
# A flavor's test app is ours to remove; the stringlings app never is.
if [[ -n "$FLAVOR" && "$FLAVOR" != stringlings && -n "${SERIAL:-}" ]]; then
  android_adb uninstall "$APP_ID" >/dev/null 2>&1 || true
fi
grep -E '^\[parity\]|^[0-9:]+ \+[0-9]+.*(: [A-Za-z]|tests passed|tests failed)|^Expected|^  Actual|^Skip' "$LOG" \
  | grep -v ': loading ' | sed 's/^/  /'
[[ $status -eq 0 ]] && echo "✔ passed on $DEVICE" || echo "✘ failed on $DEVICE (exit $status; see $LOG)"
exit $status
