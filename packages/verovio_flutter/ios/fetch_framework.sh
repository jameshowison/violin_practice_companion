#!/usr/bin/env bash
# Puts upstream's prebuilt VerovioFFI.xcframework into ios/Frameworks, which
# this vendored copy doesn't commit (README.md, "Vendored copy"). Called by the
# podspec when the framework is missing, so `pod install` does it unasked.
# Taken from the published verovio_flutter 0.3.1 archive, checked against the
# sha256 pub itself records for it (pubspec.lock); the local pub cache is used
# when it already holds that version.
set -euo pipefail
cd "$(dirname "$0")"
DEST=Frameworks/VerovioFFI.xcframework
[[ -d "$DEST" ]] && exit 0

VERSION=0.3.1
SHA256=39725851b3f4a2a33079b0b3aca3569578ecc1037f952224da69b556ca71695c
CACHED="${PUB_CACHE:-$HOME/.pub-cache}/hosted/pub.dev/verovio_flutter-$VERSION/ios/$DEST"

mkdir -p Frameworks
if [[ -d "$CACHED" ]]; then
  cp -R "$CACHED" "$DEST.tmp"
else
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' EXIT
  curl -fsSL -o "$tmp/pkg.tar.gz" \
    "https://pub.dev/api/archives/verovio_flutter-$VERSION.tar.gz"
  echo "$SHA256  $tmp/pkg.tar.gz" | shasum -a 256 -c - >/dev/null \
    || { echo "verovio_flutter $VERSION archive: checksum mismatch" >&2; exit 1; }
  tar -xzf "$tmp/pkg.tar.gz" -C "$tmp" "ios/$DEST"
  mv "$tmp/ios/$DEST" "$DEST.tmp"
fi
mv "$DEST.tmp" "$DEST"
echo "verovio_flutter: fetched $DEST ($VERSION)"
