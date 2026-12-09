#!/bin/bash
# Add a YouTube (or any yt-dlp-supported) recording to a piece in the dev library.
#
#   bash scripts/add_youtube_media.sh "I love the mountains" https://www.youtube.com/watch?v=…
#   bash scripts/add_youtube_media.sh --video happy_farmer <url> "Teacher demo (YouTube)"
#
# The piece is named by its id or by (part of) its title, as the dev library's
# state.json records it. The download goes to the private dev library
# (../violin_dev_library, never this public repo) as
# media/<pieceId>/cli_<epoch>/source.m4a (or .mp4 with --video), and a
# PieceMedia row is added to state.json, then committed there. Push it to a
# device with the usual sync:  bash scripts/sync_dev_library.sh <device>
#
# Audio by default (AAC .m4a, small, plays on iOS and Android). --video keeps
# the picture: H.264 + AAC .mp4, at most 720p, which both platforms decode.
# --trim 0:04-2:13 keeps only that stretch (either end may be left empty:
# --trim 0:04- drops the first four seconds); it re-encodes so the cut is exact.
# After the download it compares the recording's key with the score's
# (scripts/audio_key.py) and warns when they differ: the aligner can't follow
# a recording in another key. --transpose N shifts the audio N semitones
# (Rubber Band, formants kept, so a voice still sounds like a voice);
# --transpose auto uses the shift the key check suggests.
# Installs yt-dlp (and rubberband, when shifting) with Homebrew if missing. --no-commit leaves the
# library change uncommitted.

set -euo pipefail

VIDEO=false
COMMIT=true
TRIM=""
TRANSPOSE=""
while [[ "${1:-}" == --* ]]; do
  case "$1" in
    --video) VIDEO=true ;;
    --no-commit) COMMIT=false ;;
    --trim) TRIM="${2:?--trim needs START-END, e.g. 0:04-2:13}"; shift ;;
    --transpose) TRANSPOSE="${2:?--transpose needs semitones (e.g. -5) or auto}"; shift ;;
    *) echo "unknown flag: $1" >&2; exit 1 ;;
  esac
  shift
done

PIECE="${1:?usage: add_youtube_media.sh [--video] [--trim START-END] [--transpose N|auto] [--no-commit] <pieceId|title> <url> [label]}"
URL="${2:?missing url}"
LABEL_ARG="${3:-}"

# The library sits beside the MAIN checkout; from a worktree under
# .claude/worktrees, ../violin_dev_library doesn't resolve, so go via git.
if [[ -n "${DEV_LIBRARY:-}" ]]; then
  LIB="$DEV_LIBRARY"
else
  MAIN="$(cd "$(git rev-parse --git-common-dir)/.." && pwd)"
  LIB="$(dirname "$MAIN")/violin_dev_library"
fi
# Two layouts: the old sync's single state.json, or the current sync's one
# file per item under state/ (scripts/dev_library_sync.py splits the first
# into the second on its first run).
[[ -f "$LIB/state.json" || -d "$LIB/state" ]] || { echo "no dev library at $LIB (set DEV_LIBRARY)" >&2; exit 1; }

# Prints "id<TAB>title" per piece, whichever layout.
list_titles() {
  python3 - "$LIB" <<'PY'
import json, os, sys
lib = sys.argv[1]
d = os.path.join(lib, "state", "titles")
if os.path.isdir(d):
    for pid in sorted(os.listdir(d)):
        print(f"{pid}\t{open(os.path.join(d, pid), encoding='utf-8').read().strip()}")
else:
    for pid, t in json.load(open(os.path.join(lib, "state.json")))["titles"].items():
        if t: print(f"{pid}\t{t}")
PY
}

if ! command -v yt-dlp >/dev/null; then
  echo "→ installing yt-dlp (brew)"
  brew install yt-dlp
fi
command -v ffmpeg >/dev/null || { echo "→ installing ffmpeg (brew)"; brew install ffmpeg; }

# Resolve the piece: an exact id, else a unique case-insensitive title match.
TITLES="$(list_titles)"
PIECE_ID="$(TITLES="$TITLES" python3 - "$PIECE" <<'PY'
import os, sys
titles = dict(l.split("\t", 1) for l in os.environ["TITLES"].splitlines() if "\t" in l)
q = sys.argv[1]
if q in titles:
    print(q); sys.exit()
exact = [k for k, t in titles.items() if t.lower() == q.lower()]
hits = exact or [k for k, t in titles.items() if q.lower() in t.lower()]
if len(hits) != 1:
    print(f"{'no' if not hits else len(hits)} pieces match {q!r}:", file=sys.stderr)
    for k in hits: print(f"  {k}  {titles[k]}", file=sys.stderr)
    sys.exit(1)
print(hits[0])
PY
)"
TITLE="$(printf '%s\n' "$TITLES" | awk -F'\t' -v id="$PIECE_ID" '$1 == id { sub(/^[^\t]*\t/, ""); print; exit }')"

VIDEO_ID="$(yt-dlp --no-playlist --print id "$URL")"
MEDIA_ID="cli_$(date +%s)"
DEST="$LIB/media/$PIECE_ID/$MEDIA_ID"
mkdir -p "$DEST"

if $VIDEO; then
  EXT=mp4
  echo "→ downloading video $VIDEO_ID for \"$TITLE\""
  yt-dlp --no-playlist -q --progress \
    -f "bv*[vcodec^=avc1][height<=720]+ba[ext=m4a]/b[ext=mp4][height<=720]" \
    --merge-output-format mp4 -o "$DEST/source.%(ext)s" "$URL"
else
  EXT=m4a
  echo "→ downloading audio $VIDEO_ID for \"$TITLE\""
  yt-dlp --no-playlist -q --progress -f "ba[ext=m4a]/ba" \
    -x --audio-format m4a -o "$DEST/source.%(ext)s" "$URL"
fi
[[ -f "$DEST/source.$EXT" ]] || { echo "download did not produce source.$EXT" >&2; rm -rf "$DEST"; exit 1; }

if [[ -n "$TRIM" ]]; then
  FROM="${TRIM%%-*}"; TO="${TRIM#*-}"
  ARGS=()
  [[ -n "$FROM" ]] && ARGS+=(-ss "$FROM")
  [[ -n "$TO" ]] && ARGS+=(-to "$TO")
  if $VIDEO; then CODEC=(-c:v libx264 -preset veryfast -crf 20 -c:a aac -b:a 160k)
  else CODEC=(-c:a aac -b:a 160k); fi
  echo "→ trimming to $TRIM"
  ffmpeg -v error -y -i "$DEST/source.$EXT" "${ARGS[@]}" "${CODEC[@]}" \
    -movflags +faststart "$DEST/trimmed.$EXT"
  mv "$DEST/trimmed.$EXT" "$DEST/source.$EXT"
fi

# The score's key, for the check. Scanned and edited pieces keep their score
# in the library; a bundled piece's is under assets/library.
SCORE=""
for f in "$LIB/editable_fixtures/$PIECE_ID.musicxml" "$LIB/scanned_pieces/$PIECE_ID.musicxml" \
         "$(dirname "$0")/../assets/library/$PIECE_ID/score.musicxml"; do
  [[ -f "$f" ]] && { SCORE="$f"; break; }
done
SUGGESTED=""
if [[ -n "$SCORE" ]]; then
  echo "→ checking the key"
  KEYS="$(uv run -q "$(dirname "$0")/audio_key.py" "$DEST/source.$EXT" "$SCORE" 2>/dev/null)" || KEYS=""
  if [[ -n "$KEYS" ]]; then
    echo "$KEYS" | sed -n '1,2p' | sed 's/^/    /'
    SUGGESTED="$(echo "$KEYS" | tail -1)"
  else
    echo "    (key check failed; skipped)"
  fi
else
  echo "→ no score found for $PIECE_ID; key check skipped"
fi
[[ "$TRANSPOSE" == auto ]] && TRANSPOSE="${SUGGESTED:-0}"
if [[ -n "$SUGGESTED" && "$SUGGESTED" != 0 && -z "$TRANSPOSE" ]]; then
  echo "    WARNING: the keys differ, so it won't align. Re-run with --transpose $SUGGESTED"
fi

if [[ -n "$TRANSPOSE" && "$TRANSPOSE" != 0 ]]; then
  command -v rubberband-r3 >/dev/null || { echo "→ installing rubberband (brew)"; brew install rubberband; }
  echo "→ shifting $TRANSPOSE semitones"
  TMPW="$(mktemp -d)"
  ffmpeg -v error -y -i "$DEST/source.$EXT" -vn "$TMPW/in.wav"
  rubberband-r3 -q -p "$TRANSPOSE" --formant "$TMPW/in.wav" "$TMPW/out.wav"
  if $VIDEO; then
    ffmpeg -v error -y -i "$DEST/source.$EXT" -i "$TMPW/out.wav" -map 0:v -map 1:a \
      -c:v copy -c:a aac -b:a 160k -movflags +faststart "$TMPW/out.$EXT"
  else
    ffmpeg -v error -y -i "$TMPW/out.wav" -c:a aac -b:a 160k -movflags +faststart "$TMPW/out.$EXT"
  fi
  mv "$TMPW/out.$EXT" "$DEST/source.$EXT"
  rm -rf "$TMPW"
fi
[[ "$TRANSPOSE" == 0 ]] && TRANSPOSE=""

LABEL="${LABEL_ARG:-$($VIDEO && echo "YouTube video" || echo "YouTube")}"

STATE_PATH="$(python3 - "$LIB" "$PIECE_ID" "$MEDIA_ID" "$EXT" "$LABEL" "$VIDEO" <<'PY'
import json, os, sys
lib, piece_id, media_id, ext, label, video = sys.argv[1:7]
ref = {"storage": "appFile", "path": f"media/{piece_id}/{media_id}/source.{ext}"}
entry = {
    "id": media_id,
    "label": label,
    "kind": "imported",
    "alignmentKey": f"media:{piece_id}:{media_id}",
    "audio": ref,
    "analysis": ref,
    "avOffsetMs": 0,
}
if video == "true":
    entry["video"] = ref
if os.path.isdir(os.path.join(lib, "state")):
    # One file per medium, formatted as dev_library_sync.py's dumps().
    rel = f"state/media/{piece_id}/{media_id}.json"
    os.makedirs(os.path.dirname(os.path.join(lib, rel)), exist_ok=True)
    with open(os.path.join(lib, rel), "w") as f:
        f.write(json.dumps(entry, indent=2, sort_keys=True, ensure_ascii=False) + "\n")
else:
    rel = "state.json"
    state = json.load(open(os.path.join(lib, rel)))
    state["pieceMedia"].setdefault(piece_id, []).append(entry)
    # Same formatting as the old sync's pull, so diffs stay small.
    json.dump(state, open(os.path.join(lib, rel), "w"), indent=2, ensure_ascii=False)
print(rel)
PY
)"

SIZE="$(du -h "$DEST/source.$EXT" | cut -f1 | tr -d ' ')"
echo "→ added \"$LABEL\" ($SIZE) to $PIECE_ID as $MEDIA_ID"

if $COMMIT; then
  git -C "$LIB" add "media/$PIECE_ID/$MEDIA_ID" "$STATE_PATH"
  git -C "$LIB" commit -q -m "$TITLE: add $($VIDEO && echo video || echo audio) (YouTube $VIDEO_ID${TRIM:+, $TRIM}${TRANSPOSE:+, transposed $TRANSPOSE})"
  echo "→ committed in $LIB"
fi
echo
echo "Push it to a device:  bash scripts/sync_dev_library.sh <device>"
