import 'package:homr_flutter/homr_flutter.dart' show OcrModels, OmrModels;

import 'bundled_asset_path.dart';
import 'model_manifest.dart';
import 'model_store_state.dart';

export 'model_store_state.dart';

/// The scanning models bundled as assets (the F-Droid build; see
/// omr_model_source.dart). Always ready; the resolver is [bundledAssetPath],
/// which reads them in place on iOS and copies them out of the APK once on
/// Android. Needs `assets/engine/omr_models/` and `ocr_models/` in
/// pubspec.yaml, which scripts/fdroid_prepare.sh puts back.
final ScanModelSource omrModelSource = _BundledModels();

/// homr's models, for `OmrOrchestrator`.
final omrModels =
    OmrModels.inAssetDir(omrAssetDir, resolvePath: omrModelSource.resolve);

/// PaddleOCR's models, for `TextReader`.
final ocrModels =
    OcrModels.inAssetDir(ocrAssetDir, resolvePath: omrModelSource.resolve);

class _BundledModels implements ScanModelSource {
  @override
  ModelStoreState get state => const ModelsReady();

  @override
  Stream<ModelStoreState> get states => const Stream.empty();

  @override
  Future<ModelStoreState> ensure() async => const ModelsReady();

  @override
  Future<String?> resolve(String assetKey) => bundledAssetPath(assetKey);
}
