#!/bin/bash
# Attach an audio/video file to a piece on an Android emulator or device, from
# the CLI: the counterpart of sim_add_media.sh (iOS), over `adb run-as`, so the
# app must be a debuggable build (debug or profile).
#
#   bash scripts/emu_add_media.sh emulator-5556 happy_farmer track.mp3 "Happy Farmer (mp3)"
#   bash scripts/emu_add_media.sh --kind recorded --video demo.mp4 emulator-5556 \
#       lightly_row track.mp3 "Teacher demo"
#
# --kind recorded registers it as if recorded in the app (the teacher icon in
# the tray); the default is imported. --video adds a picture file alongside
# the audio (as a recording made in the app has: source.<ext> + video.mp4).
#
# It does what the importer does: copies the file into the medium's folder
# (app_flutter/media/<piece>/<id>/, the app's documents directory) and writes
# the PieceMedia row into shared_preferences' XML
# (shared_prefs/FlutterSharedPreferences.xml, key flutter.pieceMedia.<piece>).
# The app is force-stopped first: like NSUserDefaults on iOS, a running app
# holds its preferences in memory and writes them back over an edit.
# The alignment runs on first open, as for a real import.

set -euo pipefail

KIND=imported
VIDEO=""
while [[ "${1:-}" == --* ]]; do
  case "$1" in
    --kind) KIND="${2:?--kind needs imported or recorded}"; shift 2 ;;
    --video) VIDEO="${2:?--video needs a file}"; shift 2 ;;
    *) echo "unknown option $1" >&2; exit 1 ;;
  esac
done
case "$KIND" in imported|recorded) ;; *) echo "--kind must be imported or recorded" >&2; exit 1 ;; esac

SERIAL="${1:?usage: emu_add_media.sh [--kind K] [--video F] <serial> <pieceId> <file> [label]}"
PIECE_ID="${2:?missing pieceId (e.g. lightly_row)}"
SOURCE="${3:?missing source file}"
PKG="${PKG:-app.stringlings}"
[ -f "$SOURCE" ] || { echo "no such file: $SOURCE" >&2; exit 1; }
[ -z "$VIDEO" ] || [ -f "$VIDEO" ] || { echo "no such file: $VIDEO" >&2; exit 1; }

adb() { "$HOME/Library/Android/sdk/platform-tools/adb" -s "$SERIAL" "$@"; }

FILENAME="$(basename "$SOURCE")"
EXT="$(echo "${FILENAME##*.}" | tr '[:upper:]' '[:lower:]')"
LABEL="${4:-${FILENAME%.*}}"
MEDIA_ID="cli_$(date +%s)"
REL="media/$PIECE_ID/$MEDIA_ID"
case "$EXT" in mp4|mov|m4v) IS_VIDEO=true ;; *) IS_VIDEO=false ;; esac

echo "→ stopping $PKG (its in-memory preferences would clobber the write)"
adb shell am force-stop "$PKG"

# Stream each file in through stdin: no staging copy, and run-as needs none.
put() {  # put <host file> <path under the app's data dir>
  adb shell "run-as $PKG mkdir -p '$(dirname "$2")'"
  adb exec-in "run-as $PKG sh -c 'cat > $2'" < "$1"
}
put "$SOURCE" "app_flutter/$REL/source.$EXT"
echo "→ copied to app_flutter/$REL/source.$EXT"
if [ -n "$VIDEO" ]; then
  put "$VIDEO" "app_flutter/$REL/video.mp4"
  echo "→ copied to app_flutter/$REL/video.mp4"
fi
# run-as's shell creates files world-writable; the app's own are private.
adb shell "run-as $PKG chmod -R go-rwx app_flutter/media"

PREFS=shared_prefs/FlutterSharedPreferences.xml
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
adb shell "run-as $PKG cat $PREFS" > "$TMP/prefs.xml" 2>/dev/null || true

python3 - "$TMP/prefs.xml" "$PIECE_ID" "$MEDIA_ID" "$EXT" "$LABEL" "$IS_VIDEO" "$KIND" "${VIDEO:+1}" <<'PY'
import json, sys
import xml.etree.ElementTree as ET

path, piece_id, media_id, ext, label, is_video, kind, has_video = sys.argv[1:9]
rel = f"media/{piece_id}/{media_id}"
ref = {"storage": "appFile", "path": f"{rel}/source.{ext}"}
entry = {
    "id": media_id, "label": label, "kind": kind,
    "alignmentKey": f"media:{piece_id}:{media_id}",
    "audio": ref, "analysis": ref, "avOffsetMs": 0,
}
if is_video == "true":
    entry["video"] = ref
if has_video:
    entry["video"] = {"storage": "appFile", "path": f"{rel}/video.mp4"}

try:
    root = ET.parse(path).getroot()
except (ET.ParseError, FileNotFoundError):
    root = ET.Element("map")       # first launch hasn't written prefs yet
key = f"flutter.pieceMedia.{piece_id}"   # shared_preferences prefixes keys
node = root.find(f"string[@name='{key}']")
if node is None:
    node = ET.SubElement(root, "string", name=key)
existing = json.loads(node.text or "[]")
existing.append(entry)
node.text = json.dumps(existing, separators=(",", ":"))
ET.ElementTree(root).write(path, encoding="utf-8", xml_declaration=True)
print(f"→ registered as \"{label}\" ({len(existing)} medium/media on {piece_id})")
PY

adb exec-in "run-as $PKG sh -c 'cat > $PREFS'" < "$TMP/prefs.xml"
echo
echo "Now relaunch the app (flutter run, or am start) and pick it in the tray's media picker."
