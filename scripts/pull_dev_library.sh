#!/usr/bin/env bash
# The pull half of the dev-library sync: take this device's changes into the
# library. Normally run by scripts/sync_dev_library.sh, not by hand.
#
#   bash scripts/pull_dev_library.sh dev-iphone                  # simulator
#   bash scripts/pull_dev_library.sh "Hazel iPad"                # physical device
#   bash scripts/pull_dev_library.sh dev-android                 # Android (AVD or serial)
#   bash scripts/pull_dev_library.sh dev-iphone ../lib --dry-run # print the plan only
#
# Three-way merge per item (a file, a media row, a title, a piece's synced
# display setting (fretStyle), a cached alignment, the library blob)
# between the library (L), the device (D) and the device's base (B, what it
# held at its last sync — `devLibrary.base` in its prefs):
#
#   L == D          nothing to do
#   D == B          the device hasn't moved; the push will bring it up to date
#   L == B, D != B  the device moved on: take D (write or delete)
#   all differ      conflict: take D, warn — the library's version is in git
#
# The push half (lib/services/dev_library_io.dart) runs the same table the
# other way. Fingerprints MUST match it: fnv1a and canonical_json below mirror
# `fnv1a` and `canonicalJson` there (pinned by test/dev_library_test.dart).
#
# The app should be stopped first (sync_dev_library.sh does this): it holds
# NSUserDefaults in memory, so a running app's prefs plist can be stale.
set -euo pipefail

DEVICE="${1:?usage: pull_dev_library.sh <device> [library_dir] [--dry-run]}"
cd "$(dirname "$0")/.."
LIB="../violin_dev_library"
DRY=""
for arg in "${@:2}"; do
  case "$arg" in
    --dry-run) DRY=1 ;;
    *) LIB="$arg" ;;
  esac
done
BUNDLE="name.howison.violinPracticeCompanion"
FOLDERS=(scanned_pieces editable_fixtures section_overrides media teacher_recordings scan_sources abc_sources source_originals instrument_layers)
source scripts/dev_library_android.sh

if android_resolve "$DEVICE"; then
  # Android: one tar of the synced folders, the prefs XML and the staged
  # state.json (scripts/dev_library_android.sh). The app should be stopped.
  android_check_installed
  TMP=$(mktemp -d)
  trap 'rm -rf "$TMP"' EXIT
  android_pull_docs "$TMP" "${FOLDERS[@]}"
  DOCS="$TMP/app_flutter"
  mkdir -p "$DOCS"
  PLIST="$TMP/$ANDROID_PREFS"
  STAGED_STATE="$DOCS/dev_library/state.json"
elif xcrun simctl list devices | grep -q "^ *$DEVICE ("; then
  DATA=$(xcrun simctl get_app_container "$DEVICE" "$BUNDLE" data)
  DOCS="$DATA/Documents"
  PLIST="$DATA/Library/Preferences/$BUNDLE.plist"
else
  # A physical device: copy just the synced folders and the prefs plist off it
  # (not all of Documents, which also holds the staged library itself).
  #
  # Like rsync, only what changed comes over. The synced folders are kept in a
  # per-device mirror on the Mac, with the device's listing (size and
  # modification time per file) as of the last pull; one listing call
  # (~3 s) says which files differ, and only those are copied. On Jamz that
  # took the pull from ~35 s (256 MB of media/ alone took 17 s) to a few.
  # A file changed on the device at the same size within the same second
  # would be missed; DEV_LIBRARY_FULL_PULL=1 clears the mirror and copies all.
  TMP=$(mktemp -d)
  trap 'rm -rf "$TMP"' EXIT
  MIRROR="${XDG_CACHE_HOME:-$HOME/Library/Caches}/vpc_dev_library/$DEVICE"
  [[ -n "${DEV_LIBRARY_FULL_PULL:-}" ]] && rm -rf "$MIRROR"
  DOCS="$MIRROR/Documents"
  PLIST="$TMP/prefs.plist"
  mkdir -p "$DOCS"
  # A copy can fail because the item doesn't exist (CoreDevice error 7000:
  # "Failed to retrieve the file node"; on newer iOS, NSCocoaErrorDomain error
  # 260, "no such file"), which is fine: a fresh install has no media/, no
  # prefs yet. ANY other failure (a locked iPad, a dropped tunnel)
  # must stop the sync: a folder that silently failed to copy looks exactly
  # like a folder the user emptied, and the merge would delete it all from the
  # library.
  copy_from() {
    local out
    # --timeout: a wedged CoreDevice tunnel otherwise hangs here forever (see
    # device_install.sh); a timeout is "any other failure" and stops the sync.
    if ! out=$(xcrun devicectl device copy from --timeout 60 --device "$DEVICE" --quiet \
        --domain-type appDataContainer --domain-identifier "$BUNDLE" \
        --source "$1" --destination "$2" 2>&1); then
      if grep -qE "error 7000|NSCocoaErrorDomain error 260" <<<"$out"; then
        return 0
      fi
      echo "copy of $1 from $DEVICE failed; stopping before anything is merged:" >&2
      echo "$out" | grep -m3 -E "ERROR|error" >&2
      echo "(is the device unlocked and awake?)" >&2
      exit 1
    fi
  }
  # The listing is the only proof of what the device holds: if it fails, stop.
  if ! out=$(xcrun devicectl device info files --timeout 60 --device "$DEVICE" \
      --domain-type appDataContainer --domain-identifier "$BUNDLE" \
      --subdirectory Documents --recurse --json-output "$TMP/listing.json" 2>&1); then
    echo "listing $DEVICE's files failed; stopping before anything is merged:" >&2
    echo "$out" | grep -m3 -E "ERROR|error" >&2
    exit 1
  fi
  # The plan, one line each: "DIR <folder>" (copy whole: many changes, or no
  # mirror yet), "GET <path>" (one changed file), "DEL <path>" (gone from the
  # device). Paths are relative to Documents.
  python3 - "$TMP/listing.json" "$MIRROR/listing.json" "$DOCS" "$TMP/new_listing.json" "${FOLDERS[@]}" > "$TMP/plan" <<'PY'
import json, os, sys
listing, old_path, docs, new_path, *folders = sys.argv[1:]
now = {}
for f in json.load(open(listing))["result"]["files"]:
    if f["resources"]["isDirectory"]:
        continue
    rel = f["relativePath"]
    if rel.split("/")[0] in folders:
        now[rel] = [f["metadata"]["size"], f["metadata"]["lastModDate"]]
old = json.load(open(old_path)) if os.path.exists(old_path) else None
for folder in folders:
    mine = {k: v for k, v in now.items() if k.split("/")[0] == folder}
    if old is None or not os.path.isdir(os.path.join(docs, folder)):
        if mine:
            print("DIR", folder)
        continue
    was = {k: v for k, v in old.items() if k.split("/")[0] == folder}
    changed = [k for k, v in mine.items() if was.get(k) != v]
    gone = [k for k in was if k not in mine]
    if len(changed) > 20:
        print("DIR", folder)
        continue
    for k in changed:
        print("GET", k)
    for k in gone:
        print("DEL", k)
json.dump(now, open(new_path, "w"))
PY
  got=0
  while read -r op rel; do
    case "$op" in
      DIR) rm -rf "${DOCS:?}/$rel"; copy_from "Documents/$rel" "$DOCS/$rel"; got=$((got + 1)) ;;
      GET) mkdir -p "$(dirname "$DOCS/$rel")"; copy_from "Documents/$rel" "$DOCS/$rel"; got=$((got + 1)) ;;
      DEL) rm -f "$DOCS/$rel" ;;
    esac
  done < "$TMP/plan"
  # Only now, with every copy done, is the mirror as the listing says.
  mv "$TMP/new_listing.json" "$MIRROR/listing.json"
  echo "copied $got changed item(s) from $DEVICE (mirror: $MIRROR)"
  copy_from "Library/Preferences/$BUNDLE.plist" "$PLIST"
  copy_from "Documents/dev_library/state.json" "$TMP/staged_state.json"
  STAGED_STATE="$TMP/staged_state.json"
fi
STAGED_STATE="${STAGED_STATE:-$DOCS/dev_library/state.json}"

# A device that has been synced before but has no prefs plist has had its app
# data wiped, not freshly installed — on 2026-11-03 `devicectl copy to
# --remove-existing-content` emptied a whole container. Its titles, media rows
# and sync base are gone, so a pull would read every piece as deleted on the
# device. Stop; relaunching the app restores it from the staged library (with
# no base the merge takes everything), then pull again.
if [[ -f "$STAGED_STATE" && ! -f "$PLIST" && -z "${DEV_LIBRARY_ALLOW_MISSING_PREFS:-}" ]]; then
  echo "$DEVICE has a staged library but no prefs plist: its app data looks wiped." >&2
  echo "Nothing pulled. Launch the app once (it restores from the staged library)," >&2
  echo "then sync again. Override: DEV_LIBRARY_ALLOW_MISSING_PREFS=1" >&2
  exit 1
fi

mkdir -p "$LIB"
python3 - "$DOCS" "$PLIST" "$LIB" "$DRY" "${FOLDERS[@]}" <<'PY'
import json, os, plistlib, re, shutil, sys
import xml.etree.ElementTree as ET

docs, plist, lib, dry, *folders = sys.argv[1:]

def fnv1a(data: bytes) -> str:
    h = 0x811c9dc5
    for b in data:
        h = ((h ^ b) * 0x01000193) & 0xffffffff
    return format(h, "x")

def canonical_json(v) -> str:
    return json.dumps(v, sort_keys=True, separators=(",", ":"), ensure_ascii=False)

def file_fp(rel, path):
    if rel.startswith(("media/", "teacher_recordings/", "scan_sources/")):
        return f"s{os.path.getsize(path)}"
    return "h" + fnv1a(open(path, "rb").read())

def value_fp(v):
    return "j" + fnv1a(canonical_json(v).encode("utf-8"))

# Exercises are app content, not library content: each device makes its own,
# and they regenerate from their recipes. Every key of one is left out, both
# ways. Mirrors devLibraryExerciseIds / devLibraryKeyBelongsTo in
# lib/services/dev_library_io.dart (pinned by test/dev_library_test.dart).
EXERCISE_MARKER = b'name="stringlings-exercise"'
def exercise_ids(root):
    d = os.path.join(root, "scanned_pieces")
    if not os.path.isdir(d):
        return set()
    out = set()
    for n in os.listdir(d):
        if n.endswith(".musicxml"):
            try:
                if EXERCISE_MARKER in open(os.path.join(d, n), "rb").read():
                    out.add(n[:-len(".musicxml")])
            except OSError:
                pass
    return out

def belongs_to(key, ids):
    return bool(ids) and any(p in ids for p in re.split(r"[:/.]", key))

def files(root):
    out = {}
    for folder in folders:
        top = os.path.join(root, folder)
        for dirpath, _, names in os.walk(top):
            for n in names:
                if n.startswith("."):
                    continue
                path = os.path.join(dirpath, n)
                rel = os.path.relpath(path, root)
                if rel == "scanned_pieces/index.json":
                    continue
                out["file:" + rel] = file_fp(rel, path)
    return out

# ── Library ──
state_path = os.path.join(lib, "state.json")
state = json.load(open(state_path)) if os.path.exists(state_path) else {}
state.setdefault("version", 2)
state.setdefault("titles", {})
state.setdefault("pieceMedia", {})
state.setdefault("display", {})
state.setdefault("alignments", {})
state.setdefault("pieceLibrary", None)

# Per-piece display settings that travel with the library — mirror of
# devLibrarySyncedDisplay in lib/services/dev_library_io.dart.
SYNCED_DISPLAY = {"fretStyle"}
def synced_display(rest):
    name, dot, pid = rest.partition(".")
    return bool(dot) and bool(name) and name in SYNCED_DISPLAY

def state_values(st):
    v = {f"title:{k}": t for k, t in st["titles"].items()}
    for pid, rows in st["pieceMedia"].items():
        for r in rows:
            v[f"media:{pid}/{r['id']}"] = r
    for k, val in st["display"].items():
        if synced_display(k) and isinstance(val, str):
            v[f"display:{k}"] = val
    # Raw pref strings, never decoded — see devLibraryAlignmentPrefix.
    for k, val in st["alignments"].items():
        if isinstance(val, str):
            v[f"alignment:{k}"] = val
    if st["pieceLibrary"] is not None:
        v["pieceLibrary"] = st["pieceLibrary"]
    return v

# ── Device ──
def load_prefs(path):
    if not os.path.exists(path):
        return {}
    if path.endswith(".xml"):
        # Android's FlutterSharedPreferences.xml. Every pref read here is a
        # <string>; other types (and lists, stored as prefixed strings) are
        # never looked at, so only strings are loaded.
        return {e.get("name"): e.text or "" for e in ET.parse(path).getroot()
                if e.tag == "string"}
    return plistlib.load(open(path, "rb"))
prefs = load_prefs(plist)
dev_values = {}
idx = os.path.join(docs, "scanned_pieces/index.json")
if os.path.exists(idx):
    try:
        for r in json.load(open(idx))["pieces"]:
            if r.get("title"):
                dev_values[f"title:{r['id']}"] = r["title"]
    except Exception:
        pass
for k, raw in prefs.items():
    if k.startswith("flutter.pieceMedia."):
        pid = k[len("flutter.pieceMedia."):]
        for r in json.loads(raw):
            if isinstance(r, dict) and isinstance(r.get("id"), str):
                dev_values[f"media:{pid}/{r['id']}"] = r
    elif k.startswith("flutter.display.") and isinstance(raw, str):
        rest = k[len("flutter.display."):]
        if synced_display(rest):
            dev_values[f"display:{rest}"] = raw
    elif k.startswith("flutter.mediaAlignment.") and isinstance(raw, str):
        dev_values[f"alignment:{k[len('flutter.mediaAlignment.'):]}"] = raw
if "flutter.pieceLibrary" in prefs:
    try:
        dev_values["pieceLibrary"] = json.loads(prefs["flutter.pieceLibrary"])
    except Exception:
        pass
base = json.loads(prefs.get("flutter.devLibrary.base", "{}"))

lib_values = state_values(state)
L = {**files(lib), **{k: value_fp(v) for k, v in lib_values.items()}}
D = {**files(docs), **{k: value_fp(v) for k, v in dev_values.items()}}

exercises = exercise_ids(lib) | exercise_ids(docs)
taken, conflicts, skipped = [], [], 0
# Library, device and the device's base all the same, item for item: the
# device already holds the library and knows it, so a push would change
# nothing. Reported to sync_dev_library.sh, which then skips the push.
converged = True
for key in sorted(set(L) | set(D) | set(base)):
    if belongs_to(key, exercises):
        skipped += 1
        continue
    l, d, b = L.get(key), D.get(key), base.get(key)
    if not (l == d == b):
        converged = False
    if key == "pieceLibrary" and b is None and l is not None:
        b = d  # a never-synced device's blob is only its first-launch seed
    if key.startswith("display:") and b is None and l is not None:
        b = d  # set before display settings travelled: the library's wins
    if key.startswith("alignment:") and b is None and l is not None:
        b = d  # aligned before alignments travelled: the library's wins
    if l == d or d == b:
        continue
    taken.append(key)
    if l != b:
        conflicts.append(key)

for key in taken:
    present = key in D
    print(f"  {'take' if present else 'drop'}  {key}{'   CONFLICT: took the device version' if key in conflicts else ''}")
    if dry:
        continue
    if key.startswith("file:"):
        rel = key[5:]
        dst = os.path.join(lib, rel)
        if present:
            os.makedirs(os.path.dirname(dst), exist_ok=True)
            shutil.copy2(os.path.join(docs, rel), dst)
        elif os.path.exists(dst):
            os.remove(dst)
            parent = os.path.dirname(dst)
            while os.path.abspath(parent) != os.path.abspath(lib) and not os.listdir(parent):
                os.rmdir(parent)
                parent = os.path.dirname(parent)
    elif key.startswith("title:"):
        pid = key[6:]
        if present:
            state["titles"][pid] = dev_values[key]
        else:
            state["titles"].pop(pid, None)
    elif key.startswith("media:"):
        pid, mid = key[6:].split("/", 1)
        rows = state["pieceMedia"].setdefault(pid, [])
        i = next((n for n, r in enumerate(rows) if r["id"] == mid), None)
        if present:
            if i is None:
                rows.append(dev_values[key])
            else:
                rows[i] = dev_values[key]
        elif i is not None:
            rows.pop(i)
        if not rows:
            del state["pieceMedia"][pid]
    elif key.startswith("display:"):
        if present:
            state["display"][key[8:]] = dev_values[key]
        else:
            state["display"].pop(key[8:], None)
    elif key.startswith("alignment:"):
        if present:
            state["alignments"][key[10:]] = dev_values[key]
        else:
            state["alignments"].pop(key[10:], None)
    elif key == "pieceLibrary":
        state["pieceLibrary"] = dev_values.get(key)

if not dry:
    state["titles"] = dict(sorted(state["titles"].items()))
    state["display"] = dict(sorted(state["display"].items()))
    state["alignments"] = dict(sorted(state["alignments"].items()))
    json.dump(state, open(state_path, "w"), indent=2, ensure_ascii=False)
    open(state_path, "a").write("\n")
if os.environ.get("DEV_LIBRARY_CONVERGED_FILE"):
    open(os.environ["DEV_LIBRARY_CONVERGED_FILE"], "w").write("yes" if converged else "no")
print(f"pull: {len(taken)} taken from the device, {len(conflicts)} conflicts"
      f"{f', {skipped} exercise keys left out' if skipped else ''}"
      f"{' (dry run, nothing written)' if dry else ''}")
PY
