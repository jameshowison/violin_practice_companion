// Evaluates plan.md §8 Phase 4's scan path end to end: homr's staves
// (recogniseMultiPageWithStaves), the lyrics read band by band under them
// (LyricReader), and the verses laid on the notes (ScannedLyrics). Prints
// counts, scores and timings only, never the words, since pages may carry
// lyrics under copyright (CONTRIBUTING.md, "Content and copyright").
//
//   flutter test integration_test/lyric_scan_eval_test.dart -d dev-iphone-se \
//     --dart-define=LYRIC_PAGES_DIR=$PWD/lyrics_eval \
//     --dart-define=OMR_MODELS_DIR=$PWD/assets/engine
//
// OMR_MODELS_DIR is the folder holding omr_models/ and ocr_models/ (the
// scanning models are downloaded by the app, not bundled; a simulator reads
// the Mac's disk, the emulator a folder pushed to /data/local/tmp). Without
// it the test fails at once rather than downloading 162 MB.
//
// LYRIC_PAGES_DIR holds one folder per page with `<name>.png` and the
// spike's `answer.gt.txt` (one row per note, `bar pitch … | verse 1 | verse
// 2 …`, systems headed `# system N`). Skipped without LYRIC_PAGES_DIR.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:homr_flutter/homr_flutter.dart';
import 'package:integration_test/integration_test.dart';
import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:violin_practice_companion/services/omr_model_source.dart';
import 'package:violin_practice_companion/services/lyric_reader.dart';

const _dir = String.fromEnvironment('LYRIC_PAGES_DIR');
const _detail = bool.fromEnvironment('LYRIC_EVAL_DETAIL');

List<String> _syllables(String text) => [
      for (final w in text.split(RegExp(r'[\s\-–—_]+')))
        if (RegExp(r'[A-Za-z]').hasMatch(w))
          w.toLowerCase().replaceAll(RegExp(r"[^a-z']"), ''),
    ];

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

/// The key's verse-1 syllables, system by system.
List<List<String>> _key(File f) {
  final out = <List<String>>[];
  for (final row in f.readAsLinesSync()) {
    if (RegExp(r'^#\s*system\b').hasMatch(row)) {
      out.add([]);
      continue;
    }
    if (row.startsWith('#') || !row.contains('|')) continue;
    if (out.isEmpty) out.add([]);
    final s = row.split('|')[1].trim();
    if (s.isNotEmpty && s != '?') out.last.addAll(_syllables(s));
  }
  return out;
}

String _pc(int a, int b) => b == 0 ? '-' : '${(100 * a / b).round()}%';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('lyrics read and laid system by system', (tester) async {
    await tester.runAsync(() async {
      final state = await omrModelSource.ensure();
      expect(state, isA<ModelsReady>(),
          reason: 'pass --dart-define=OMR_MODELS_DIR=<checkout>/assets/engine');
    });
    final models = omrModels;
    final dirs = Directory(_dir).listSync().whereType<Directory>().toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    var hitAll = 0, wantAll = 0, hitSysAll = 0;
    for (final d in dirs) {
      final name = d.uri.pathSegments.where((s) => s.isNotEmpty).last;
      final png = File('${d.path}/$name.png');
      final keyFile = File('${d.path}/answer.gt.txt');
      if (!png.existsSync() || !keyFile.existsSync()) continue;
      await tester.runAsync(() async {
        final bytes = Uint8List.fromList(await png.readAsBytes());
        final omr = await OmrOrchestrator(models: models)
            .recogniseMultiPageWithStaves([bytes]);
        final sw = Stopwatch()..start();
        final bands = <int, List<PageText>>{};
        final verses = await LyricReader.read([bytes], omr.staves,
            onBand: (i, lines) => bands[i] = lines);
        final ms = sw.elapsedMilliseconds;
        final key = _key(keyFile);
        final want = [for (final s in key) ...s];

        final lines = verses.isEmpty ? <String>[] : verses.first.split('\n');
        final read = [for (final l in lines) ..._syllables(l)];
        final hit = _lcs(read, want);
        // Per system, when homr found as many systems as the key has.
        var hitSys = -1;
        if (lines.length == key.length) {
          hitSys = 0;
          for (var s = 0; s < key.length; s++) {
            hitSys += _lcs(_syllables(lines[s]), key[s]);
          }
        }

        final piece = MusicXmlParser().parse(omr.musicXml);
        final slots = LyricAligner.slots(piece);
        final systems = LyricAligner.systemStarts(slots).length;
        final parsed = [
          for (final v in verses) LyricText.parseLines(v),
        ];
        final bySystem = parsed.isNotEmpty &&
            LyricAligner.alignBySystem(parsed.first, slots) != null;
        final short = parsed.isEmpty
            ? null
            : LyricAligner.shortfalls(parsed.first, slots);
        // Systems whose line really lacks key syllables, against those marked.
        var lacking = 0, markedLacking = 0;
        if (short != null && lines.length == key.length) {
          for (var s = 0; s < key.length; s++) {
            final lacks = _lcs(_syllables(lines[s]), key[s]) < key[s].length;
            if (lacks) lacking++;
            if (lacks && short[s] > 0) markedLacking++;
          }
        }
        final written = ScannedLyrics.writeInto(omr.musicXml, verses).written;

        // Each line read under each staff: where it starts below the staff
        // (in staff heights), its syllables, and how many of them match the
        // key's system of the same index, in order.
        if (_detail) {
          for (final MapEntry(key: i, value: ls) in bands.entries) {
            final st = omr.staves[i].box;
            final ks = i < key.length ? key[i] : const <String>[];
            final desc = [
              for (final l in ls)
                '${((l.box.top - st.bottom) / st.height).toStringAsFixed(1)}h'
                    '/${_syllables(l.text).length}s'
                    '/${_lcs(_syllables(LyricOcrCleanup.clean(l.text)), ks)}k'
                    '${LyricOcrCleanup.isOnlyDirections(LyricOcrCleanup.clean(l.text)) ? 'D' : ''}',
            ];
            // ignore: avoid_print
            print('[lyrics-eval]   $name staff $i (h=${(st.height * 1000).round()}‰, '
                'key ${ks.length}s): ${desc.join(' ')}');
          }
        }

        hitAll += hit;
        wantAll += want.length;
        if (hitSys >= 0) hitSysAll += hitSys;
        // ignore: avoid_print
        print('[lyrics-eval] $name: ${omr.staves.length} staves, '
            '$systems systems in the xml, key ${key.length}; '
            '${verses.length} verses read, written $written; verse 1 '
            '$hit/${want.length} in order (${_pc(hit, want.length)}), '
            '${read.length - hit} extra, per system '
            '${hitSys < 0 ? 'n/a' : _pc(hitSys, want.length)}; '
            'laid ${bySystem ? 'by system' : 'as one stream'}; marked short '
            '${short?.where((n) => n > 0).length ?? 0} lines, really lacking '
            '$lacking ($markedLacking of them marked); ${ms}ms');
      });
    }
    // ignore: avoid_print
    print('[lyrics-eval] TOTAL verse 1: $hitAll/$wantAll '
        '(${_pc(hitAll, wantAll)}), per-system sum $hitSysAll');
  }, skip: _dir.isEmpty, timeout: const Timeout(Duration(minutes: 20)));
}
