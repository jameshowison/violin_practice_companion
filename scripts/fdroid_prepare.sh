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
#   3. runs `flutter pub get`, which rewrites pubspec.lock and the generated
#      plugin registrants without it.
#
# Idempotent: a second run finds nothing left to change. It edits tracked
# files, so undo with
#   git checkout -- pubspec.yaml pubspec.lock lib/services/ && flutter pub get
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

# 3. Resolve without it.
flutter pub get
if grep -q 'flutter_doc_scanner' pubspec.lock; then
  echo "✘ pubspec.lock still lists flutter_doc_scanner" >&2; exit 1
fi
echo "✔ F-Droid variant prepared (no flutter_doc_scanner, no Play Services)"
