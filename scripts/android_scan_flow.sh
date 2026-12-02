#!/usr/bin/env bash
# Run the whole scan flow on an Android device or emulator, unattended, the way
# a user would: Add a piece ▸ Scan a page ▸ Choose from Photos ▸ the system
# photo picker ▸ uCrop (full frame) ▸ recognition ▸ the new piece opens.
# Prints how long each stage took, the peak memory, and what was saved.
#
#   bash scripts/android_scan_flow.sh <device> <photo> [--title T] [--measures N]
#                                     [--fifths N] [--reference XML] [--keep-photo]
#
#   <device>  adb serial (PaperT: 987800972719184) or AVD name (dev-android,
#             dev-android-low — check scanning speed and memory on the low one)
#   <photo>   any JPEG/PNG of a page. A dev-library original works well:
#             ../violin_dev_library/scan_sources/<id>/page_1_original.jpg.
#             Never commit one (CLAUDE.md, "Content and copyright").
#   --title, --measures, --fifths  expected results; any mismatch exits 1
#   --reference XML  a correct MusicXML of the same page (the dev library's
#             scanned_pieces/<id>.musicxml, hand-corrected) to compare against,
#             bar by bar and voice by voice (scripts/compare_musicxml.py).
#             Reported, not a failure: scans differ across hardware (CLAUDE.md,
#             "Android emulator"), so gate on the expectations above.
#
# Needs the app installed. Checking the saved score needs a debuggable build
# (debug or profile: run-as), and is skipped on a release build. Use a profile
# build for timings, since a debug build's recognition is far slower.
#
# What it leaves behind:
#   - the photo is pushed to /sdcard/Pictures/vpc_scan_test.<ext> and deleted
#     again afterwards, file and MediaStore row, unless --keep-photo;
#   - the scanned piece stays in the app's library. On a device that syncs the
#     dev library, delete it in the app before the next sync, or the sync takes
#     it into the library.
#
# How it drives the UI: scripts/android_ui.sh (uiautomator labels, adb taps).
# The picker sorts by file time and `adb push` keeps the Mac's mtime, so the
# photo is touched on the device to make it the newest, then the first photo
# is picked.
set -uo pipefail
cd "$(dirname "$0")/.."

usage() { sed -n '2,/^set -uo/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; exit "${1:-1}"; }
[[ $# -ge 2 ]] || usage
DEVICE="$1"; PHOTO="$2"; shift 2
WANT_TITLE=""; WANT_MEASURES=""; WANT_FIFTHS=""; KEEP_PHOTO=""; REFERENCE=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --title) WANT_TITLE="$2"; shift 2 ;;
    --measures) WANT_MEASURES="$2"; shift 2 ;;
    --fifths) WANT_FIFTHS="$2"; shift 2 ;;
    --reference) REFERENCE="$2"; shift 2 ;;
    --keep-photo) KEEP_PHOTO=1; shift ;;
    -h|--help) usage 0 ;;
    *) echo "unknown argument: $1" >&2; usage ;;
  esac
done
[[ -f "$PHOTO" ]] || { echo "no such photo: $PHOTO" >&2; exit 1; }
[[ -z "$REFERENCE" || -f "$REFERENCE" ]] || { echo "no such reference: $REFERENCE" >&2; exit 1; }

source scripts/dev_library_android.sh
android_resolve "$DEVICE" || { echo "$DEVICE: not a connected Android device (adb devices)" >&2; exit 1; }
export SERIAL
source scripts/android_ui.sh   # ui_dump, ui_tap, ui_wait; its adb() uses $SERIAL
PKG="$ANDROID_PKG"
android_adb shell pm path "$PKG" >/dev/null 2>&1 || { echo "$PKG is not installed on $SERIAL" >&2; exit 1; }
DEBUGGABLE=""
android_adb shell run-as "$PKG" true >/dev/null 2>&1 && DEBUGGABLE=1

ext="${PHOTO##*.}"; ext="$(echo "$ext" | tr 'A-Z' 'a-z')"
NAME="vpc_scan_test.$ext"
REMOTE="/sdcard/Pictures/$NAME"
forget_photo() {
  android_adb shell rm -f "$REMOTE"
  android_adb shell content delete --uri content://media/external/images/media \
    --where "\"_display_name='$NAME'\"" >/dev/null 2>&1 || true
}
cleanup() { [[ -n "$KEEP_PHOTO" ]] || forget_photo; }
trap cleanup EXIT

step() { echo "▶ $*"; }
fail() { echo "✘ $*" >&2; exit 1; }

step "photo → $SERIAL:$REMOTE"
forget_photo
android_adb push "$PHOTO" "$REMOTE" >/dev/null 2>&1 || fail "push failed"
android_adb shell touch "$REMOTE"
android_adb shell am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE \
  -d "file://$REMOTE" >/dev/null

newest_piece() {  # the id of the newest scanned piece, or nothing
  [[ -n "$DEBUGGABLE" ]] || return 0
  android_adb shell run-as "$PKG" ls -t app_flutter/scanned_pieces 2>/dev/null \
    | tr -d '\r' | grep '\.musicxml$' | head -1 | sed 's/\.musicxml$//'
}
BEFORE="$(newest_piece)"

step "launch"
android_adb shell am force-stop "$PKG"
# `am start`, not monkey: monkey's launcher intent silently did nothing on the emulator.
android_adb shell am start -W -n "$PKG/$ANDROID_ACTIVITY" >/dev/null || fail "launch failed"
ui_wait "Add a piece" 60 || fail "the piece list never appeared"

step "Add a piece ▸ Scan a page ▸ Choose from Photos"
ui_tap "Add a piece" && ui_wait "Scan a page" 10 && ui_tap "Scan a page" \
  && ui_wait "Choose from Photos" 10 && ui_tap "Choose from Photos" \
  || fail "couldn't reach the photo picker"

step "photo picker: the newest photo, then Done"
ui_wait "Photo taken on.*" 30 || fail "the photo picker showed no photos"
ui_tap "Photo taken on.*" && ui_wait "Done" 10 && ui_tap "Done" \
  || fail "couldn't pick the photo"

step "crop: the full frame"
ui_wait "Crop to Music" 30 || fail "the crop screen never appeared"
sleep 2   # until uCrop has loaded the image (CLAUDE.md, "Android emulator")
ui_tap "Crop" || fail "no Crop button"

step "recognition"
STAGES='Starting…|Capturing page…|Crop to music…|Reading title…|Detecting staves…|Detecting symbols…|Recognising notes…|Assembling MusicXML…|Reading lyrics…|Scan failed'
t0=$(date +%s); last=""; last_t=$t0; peak_kb=0; timeline=()
while true; do
  now=$(date +%s)
  dump="$(ui_dump)"
  stage="$(echo "$dump" | grep -oE "^($STAGES)" | head -1)"
  pss=$(android_adb shell dumpsys meminfo "$PKG" 2>/dev/null | awk '/TOTAL PSS:/ {print $3; exit} /^ *TOTAL / {print $2; exit}')
  [[ "$pss" =~ ^[0-9]+$ ]] && (( pss > peak_kb )) && peak_kb=$pss
  if [[ "$stage" != "$last" ]]; then
    [[ -n "$last" ]] && timeline+=("$last $((now - last_t))s")
    [[ -n "$stage" ]] && echo "  $((now - t0))s  $stage"
    last="$stage"; last_t=$now
  fi
  [[ "$stage" == "Scan failed" ]] && fail "the app said: Scan failed ($(echo "$dump" | grep -v '^Scan failed' | head -3 | cut -f1 | tr '\n' ' '))"
  if [[ -z "$stage" ]] && ! echo "$dump" | grep -q "^Scan a Page"; then break; fi
  (( now - t0 > 900 )) && fail "still recognising after 15 min (stage: ${last:-none})"
done
TOTAL=$(( $(date +%s) - t0 ))
echo "  ${TOTAL}s  the piece opened"

echo "── result on $SERIAL"
echo "  total     ${TOTAL}s   (${timeline[*]:-})"
echo "  peak PSS  $((peak_kb / 1024)) MB"
bad=0
if [[ -z "$DEBUGGABLE" ]]; then
  echo "  score     not checked: a release build has no run-as"
  [[ -n "$WANT_TITLE$WANT_MEASURES$WANT_FIFTHS$REFERENCE" ]] && { echo "✘ expectations given but can't be checked" >&2; exit 1; }
  exit 0
fi
ID="$(newest_piece)"
[[ -n "$ID" && "$ID" != "$BEFORE" ]] || fail "no new scanned piece was saved"
XML="$(android_adb exec-out run-as "$PKG" cat "app_flutter/scanned_pieces/$ID.musicxml")"
TITLE="$(android_adb exec-out run-as "$PKG" cat app_flutter/scanned_pieces/index.json \
  | python3 -I -c 'import json,sys; id=sys.argv[1]; print(next((p["title"] for p in json.load(sys.stdin)["pieces"] if p["id"]==id), ""))' "$ID")"
MEASURES=$(echo "$XML" | grep -c '<measure ')
NOTES=$(echo "$XML" | grep -c '<note')
FIFTHS=$(echo "$XML" | grep -oE '<fifths>-?[0-9]+' | head -1 | grep -oE -- '-?[0-9]+')
TIME=$(echo "$XML" | tr -d '\n' | grep -oE '<beats>[0-9]+</beats>[[:space:]]*<beat-type>[0-9]+' | head -1 | grep -oE '[0-9]+' | paste -sd/ -)
echo "  piece     $ID"
echo "  title     $TITLE"
echo "  score     $MEASURES measures, $NOTES notes, fifths ${FIFTHS:-?}, time ${TIME:-?}"
check() {  # name want got
  [[ -z "$2" ]] && return 0
  if [[ "$2" == "$3" ]]; then echo "  ✔ $1 = $3"; else echo "  ✘ $1: want '$2', got '$3'"; bad=1; fi
}
check title "$WANT_TITLE" "$TITLE"
check measures "$WANT_MEASURES" "$MEASURES"
check fifths "$WANT_FIFTHS" "${FIFTHS:-}"
if [[ -n "$REFERENCE" ]]; then
  echo "── against $REFERENCE"
  scan_xml="$(mktemp -t vpc_scan).musicxml"
  printf '%s\n' "$XML" > "$scan_xml"
  python3 -I scripts/compare_musicxml.py "$REFERENCE" "$scan_xml" | sed 's/^/  /'
  rm -f "$scan_xml"
fi
echo "  (the piece stays in the library: delete it in the app before a dev-library sync)"
exit $bad
