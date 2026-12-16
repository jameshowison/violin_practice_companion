import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'model_manifest.dart';
import 'model_store_io.dart';
import 'model_store_state.dart';

/// Debug builds only: a folder that already holds the five models, used in
/// place of the download (dev runs, integration tests). `scripts/dev_run.sh`
/// passes the main checkout's `assets/engine`.
const _devModelsDir = String.fromEnvironment('OMR_MODELS_DIR');

const _channel = MethodChannel('stringlings/bundled_asset');

/// The app's [ScanModelSource] in a build that downloads its models.
ScanModelSource appModelSource() {
  if (kDebugMode && _devModelsDir.isNotEmpty) {
    debugPrint('[models] reading the models from $_devModelsDir (OMR_MODELS_DIR)');
    return ModelFolderView(Directory(_devModelsDir));
  }
  return ModelStore(
    root: _modelsDir,
    excludeFromBackup: _excludeFromBackup,
    legacyCopies: bundledAssetModelCopies,
  );
}

/// The store's own directory, made by the native side: Android's
/// `noBackupFilesDir/models` (out of Auto Backup, never cleared by the
/// system), iOS's `Library/Application Support/models`, excluded from iCloud
/// backup (BundledAssetPlugin on each side). Application Support/models as a
/// fallback where there is no native half.
Future<Directory> _modelsDir() async {
  try {
    final path = await _channel.invokeMethod<String>('modelsDir');
    if (path != null) return Directory(path);
  } on MissingPluginException {
    // no native half
  }
  final dir = Directory('${(await getApplicationSupportDirectory()).path}/models');
  await dir.create(recursive: true);
  return dir;
}

/// iOS wants `isExcludedFromBackup` set on every file as it is created; on
/// Android the directory is already out of backup and this does nothing.
Future<void> _excludeFromBackup(String path) async {
  try {
    await _channel.invokeMethod<void>('excludeFromBackup', path);
  } on MissingPluginException {
    // no native half
  }
}

/// The models an older, model-bundling install copied out of its APK
/// (BundledAssetPlugin.kt: `cache/bundled_assets/<install time>/<asset key>`),
/// together with any half-copied `.part`. Nothing on iOS, which read them in
/// place in the app bundle. [cacheDir] is for tests.
Future<List<File>> bundledAssetModelCopies({Directory? cacheDir}) async {
  final cache = cacheDir ?? await getTemporaryDirectory();
  final root = Directory('${cache.path}/bundled_assets');
  if (!await root.exists()) return const [];
  final names = {
    for (final f in homrModelSet.files) ...[f.name, '${f.name}.part'],
  };
  final found = <File>[];
  await for (final install in root.list()) {
    if (install is! Directory) continue;
    for (final dir in [omrAssetDir, ocrAssetDir]) {
      final d = Directory('${install.path}/$dir');
      if (!await d.exists()) continue;
      await for (final e in d.list()) {
        if (e is File && names.contains(e.uri.pathSegments.last)) found.add(e);
      }
    }
  }
  return found;
}
