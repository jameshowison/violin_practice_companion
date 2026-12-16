#!/usr/bin/env bash
# Turn this checkout into the F-Droid variant: no Google Play Services.
#
#   bash scripts/fdroid_prepare.sh        # from anywhere; works on the repo root
#
# F-Droid's build recipe (fdroiddata metadata) runs this in `prebuild`, before
# its scanner and the build. See docs/fdroid.md, "Building without Play
# Services".
#
# The one Play Services dependency is flutter_doc_scanner, whose Android side
# pulls in play-services-mlkit-document-scanner (and with it ML Kit,
# play-services-base/basement/tasks and Firebase's components). So this:
#   1. removes flutter_doc_scanner from pubspec.yaml;
#   2. points lib/services/doc_scanner.dart at doc_scanner_none.dart (the
#      camera scan then takes a plain photo with the system camera, and the
#      usual uCrop step frames it), and deletes doc_scanner_gms.dart, the
#      only file that imports the package;
#   3. drops its entry from pubspec.lock and runs `flutter pub get
#      --enforce-lockfile` (as F-Droid resolves), which regenerates the
#      plugin registrants without it;
#   4. sets stringlings.fdroid=true in android/gradle.properties: package id
#      app.stringlings.fdroid, arm64-v8a only;
#   5. lowers Gradle's and Kotlin's memory limits and caps the workers, so the
#      build fits on F-Droid's build server (the defaults here assume a dev
#      Mac).
#
# Idempotent: a second run finds nothing left to change. It edits tracked
# files, so undo with
#   git checkout -- pubspec.yaml pubspec.lock lib/services/ android/gradle.properties \
#     && flutter pub get
#
# Check the result (needs a JDK; Android Studio's will do):
#   cd android && ./gradlew :app:dependencies \
#     --configuration stringlingsReleaseRuntimeClasspath \
#     | grep -iE 'gms|firebase|mlkit'          # want no output
set -euo pipefail
cd "$(dirname "$0")/.."

# 1. The dependency line (and nothing else: no other key contains the name).
if grep -qE '^[[:space:]]*flutter_doc_scanner:' pubspec.yaml; then
  sed -i.bak '/^[[:space:]]*flutter_doc_scanner:/d' pubspec.yaml && rm -f pubspec.yaml.bak
  echo "pubspec.yaml: removed flutter_doc_scanner"
fi

# 2. The scanner seam.
seam=lib/services/doc_scanner.dart
if grep -q "^export 'doc_scanner_gms.dart';" "$seam"; then
  sed -i.bak "s/^export 'doc_scanner_gms.dart';/export 'doc_scanner_none.dart';/" "$seam" && rm -f "$seam.bak"
  echo "$seam: now exports doc_scanner_none.dart"
fi
grep -q "^export 'doc_scanner_none.dart';" "$seam" \
  || { echo "✘ $seam does not export doc_scanner_none.dart" >&2; exit 1; }
if [[ -f lib/services/doc_scanner_gms.dart ]]; then
  rm lib/services/doc_scanner_gms.dart
  echo "removed lib/services/doc_scanner_gms.dart"
fi

# Nothing in Dart may still name the package.
if left="$(grep -rln 'package:flutter_doc_scanner' lib packages 2>/dev/null)"; then
  echo "✘ still imported by: $left" >&2; exit 1
fi

# 3. Drop its entry from pubspec.lock by hand (it has no dependencies of its
# own that nothing else uses, so that is its whole footprint), then resolve
# with --enforce-lockfile: F-Droid's recipe resolves that way, and it fails
# if the edited lock doesn't match pubspec.yaml exactly, so no other
# package's version can move.
awk '
  /^  flutter_doc_scanner:$/ { skip = 1; next }
  skip && /^  [^ ]/          { skip = 0 }
  skip && /^[^ ]/            { skip = 0 }
  !skip
' pubspec.lock > pubspec.lock.tmp && mv pubspec.lock.tmp pubspec.lock
if grep -q 'flutter_doc_scanner' pubspec.lock; then
  echo "✘ pubspec.lock still lists flutter_doc_scanner" >&2; exit 1
fi
flutter pub get --enforce-lockfile

# 4. The Gradle switch (android/app/build.gradle.kts): package id
# app.stringlings.fdroid, and arm64-v8a only, with versionCode left at
# pubspec's build number.
if ! grep -q '^stringlings.fdroid=true$' android/gradle.properties; then
  printf '\nstringlings.fdroid=true\n' >> android/gradle.properties
  echo "android/gradle.properties: stringlings.fdroid=true"
fi

# 5. Memory for F-Droid's build server.
gp=android/gradle.properties
jvm='-Xmx3g -XX:MaxMetaspaceSize=1g -XX:ReservedCodeCacheSize=256m'
sed -i.bak "s/^org.gradle.jvmargs=.*/org.gradle.jvmargs=$jvm/" "$gp" && rm -f "$gp.bak"
for line in kotlin.daemon.jvmargs=-Xmx1g org.gradle.workers.max=4; do
  grep -qx "$line" "$gp" || echo "$line" >> "$gp"
done
echo "$gp: memory limits for the build server"
echo "✔ F-Droid variant prepared (no flutter_doc_scanner, no Play Services)"
