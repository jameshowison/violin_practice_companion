import 'package:xml/xml.dart';

/// Splits a part written on two (or more) staves into one single-staff score
/// per staff.
///
/// The recogniser reads staves joined on the page (two violins under one
/// bracket, say) together, and writes the lower one's notes on `<staff>2`,
/// interleaved with the upper's through `<backup>`s. The app follows one line
/// of music, so a scan like that is saved as one piece per staff, or the top
/// one alone.
///
/// Each staff's bars are rebuilt from the onsets of what was on it: its notes
/// in time order, a `<forward>` over any gap, a `<backup>` between its own
/// voices, and a whole-bar rest where it had nothing. Elements on no
/// particular staff (`<harmony>`, `<print>`, barlines, a direction without a
/// `<staff>`) go with every staff, at their onsets.
class StaffSplitter {
  /// How many staves [musicXml]'s part is written on: the largest `<staves>`
  /// or `<staff>` number, 1 if there are none, or if it doesn't parse.
  static int staffCount(String musicXml) {
    if (!musicXml.contains('<staves>') && !musicXml.contains('<staff>')) return 1;
    final XmlDocument doc;
    try {
      doc = XmlDocument.parse(musicXml);
    } on XmlException {
      return 1;
    }
    var n = 1;
    for (final e in [...doc.findAllElements('staves'), ...doc.findAllElements('staff')]) {
      final v = int.tryParse(e.innerText.trim());
      if (v != null && v > n) n = v;
    }
    return n;
  }

  /// One score per staff of [musicXml], top staff first; a staff with no
  /// notes anywhere is left out. [musicXml] itself, alone, if it has one
  /// staff or doesn't parse.
  static List<String> split(String musicXml) {
    final count = staffCount(musicXml);
    if (count < 2) return [musicXml];
    final result = <String>[];
    for (var s = 1; s <= count; s++) {
      final doc = XmlDocument.parse(musicXml);
      var anyNote = false;
      for (final measure in doc.findAllElements('measure').toList()) {
        anyNote |= _keepStaff(measure, s);
      }
      if (anyNote) result.add(doc.toXmlString(pretty: true, indent: '  '));
    }
    return result.isEmpty ? [musicXml] : result;
  }

  static int _staffOf(XmlElement e) =>
      int.tryParse(e.getElement('staff')?.innerText.trim() ?? '') ?? 1;

  static int _duration(XmlElement e) =>
      int.tryParse(e.getElement('duration')?.innerText.trim() ?? '') ?? 0;

  /// Rewrites [measure] to hold staff [s] only. Whether it kept a note
  /// (rather than nothing, or only a filler rest).
  static bool _keepStaff(XmlElement measure, int s) {
    // Onsets, in divisions, of everything in the bar.
    final items = <_Item>[];
    var t = 0, lastOnset = 0, end = 0;
    for (final (i, node) in measure.children.whereType<XmlElement>().indexed) {
      switch (node.name.local) {
        case 'note':
          final isChord = node.getElement('chord') != null;
          final onset = isChord ? lastOnset : t;
          final grace = node.getElement('grace') != null;
          final dur = grace ? 0 : _duration(node);
          if (!isChord) {
            lastOnset = t;
            t += dur;
          }
          items.add(_Item(node, onset, i, dur));
        case 'backup':
          t -= _duration(node);
        case 'forward':
          t += _duration(node);
        default:
          items.add(_Item(node, t, i, 0));
      }
      if (t > end) end = t;
    }

    // What staff s keeps, by voice; elements on no staff ride with voice 1.
    final voices = <String, List<_Item>>{};
    final shared = <_Item>[];
    for (final it in items) {
      final e = it.element;
      switch (e.name.local) {
        case 'note':
          if (_staffOf(e) != s) continue;
          final v = e.getElement('voice')?.innerText.trim() ?? '1';
          (voices[v] ??= []).add(it);
        case 'attributes':
          _keepAttributesFor(e, s);
          shared.add(it);
        case 'direction' || 'harmony' || 'figured-bass' || 'sound':
          if (e.getElement('staff') == null || _staffOf(e) == s) {
            e.getElement('staff')?.remove();
            shared.add(it);
          }
        default:
          shared.add(it);
      }
    }

    final children = <XmlNode>[];
    var cursor = 0;
    void emit(List<_Item> stream) {
      stream.sort((a, b) {
        final byOnset = a.onset.compareTo(b.onset);
        return byOnset != 0 ? byOnset : a.index.compareTo(b.index);
      });
      for (final it in stream) {
        final e = it.element;
        final isRightBarline =
            e.name.local == 'barline' && e.getAttribute('location') == 'right';
        if (!isRightBarline && it.onset > cursor) {
          children.add(_durationElement('forward', it.onset - cursor));
          cursor = it.onset;
        }
        children.add(e.copy());
        if (e.name.local == 'note' && e.getElement('chord') == null) {
          cursor = it.onset + it.duration;
        }
      }
    }

    final voiceIds = voices.keys.toList();
    final hasNotes = voiceIds.isNotEmpty;
    if (!hasNotes) {
      // Nothing on this staff here: a whole-bar rest keeps the bar's length.
      voices['1'] = [
        _Item(
            XmlElement(XmlName.parts('note'), [], [
              XmlElement(XmlName.parts('rest'), [XmlAttribute(XmlName.parts('measure'), 'yes')]),
              XmlElement(XmlName.parts('duration'), [], [XmlText('$end')]),
              XmlElement(XmlName.parts('voice'), [], [XmlText('1')]),
            ]),
            0,
            -1,
            end),
      ];
      voiceIds.add('1');
    }
    for (final (n, v) in voiceIds.indexed) {
      for (final it in voices[v]!) {
        it.element.getElement('staff')?.remove();
        it.element.getElement('voice')?.innerText = '${n + 1}';
      }
      if (n == 0) {
        emit([...shared, ...voices[v]!]);
      } else {
        // Back to the bar's start, ahead of any right barline already out.
        final barline = children.lastIndexWhere((c) =>
            c is XmlElement &&
            c.name.local == 'barline' &&
            c.getAttribute('location') == 'right');
        final at = barline < 0 ? children.length : barline;
        final tail = children.sublist(at);
        children.removeRange(at, children.length);
        if (cursor > 0) children.add(_durationElement('backup', cursor));
        cursor = 0;
        emit(voices[v]!);
        children.addAll(tail);
      }
    }

    measure.children
      ..clear()
      ..addAll(children);
    return hasNotes;
  }

  /// [attrs] as staff [s] alone sees it: no `<staves>`, only its own clef and
  /// staff details, with their `number`s gone.
  static void _keepAttributesFor(XmlElement attrs, int s) {
    attrs.getElement('staves')?.remove();
    for (final name in ['clef', 'staff-details', 'transpose']) {
      for (final e in attrs.findElements(name).toList()) {
        final number = int.tryParse(e.getAttribute('number') ?? '');
        if (number != null && number != s) {
          e.remove();
        } else {
          e.removeAttribute('number');
        }
      }
    }
  }

  static XmlElement _durationElement(String name, int duration) =>
      XmlElement(XmlName.parts(name), [], [
        XmlElement(XmlName.parts('duration'), [], [XmlText('$duration')]),
      ]);
}

class _Item {
  final XmlElement element;
  final int onset;
  final int index;
  final int duration;
  _Item(this.element, this.onset, this.index, this.duration);
}
