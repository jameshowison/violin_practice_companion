// Probe (plan 2.5): does TextReader read the chord names printed over a
// scanned staff, and where? Prints chord-only lines (chord names are facts,
// not lyrics) with their x and their height relative to the nearest staff,
// plus each staff's barline x positions found in the image.
//
//   flutter test integration_test/chord_ocr_probe_test.dart -d dev-ipad \
//     --dart-define=CHORD_PAGES_DIR=/abs/dir/of/pngs
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:homr_flutter/homr_flutter.dart';
import 'package:image/image.dart' as img;
import 'package:integration_test/integration_test.dart';
import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:violin_practice_companion/services/title_recognizer_io.dart';

const _dir = String.fromEnvironment('CHORD_PAGES_DIR');

/// Staves on [page]: each a (top, bottom) in rows, a stack of five rules.
List<(int, int)> _staves(img.Image page) {
  final g = img.grayscale(page);
  final w = g.width;
  int dark(int y) {
    var n = 0;
    for (var x = 0; x < w; x += 2) {
      if (g.getPixel(x, y).r < 160) n += 2;
    }
    return n;
  }

  final rows = [for (var y = 0; y < g.height; y++) dark(y)];
  int at(int y) => rows[y.clamp(0, g.height - 1)];
  final rules = <int>[];
  for (var y = 0; y < g.height; y++) {
    final d = rows[y];
    if (d > 0.4 * w && _max(at(y - 3), at(y + 3)) < 0.5 * d) {
      if (rules.isEmpty || y - rules.last > 2) rules.add(y);
    }
  }
  final out = <(int, int)>[];
  var i = 0;
  while (i + 4 < rules.length) {
    final gaps = [for (var k = 0; k < 4; k++) rules[i + k + 1] - rules[i + k]];
    final mean = gaps.reduce((a, b) => a + b) / 4;
    if (gaps.every((d) => (d - mean).abs() < 0.3 * mean) && mean < 40) {
      out.add((rules[i], rules[i + 4]));
      i += 5;
    } else {
      i++;
    }
  }
  return out;
}

int _max(int a, int b) => a > b ? a : b;


/// Columns inside staff (top, bottom) dark from the top rule to the bottom
/// one: barlines (and the odd stem that spans the staff).
List<int> _barlines(img.Image page, (int, int) staff) {
  final g = img.grayscale(page);
  final (t, b) = staff;
  final xs = <int>[];
  for (var x = 0; x < g.width; x++) {
    var dark = 0;
    for (var y = t; y <= b; y++) {
      if (g.getPixel(x, y).r < 140) dark++;
    }
    if (dark >= 0.95 * (b - t + 1)) {
      if (xs.isEmpty || x - xs.last > 6) xs.add(x);
    }
  }
  return xs;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('chord names read over each staff', (tester) async {
    for (final f in Directory(_dir).listSync().whereType<File>()) {
      if (!f.path.endsWith('.png')) continue;
      await tester.runAsync(() async {
        final bytes = Uint8List.fromList(await f.readAsBytes());
        final page = img.decodeImage(bytes)!;
        final staves = _staves(page);
        final reader = TextReader(TitleRecognizer.ocrModels);
        final List<OcrLine> lines;
        try {
          lines = await reader.readText(bytes);
        } finally {
          await reader.dispose();
        }
        final w = page.width, h = page.height;
        // ignore: avoid_print
        print('[chord-probe] ${f.path.split('/').last}: ${w}x$h, ${staves.length} staves, ${lines.length} lines');
        for (var s = 0; s < staves.length; s++) {
          // ignore: avoid_print
          print('[chord-probe] staff $s y ${staves[s].$1}-${staves[s].$2} barlines x ${_barlines(page, staves[s])}');
        }
        for (final l in lines) {
          final text = LyricOcrCleanup.clean(l.text);
          if (!LyricOcrCleanup.isOnlyDirections(text)) continue;
          final top = l.box.top * h, bottom = l.box.bottom * h;
          // The staff whose top is nearest below this line.
          var best = -1;
          for (var s = 0; s < staves.length; s++) {
            if (staves[s].$1 >= bottom - 2 && (best < 0 || staves[s].$1 < staves[best].$1)) best = s;
          }
          final above = best < 0 ? '-' : '${((staves[best].$1 - bottom) / (staves[best].$2 - staves[best].$1)).toStringAsFixed(2)} staff heights over staff $best';
          // ignore: avoid_print
          print('[chord-probe] "$text" x ${(l.box.left * w).round()}-${(l.box.right * w).round()} y ${top.round()}-${bottom.round()} conf ${l.confidence.toStringAsFixed(2)} ($above)');
        }
      });
    }
  }, skip: _dir.isEmpty);
}
