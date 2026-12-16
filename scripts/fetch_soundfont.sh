#!/usr/bin/env bash
# Put the app's soundfont into assets/engine/soundfonts/generaluser_gs.sf2:
# GeneralUser GS (S. Christian Collins) cut down to the presets the app plays.
# Run once per checkout, before building:
#
#   bash scripts/fetch_soundfont.sh
#
# The bank is not in git. This downloads GeneralUser GS at a pinned commit,
# checks its SHA-256, cuts it with scripts/subset_soundfont.py (deterministic)
# and checks the result's SHA-256 too, so every checkout and F-Droid's build
# get the same 3.9 MB file. With a sibling ../GeneralUser-GS checkout holding
# the same release it's read from there instead (offline). A bundled bank
# that is already correct is left alone.
#
# If the app starts playing another instrument, add its --keep below (README,
# "The soundfont"), rerun with --update to print the new SUBSET_SHA, and
# commit both.
set -euo pipefail
cd "$(dirname "$0")/.."

# GeneralUser GS v2.0.3 ("Update SoundFont to v2.0.3", 2026-02-23).
COMMIT=97049183643d5fc5a9322a69c5b09efb667c6c3a
URL=https://raw.githubusercontent.com/mrbumpy409/GeneralUser-GS/$COMMIT/GeneralUser-GS.sf2
SOURCE_SHA=9575028c7a1f589f5770fccc8cff2734566af40cd26ed836944e9a5152688cfe
SUBSET_SHA=61ec604554ef9672492ec82a20dbca0c7208f4e5de76f6e32d402ed4218f6638
KEEP=(--keep 0:40 --keep 0:41 --keep 0:42 --keep 0:73 --keep 16:25 --keep 128:0:76,77)
OUT=assets/engine/soundfonts/generaluser_gs.sf2

sha256() {
  if command -v sha256sum >/dev/null; then sha256sum "$1" | cut -d' ' -f1
  else shasum -a 256 "$1" | cut -d' ' -f1; fi
}

update=false
[[ "${1:-}" == "--update" ]] && update=true

if ! $update && [[ -f "$OUT" ]] && [[ "$(sha256 "$OUT")" == "$SUBSET_SHA" ]]; then
  echo "✔ $OUT already present and correct"
  exit 0
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
src=$tmp/GeneralUser-GS.sf2

sibling=../GeneralUser-GS/GeneralUser-GS.sf2
if [[ -f "$sibling" ]] && [[ "$(sha256 "$sibling")" == "$SOURCE_SHA" ]]; then
  cp "$sibling" "$src"
  echo "GeneralUser GS: copied from $sibling"
else
  curl -fsSL -o "$src" "$URL"
  echo "GeneralUser GS: downloaded at ${COMMIT:0:8}"
fi
got=$(sha256 "$src")
if [[ "$got" != "$SOURCE_SHA" ]]; then
  echo "✘ GeneralUser GS checksum $got, want $SOURCE_SHA" >&2
  exit 1
fi

python3 scripts/subset_soundfont.py "$src" "$OUT" "${KEEP[@]}"
got=$(sha256 "$OUT")
if $update; then
  echo "SUBSET_SHA=$got"
elif [[ "$got" != "$SUBSET_SHA" ]]; then
  rm -f "$OUT"
  echo "✘ subset checksum $got, want $SUBSET_SHA" >&2
  exit 1
fi
echo "✔ $OUT"
