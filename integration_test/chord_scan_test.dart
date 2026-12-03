// The scan's chord reading end to end (plan 2.5): homr recognition of each
// page in CHORD_PAGES_DIR, then ChordReader, as OmrService runs them.
// Prints each bar's chords (chord names are facts, not lyrics). Skipped
// without CHORD_PAGES_DIR.
//
//   flutter test integration_test/chord_scan_test.dart -d dev-ipad \
//     --dart-define=CHORD_PAGES_DIR=/abs/dir/of/pngs
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:homr_flutter/homr_flutter.dart';
import 'package:integration_test/integration_test.dart';
import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:violin_practice_companion/services/bundled_asset_path.dart';
import 'package:violin_practice_companion/services/chord_reader.dart';

const _dir = String.fromEnvironment('CHORD_PAGES_DIR');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('chords read off scanned pages', (tester) async {
    final models = OmrModels.inAssetDir('assets/engine/omr_models',
        resolvePath: bundledAssetPath);
    for (final f in Directory(_dir).listSync().whereType<File>()) {
      if (!f.path.endsWith('.png') && !f.path.endsWith('.jpg')) continue;
      await tester.runAsync(() async {
        final page = Uint8List.fromList(await f.readAsBytes());
        final r = await OmrOrchestrator(models: models)
            .recogniseMultiPageWithStaves([page], title: 'probe');
        final lines = <ScannedChordLine>[];
        final xml = await ChordReader.read([page], r.staves, r.musicXml,
            onLine: (i, read, line) {
          lines.add(line);
          // ignore: avoid_print
          print('[chord-scan] staff $i read ${[for (final l in read) '"${l.text}"@${l.box.left.toStringAsFixed(3)}/${l.confidence.toStringAsFixed(2)}/${((r.staves[i].box.top - l.box.bottom) / r.staves[i].box.height).toStringAsFixed(2)}'].join(' ')}');
        });
        final systems = ScannedChords.systems(r.musicXml);
        final parsed = MusicXmlParser().parse(r.musicXml);
        for (var i = 0; i < lines.length && i < systems.length; i++) {
          final units = [
            for (final b in systems[i])
              parsed.measures.firstWhere((m) => m.number == b).notes.where((n) => !n.isChord).fold<double>(0, (a, n) => a + n.units),
          ];
          // ignore: avoid_print
          print('[chord-scan] staff $i cands ${[for (final c in lines[i].barlineCandidates) c.toStringAsFixed(3)]} '
              'units $units edges ${[for (final e in ScannedChords.bars(lines[i], units, fifths: parsed.keyFifths, timeShown: i == 0)) e.toStringAsFixed(3)]} '
              'words ${lines[i].words}');
        }
        final p = MusicXmlParser().parse(xml);
        final bars = [
          for (final m in p.measures)
            '${m.number}:${[for (var i = 0; i < m.notes.length; i++) if (m.notes[i].chordSymbol case final c?) '$c@$i'].join(',')}',
        ];
        // ignore: avoid_print
        print('[chord-scan] ${f.path.split('/').last}: ${r.staves.length} staves, '
            '${ScannedChords.systems(xml).map((s) => s.length).toList()} bars per line\n'
            '[chord-scan] ${bars.join('  ')}');
      });
    }
  }, skip: _dir.isEmpty);
}
