#!/usr/bin/env bash
# Scan files (PDF or images) through the app's real scan flow on a simulator,
# crop screen included, and leave the pieces in its library. Each file is
# delivered as the Share Extension delivers one (a batch folder in the App
# Group's Inbox/ with a `done` marker, then <scheme>://share), and
# ios/RunnerUITests/ScanPdfTests taps Done on the crop and waits for the
# scan. The UI test builds and installs its own copy of the app, so this
# stops the simulator's `flutter run` on $FLUTTER_FIFO first; relaunch it
# with dev_run.sh afterwards to look at the results.
#
#   bash scripts/sim_scan_files.sh dev-iphone-se a.pdf b.pdf
#
# Known gap (2026-12-03): the UI test taps the system "Open in Stringlings?"
# prompt, but doesn't find the cropper's Done button, so tap Done by hand
# (the full frame). The app takes the inbox whenever it comes to the front,
# so a second nudge can leave a second prompt behind.
#
# Never commit the files (CLAUDE.md, "Content and copyright").
set -euo pipefail
SIM="$1"; shift
BUNDLE="${BUNDLE:-name.howison.violinPracticeCompanion}"
FIFO="${FLUTTER_FIFO:-/tmp/flutter_ctl}"
LOG="${SCAN_LOG:-sim_scan_files.log}"
# A pipe with no reader (the run already gone) would block the write.
if [ -p "$FIFO" ]; then
  (echo q > "$FIFO") & q=$!
  sleep 3
  kill $q 2>/dev/null || true
fi
# A stale entry point (an integration test's) in Generated.xcconfig breaks
# the Xcode build.
flutter build ios --config-only --simulator --debug >/dev/null

TEST_RUNNER_COUNT=$# xcodebuild test -workspace ios/Runner.xcworkspace -scheme Runner \
  -destination "platform=iOS Simulator,name=$SIM" \
  -only-testing:RunnerUITests/ScanPdfTests/testScanPdfs > "$LOG" 2>&1 &
TEST=$!

wait_for() {  # a line in the log, or the test ending
  until grep -q "$1" "$LOG"; do
    kill -0 $TEST 2>/dev/null || { echo "✘ the UI test ended early; see $LOG"; exit 1; }
    sleep 3
  done
}

wait_for "\[scan-pdf\] ready"
GROUP="$(xcrun simctl get_app_container "$SIM" "$BUNDLE" groups | awk -v g="group.$BUNDLE" '$1 == g {print $2}')"
[ -n "$GROUP" ] || { echo "✘ no App Group group.$BUNDLE on $SIM"; kill $TEST; exit 1; }
n=0
for f in "$@"; do
  n=$((n + 1))
  batch="$GROUP/Inbox/$(date +%s)_$n"
  mkdir -p "$batch"
  cp "$f" "$batch/"
  touch "$batch/done"
  echo "▶ $n: $(basename "$f")"
  xcrun simctl openurl "$SIM" "$BUNDLE://share"
  wait_for "\[scan-pdf\] scanned $n"
  echo "  scanned"
done
wait $TEST && echo "✔ done" || { echo "✘ UI test failed; see $LOG"; exit 1; }
