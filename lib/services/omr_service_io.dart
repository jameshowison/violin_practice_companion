import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:homr_flutter/homr_flutter.dart';
import 'package:image_cropper/image_cropper.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdfx/pdfx.dart';

import 'package:musicxml_tools/musicxml_tools.dart';
import 'bundled_asset_path.dart';
import 'chord_reader.dart';
import 'doc_scanner.dart';
import 'part_name_reader.dart';
import 'lyric_reader.dart';
import 'omr_service_base.dart';
import 'storage_cleanup_io.dart';
import 'title_recognizer.dart';

/// Mobile/desktop scan-to-MusicXML pipeline: acquire every page's image
/// (document scanner, photo library, or file/PDF) → crop each page to the
/// music region, in colour at full resolution → `homr_flutter` recognition
/// (resize to 1920 + CLAHE inside), concatenated across pages into one piece.
class OmrService implements OmrServiceBase {
  static const _contentResolverChannel = MethodChannel('dev.homr/content_resolver');
  static const _orientationLock = MethodChannel('stringlings/orientation_lock');
  static const _documentCamera = MethodChannel('stringlings/document_camera');

  /// homr's models, bundled with the app by scripts/fetch_omr_models.sh.
  /// Opened by path: on iOS that reads them in place, where the plugin's own
  /// asset loader would copy all 142 MB into Library/Caches first.
  static final _models = OmrModels.inAssetDir('assets/engine/omr_models',
      resolvePath: bundledAssetPath);

  @override
  Future<OmrScanResult?> scan({
    OmrImageSource source = OmrImageSource.camera,
    List<String> sharedFiles = const [],
    void Function(OmrScanStage stage)? onProgress,
    void Function(List<ScanSourcePage> pages)? onSourcePages,
    void Function(List<Uint8List> pdfs)? onSourceDocuments,
  }) async {
    onProgress?.call(OmrScanStage.capturing);
    final pages = await _acquire(source, sharedFiles);
    if (pages == null || pages.isEmpty) return null;

    // No preprocessing before the crop, and no binarization after it: the
    // user crops the page as acquired, at full resolution, and that colour
    // crop is the recogniser's input. OmrOrchestrator resizes it to 1920 px
    // wide and applies CLAHE, exactly as Python homr does. Both earlier steps
    // were harmful: resizing the WHOLE page to 1920 before cropping left a
    // half-page crop at 960 px, half the scale homr expects, and a fixed
    // threshold at 128 erased the grey staff lines of a photographed page
    // ("I Love the Mountains", Oct 2026). See
    // homr_flutter/integration_test/threshold_strategy_test.dart.
    onProgress?.call(OmrScanStage.cropping);
    final croppedPages = <Uint8List>[];
    for (var i = 0; i < pages.length; i++) {
      final cropped = await _cropToMusic(
        pages[i],
        pageIndex: i,
        pageCount: pages.length,
      );
      if (cropped == null) return null; // cancelling any page's crop cancels the whole scan
      croppedPages.add(cropped);
    }
    onSourcePages?.call([
      for (var i = 0; i < pages.length; i++)
        ScanSourcePage(original: pages[i], cropped: croppedPages[i]),
    ]);
    if (_pdfs.isNotEmpty) onSourceDocuments?.call(List.of(_pdfs));

    return recognise(croppedPages, firstOriginal: pages[0], onProgress: onProgress);
  }

  /// Everything a scan does after the crop: the title, recognition and its
  /// repairs, the printed chords, the lyrics. [croppedPages] are the
  /// recogniser's input, in page order; [firstOriginal] is the first page as
  /// acquired (the title can sit above the crop), the first crop if null.
  /// [scan] runs it after its picker and cropper; the debug `scanFiles`
  /// extension (`lib/debug/scan_files.dart`) runs it on files headlessly.
  Future<OmrScanResult> recognise(List<Uint8List> croppedPages,
      {Uint8List? firstOriginal, void Function(OmrScanStage stage)? onProgress}) async {
    // The title is printed over the first page's music: read it from the
    // page around the top of that crop. Never fails the scan.
    onProgress?.call(OmrScanStage.readingTitle);
    final read = await TitleRecognizer()
        .recognise(original: firstOriginal ?? croppedPages[0], cropped: croppedPages[0]);
    final title = (read == null || read.isEmpty) ? _defaultTitle(DateTime.now()) : read;

    final recognised =
        await OmrOrchestrator(models: _models).recogniseMultiPageWithStaves(
      croppedPages,
      title: title,
      onProgress: (pageIndex, stage) => onProgress?.call(switch (stage) {
        OmrStage.segmenting => OmrScanStage.segmenting,
        OmrStage.detecting => OmrScanStage.detecting,
        OmrStage.recognising => OmrScanStage.recognising,
        OmrStage.assembling => OmrScanStage.assembling,
      }),
    );
    // The recogniser misreads time-signature digits far more often than note
    // values: re-derive the meters from the bars (MeterRepair). Its whole
    // rests are whole-bar rests, which say nothing about the meter, so they
    // are marked first and sized to their bars after (BarRestRepair). Then,
    // against those meters, drop the triplets it made out of fingerings
    // (TupletRepair).
    //
    // Staves joined on the page come back as one score on several staves;
    // the app follows one line, so they are split first, one score per
    // staff (StaffSplitter), and each is repaired as a score of its own.
    String repair(String xml) => TupletRepair.repair(
        BarRestRepair.fit(MeterRepair.repair(BarRestRepair.mark(xml))));
    //
    // Each part is then brought down to one line, as an imported file is
    // (MusicXmlFileReader.oneLine): a second voice on a staff, such as a
    // held note under a moving melody, is dropped, since the app plays a
    // bar's notes one after another. Before the repairs, which measure bars.
    final lineNotes = <String>{};
    final parts = [
      for (final p in StaffSplitter.split(recognised.musicXml))
        repair(() {
          final line = MusicXmlFileReader.oneLine(p);
          lineNotes.addAll(line.notes);
          return line.xml;
        }())
    ];

    // The chord names printed over the staves, written in as the piece's
    // own chords. Never fails the scan.
    onProgress?.call(OmrScanStage.readingChords);
    final withChords = await ChordReader.readAll(croppedPages, recognised.staves, parts);
    final otherParts = withChords.sublist(1);

    // The words under the staves homr read, one line per printed system,
    // for the lyrics editor to open on. Never fails the scan.
    onProgress?.call(OmrScanStage.readingLyrics);
    final lyrics = await LyricReader.read(croppedPages, recognised.staves);
    final partNames = otherParts.isEmpty
        ? const <String?>[]
        : await PartNameReader.read(croppedPages, recognised.staves);
    return OmrScanResult(
        musicXml: withChords.first,
        title: title,
        lyrics: lyrics,
        otherParts: otherParts,
        partNames: partNames,
        notes: lineNotes.toList());
  }

  static const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

  /// When no title can be read: "Scanned piece 10 Nov 2026 16:40". Rename it
  /// by pressing and holding it in the piece list.
  static String _defaultTitle(DateTime t) {
    String two(int n) => n.toString().padLeft(2, '0');
    return 'Scanned piece ${t.day} ${_months[t.month - 1]} ${t.year} ${two(t.hour)}:${two(t.minute)}';
  }

  /// Acquire the raw page-image bytes (JPEG or PNG), one entry per page, in
  /// page order, from the chosen [source]. Returns null if the user cancels
  /// the picker. The cropper and the recogniser both decode either format,
  /// so no conversion is needed here.
  Future<List<Uint8List>?> _acquire(
      OmrImageSource source, List<String> sharedFiles) async {
    switch (source) {
      case OmrImageSource.camera:
        return _acquireFromCamera();
      case OmrImageSource.photoLibrary:
        return _acquireFromPhotos();
      case OmrImageSource.file:
        return _acquireFromFile();
      case OmrImageSource.shared:
        return _acquireFromShared(sharedFiles);
    }
  }

  Future<List<Uint8List>?> _acquireFromCamera() async {
    // On iOS, flutter_doc_scanner uses VisionKit's
    // VNDocumentCameraViewController. Where that doesn't exist, its
    // initializer throws an uncatchable ObjC NSException that aborts the
    // whole app, so ask the system first (AppDelegate.swift, "Document
    // camera"). It is missing in two places:
    //  - the Simulator, which has no camera at all: fail with a friendly
    //    message the ScanScreen can show. Use Photos or File to scan there.
    //  - the iPad app on a Mac (Mac App Store 1.2.1 build 11 crashed so,
    //    2026-12-17). UIImagePickerController's camera is there, with the
    //    Mac's own camera as its only, front, device (measured on a MacBook
    //    Pro), so take a plain photo, as the F-Droid build does, and let the
    //    crop step below frame the music.
    //
    // Android's scanner (Play Services ML Kit) runs fine on an emulator with
    // a Play Store image, against its virtual camera scene (checked
    // 2026-11-17 on dev-android), so it isn't refused there.
    if (Platform.isIOS &&
        await _documentCamera.invokeMethod<bool>('isSupported') != true) {
      final ios = await DeviceInfoPlugin().iosInfo;
      if (!ios.isPhysicalDevice) {
        throw UnsupportedError(
          'Camera scanning needs a real device — the simulator has no '
          'document camera. Use "Choose from Photos" or "Choose File" instead.',
        );
      }
      return _acquireCameraPhoto(
          ios.isiOSAppOnMac ? CameraDevice.front : CameraDevice.rear);
    }

    // VisionKit's camera rotates with the device, mid-scan too, so iOS pins
    // the app (scanner included) to its current orientation until it returns
    // (AppDelegate.swift, "Orientation lock"). Android's scanner is Play
    // Services' own activity, with no orientation option: nothing to do there.
    final lock = Platform.isIOS;
    if (lock) await _orientationLock.invokeMethod<void>('lock');
    final List<String>? images;
    try {
      // doc_scanner.dart: the document scanner, or in an F-Droid build a
      // plain camera photo, which the crop step below then frames.
      images = await scanDocumentPages();
    } finally {
      if (lock) await _orientationLock.invokeMethod<void>('unlock');
    }
    if (images == null || images.isEmpty) return null;

    final pages = <Uint8List>[];
    for (final path in images) {
      final file = await _resolveToFile(path);
      pages.add(await file.readAsBytes());
      // The scanner writes each page loose into Documents (iOS) and never
      // removes it; the bytes are all the pipeline needs from here on.
      await StorageCleanup.instance.deleteScratch(path);
      await StorageCleanup.instance.deleteScratch(file.path);
    }
    return pages;
  }

  /// False only on the iOS Simulator, where VisionKit's document camera
  /// throws on init and crashes the app (see [_acquireFromCamera]).
  /// Everywhere else the camera path is attempted (on a Mac, as a plain
  /// photo), and fails through the plugin if there is no camera.
  static Future<bool> cameraScanAvailable() async {
    if (!Platform.isIOS) return true;
    return (await DeviceInfoPlugin().iosInfo).isPhysicalDevice;
  }

  /// One plain photo, where iOS has no document camera (see
  /// [_acquireFromCamera]). [device] is front on a Mac, whose camera
  /// UIImagePickerController lists as the front one only; asking for the
  /// rear would get image_picker's "Camera not available" alert.
  Future<List<Uint8List>?> _acquireCameraPhoto(CameraDevice device) async {
    final photo = await ImagePicker()
        .pickImage(source: ImageSource.camera, preferredCameraDevice: device);
    if (photo == null) return null;
    final bytes = await photo.readAsBytes();
    await StorageCleanup.instance.deleteScratch(photo.path);
    return [bytes];
  }

  Future<List<Uint8List>?> _acquireFromPhotos() async {
    // pickMultiImage() signals cancel with an empty list, never null — unlike
    // pickImage(), which this replaces.
    final picked = await ImagePicker().pickMultiImage();
    if (picked.isEmpty) return null;

    final pages = <Uint8List>[];
    for (final file in picked) {
      pages.add(await file.readAsBytes());
      await StorageCleanup.instance.deleteScratch(file.path); // picker's copy
    }
    return pages;
  }

  /// The PDFs [_acquireFromFile] rendered pages from, whole.
  final _pdfs = <Uint8List>[];

  Future<List<Uint8List>?> _acquireFromFile() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['jpg', 'jpeg', 'png', 'pdf'],
      withData: true,
      allowMultiple: true,
    );
    final files = result?.files;
    if (files == null || files.isEmpty) return null;

    final pages = <Uint8List>[];
    for (final file in files) {
      final bytes = file.bytes ?? (file.path != null ? await File(file.path!).readAsBytes() : null);
      if (bytes == null) continue; // unreadable entry — skip rather than abort the whole selection

      await StorageCleanup.instance.deleteScratch(file.path); // picker's copy
      await _addPages(pages, bytes);
    }
    if (pages.isEmpty) return null;
    return pages;
  }

  /// Pages from files another app handed over (see `incoming_share.dart`).
  /// The native side has already made any HEIC or other image a JPEG.
  Future<List<Uint8List>?> _acquireFromShared(List<String> paths) async {
    final pages = <Uint8List>[];
    for (final path in paths) {
      final file = File(path);
      if (!await file.exists()) continue;
      await _addPages(pages, await file.readAsBytes());
    }
    return pages.isEmpty ? null : pages;
  }

  /// Adds [bytes] to [pages]: a PDF as every one of its pages (and keeps the
  /// PDF itself), an image as itself. Told apart by content, not by name:
  /// a mail attachment's name can be anything.
  Future<void> _addPages(List<Uint8List> pages, Uint8List bytes) async {
    final isPdf = bytes.length > 4 &&
        bytes[0] == 0x25 && bytes[1] == 0x50 && bytes[2] == 0x44 && bytes[3] == 0x46; // %PDF
    if (isPdf) _pdfs.add(bytes);
    pages.addAll(await pagesOf(bytes));
  }

  /// The pages to recognise in [bytes]: every page of a PDF, rendered, or
  /// an image as itself.
  Future<List<Uint8List>> pagesOf(Uint8List bytes) async {
    final isPdf = bytes.length > 4 &&
        bytes[0] == 0x25 && bytes[1] == 0x50 && bytes[2] == 0x44 && bytes[3] == 0x46; // %PDF
    return isPdf ? _rasterizeAllPdfPages(bytes) : [bytes];
  }

  /// Render every page of a PDF to PNG bytes for the OMR pipeline, in
  /// document order. Renders at [_pdfTargetWidth] px wide — twice homr's 1920,
  /// so that a crop of half the page still reaches the recogniser at full
  /// scale rather than being upscaled from too few pixels.
  static const _pdfTargetWidth = 3840.0;

  Future<List<Uint8List>> _rasterizeAllPdfPages(Uint8List pdfBytes) async {
    final document = await PdfDocument.openData(pdfBytes);
    try {
      final rendered = <Uint8List>[];
      for (var pageNum = 1; pageNum <= document.pagesCount; pageNum++) { // pdfx is 1-based
        final page = await document.getPage(pageNum);
        try {
          final scale = _pdfTargetWidth / page.width;
          final result = await page.render(
            width: _pdfTargetWidth,
            height: page.height * scale,
            format: PdfPageImageFormat.png,
            backgroundColor: '#FFFFFF',
          );
          if (result != null) rendered.add(result.bytes);
        } finally {
          await page.close();
        }
      }
      return rendered;
    } finally {
      await document.close();
    }
  }

  Future<Uint8List?> _cropToMusic(
    Uint8List pageBytes, {
    required int pageIndex,
    required int pageCount,
  }) async {
    final dir = await getTemporaryDirectory();
    // The page as acquired: JPEG from the camera or photo library, PNG from a
    // PDF render. Named by content so the cropper decodes it as what it is.
    final isPng = pageBytes.length > 3 && pageBytes[0] == 0x89 && pageBytes[1] == 0x50;
    final source = File(
      '${dir.path}/omr_page_${DateTime.now().millisecondsSinceEpoch}_$pageIndex.${isPng ? 'png' : 'jpg'}',
    );
    await source.writeAsBytes(pageBytes);

    final title = pageCount > 1 ? 'Crop to Music — Page ${pageIndex + 1} of $pageCount' : 'Crop to Music';

    final CroppedFile? cropped;
    try {
      cropped = await ImageCropper().cropImage(
      sourcePath: source.path,
      // Lossless: this is the recogniser's input, and JPEG ringing around
      // thin staff lines is exactly what a threshold has to see through.
      compressFormat: ImageCompressFormat.png,
      // Caps a crop from a 48 MP photo; still at least twice the 1920 the
      // orchestrator resizes to.
      maxWidth: 4000,
      maxHeight: 4000,
      uiSettings: [
        IOSUiSettings(
          title: title,
          doneButtonTitle: 'Done',
          cancelButtonTitle: 'Cancel',
          rotateButtonsHidden: true,
          resetButtonHidden: true,
          aspectRatioLockEnabled: false,
        ),
        // Without these Android runs uCrop's defaults: a fixed frame with no
        // handles, the image panned underneath it. An unlocked ratio is what
        // turns on free-style cropping (draggable corners and edges); the
        // bottom tabs (ratio / rotate / scale) are hidden, as rotate is on iOS.
        AndroidUiSettings(
          toolbarTitle: title,
          lockAspectRatio: false,
          hideBottomControls: true,
          showCropGrid: false,
        ),
      ],
    );
    } finally {
      await StorageCleanup.instance.deleteScratch(source.path);
    }
    if (cropped == null) return null;
    final bytes = await cropped.readAsBytes();
    await StorageCleanup.instance.deleteScratch(cropped.path); // cropper's output
    return bytes;
  }

  /// On iOS the scanner returns a direct file path; on Android it returns a
  /// content:// URI. Copy to the app cache dir so the rest of the pipeline
  /// always receives a regular File.
  Future<File> _resolveToFile(String path) async {
    if (!path.startsWith('content://')) return File(path);

    final bytes = await _contentResolverChannel.invokeMethod<Uint8List>('readBytes', {'uri': path});
    if (bytes == null) throw Exception('Failed to read content URI: $path');

    final dir = await getTemporaryDirectory();
    final dest = File('${dir.path}/scan_${DateTime.now().millisecondsSinceEpoch}.jpg');
    await dest.writeAsBytes(bytes);
    return dest;
  }
}
