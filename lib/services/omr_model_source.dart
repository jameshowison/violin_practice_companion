// Where the scanning models come from, chosen at build time
// (docs/omr-model-download-plan.md): downloaded on first open (App Store,
// Play, dev builds), or bundled as assets (F-Droid, where a runtime download
// would carry the NonFreeNet anti-feature). scripts/fdroid_prepare.sh
// re-points this line at omr_model_source_bundled.dart. Both give the same
// API: omrModelSource (state, progress stream, ensure, resolver), omrModels
// and ocrModels.
export 'omr_model_source_download.dart';
