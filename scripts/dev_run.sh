#!/usr/bin/env bash
# Relaunch the Flutter dev server on a simulator using the fifo control pattern
# documented in CLAUDE.md. Safe to re-run: kills the previous run on THIS pipe first.
# Defaults to dev-iphone-se; pass another simulator name as $1, e.g.
#   scripts/dev_run.sh dev-ipad
#
# Parallel sessions (CLAUDE.md, "Parallel Claude sessions"): give each its own
# simulator and pipe, e.g.
#   FLUTTER_FIFO=/tmp/flutter_ctl_ipad bash scripts/dev_run.sh dev-ipad
# Only the flutter run and pipe holder attached to $FLUTTER_FIFO are killed. If
# another run already holds the device, the script refuses unless --takeover.
# (see README "Simulator names" for how the dev-* aliases are set up)
#
# Flavors (docs/family/mandolin-app.md): FLUTTER_FLAVOR=mandolin builds the
# Mandolin app, which installs beside Stringlings under its own bundle id.
# Unset, flutter uses pubspec's default-flavor (stringlings). The dev library
# sync knows only Stringlings' bundle id, so it is skipped for mandolin.
# FLUTTER_FLAVOR=windlings (the recorder, docs/family/windlings-app.md) is the
# same.
#   FLUTTER_FLAVOR=mandolin FLUTTER_FIFO=/tmp/flutter_ctl_mandolin bash scripts/dev_run.sh dev-ipad
set -u

# Before every launch the dev library is synced with this simulator (see
# scripts/sync_dev_library.sh); the app merges it as it starts. --no-sync skips
# it (--sync is still accepted, and is the default). Skipped with a note when
# ../violin_dev_library isn't checked out.
SYNC=1
TAKEOVER=""
ARGS=()
FLUTTER_ARGS=()
for arg in "$@"; do
  case "$arg" in
    --sync) SYNC=1 ;;
    --no-sync) SYNC="" ;;
    --takeover) TAKEOVER=1 ;;
    # Anything else starting with -- goes to flutter run, e.g.
    # --dart-define=SCREENSHOTS=true (README, "App Store screenshots").
    --*) FLUTTER_ARGS+=("$arg") ;;
    *) ARGS+=("$arg") ;;
  esac
done
DEVICE="${ARGS[0]:-${DEVICE:-dev-iphone-se}}"
# The App Store screenshot sims show only the bundled pieces, so they never take
# the dev library (its scanned pieces, and relabels synced back from there).
[[ "$DEVICE" == shots-* ]] && SYNC=""
FIFO="${FLUTTER_FIFO:-/tmp/flutter_ctl}"
FLAVOR="${FLUTTER_FLAVOR:-}"
if [[ -n "$FLAVOR" ]]; then
  FLUTTER_ARGS+=("--flavor" "$FLAVOR")
  if [[ "$FLAVOR" != stringlings && -n "$SYNC" ]]; then
    echo "flavor $FLAVOR: skipping the dev library sync (it targets Stringlings' bundle id)"
    SYNC=""
  fi
fi
LOG="${FLUTTER_LOG:-flutter_run.log}"

# The scanning models aren't bundled: the app downloads them on first open
# (docs/omr-model-download-plan.md). A dev run must not download 162 MB, so it
# reads them in place from a checkout's assets/engine (omr_models/ and
# ocr_models/, put there by scripts/fetch_omr_models.sh) through the debug-only
# OMR_MODELS_DIR define. The main checkout's first, so a worktree without
# models still scans; then this checkout's. A simulator reads the Mac's disk.
# Pass your own --dart-define=OMR_MODELS_DIR=... to override, or
# OMR_MODELS_DIR=none to try the real download.
HERE="$(cd "$(dirname "$0")/.." && pwd)"
MAIN="$(cd "$HERE" && dirname "$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)")"
has_models() { [[ $(ls "$1/omr_models/"*.onnx "$1/ocr_models/"*.onnx 2>/dev/null | wc -l) -ge 5 ]]; }
MODELS_DIR="${OMR_MODELS_DIR:-}"
if [[ -z "$MODELS_DIR" ]]; then
  for candidate in "$MAIN/assets/engine" "$HERE/assets/engine"; do
    if has_models "$candidate"; then MODELS_DIR="$candidate"; break; fi
  done
fi
if [[ " ${FLUTTER_ARGS[*]+${FLUTTER_ARGS[*]}} " == *"OMR_MODELS_DIR="* || "$MODELS_DIR" == none ]]; then
  :
elif [[ -n "$MODELS_DIR" ]]; then
  FLUTTER_ARGS+=("--dart-define=OMR_MODELS_DIR=$MODELS_DIR")
else
  echo "warning: no checkout has the scanning models; the app will download them (162 MB)." >&2
  echo "         run: bash scripts/fetch_omr_models.sh" >&2
fi

# Kill only what belongs to this pipe: the flutter run reading it and the
# `sleep 86400` holding its write end (fifo_pids, in dev_claims.sh). The same
# file records this launch against the Claude session, for its SessionEnd hook.
. "$(dirname "$0")/dev_claims.sh"
# A fast stand-in for the xattr pass Flutter makes before every iOS build
# (scripts/bin/xattr), inherited by the flutter run below.
export PATH="$(cd "$(dirname "$0")" && pwd)/bin:$PATH"
OWN=$(fifo_pids "$FIFO")

# Another flutter run on the same device that isn't ours: two runs would fight
# over the install, so stop rather than kill another session's dev server.
OTHERS=""
for pid in $(pgrep -f "flutter_tools.snapshot run .*-d $DEVICE( |\$)"); do
  grep -qx "$pid" <<<"$OWN" || OTHERS+="$pid "
done
if [[ -n "$OTHERS" ]]; then
  if [[ -n "$TAKEOVER" ]]; then
    echo "taking over $DEVICE from flutter run pid(s) $OTHERS"
    kill $OTHERS 2>/dev/null
  else
    echo "error: $DEVICE already has a flutter run not on $FIFO (pid $OTHERS)." >&2
    echo "       Another session may be using it. Pick another simulator and pipe," >&2
    echo "       e.g. FLUTTER_FIFO=/tmp/flutter_ctl_ipad $0 dev-ipad," >&2
    echo "       or pass --takeover to kill it." >&2
    exit 1
  fi
fi
[[ -n "$OWN" ]] && kill $OWN 2>/dev/null
sleep 1

# Ensure the simulator is booted, then show it. Whether this launch booted it
# decides whether the session's SessionEnd hook shuts it down (dev_stop.sh).
BOOTED_HERE=1
xcrun simctl list devices | grep -F "    $DEVICE (" | grep -q "Booted" && BOOTED_HERE=0
xcrun simctl boot "$DEVICE" 2>/dev/null || true
# Give the device a moment to reach Booted.
for _ in $(seq 1 20); do
  xcrun simctl list devices | grep "$DEVICE" | grep -q "Booted" && break
  sleep 1
done
# Xcode 27 replaced Simulator.app with Device Hub, which brings one device to
# the front through a devices:// link (by UDID, so resolve the name first;
# the trailing " (" keeps dev-iphone from matching dev-iphone-se). Older
# Xcodes still have Simulator.app.
UDID=$(xcrun simctl list devices | grep -F "    $DEVICE (" | grep -oE '[0-9A-F]{8}(-[0-9A-F]{4}){3}-[0-9A-F]{12}' | head -1)
if [[ -n "$UDID" ]] && open "devices://device/open?id=$UDID" 2>/dev/null; then
  :
else
  open -a Simulator 2>/dev/null || true
fi

if [[ -n "$SYNC" ]]; then
  LIBDIR="${DEV_LIBRARY:-$(dirname "$0")/../../violin_dev_library}"
  if [[ ! -d "$LIBDIR/.git" ]]; then
    echo "no dev library at $LIBDIR; launching without it"
  elif ! bash "$(dirname "$0")/sync_dev_library.sh" "$DEVICE" --no-launch; then
    echo "WARNING: dev library sync failed (see above); launching without it." >&2
  fi
fi

rm -f "$FIFO"
mkfifo "$FIFO"

# Stamp the build before launching, so the AppBar says which build is live and the
# expected value is right here in this script's output. See CLAUDE.md "Verify the
# build is live".
STAMP=$(bash "$(dirname "$0")/gen_build_info.sh")

flutter run -d "$DEVICE" ${FLUTTER_ARGS[@]+"${FLUTTER_ARGS[@]}"} < "$FIFO" > "$LOG" 2>&1 &

# Hold the write end open so the fifo doesn't close. Detached on purpose: `exec 3>`
# would last only as long as THIS shell, so the pipe would lose its only writer the
# moment the script exits — and every later `echo "r" > $FIFO` would be shouting into
# a closed pipe.
nohup sleep 86400 > "$FIFO" 2>/dev/null &

claim_record "$FIFO" "$DEVICE" "$BOOTED_HERE"

echo "launched (device=$DEVICE, pipe=$FIFO, log=$LOG${FLUTTER_ARGS[@]+, ${FLUTTER_ARGS[*]}})"
echo "$STAMP"
