import 'package:musicxml_tools/musicxml_tools.dart';

/// The briefing sent with a piece to a chat app (plan.md §8, 1.3): how the
/// app uses MusicXML, so an agent can map "bar 9", "the B section" or
/// "E2H" onto the file. It is a maintained asset, not generated;
/// `test/agent_briefing_test.dart` checks that every element it names is one
/// the import reads, so it can't drift from the parser.
class AgentBriefing {
  AgentBriefing._();

  static const asset = 'assets/engine/agent_briefing.md';

  /// [template] (the asset) with the piece's facts in its `{{…}}` slots.
  /// [attachments] says what else is attached, as a phrase after "its
  /// MusicXML" (", its ABC and 2 scanned pages"), or empty.
  static String fill(
    String template, {
    required String title,
    required String instrument,
    required ParsedPiece parsed,
    required List<Section> sections,
    String attachments = '',
  }) {
    final values = {
      'title': title,
      'instrument': instrument,
      'key': '${parsed.keySignature} ${parsed.keyMode.name}',
      'time': '${parsed.beatsPerMeasure}/${parsed.beatType}',
      'bars': '${parsed.measures.length}',
      'sections': describeSections(sections),
      'attachments': attachments,
    };
    return template.replaceAllMapped(RegExp(r'\{\{(\w+)\}\}'),
        (m) => values[m.group(1)] ?? m.group(0)!);
  }

  /// "A from bar 1, B from bar 9 (its 2nd note)", or "none marked".
  static String describeSections(List<Section> sections) {
    if (sections.isEmpty) return 'none marked';
    return [
      for (final s in sections)
        '${s.label} from bar ${s.startMeasure}'
            '${s.startNote == 0 ? '' : ' (its ${_ordinal(s.startNote + 1)} note)'}',
    ].join(', ');
  }

  /// ", its ABC and 2 scanned pages" — what is attached besides the MusicXML.
  static String attachmentsPhrase({bool abc = false, int pages = 0, int pdfs = 0}) {
    final parts = [
      if (abc) 'the ABC it was imported from',
      if (pdfs > 0) pdfs == 1 ? 'the PDF it was scanned from' : 'the $pdfs PDFs it was scanned from',
      if (pdfs == 0 && pages > 0)
        pages == 1 ? 'the page it was scanned from' : 'the $pages pages it was scanned from',
    ];
    if (parts.isEmpty) return '';
    if (parts.length == 1) return ', and ${parts.single}';
    return ', ${parts.sublist(0, parts.length - 1).join(', ')} and ${parts.last}';
  }

  static String _ordinal(int n) {
    final suffix = (n % 100 >= 11 && n % 100 <= 13)
        ? 'th'
        : switch (n % 10) { 1 => 'st', 2 => 'nd', 3 => 'rd', _ => 'th' };
    return '$n$suffix';
  }
}
