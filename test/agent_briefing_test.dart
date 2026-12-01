import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:violin_practice_companion/services/agent_briefing.dart';
import 'package:violin_practice_companion/services/incoming_share.dart';

void main() {
  final template = File(AgentBriefing.asset).readAsStringSync();

  test('every element the briefing names is one the import reads', () {
    // Where an element is handled: read by the parser, reduced by the
    // import's reader, or rewritten by one of the repairs savePiece runs.
    const sources = [
      'packages/musicxml_tools/lib/src/services/musicxml_parser.dart',
      'packages/musicxml_tools/lib/src/services/musicxml_file_reader.dart',
      'packages/musicxml_tools/lib/src/services/musicxml_consistency.dart',
      'packages/musicxml_tools/lib/src/services/musicxml_normalizer.dart',
      'packages/musicxml_tools/lib/src/services/musicxml_beamer.dart',
    ];
    final code = sources.map((p) => File(p).readAsStringSync()).join('\n');
    final named = {
      for (final m in RegExp(r'<([a-z][a-z-]*)').allMatches(template)) m.group(1)!,
    };
    expect(named, isNotEmpty);
    final unhandled = [
      for (final e in named)
        if (!code.contains("'$e'")) e,
    ];
    expect(unhandled, isEmpty,
        reason: 'the briefing names elements no import code handles');
  });

  test('fills every slot', () {
    final parsed = MusicXmlParser().parse('''
<score-partwise><part id="P1"><measure number="1"><attributes><divisions>1</divisions>
<key><fifths>2</fifths></key><time><beats>3</beats><beat-type>4</beat-type></time></attributes>
<note><pitch><step>D</step><octave>4</octave></pitch><duration>3</duration><type>half</type><dot/></note>
</measure></part></score-partwise>''');
    final text = AgentBriefing.fill(template,
        title: 'Waltz',
        instrument: 'Violin',
        parsed: parsed,
        sections: const [
          Section(label: 'A', startMeasure: 1),
          Section(label: 'B', startMeasure: 9, startNote: 1),
        ],
        attachments: AgentBriefing.attachmentsPhrase(abc: true, pages: 2));
    expect(text, isNot(contains('{{')));
    expect(text, contains('"Waltz"'));
    expect(text, contains('Key: D major; time: 3/4; 1 bars'));
    expect(text, contains('A from bar 1, B from bar 9 (its 2nd note)'));
    expect(text,
        contains('its MusicXML, the ABC it was imported from and the 2 pages it was scanned from.'));
  });

  test('attachments read as a phrase', () {
    expect(AgentBriefing.attachmentsPhrase(), '');
    expect(AgentBriefing.attachmentsPhrase(pdfs: 1, pages: 3),
        ', and the PDF it was scanned from');
    expect(AgentBriefing.describeSections(const []), 'none marked');
  });

  test('incoming files are routed by extension', () {
    expect(IncomingFileKind.of('/c/ABC-Tune.stringlings'), IncomingFileKind.share);
    expect(IncomingFileKind.of('/c/x.MXL'), IncomingFileKind.musicXml);
    expect(IncomingFileKind.of('/c/x.musicxml'), IncomingFileKind.musicXml);
    expect(IncomingFileKind.of('/c/001-IMG_1.jpg'), IncomingFileKind.scan);
    expect(IncomingFileKind.of('/c/book.pdf'), IncomingFileKind.scan);
    expect(IncomingFileKind.of('/c/noext'), IncomingFileKind.share);
  });
}
