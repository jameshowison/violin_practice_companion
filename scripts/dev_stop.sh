#!/usr/bin/env bash
# Stop the dev servers a Claude Code session started with dev_run.sh, and shut
# down the simulators its launches booted. The SessionEnd hook runs it on /clear
# and on exit (.claude/hooks/session_end_sims.sh); by hand:
#   bash scripts/dev_stop.sh                  # this session ($CLAUDE_CODE_SESSION_ID)
#   bash scripts/dev_stop.sh --session <id>
#   bash scripts/dev_stop.sh --list           # every session's claims
# A simulator is left running when another live session's claim names it, when
# some other flutter run is still on it, or when it was already booted before
# any of our launches (someone else's, or booted by hand). Android emulators
# (device "android:<avd>", from emu_boot.sh / dev_run_android.sh) follow the
# same rules and are stopped with `adb emu kill`; a physical device is never
# touched beyond its flutter run.
set -u
. "$(dirname "$0")/dev_claims.sh"

SID=${CLAUDE_CODE_SESSION_ID:-}
LIST=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --session) SID=${2:-}; shift ;;
    --list) LIST=1 ;;
    *) echo "usage: $0 [--session <id>] [--list]" >&2; exit 2 ;;
  esac
  shift
done

if [[ -n "$LIST" ]]; then
  for f in "$CLAIMS_DIR"/*.tsv; do
    [[ -f "$f" ]] && awk -v s="$(basename "$f" .tsv)" '{print s "\t" $0}' "$f"
  done
  exit 0
fi

[[ -n "$SID" ]] || { echo "no session id (pass --session)" >&2; exit 2; }
CLAIM="$CLAIMS_DIR/$SID.tsv"
[[ -f "$CLAIM" ]] || { echo "session $SID: nothing to stop"; exit 0; }

echo "$(date '+%F %T') stopping session $SID"
SHUTDOWN=()
while IFS=$'\t' read -r fifo device booted _; do
  if [[ "$fifo" != emu:* ]]; then   # emu:<avd> = a boot with no pipe (emu_boot.sh)
    pids=$(fifo_pids "$fifo")
    if [[ -n "$pids" ]]; then
      echo "  $device: killing flutter run + pipe holder on $fifo (pid $(echo $pids))"
      kill $pids 2>/dev/null
    fi
    rm -f "$fifo"
  fi
  [[ "$booted" == 1 ]] && SHUTDOWN+=("$device")
done < "$CLAIM"
rm -f "$CLAIM"

# Let the killed runs exit before asking whether anything else is on the device.
[[ ${#SHUTDOWN[@]} -gt 0 ]] && sleep 2
ADB="${ANDROID_HOME:-$HOME/Library/Android/sdk}/platform-tools/adb"
emu_serial() {   # adb serial of the running emulator for AVD $1, if any
  local s
  for s in $("$ADB" devices 2>/dev/null | awk 'NR>1 && $1 ~ /^emulator-/ {print $1}'); do
    [[ "$("$ADB" -s "$s" emu avd name 2>/dev/null | head -1 | tr -d '\r')" == "$1" ]] \
      && { echo "$s"; return 0; }
  done
  return 1
}
for device in $(printf '%s\n' ${SHUTDOWN[@]+"${SHUTDOWN[@]}"} | sort -u); do
  if [[ "$device" == android:* ]]; then
    avd=${device#android:}
    serial=$(emu_serial "$avd")
    if [[ -z "$serial" ]]; then
      echo "  $device: not running"
    elif claim_device_elsewhere "$device" "$SID"; then
      echo "  $device: another session claims it, leaving it running"
    elif pgrep -f "flutter_tools.snapshot run .*-d $serial( |\$)" >/dev/null; then
      echo "  $device: another flutter run is on it, leaving it running"
    else
      echo "  $device: killing emulator $serial"
      "$ADB" -s "$serial" emu kill 2>&1 | sed 's/^/    /'
    fi
    continue
  fi
  if claim_device_elsewhere "$device" "$SID"; then
    echo "  $device: another session claims it, leaving it booted"
  elif pgrep -f "flutter_tools.snapshot run .*-d $device( |\$)" >/dev/null; then
    echo "  $device: another flutter run is on it, leaving it booted"
  else
    echo "  $device: shutting down"
    xcrun simctl shutdown "$device" 2>&1 | sed 's/^/    /'
  fi
done
