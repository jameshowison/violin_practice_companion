import 'package:homr_flutter/homr_flutter.dart' show OcrModels, OmrModels;

import 'model_manifest.dart';
import 'model_store.dart';
import 'model_store_state.dart';

export 'model_store_state.dart';

/// The scanning models, downloaded once into the app's own storage
/// ([ModelStore]); `main.dart` calls `ensure()` after the first frame. In a
/// debug build with `--dart-define=OMR_MODELS_DIR=<dir>`, a read-only view of
/// that folder instead.
final ScanModelSource omrModelSource = appModelSource();

/// homr's models, for `OmrOrchestrator`.
final omrModels =
    OmrModels.inAssetDir(omrAssetDir, resolvePath: omrModelSource.resolve);

/// PaddleOCR's models, for `TextReader`.
final ocrModels =
    OcrModels.inAssetDir(ocrAssetDir, resolvePath: omrModelSource.resolve);
