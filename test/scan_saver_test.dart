import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:violin_practice_companion/services/omr_service_base.dart';
import 'package:violin_practice_companion/services/piece_repository.dart';
import 'package:violin_practice_companion/services/piece_storage_io.dart';
import 'package:violin_practice_companion/services/scan_saver.dart';
import 'package:violin_practice_companion/services/scan_source_store_io.dart';

String _score(String title, String step) => '''<?xml version="1.0" encoding="UTF-8"?>
<score-partwise version="4.0">
  <work><work-title>$title</work-title></work>
  <part-list><score-part id="P1"><part-name>Music</part-name></score-part></part-list>
  <part id="P1"><measure number="1">
    <attributes><divisions>1</divisions><time><beats>4</beats><beat-type>4</beat-type></time>
      <clef><sign>G</sign><line>2</line></clef></attributes>
    <note><pitch><step>$step</step><octave>5</octave></pitch><duration>4</duration><type>whole</type></note>
  </measure></part>
</score-partwise>''';

void main() {
  late Directory root;
  late PieceRepository repo;
  late ScanSourceStore store;

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('scan_saver');
    repo = PieceRepository(storage: PieceStorage(root: root));
    store = ScanSourceStore(root: root);
  });
  tearDown(() async => root.delete(recursive: true));

  // A page of two joined staves, already split by the recogniser's side.
  final result = OmrScanResult(
    musicXml: _score('Round', 'C'),
    title: 'Round',
    otherParts: [_score('Round', 'E')],
  );
  final page = Uint8List.fromList([0x89, 0x50, 0x4e, 0x47, 1, 2]);

  test('the top part alone, unless the other parts are wanted', () async {
    final saved = await saveScan(repo, store, result,
        source: OmrImageSource.file,
        sources: [ScanSourcePage(original: page, cropped: page)]);
    expect(saved.piece.title, 'Round');
    expect(saved.others, isEmpty);
  });

  test('each part as a piece of its own, titled and kept with its page',
      () async {
    final saved = await saveScan(repo, store, result,
        source: OmrImageSource.file,
        sources: [ScanSourcePage(original: page, cropped: page)],
        keepOtherParts: true);
    expect(saved.others, hasLength(1));
    final part2 = saved.others.single;
    expect(saved.piece.title, 'Round (Part 1)');
    expect(part2.title, 'Round (Part 2)');
    expect(part2.id, isNot(saved.piece.id));

    // The score's own title matches, as the library falls back on it.
    final xml = await repo.loadMusicXml(part2);
    expect(MusicXmlParser.titleOf(xml), 'Round (Part 2)');
    expect(MusicXmlParser.titleOf(await repo.loadMusicXml(saved.piece)),
        'Round (Part 1)');
    expect(MusicXmlParser().parse(xml).measures.single.notes.single.pitch, 'E5');

    for (final p in [saved.piece, part2]) {
      expect(Directory('${root.path}/scan_sources/${p.id}').existsSync(), isTrue,
          reason: p.title);
    }
  });

  test('parts are titled by the names printed beside their staves', () {
    OmrScanResult named(List<String?> names) => OmrScanResult(
        musicXml: '', title: 'Round', otherParts: const [''], partNames: names);
    expect(partTitle(named(['Violin 1-4', 'Violin']), 0), 'Round (Violin 1-4)');
    expect(partTitle(named(['Violin 1-4', 'Violin']), 1), 'Round (Violin)');
    // A name not read, or read twice, is a number instead.
    expect(partTitle(named(['Violin 1-4', null]), 1), 'Round (Part 2)');
    expect(partTitle(named(['Violin', 'violin']), 0), 'Round (Part 1)');
    expect(partTitle(named(const []), 1), 'Round (Part 2)');
  });
}
