// Prints scan-quality measures (scan_quality.dart) for images, one JSON
// object per line, with decode and measure times.
//
//   dart run tool/scan_quality/measure.dart <image or dir>...
//
// A directory means every .png/.jpg in it (not *_teaser.png). For speed on a
// big sweep, compile first: dart compile exe tool/scan_quality/measure.dart
// ignore_for_file: avoid_print
import 'dart:convert';
import 'dart:io';

import 'package:image/image.dart' as img;

import 'scan_quality.dart';

void main(List<String> args) {
  final files = <String>[];
  for (final a in args) {
    if (FileSystemEntity.isDirectorySync(a)) {
      final ls = Directory(a)
          .listSync()
          .whereType<File>()
          .map((f) => f.path)
          .where((p) =>
              RegExp(r'\.(png|jpe?g)$', caseSensitive: false).hasMatch(p) &&
              !p.endsWith('_teaser.png'))
          .toList()
        ..sort();
      files.addAll(ls);
    } else {
      files.add(a);
    }
  }
  for (final f in files) {
    final sw = Stopwatch()..start();
    final im = img.decodeImage(File(f).readAsBytesSync());
    final decodeMs = sw.elapsedMilliseconds;
    if (im == null) {
      print(jsonEncode({'file': f, 'error': 'undecodable'}));
      continue;
    }
    sw.reset();
    final q = measure(im);
    print(jsonEncode({
      'file': f,
      ...q.toJson(),
      'decodeMs': decodeMs,
      'measureMs': sw.elapsedMilliseconds,
    }));
  }
}
