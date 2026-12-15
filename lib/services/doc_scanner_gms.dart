// The camera scan's page capture, through flutter_doc_scanner: VisionKit's
// document camera on iOS, Play Services' ML Kit document scanner on
// Android. The ONLY file that imports flutter_doc_scanner.
//
// An F-Droid build has no Play Services: scripts/fdroid_prepare.sh drops
// the package from pubspec.yaml and points doc_scanner.dart at
// doc_scanner_none.dart instead, which has the same API.
import 'package:flutter_doc_scanner/flutter_doc_scanner.dart';

/// Opens the system document scanner for one page. Returns the captured
/// pages' image paths (a file path on iOS, a content:// URI on Android),
/// or null if the user cancelled. The caller reads and deletes them.
Future<List<String>?> scanDocumentPages() async {
  final result = await FlutterDocScanner().getScannedDocumentAsImages(
    page: 1,
    imageFormat: ImageFormat.jpeg,
  );
  if (result == null || result.images.isEmpty) return null;
  return List.of(result.images);
}
