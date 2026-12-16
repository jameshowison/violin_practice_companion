// The compiled-in model set (lib/services/model_manifest.dart) against
// homr_flutter's pins and, where scripts/fetch_omr_models.sh has run, the
// files themselves: a wrong size here would make every install download
// forever, a wrong hash would reject every download.
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:homr_flutter/homr_flutter.dart' show OcrModels, OmrModels;
import 'package:violin_practice_companion/services/model_manifest.dart';

void main() {
  test('the set is homr_flutter\'s five pinned files', () {
    final pins = {...OmrModels.sha256, ...OcrModels.sha256};
    expect({for (final f in homrModelSet.files) f.name: f.sha256}, pins);
    expect(homrModelSet.id, 'homr-308-367');
    expect(homrModelSet.mirrors.single,
        'https://github.com/jameshowison/homr_flutter/releases/download/models-homr-308-367/');
    for (final f in homrModelSet.files) {
      expect(f.assetDir, OcrModels.sha256.containsKey(f.name) ? ocrAssetDir : omrAssetDir);
    }
  });

  final fetched = homrModelSet.files.every((f) => File(f.assetKey).existsSync());
  test('sizes and hashes match the fetched files', () async {
    for (final f in homrModelSet.files) {
      final file = File(f.assetKey);
      expect(file.lengthSync(), f.size, reason: f.name);
      expect((await crypto.sha256.bind(file.openRead()).first).toString(), f.sha256,
          reason: f.name);
    }
  }, skip: fetched ? false : 'models not fetched (scripts/fetch_omr_models.sh)');
}
