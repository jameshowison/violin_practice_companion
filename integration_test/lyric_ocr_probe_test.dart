// Probe for plan.md §8 Phase 4's scan half: does homr_flutter's TextReader
// (PaddleOCR, the title reader) read the lyric lines under each staff?
// Prints counts and scores only, never the words, since pages may carry
// lyrics under copyright (CONTRIBUTING.md, "Content and copyright").
//
//   flutter test integration_test/lyric_ocr_probe_test.dart -d dev-iphone-se \
//     --dart-define=LYRIC_PAGES_DIR=$PWD/lyrics_eval
//
// LYRIC_PAGES_DIR holds one folder per page with `<name>.png`, and
// optionally the spike's `answer.gt.txt` (one row per note: `bar pitch
// … | syllable`), against which the syllables read are scored in order.
// Skipped without LYRIC_PAGES_DIR.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:homr_flutter/homr_flutter.dart';
import 'package:image/image.dart' as img;
import 'package:integration_test/integration_test.dart';
import 'package:violin_practice_companion/services/title_recognizer_io.dart';

const _dir = String.fromEnvironment('LYRIC_PAGES_DIR');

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

List<String> _syllables(String text) => [
      for (final w in text.split(RegExp(r'[\s\-–—_]+')))
        if (RegExp(r'[A-Za-z]').hasMatch(w)) w.toLowerCase().replaceAll(RegExp(r"[^a-z']"), ''),
    ];

/// Longest common subsequence length.
int _lcs(List<String> a, List<String> b) {
  final d = List.generate(a.length + 1, (_) => List.filled(b.length + 1, 0));
  for (var i = 1; i <= a.length; i++) {
    for (var j = 1; j <= b.length; j++) {
      d[i][j] = a[i - 1] == b[j - 1]
          ? d[i - 1][j - 1] + 1
          : (d[i - 1][j] > d[i][j - 1] ? d[i - 1][j] : d[i][j - 1]);
    }
  }
  return d[a.length][b.length];
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('lyric lines read under each staff', (tester) async {
    final dirs = Directory(_dir).listSync().whereType<Directory>().toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    for (final d in dirs) {
      final name = d.uri.pathSegments.where((s) => s.isNotEmpty).last;
      final png = File('${d.path}/$name.png');
      if (!png.existsSync()) continue;
      await tester.runAsync(() async {
        final bytes = Uint8List.fromList(await png.readAsBytes());
        final page = img.decodeImage(bytes)!;
        final staves = _staves(page);
        final reader = TextReader(TitleRecognizer.ocrModels);
        final sw = Stopwatch()..start();
        final List<OcrLine> lines;
        try {
          lines = await reader.readText(bytes);
        } finally {
          await reader.dispose();
        }
        final ms = sw.elapsedMilliseconds;
        // A lyric line: its top lies below a staff and above the next one,
        // nearer the staff above than a staff's height times three.
        final h = page.height;
        final perStaff = <int, List<OcrLine>>{};
        var onStaff = 0;
        for (final l in lines) {
          final top = l.box.top * h, bottom = l.box.bottom * h;
          if (staves.any((s) => bottom > s.$1 + 2 && top < s.$2 - 2)) {
            onStaff++;
            continue;
          }
          for (var s = 0; s < staves.length; s++) {
            final (st, sb) = staves[s];
            final next = s + 1 < staves.length ? staves[s + 1].$1 : h;
            if (top >= sb && top < next && top - sb < 3 * (sb - st)) {
              (perStaff[s] ??= []).add(l);
              break;
            }
          }
        }
        final read = [
          for (var s = 0; s < staves.length; s++)
            for (final l in perStaff[s] ?? const <OcrLine>[]) ..._syllables(l.text),
        ];
        final conf = lines.isEmpty
            ? 0
            : lines.map((l) => l.confidence).reduce((a, b) => a + b) / lines.length;
        var score = '';
        final key = File('${d.path}/answer.gt.txt');
        if (key.existsSync()) {
          final want = <String>[];
          for (final row in key.readAsLinesSync()) {
            if (row.startsWith('#') || !row.contains('|')) continue;
            final s = row.split('|')[1].trim();
            if (s.isNotEmpty && s != '?') want.addAll(_syllables(s));
          }
          final hit = _lcs(read, want);
          if (want.isNotEmpty) {
            score = '  key: $hit/${want.length} syllables in order '
                '(${(100 * hit / want.length).round()}%), '
                '${read.length - hit} extra';
          }
        }
        // ignore: avoid_print
        print('[lyrics-probe] $name: ${staves.length} staves, ${lines.length} '
            'lines ($onStaff on a staff), lyric lines per staff '
            '${[for (var s = 0; s < staves.length; s++) perStaff[s]?.length ?? 0]}, '
            'syllables per staff '
            '${[for (var s = 0; s < staves.length; s++) (perStaff[s] ?? const <OcrLine>[]).expand((l) => _syllables(l.text)).length]}, '
            'mean conf ${conf.toStringAsFixed(2)}, ${ms}ms$score');
      });
    }
  }, skip: _dir.isEmpty);
}
