# F-Droid

## Building without Play Services

F-Droid accepts no proprietary dependencies, and the Android app has exactly
one: `flutter_doc_scanner`, whose Android side depends on
`com.google.android.gms:play-services-mlkit-document-scanner` (and through it
ML Kit, `play-services-base`/`basement`/`tasks` and Firebase's component
libraries). It is used for one thing only, the Scan screen's camera button
(`OmrImageSource.camera`).

The seam is `lib/services/doc_scanner.dart`, which exports one of two files
with the same API, `scanDocumentPages()`:

- `doc_scanner_gms.dart` (Play, App Store, and every normal build): the system
  document scanner, ML Kit's on Android and VisionKit's on iOS. It is the only
  file that imports `flutter_doc_scanner`.
- `doc_scanner_none.dart` (F-Droid): a plain photo from the system camera app
  through `image_picker` (`ImageSource.camera`). `omr_service_io.dart` then
  crops it in uCrop exactly as it crops a photo picked from the library. The
  user loses the scanner's edge detection and perspective correction, and
  frames the music in the cropper instead. Photos, files and shared pages are
  unaffected.

`bash scripts/fdroid_prepare.sh` makes the switch. It deletes the
`flutter_doc_scanner` line from `pubspec.yaml` and its entry from
`pubspec.lock`, points `doc_scanner.dart` at the stub, deletes
`doc_scanner_gms.dart`, and runs `flutter pub get --enforce-lockfile`. F-Droid
resolves with that flag, which refuses a lock that doesn't match the pubspec
exactly, so the edited lock is checked and no other package's version can
move. (Left with the committed lock, it fails.) It is idempotent, and
F-Droid's recipe runs it in `prebuild`. Then build as usual
(`bash scripts/android_build.sh --release`). It edits tracked files; undo with
`git checkout -- pubspec.yaml pubspec.lock lib/services/ && flutter pub get`.

Check that nothing proprietary is left (needs a JDK; Android Studio's will do,
`export JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"`):

```bash
cd android && ./gradlew :app:dependencies \
  --configuration stringlingsReleaseRuntimeClasspath | grep -iE 'gms|firebase|mlkit'
```

That prints nothing after `fdroid_prepare.sh`. Before it, it lists
`play-services-mlkit-document-scanner`, `play-services-base`/`basement`/`tasks`,
`com.google.mlkit:common` and five `com.google.firebase` libraries. (Adding
`play` to the pattern also matches Media3's `exoplayer`, which is open source.)

One `gms` name is left in the merged manifest, and it isn't a dependency:
image_picker_android declares a disabled stub service,
`com.google.android.gms.metadata.ModuleDependencies`, to ask Play Services
for the backported photo picker on old Android versions. It has no code
behind it in the APK (the dex files have no `com/google/android/gms` class),
and it is in every build that uses image_picker.
