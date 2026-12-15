// The camera scan's page capture without a document scanner, for builds
// with no Play Services (F-Droid; see docs/fdroid.md and
// scripts/fdroid_prepare.sh, which points doc_scanner.dart here). Same API
// as doc_scanner_gms.dart.
//
// It takes a plain photo with the system camera app (image_picker's
// ACTION_IMAGE_CAPTURE on Android). The scan then crops it in uCrop like a
// photo picked from the library, so the user frames the music there
// instead of in the scanner. No edge detection or perspective correction.
import 'package:image_picker/image_picker.dart';

/// Takes one photo with the system camera. Returns its path, or null if the
/// user cancelled. The caller reads and deletes it.
Future<List<String>?> scanDocumentPages() async {
  final photo = await ImagePicker().pickImage(source: ImageSource.camera);
  if (photo == null) return null;
  return [photo.path];
}
