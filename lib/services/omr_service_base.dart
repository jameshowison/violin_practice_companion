import 'dart:typed_data';

/// Where the page image comes from before the OMR pipeline runs.
/// [camera] drives the live document scanner; [photoLibrary] picks an existing
/// photo; [file] picks an image or PDF from the file system; [shared] takes
/// images or PDFs another app handed over (Open in, the share sheet), passed
/// to [OmrServiceBase.scan] as `sharedFiles`.
enum OmrImageSource { camera, photoLibrary, file, shared }

/// Stages reported via [OmrServiceBase.scan]'s `onProgress` callback, in
/// order. Capture and crop happen on-device before handing the colour crop to
/// the `homr_flutter` recognition pipeline (which resizes it and applies CLAHE).
enum OmrScanStage {
  capturing,
  cropping,
  readingTitle,
  segmenting,
  detecting,
  recognising,
  assembling,
  readingChords,
  readingLyrics,
}

/// One page as it went into recognition: the image as acquired, and the
/// user's colour crop of it — the exact input the OMR pipeline received. Kept so a bad scan can be diagnosed afterwards; see
/// `ScanSourceStore`.
class ScanSourcePage {
  final Uint8List original;
  final Uint8List cropped;
  const ScanSourcePage({required this.original, required this.cropped});
}

/// A recognised piece: its MusicXML, and the title read off the first page
/// (or a dated default when none could be read — see `title_recognizer.dart`).
///
/// [lyrics] are the verses read under the staves, verse 1 first, each as
/// the lyrics editor's text with one line per printed system (plan.md §8,
/// Phase 4); empty when the page has none. They are not in [musicXml].
class OmrScanResult {
  /// The piece: the top staff, if the page had staves joined into systems.
  final String musicXml;
  final String title;
  final List<String> lyrics;

  /// The other staves of joined systems (a second violin under a bracket),
  /// each a single-staff score like [musicXml], top to bottom. Empty for a
  /// page of single staves. The person scanning chooses whether each becomes
  /// a piece of its own ([saveScan]'s `keepOtherParts`).
  final List<String> otherParts;

  /// The names printed beside the joined staves, one per part ([musicXml]
  /// first, then [otherParts]), null where none was read. Empty when none
  /// were read at all.
  final List<String?> partNames;

  /// What was left out of the parts, in words for the player ("Kept the
  /// first voice only."), as an import reports it. Empty when nothing was.
  final List<String> notes;

  const OmrScanResult(
      {required this.musicXml,
      required this.title,
      this.lyrics = const [],
      this.otherParts = const [],
      this.partNames = const [],
      this.notes = const []});
}

/// Scans one or more pages of printed sheet music and recognises them as a
/// single MusicXML piece.
///
/// [OmrService] in `omr_service_io.dart` drives a real document scanner +
/// on-device OMR pipeline.
abstract class OmrServiceBase {
  /// Returns the recognised piece, or `null` if the user cancels at any
  /// step (acquiring the pages or cropping any of them). [source] selects
  /// where the pages come from. The title is read from the first page, just
  /// above and into its crop, and embedded as the MusicXML work-title.
  ///
  /// Multi-page sources — a scanned multi-page document, several
  /// photo-library selections, or a multi-page PDF — are all imported as one
  /// piece: every page is acquired, cropped, and recognised in order, then
  /// concatenated into a single continuous MusicXML result.
  ///
  /// [onSourcePages] receives every page's source images once the last crop
  /// is done, before recognition starts, so the caller can keep what a
  /// nonsense result was recognised from.
  ///
  /// [onSourceDocuments] receives, at the same moment, each PDF the pages
  /// were rendered from, whole, so the piece can keep the document itself
  /// and not only its rendered pages. Not called when no PDF was picked.
  ///
  /// [sharedFiles] are the local paths of the images and PDFs to scan when
  /// [source] is [OmrImageSource.shared], in page order. The caller owns
  /// them; the scan only reads them.
  Future<OmrScanResult?> scan({
    OmrImageSource source = OmrImageSource.camera,
    List<String> sharedFiles = const [],
    void Function(OmrScanStage stage)? onProgress,
    void Function(List<ScanSourcePage> pages)? onSourcePages,
    void Function(List<Uint8List> pdfs)? onSourceDocuments,
  });
}
