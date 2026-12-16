#!/usr/bin/env bash
# The Android counterpart of dev_run.sh: the Flutter dev server on an emulator
# (by AVD name, booted if needed) or a connected device (by adb serial), with
# the fifo control pattern (CLAUDE.md, "Android emulator"). Safe to re-run:
# kills the previous run on THIS pipe first.
#
#   bash scripts/dev_run_android.sh dev-android            # pipe /tmp/flutter_ctl_android
#   echo r > /tmp/flutter_ctl_android                     # hot reload
#   FLUTTER_FIFO=/tmp/flutter_ctl_android_low FLUTTER_LOG=flutter_run_android_low.log \
#     bash scripts/dev_run_android.sh dev-android-low
#
# Log: flutter_run_android.log (FLUTTER_LOG). Arguments starting with -- go to
# flutter run (e.g. --dart-define=TUNER_RECORDING=true), except --takeover,
# which kills another flutter run already on the device instead of refusing.
#
# The launch is recorded against the Claude Code session (dev_claims.sh), so
# the SessionEnd hook stops this run and its pipe holder, and kills the
# emulator if this session booted it (dev_stop.sh). There is no dev library
# sync here: the sync is two-way, and emulator content must not flow into the
# library unasked. Run scripts/sync_dev_library.sh <avd> yourself if wanted.
set -u
cd "$(dirname "$0")/.."
. scripts/dev_claims.sh

TAKEOVER=""; ARGS=(); FLUTTER_ARGS=()
for arg in "$@"; do
  case "$arg" in
    --takeover) TAKEOVER=1 ;;
    --*) FLUTTER_ARGS+=("$arg") ;;
    *) ARGS+=("$arg") ;;
  esac
done
TARGET="${ARGS[0]:-dev-android}"
FIFO="${FLUTTER_FIFO:-/tmp/flutter_ctl_android}"
LOG="${FLUTTER_LOG:-flutter_run_android.log}"
ADB="${ANDROID_HOME:-$HOME/Library/Android/sdk}/platform-tools/adb"

# An AVD name boots (or finds) the emulator; anything else must be a serial
# adb already lists (a physical device: nothing to boot or shut down).
if "${ANDROID_HOME:-$HOME/Library/Android/sdk}/emulator/emulator" -list-avds 2>/dev/null | grep -qx "$TARGET"; then
  SERIAL=$(bash scripts/emu_boot.sh "$TARGET" | tail -1)
  [[ "$SERIAL" == emulator-* ]] || { echo "could not boot $TARGET" >&2; exit 1; }
  DEVICE="android:$TARGET"
else
  "$ADB" devices | awk 'NR>1 && $2=="device" {print $1}' | grep -qx "$TARGET" \
    || { echo "$TARGET is neither an AVD nor a connected adb serial" >&2; exit 1; }
  SERIAL="$TARGET"
  DEVICE="android:$TARGET"
fi

# Kill only what belongs to this pipe; refuse if another run holds the device.
OWN=$(fifo_pids "$FIFO")
OTHERS=""
for pid in $(pgrep -f "flutter_tools.snapshot run .*-d $SERIAL( |\$)"); do
  grep -qx "$pid" <<<"$OWN" || OTHERS+="$pid "
done
if [[ -n "$OTHERS" ]]; then
  if [[ -n "$TAKEOVER" ]]; then
    echo "taking over $SERIAL from flutter run pid(s) $OTHERS"
    kill $OTHERS 2>/dev/null
  else
    echo "error: $SERIAL already has a flutter run not on $FIFO (pid $OTHERS)." >&2
    echo "       Another session may be using it; pass --takeover to kill it." >&2
    exit 1
  fi
fi
[[ -n "$OWN" ]] && kill $OWN 2>/dev/null
sleep 1

rm -f "$FIFO"
mkfifo "$FIFO"
STAMP=$(bash scripts/gen_build_info.sh)

# Both detached in their own process sessions, like dev_run.sh's: a tool
# call's shell ends when it returns, and must not take the run with it.
nohup bash -c 'flutter run -d "$0" "${@}" < "'"$FIFO"'" > "'"$LOG"'" 2>&1' \
  "$SERIAL" ${FLUTTER_ARGS[@]+"${FLUTTER_ARGS[@]}"} >/dev/null 2>&1 &
nohup sleep 86400 > "$FIFO" 2>/dev/null &

claim_record "$FIFO" "$DEVICE" 0

echo "launched (device=$DEVICE serial=$SERIAL, pipe=$FIFO, log=$LOG${FLUTTER_ARGS[@]+, ${FLUTTER_ARGS[*]}})"
echo "$STAMP"
