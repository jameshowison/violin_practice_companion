#!/usr/bin/env bash
# Sync the dev library with one device, over the cable: its changes go into the
# library, the library's changes go onto it. No network involved.
#
#   bash scripts/sync_dev_library.sh dev-iphone
#   bash scripts/sync_dev_library.sh "Hazel iPad"
#   bash scripts/sync_dev_library.sh dev-iphone --no-launch   # leave the app stopped
#   bash scripts/sync_dev_library.sh dev-android      # Android: AVD name or adb serial
#
# Sync each device in turn ("sync dev-iphone, then sync Hazel iPad") and each
# sees the other's work. The library is ../violin_dev_library, a private git
# repo; every sync commits there locally, so a conflict — the same thing
# changed on two devices — never loses the library's version: it is the
# previous commit. Pushing that repo to GitHub is up to you.
#
#   1. stop the app      a running app holds NSUserDefaults in memory
#   2. pull              device -> library   (scripts/pull_dev_library.sh)
#   3. commit            in the library repo, if anything changed
#   4. push              library -> device staging (scripts/push_dev_library.sh)
#   5. relaunch          the app merges the staged library at launch
#                        (lib/services/dev_library_io.dart) and records the
#                        new base, so the NEXT sync knows what changed since.
set -euo pipefail

DEVICE="${1:?usage: sync_dev_library.sh <device> [--no-launch]}"
[[ "$DEVICE" == "Jamz" ]] && DEVICE="JamzJamzJamzz" # shorthand for the phone
LAUNCH=1
[[ "${2:-}" == "--no-launch" ]] && LAUNCH=""
cd "$(dirname "$0")/.."
LIB="${DEV_LIBRARY:-../violin_dev_library}"
BUNDLE="name.howison.violinPracticeCompanion"
source scripts/dev_library_android.sh

ANDROID=""
if android_resolve "$DEVICE"; then
  # Android (scripts/dev_library_android.sh): an emulator or phone, by AVD name
  # or adb serial. Everything below works on the serial.
  ANDROID=1
  SIM=""
  android_check_installed
  # A flutter run attached here loses its app to the force-stop; it can't
  # pick the merge up with a hot restart (the merge runs at launch), so say so
  # at the end rather than kill another session's run.
  ATTACHED=$(android_flutter_runs "$DEVICE")
  android_stop_app
  DEVICE="$SERIAL"
elif xcrun simctl list devices | grep -q "^ *$DEVICE ("; then
  SIM=1
  xcrun simctl boot "$DEVICE" 2>/dev/null || true
  # A dev server on this simulator would relaunch the app under us, so stop
  # it — that one only, never another session's. Match what is actually
  # running: the `flutter` launcher execs dart on flutter_tools.snapshot, so
  # no process has "flutter run" in its command line (same pattern as
  # dev_run.sh). dev_run.sh calls this before it launches its own run.
  pkill -f "flutter_tools.snapshot run .*-d $DEVICE( |\$)" || true
  xcrun simctl terminate "$DEVICE" "$BUNDLE" 2>/dev/null || true
else
  SIM=""
  # --timeout on every devicectl call: a wedged CoreDevice tunnel otherwise
  # hangs forever (see device_install.sh). This first call doubles as the
  # check that the device is reachable at all.
  if ! PROCS=$(xcrun devicectl device info processes --timeout 60 --device "$DEVICE" 2>&1); then
    echo "can't reach $DEVICE:" >&2
    echo "$PROCS" | grep -m3 -E "ERROR|error" >&2
    echo "(unlocked? if \`xcrun devicectl list devices\` says \"connecting\", see README \"Installing on a physical device\")" >&2
    exit 1
  fi
  PID=$(awk '/Runner\.app\/Runner$/ {print $1; exit}' <<<"$PROCS")
  if [[ -n "$PID" ]]; then
    xcrun devicectl device process terminate --timeout 60 --device "$DEVICE" --pid "$PID" >/dev/null 2>&1 || true
  fi
fi
sleep 1 # let the prefs plist land on disk

# The pull reports whether the device already matched the library exactly
# (and its base did too); then the push, the whole library over the cable or
# Wi-Fi (320 MB, ~50 s to a phone), would change nothing and is skipped.
# DEV_LIBRARY_FORCE_PUSH=1 pushes anyway.
CONVERGED_FILE=$(mktemp)
DEV_LIBRARY_CONVERGED_FILE="$CONVERGED_FILE" bash scripts/pull_dev_library.sh "$DEVICE" "$LIB"
CONVERGED=$(cat "$CONVERGED_FILE"); rm -f "$CONVERGED_FILE"

if [[ -d "$LIB/.git" ]]; then
  git -C "$LIB" add -A
  if ! git -C "$LIB" diff --cached --quiet; then
    git -C "$LIB" commit -q -m "sync from $DEVICE"
    echo "commit: $(git -C "$LIB" log --oneline -1)"
  fi
fi

if [[ "$CONVERGED" == "yes" && -z "${DEV_LIBRARY_FORCE_PUSH:-}" ]]; then
  echo "push: skipped, $DEVICE already matches the library"
else
  bash scripts/push_dev_library.sh "$DEVICE" "$LIB"
fi

[[ -z "$LAUNCH" ]] && { echo "app left stopped; it merges the library at next launch"; exit 0; }
if [[ -n "$ANDROID" ]]; then
  # No dev_run.sh on Android: leave the app stopped, it merges at next launch.
  echo "app left stopped on $SERIAL; it merges the library at next launch:"
  if [[ -n "$ATTACHED" ]]; then
    echo "  a flutter run was attached (pid $(tr '\n' ' ' <<<"$ATTACHED")); the stop ended its session and a"
    echo "  hot restart won't merge — quit it (echo q > /tmp/flutter_ctl_android) and start a new flutter run"
  else
    echo "  $ADB -s $SERIAL shell monkey -p $ANDROID_PKG -c android.intent.category.LAUNCHER 1"
    echo "  or a flutter run -d $SERIAL (CLAUDE.md, \"Android emulator\")"
  fi
elif [[ -n "$SIM" ]]; then
  bash scripts/dev_run.sh "$DEVICE"
else
  xcrun devicectl device process launch --timeout 60 --device "$DEVICE" "$BUNDLE" >/dev/null
  echo "launched on $DEVICE"
fi
echo "to confirm it converged: bash scripts/pull_dev_library.sh \"$DEVICE\" --dry-run   (want 0 taken)"
