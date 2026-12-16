import 'package:homr_flutter/homr_flutter.dart' show OcrModels, OmrModels;

/// Where the scanning models' asset keys point. homr_flutter asks for a model
/// by asset key (`OmrModels.inAssetDir`), and the resolver of
/// `omr_model_source.dart` turns the key into a file: the bundled asset in the
/// F-Droid build, the downloaded copy otherwise.
const omrAssetDir = 'assets/engine/omr_models';
const ocrAssetDir = 'assets/engine/ocr_models';

/// One model file of a [ModelSet]: its name, size and SHA-256.
class ModelFile {
  const ModelFile({
    required this.name,
    required this.size,
    required this.sha256,
    required this.assetDir,
  });

  final String name;
  final int size;
  final String sha256;
  final String assetDir;

  String get assetKey => '$assetDir/$name';

  /// Stored by content (docs/omr-model-download-plan.md, "Layout"), so a later
  /// set that keeps a file downloads only what changed.
  String get blobName => '$sha256.onnx';
}

/// A set of models the app version is tested with, and where to get them.
/// Compiled in: there is no remote manifest, and the release behind
/// [mirrors] is immutable.
class ModelSet {
  const ModelSet({required this.id, required this.files, required this.mirrors});

  final String id;
  final List<ModelFile> files;

  /// Base URLs, each ending in `/`, tried in order for every file.
  final List<String> mirrors;

  int get totalBytes => files.fold(0, (sum, f) => sum + f.size);

  ModelFile? byName(String name) {
    for (final f in files) {
      if (f.name == name) return f;
    }
    return null;
  }

  List<Uri> urlsFor(ModelFile f) => [for (final m in mirrors) Uri.parse('$m${f.name}')];
}

/// homr's segnet 308 and transformer 367, and PaddleOCR's v5 detector and
/// Latin recogniser: what homr_flutter v0.7.2 is tested against. Hashes from
/// [OmrModels.sha256] and [OcrModels.sha256]; sizes measured on the files
/// `scripts/fetch_omr_models.sh` verifies (test/model_manifest_test.dart
/// checks both against the fetched files when they are there).
///
/// Mirror: our own immutable release only (docs/model-hosting.md on branch
/// model-hosting). Upstream hosts are left out of the app on purpose.
final homrModelSet = ModelSet(
  id: 'homr-308-367',
  mirrors: const [
    'https://github.com/jameshowison/homr_flutter/releases/download/models-homr-308-367/',
  ],
  files: [
    ModelFile(
      name: OmrModels.segnetFile,
      size: 28667207,
      sha256: OmrModels.sha256[OmrModels.segnetFile]!,
      assetDir: omrAssetDir,
    ),
    ModelFile(
      name: OmrModels.encoderFile,
      size: 26466256,
      sha256: OmrModels.sha256[OmrModels.encoderFile]!,
      assetDir: omrAssetDir,
    ),
    ModelFile(
      name: OmrModels.decoderFile,
      size: 94076783,
      sha256: OmrModels.sha256[OmrModels.decoderFile]!,
      assetDir: omrAssetDir,
    ),
    ModelFile(
      name: OcrModels.detFile,
      size: 4819576,
      sha256: OcrModels.sha256[OcrModels.detFile]!,
      assetDir: ocrAssetDir,
    ),
    ModelFile(
      name: OcrModels.recFile,
      size: 7904513,
      sha256: OcrModels.sha256[OcrModels.recFile]!,
      assetDir: ocrAssetDir,
    ),
  ],
);

/// The pinned set's size, for what the app says before and during the
/// download (162 MB).
final homrModelSetBytes = homrModelSet.totalBytes;
