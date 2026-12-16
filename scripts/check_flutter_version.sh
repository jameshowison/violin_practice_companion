#!/usr/bin/env bash
# Warn when the Flutter on PATH isn't the one pinned in .fvmrc.
#
#   bash scripts/check_flutter_version.sh     # exit 0 either way; prints a warning
#
# .fvmrc (FVM's format) is the single pin of the Flutter version. F-Droid's
# recipe reads it and checks out that version of its flutter srclib
# (docs/fdroid.md, "Flutter version"), so the store builds and F-Droid's
# build should come from the same Flutter. Called by android_build.sh and
# play_build.sh. To move Flutter: upgrade, then edit .fvmrc in the same commit.
cd "$(dirname "$0")/.."
pinned="$(grep flutter .fvmrc | cut -d ":" -f2 | cut -d "\"" -f2)"
local_v="$(flutter --version --machine 2>/dev/null \
  | sed -n 's/.*"frameworkVersion": *"\([^"]*\)".*/\1/p')"
if [[ -z "$pinned" ]]; then
  echo "⚠ .fvmrc has no flutter version" >&2
elif [[ "$local_v" != "$pinned" ]]; then
  echo "⚠ Flutter ${local_v:-?} on PATH, but .fvmrc pins $pinned (F-Droid builds with $pinned)" >&2
fi
exit 0
