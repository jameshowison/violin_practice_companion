#!/usr/bin/env bash
# Sync the dev library with one device: its changes go into the library, the
# library's changes go onto it. Over the cable or Wi-Fi; nothing else involved.
#
#   bash scripts/sync_dev_library.sh dev-iphone
#   bash scripts/sync_dev_library.sh "Hazel iPad"
#   bash scripts/sync_dev_library.sh dev-iphone --no-launch   # leave the app stopped
#   bash scripts/sync_dev_library.sh dev-android      # Android: AVD name, adb serial or alias (PaperT)
#   bash scripts/sync_dev_library.sh PaperT --dry-run # what a sync would take and send; the
#                                                     # app keeps running, nothing changes
#
# Sync each device in turn ("sync dev-iphone, then sync Hazel iPad") and each
# sees the other's work. The library is ../violin_dev_library, a private git
# repo with one branch per device (device/<name>: what it held at its last
# sync), merged into main on the Mac. A conflict, the same thing changed on
# two devices, takes the device's version and never loses the library's: it
# is the previous commit. Pushing the repo, device branches included
# (`git push origin main 'device/*'`), is up to you.
#
#   1. stop the app      a running app holds NSUserDefaults in memory
#   2. sync              scripts/dev_library_sync.py: copy what changed off the
#                        device, commit it on its branch, merge into main, and
#                        stage only what the device lacks, with changes.json
#   3. relaunch          the app applies the changeset at launch
#                        (lib/services/dev_library_io.dart)
set -euo pipefail

DEVICE="${1:?usage: sync_dev_library.sh <device> [--no-launch] [--dry-run]}"
[[ "$DEVICE" == "Jamz" ]] && DEVICE="JamzJamzJamzz" # shorthand for the phone
LAUNCH=1
DRY=""
for arg in "${@:2}"; do
  case "$arg" in
    --no-launch) LAUNCH="" ;;
    --dry-run) DRY=1 ;;
    *) echo "unknown option $arg" >&2; exit 1 ;;
  esac
done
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
  NAME=$(android_device_name)
  TARGET=(--android "$SERIAL" --name "$NAME" --adb "$ADB" --pkg "$ANDROID_PKG")
  if [[ -n "$DRY" ]]; then
    exec python3 scripts/dev_library_sync.py --lib "$LIB" "${TARGET[@]}" --dry-run
  fi
  # A flutter run attached here loses its app to the force-stop; it can't
  # pick the changes up with a hot restart (they apply at launch), so say so
  # at the end rather than kill another session's run.
  ATTACHED=$(android_flutter_runs "$DEVICE")
  android_stop_app
  DEVICE="$SERIAL"
elif xcrun simctl list devices | grep -q "^ *$DEVICE ("; then
  SIM=1
  TARGET=(--sim "$DEVICE")
  if [[ -n "$DRY" ]]; then
    exec python3 scripts/dev_library_sync.py --lib "$LIB" "${TARGET[@]}" --dry-run
  fi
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
  TARGET=(--ios "$DEVICE")
  if [[ -n "$DRY" ]]; then
    exec python3 scripts/dev_library_sync.py --lib "$LIB" "${TARGET[@]}" --dry-run
  fi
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

python3 scripts/dev_library_sync.py --lib "$LIB" "${TARGET[@]}"

[[ -z "$LAUNCH" ]] && { echo "app left stopped; it applies the changes at next launch"; exit 0; }
if [[ -n "$ANDROID" ]]; then
  if [[ -n "$ATTACHED" ]]; then
    # Launching here would leave that run detached from the app; let its
    # owner restart it.
    echo "app left stopped on $SERIAL; it applies the changes at next launch:"
    echo "  a flutter run was attached (pid $(tr '\n' ' ' <<<"$ATTACHED")); the stop ended its session and a"
    echo "  hot restart won't apply them — quit it (echo q > /tmp/flutter_ctl_android) and start a new flutter run"
  else
    # am start -n, not monkey: monkey's launcher intent once did nothing.
    android_adb shell am start -n "$ANDROID_PKG/$ANDROID_ACTIVITY" >/dev/null
    echo "launched on $SERIAL"
  fi
elif [[ -n "$SIM" ]]; then
  bash scripts/dev_run.sh "$DEVICE"
else
  # --terminate-existing: if the stop above missed the app (its pid not
  # found), a plain launch only brings it to the front and the changeset
  # waits for some later launch (2026-12-16, Jamz).
  xcrun devicectl device process launch --terminate-existing --timeout 60 --device "$DEVICE" "$BUNDLE" >/dev/null
  echo "launched on $DEVICE"
fi
echo "to confirm it converged, once the app has launched: bash scripts/sync_dev_library.sh \"$1\" --dry-run   (want 0 taken, 0 to send)"
