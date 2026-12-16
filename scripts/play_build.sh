#!/usr/bin/env bash
# Build the Android App Bundle for Google Play, signed with the upload key.
#
#   bash scripts/play_build.sh [--flavor stringlings] [flutter args]
#
# The upload key lives in 1Password (howison-ssh-stuff vault, "Google Play upload key":
# the keystore attached as upload-keystore/jks, its password, alias "upload").
# It is read with `op read` (Touch ID) into a private temp dir, handed to
# Gradle through PLAY_UPLOAD_* (android/app/build.gradle.kts), and deleted on
# exit. Google re-signs for users with its own app signing key (Play App
# Signing), so a Play install can't be updated by a sideloaded APK, and the
# other way round.
#
# Like android_build.sh, it deletes Gradle's merged copies of libapp.so first
# and then checks that the bundle carries the build stamp just generated,
# because Gradle has packaged stale Dart before. It also checks the bundle's
# signer, and estimates the per-device download with bundletool if it's at
# ~/.local/share/bundletool/bundletool.jar.
#
# The version comes from pubspec.yaml (`version: x.y.z+N`, N = versionCode).
# Play refuses a versionCode it has already seen, so bump N per upload.
set -uo pipefail
cd "$(dirname "$0")/.."

FLAVOR="stringlings"; ARGS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --flavor) FLAVOR="$2"; shift 2 ;;
    -h|--help) sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) ARGS+=("$1"); shift ;;
  esac
done

export JAVA_HOME="${JAVA_HOME:-/Applications/Android Studio.app/Contents/jbr/Contents/Home}"
KEYTOOL="$JAVA_HOME/bin/keytool"
ITEM="op://howison-ssh-stuff/Google Play upload key"

KEYDIR="$(mktemp -d)"; chmod 700 "$KEYDIR"
trap 'rm -rf "$KEYDIR"' EXIT
echo "▶ reading the upload key from 1Password"
op read "$ITEM/upload-keystore/jks" --out-file "$KEYDIR/upload.jks" >/dev/null \
  || { echo "✘ couldn't read the keystore from 1Password" >&2; exit 1; }
export PLAY_UPLOAD_KEYSTORE="$KEYDIR/upload.jks"
PLAY_UPLOAD_PASSWORD="$(op read "$ITEM/password")" \
  || { echo "✘ couldn't read the key password" >&2; exit 1; }
export PLAY_UPLOAD_PASSWORD PLAY_UPLOAD_ALIAS=upload
KEY_SHA="$("$KEYTOOL" -list -v -keystore "$PLAY_UPLOAD_KEYSTORE" \
  -storepass:env PLAY_UPLOAD_PASSWORD -alias upload | sed -n 's/^[[:space:]]*SHA256: //p')"

cap() { echo "$(echo "${1:0:1}" | tr a-z A-Z)${1:1}"; }
VARIANT="${FLAVOR}Release"
INT=build/app/intermediates
for d in merged_jni_libs merged_native_libs stripped_native_libs; do
  rm -rf "$INT/$d/$VARIANT"
done

bash scripts/check_flutter_version.sh
bash scripts/gen_build_info.sh >/dev/null
STAMP="$(sed -n "s/.*kBuildRef = '\(.*\)';.*/\1/p" lib/build_info.dart)"
VERSION="$(sed -n 's/^version: //p' pubspec.yaml)"
echo "▶ flutter build appbundle --release --flavor $FLAVOR ${ARGS[*]:-} (version $VERSION)"
flutter build appbundle --release --flavor "$FLAVOR" ${ARGS[@]+"${ARGS[@]}"} 2>&1 \
  | grep -E '✓ Built|FAILURE|Error|error:' \
  || { echo "✘ build failed" >&2; exit 1; }
AAB="build/app/outputs/bundle/$VARIANT/app-$FLAVOR-release.aab"
[[ -f "$AAB" ]] || { echo "✘ no $AAB" >&2; exit 1; }

tmp="$(mktemp -d)"
unzip -q -o "$AAB" base/lib/arm64-v8a/libapp.so -d "$tmp"
if ! grep -a -q -F "$STAMP" "$tmp/base/lib/arm64-v8a/libapp.so"; then
  rm -rf "$tmp"; echo "✘ $AAB does not contain the Dart just compiled (no stamp '$STAMP')" >&2; exit 1
fi
rm -rf "$tmp"
echo "✔ carries this build's Dart ($STAMP)"

SIGNER="$("$KEYTOOL" -printcert -jarfile "$AAB" 2>/dev/null | sed -n 's/^[[:space:]]*SHA256: //p' | head -1)"
if [[ -z "$KEY_SHA" || "$SIGNER" != "$KEY_SHA" ]]; then
  echo "✘ $AAB is not signed with the upload key (signer: ${SIGNER:-none})" >&2; exit 1
fi
echo "✔ signed with the upload key"

BT="$HOME/.local/share/bundletool/bundletool.jar"
if [[ -f "$BT" ]]; then
  # The password goes by file (in the private temp dir) or env, never argv,
  # where any process could read it with ps.
  (umask 077; printf '%s' "$PLAY_UPLOAD_PASSWORD" > "$KEYDIR/pass")
  "$JAVA_HOME/bin/java" -jar "$BT" build-apks --bundle="$AAB" \
    --output="$KEYDIR/size.apks" --ks="$PLAY_UPLOAD_KEYSTORE" --ks-key-alias=upload \
    --ks-pass="file:$KEYDIR/pass" >/dev/null 2>&1 \
  && echo "▶ estimated download (bytes, min–max over devices):" \
  && "$JAVA_HOME/bin/java" -jar "$BT" get-size total --apks="$KEYDIR/size.apks" \
       --dimensions=ABI | sed 's/^/    /'
fi
echo "✔ done: $AAB ($(du -h "$AAB" | cut -f1)), version $VERSION"
