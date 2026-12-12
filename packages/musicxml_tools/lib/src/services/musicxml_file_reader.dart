import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

import 'musicxml_parser.dart';

/// A MusicXML file as read for import: one part, one voice, as text.
class MusicXmlFile {
  /// The score, reduced to what the app reads (see [MusicXmlFileReader]).
  final String xml;

  /// `<work-title>` or `<movement-title>`, else the file name without its
  /// extension; null when there is neither.
  final String? title;

  /// What was left out on the way in, in words for the player ("Kept the
  /// first of 3 parts, Violin I"). Empty when nothing was.
  final List<String> notes;

  /// The app piece this file was sent out as ([PieceIdTag]), so that opening
  /// it again can update that piece instead of adding a copy. Null for a
  /// file from anywhere else. Taken out of [xml].
  final String? pieceId;

  const MusicXmlFile(
      {required this.xml, this.title, this.notes = const [], this.pieceId});
}

/// The app's own piece id, carried inside a MusicXML file it sends out (to
/// a chat app, for an agent to edit) as a `miscellaneous-field` named
/// `stringlings-piece-id` in the header's `identification`, the standard's
/// place for a program's own data. When the file comes back, [MusicXmlFileReader.read] takes it out
/// again and reports it as [MusicXmlFile.pieceId], so a stored score never
/// holds an id, stale or not.
class PieceIdTag {
  PieceIdTag._();

  static const fieldName = 'stringlings-piece-id';

  /// [xml] with [id] as its piece id, replacing any it had. [xml] unchanged
  /// if it doesn't parse.
  static String write(String xml, String id) {
    final XmlDocument doc;
    try {
      doc = XmlDocument.parse(xml);
    } on XmlException {
      return xml;
    }
    final score = doc.rootElement;
    _remove(score);
    var ident = score.getElement('identification');
    if (ident == null) {
      // The header's order: work, movement-number, movement-title,
      // identification, defaults, credit, part-list.
      ident = XmlElement(XmlName.parts('identification'));
      final before = score.childElements
          .where((e) => const {'defaults', 'credit', 'part-list', 'part'}
              .contains(e.name.local))
          .firstOrNull;
      if (before != null) {
        before.parent!.children.insert(before.parent!.children.indexOf(before), ident);
      } else {
        score.children.add(ident);
      }
    }
    // Last in <identification>, so appending keeps the order.
    var misc = ident.getElement('miscellaneous');
    if (misc == null) {
      misc = XmlElement(XmlName.parts('miscellaneous'));
      ident.children.add(misc);
    }
    misc.children.add(XmlElement(XmlName.parts('miscellaneous-field'),
        [XmlAttribute(XmlName.parts('name'), fieldName)], [XmlText(id)]));
    return doc.toXmlString();
  }

  /// The piece id in [score], taken out of it (with the elements it leaves
  /// empty). Null when it has none.
  static String? take(XmlElement score) {
    final id = _fields(score)
        .map((f) => f.innerText.trim())
        .where((t) => t.isNotEmpty)
        .firstOrNull;
    _remove(score);
    return id;
  }

  static Iterable<XmlElement> _fields(XmlElement score) =>
      (score.getElement('identification')?.getElement('miscellaneous')
                  ?.findElements('miscellaneous-field') ??
              const <XmlElement>[])
          .where((f) => f.getAttribute('name') == fieldName)
          .toList();

  static void _remove(XmlElement score) {
    final fields = _fields(score).toList();
    if (fields.isEmpty) return;
    for (final f in fields) {
      f.remove();
    }
    final ident = score.getElement('identification')!;
    final misc = ident.getElement('miscellaneous');
    if (misc != null && misc.childElements.isEmpty) misc.remove();
    if (ident.childElements.isEmpty) ident.remove();
  }
}

/// Reads a `.musicxml`, `.xml` or `.mxl` file into the score the app keeps.
///
/// The app's parser reads every `<measure>` in the document as one line of
/// notes, so a file from a notation program has to be brought down to that
/// first: the first part only, and in it the first staff's first voice. The
/// result then goes through `PieceRepository.savePiece` like a scan or an
/// ABC import, which repairs and rebeams it.
///
/// Throws [FormatException] with a message fit to show the player when the
/// bytes aren't a partwise MusicXML score.
class MusicXmlFileReader {
  MusicXmlFileReader._();

  /// The file extensions this reads.
  static const extensions = ['musicxml', 'xml', 'mxl'];

  static MusicXmlFile read(Uint8List bytes, {String? fileName}) {
    final text = _isZip(bytes) ? _fromMxl(bytes) : decodeText(bytes);
    final XmlDocument doc;
    try {
      doc = XmlDocument.parse(text);
    } on XmlException {
      throw const FormatException(
          'This file isn’t MusicXML: it doesn’t read as XML.');
    }
    final root = doc.rootElement.name.local;
    if (root == 'score-timewise') {
      throw const FormatException(
          'This is a “timewise” MusicXML score, which isn’t supported. '
          'Export it as partwise MusicXML (the usual kind) and try again.');
    }
    if (root != 'score-partwise') {
      throw const FormatException(
          'This file isn’t a MusicXML score.');
    }
    final notes = <String>[];
    _keepFirstPart(doc, notes);
    _keepFirstVoice(doc, notes);
    if (doc.findAllElements('note').isEmpty) {
      throw const FormatException('This score has no notes in it.');
    }
    final pieceId = PieceIdTag.take(doc.rootElement);
    final xml = doc.toXmlString();
    return MusicXmlFile(
      xml: xml,
      title: MusicXmlParser.titleOf(xml) ?? _stem(fileName),
      notes: notes,
      pieceId: pieceId,
    );
  }

  /// [xml] brought down to what the app's parser reads, as [read] does to a
  /// file: the first part, and in it the first staff's first voice. A scan
  /// goes through this too (`OmrService.recognise`), so a second voice on a
  /// staff (a held note under a moving line) is dropped rather than played
  /// after the first. [xml] unchanged, with no notes, if it doesn't parse.
  static ({String xml, List<String> notes}) oneLine(String xml) {
    final XmlDocument doc;
    try {
      doc = XmlDocument.parse(xml);
    } on XmlException {
      return (xml: xml, notes: const []);
    }
    final notes = <String>[];
    _keepFirstPart(doc, notes);
    _keepFirstVoice(doc, notes);
    if (notes.isEmpty) return (xml: xml, notes: notes);
    return (xml: doc.toXmlString(), notes: notes);
  }

  static bool _isZip(Uint8List b) =>
      b.length > 4 && b[0] == 0x50 && b[1] == 0x4B && b[2] == 0x03 && b[3] == 0x04;

  /// Text from bytes: UTF-8 (with or without a BOM), or UTF-16 by its BOM,
  /// as some notation programs still export.
  static String decodeText(Uint8List b) {
    if (b.length >= 2 && b[0] == 0xFF && b[1] == 0xFE) {
      return _utf16(b.sublist(2), littleEndian: true);
    }
    if (b.length >= 2 && b[0] == 0xFE && b[1] == 0xFF) {
      return _utf16(b.sublist(2), littleEndian: false);
    }
    final start = b.length >= 3 && b[0] == 0xEF && b[1] == 0xBB && b[2] == 0xBF ? 3 : 0;
    return utf8.decode(b.sublist(start), allowMalformed: true);
  }

  static String _utf16(Uint8List b, {required bool littleEndian}) {
    final units = <int>[];
    for (var i = 0; i + 1 < b.length; i += 2) {
      units.add(littleEndian ? b[i] | (b[i + 1] << 8) : (b[i] << 8) | b[i + 1]);
    }
    return String.fromCharCodes(units);
  }

  /// The score inside a compressed `.mxl`: the root file
  /// `META-INF/container.xml` names, else the first `.musicxml`/`.xml`
  /// outside `META-INF`.
  static String _fromMxl(Uint8List bytes) {
    final Archive zip;
    try {
      zip = ZipDecoder().decodeBytes(bytes);
    } catch (_) {
      throw const FormatException('This .mxl file is damaged and can’t be opened.');
    }
    String? rootPath;
    final container = zip.findFile('META-INF/container.xml');
    if (container != null) {
      try {
        rootPath = XmlDocument.parse(decodeText(container.content))
            .findAllElements('rootfile')
            .map((e) => e.getAttribute('full-path'))
            .whereType<String>()
            .firstOrNull;
      } on XmlException {
        // Fall back to looking for the score by name.
      }
    }
    final entry = (rootPath == null ? null : zip.findFile(rootPath)) ??
        zip.files.where((f) {
          final n = f.name.toLowerCase();
          return f.isFile &&
              !n.startsWith('meta-inf/') &&
              (n.endsWith('.musicxml') || n.endsWith('.xml'));
        }).firstOrNull;
    if (entry == null) {
      throw const FormatException('This .mxl file has no score in it.');
    }
    return decodeText(entry.content);
  }

  /// Drops every part but the first, from the part list too.
  static void _keepFirstPart(XmlDocument doc, List<String> notes) {
    final score = doc.rootElement;
    final parts = score.findElements('part').toList();
    if (parts.length <= 1) return;
    final keepId = parts.first.getAttribute('id');
    for (final p in parts.skip(1)) {
      p.remove();
    }
    final list = score.getElement('part-list');
    String? name;
    if (list != null) {
      for (final sp in list.findElements('score-part').toList()) {
        if (sp.getAttribute('id') == keepId) {
          name = sp.getElement('part-name')?.innerText.trim();
        } else {
          sp.remove();
        }
      }
      // Group brackets around parts that are gone mean nothing now.
      for (final g in list.findElements('part-group').toList()) {
        g.remove();
      }
    }
    notes.add('Kept the first of ${parts.length} parts'
        '${name == null || name.isEmpty ? '' : ', $name'}.');
  }

  /// In the one part left, keeps the first staff's first voice: drops other
  /// staves' and voices' notes, and the `<backup>`s and `<forward>`s that
  /// moved between them. A `<forward>` before any `<backup>` in its bar, in
  /// no voice or in the kept one, is a gap in the kept voice and stays.
  static void _keepFirstVoice(XmlDocument doc, List<String> notes) {
    final part = doc.rootElement.findElements('part').firstOrNull;
    if (part == null) return;
    String voiceOf(XmlElement n) => n.getElement('voice')?.innerText.trim() ?? '1';
    String staffOf(XmlElement n) => n.getElement('staff')?.innerText.trim() ?? '1';

    final firstNote = part
        .findAllElements('note')
        .where((n) => n.getElement('grace') == null && staffOf(n) == '1')
        .firstOrNull;
    final keepVoice = firstNote == null ? '1' : voiceOf(firstNote);

    var droppedVoice = false, droppedStaff = false;
    for (final measure in part.findElements('measure')) {
      var backedUp = false;
      for (final el in measure.childElements.toList()) {
        switch (el.name.local) {
          case 'backup':
            backedUp = true;
            el.remove();
          case 'forward':
            final v = el.getElement('voice')?.innerText.trim();
            if (backedUp || (v != null && v != keepVoice)) el.remove();
          case 'note':
            if (staffOf(el) != '1') {
              droppedStaff = true;
              el.remove();
            } else if (voiceOf(el) != keepVoice) {
              droppedVoice = true;
              el.remove();
            }
          case 'direction' || 'harmony':
            // A second staff's marks would land on the kept staff's notes.
            final staff = el.getElement('staff')?.innerText.trim();
            if (staff != null && staff != '1') el.remove();
        }
      }
    }
    if (droppedStaff) {
      // Only the top staff's clef applies now.
      for (final attrs in part.findAllElements('attributes')) {
        attrs.getElement('staves')?.remove();
        for (final c in attrs.findElements('clef').toList()) {
          final n = c.getAttribute('number');
          if (n != null && n != '1') c.remove();
        }
        for (final c in attrs.findElements('clef')) {
          c.removeAttribute('number');
        }
      }
      notes.add('Kept the top staff only.');
    }
    if (droppedVoice) notes.add('Kept the first voice only.');
  }

  static String? _stem(String? fileName) {
    if (fileName == null) return null;
    var name = fileName.split(RegExp(r'[/\\]')).last;
    final dot = name.lastIndexOf('.');
    if (dot > 0) name = name.substring(0, dot);
    name = name.replaceAll('_', ' ').trim();
    return name.isEmpty ? null : name;
  }
}
