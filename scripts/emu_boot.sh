#!/usr/bin/env bash
# Boot an Android emulator by AVD name (if it isn't running), wait until it has
# finished booting, mute it, and print its adb serial on the last line.
#
#   bash scripts/emu_boot.sh dev-android        # → emulator-5554
#   SERIAL=$(bash scripts/emu_boot.sh dev-android | tail -1)
#
# Inside Claude Code the boot is recorded against the session
# (scripts/dev_claims.sh, device "android:<avd>"), so the SessionEnd hook
# (scripts/dev_stop.sh) kills the emulator when the session ends, unless it
# was already running, another live session claims it, or a flutter run not
# ours is still on it. dev_run_android.sh boots through this script.
#
# The emulator runs detached in its own process session (it must outlive the
# shell that started it), with -no-snapshot-save, logging to
# /tmp/vpc_emu_<avd>.log. Never boot an AVD by hand with a bare
# `emulator -avd … &` inside a session: nothing would shut it down.
set -u
cd "$(dirname "$0")/.."
. scripts/dev_claims.sh

AVD=${1:-}
[[ -n "$AVD" ]] || { sed -n '2,6p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
SDK="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
ADB="$SDK/platform-tools/adb"
EMU="$SDK/emulator/emulator"
"$EMU" -list-avds 2>/dev/null | grep -qx "$AVD" \
  || { echo "no AVD named $AVD ($("$EMU" -list-avds | tr '\n' ' '))" >&2; exit 1; }

serial_of() {   # the adb serial of the running emulator for AVD $1, if any
  local s
  for s in $("$ADB" devices 2>/dev/null | awk 'NR>1 && $1 ~ /^emulator-/ {print $1}'); do
    [[ "$("$ADB" -s "$s" emu avd name 2>/dev/null | head -1 | tr -d '\r')" == "$1" ]] \
      && { echo "$s"; return 0; }
  done
  return 1
}

BOOTED_HERE=0
SERIAL=$(serial_of "$AVD")
if [[ -z "$SERIAL" ]]; then
  BOOTED_HERE=1
  echo "booting $AVD (log /tmp/vpc_emu_$AVD.log)" >&2
  nohup perl -MPOSIX -e 'POSIX::setsid(); exec @ARGV' "$EMU" -avd "$AVD" -no-snapshot-save \
    > "/tmp/vpc_emu_$AVD.log" 2>&1 < /dev/null &
  for _ in $(seq 1 90); do
    SERIAL=$(serial_of "$AVD") && break
    sleep 2
  done
  [[ -n "$SERIAL" ]] || { echo "$AVD did not appear in adb devices" >&2; exit 1; }
fi
for _ in $(seq 1 120); do
  [[ "$("$ADB" -s "$SERIAL" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" == 1 ]] && break
  sleep 2
done
# Muting right after boot silently does nothing with media_session; this sticks
# (CLAUDE.md, "Muting").
"$ADB" -s "$SERIAL" shell cmd audio set-volume 3 0 >/dev/null 2>&1

# A boot-only claim, keyed "emu:<avd>" in the pipe column (dev_claims.sh keys
# claims by pipe; this one has none). dev_run_android.sh adds its pipe's own.
claim_record "emu:$AVD" "android:$AVD" "$BOOTED_HERE"
echo "$SERIAL"
