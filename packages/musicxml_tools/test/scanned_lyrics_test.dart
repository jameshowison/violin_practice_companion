import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:test/test.dart';

// Words here are public domain (Jane Taylor, 1806) or nonsense syllables.

/// [systems] printed lines of [bars] bars each, four quarter notes a bar
/// (or as [bar] gives them), each line after the first opening with
/// `<print new-system="yes"/>`.
String _xml(int systems, int bars, {String Function(int bar)? bar}) {
  final b = StringBuffer('<?xml version="1.0"?><score-partwise><part-list>'
      '<score-part id="P1"><part-name>V</part-name></score-part></part-list>'
      '<part id="P1">');
  var n = 1;
  for (var s = 0; s < systems; s++) {
    for (var m = 0; m < bars; m++, n++) {
      b.write('<measure number="$n">');
      if (n == 1) {
        b.write('<attributes><divisions>2</divisions><key><fifths>0</fifths>'
            '</key><time><beats>4</beats><beat-type>4</beat-type></time>'
            '<clef><sign>G</sign><line>2</line></clef></attributes>');
      } else if (m == 0) {
        b.write('<print new-system="yes"/>');
      }
      b.write(bar?.call(n) ??
          List.filled(4, '<note><pitch><step>C</step><octave>5</octave>'
                  '</pitch><duration>2</duration><type>quarter</type></note>')
              .join());
      b.write('</measure>');
    }
  }
  b.write('</part></score-partwise>');
  return b.toString();
}

const _quarter = '<note><pitch><step>C</step><octave>5</octave></pitch>'
    '<duration>2</duration><type>quarter</type></note>';
const _wholeRest =
    '<note><rest measure="yes"/><duration>8</duration><type>whole</type></note>';

List<LyricSlot> _slots(String xml) =>
    LyricAligner.slots(MusicXmlParser().parse(xml));

void main() {
  group('LyricOcrCleanup.clean', () {
    final cases = {
      'Twin - kle, twin - kle': 'Twin-kle, twin-kle',
      'Twin -kle twin- kle': 'Twin-kle twin-kle',
      'lit • tle star': 'lit-tle star',
      'star ____ how': 'star _ how',
      'star— how': 'star _ how',
      'star -- how': 'star _ how',
      '1. Twin - kle': '1. Twin-kle',
      '2) Up a - bove': '2. Up a-bove',
      '| won - der': 'I won-der',
      'l won - der': 'I won-der',
      'h0w I w0n - der': 'how I won-der',
      'what y0u are': 'what you are',
      'wor1d so high 3': 'world so high',
      'Up a -': 'Up a-',
      'Up a - ': 'Up a-',
      '‘tis the star’s': "'tis the star's",
    };
    cases.forEach((ocr, want) {
      test('"$ocr"', () => expect(LyricOcrCleanup.clean(ocr), want));
    });

    test('a verse number keeps its syllable to one note', () {
      final t = LyricText.parse(LyricOcrCleanup.clean('1. Twin - kle'));
      expect(t.map((x) => x.text), ['1. Twin', 'kle']);
    });
  });

  group('LyricOcrCleanup.looksSung', () {
    test('words are sung', () {
      expect(LyricOcrCleanup.looksSung('Twin-kle, twin-kle, lit-tle star'),
          isTrue);
      expect(LyricOcrCleanup.looksSung('Up a-bove'), isTrue);
    });
    test('chord names, directions and stray letters are not', () {
      for (final s in ['G D7 G', 'C G/B Am', 'cresc.', 'mf', 'D.C. al Fine',
          'a', 'p f', 'Am7 (E7)']) {
        expect(LyricOcrCleanup.looksSung(s), isFalse, reason: s);
      }
    });
  });

  group('LyricText lines', () {
    test('a word broken over a line end stays one word', () {
      final lines = LyricText.parseLines('Twin-kle lit-\ntle star');
      expect(lines.length, 2);
      expect(lines[0].last, const LyricToken('lit', syllabic: 'begin'));
      expect(lines[1].first, const LyricToken('tle', syllabic: 'end'));
    });

    test('empty lines are kept', () {
      expect(LyricText.parseLines('la\n\nla').map((l) => l.length), [1, 0, 1]);
    });

    test('formatLines is parseLines inverted', () {
      const text = 'Twin-kle lit-\ntle star\n\nhow I';
      final lines = LyricText.parseLines(text);
      expect(
          LyricText.formatLines([
            for (final l in lines)
              [for (final t in l) Lyric(t.text, syllabic: t.syllabic)],
          ]),
          text);
    });
  });

  group('LyricAligner by system', () {
    test('system starts follow the printed lines, past a bar of rest', () {
      final xml = _xml(3, 2, bar: (n) => n == 3 ? _wholeRest : List.filled(4, _quarter).join());
      final slots = _slots(xml);
      // Line 2 opens on bar 3, all rest: its first note is bar 4's.
      expect(LyricAligner.systemStarts(slots), [0, 8, 12]);
    });

    test('a word missing in one line moves only that line', () {
      final slots = _slots(_xml(2, 1));
      // Line 1 lacks a word; line 2 is whole.
      final lines = LyricText.parseLines('twin-kle twin\nlit-tle star how');
      final at = LyricAligner.alignBySystem(lines, slots)!;
      expect(at, [0, 1, 2, 4, 5, 6, 7]);
      // As one stream, line 2 would start a note early.
      final flat = LyricAligner.align([for (final l in lines) ...l], slots)!;
      expect(flat[3], 3);
    });

    test('falls back when the line count differs or a line overflows', () {
      final slots = _slots(_xml(2, 1));
      expect(LyricAligner.alignBySystem(LyricText.parseLines('la la'), slots),
          isNull);
      expect(
          LyricAligner.alignBySystem(
              LyricText.parseLines('la la la la la\nla'), slots),
          isNull);
    });

    test('a pin on another line\'s system falls back', () {
      final slots = _slots(_xml(2, 1));
      final lines = LyricText.parseLines('la la\nla la');
      expect(LyricAligner.alignBySystem(lines, slots, pins: {1: 5}), isNull);
      expect(LyricAligner.alignBySystem(lines, slots, pins: {1: 3}),
          [0, 3, 4, 5]);
    });

    test('shortfalls count the notes a line lacks', () {
      final slots = _slots(_xml(3, 1));
      final lines = LyricText.parseLines('la la la la\nla la\n');
      expect(LyricAligner.shortfalls(lines, slots), [0, 2, 0]);
      expect(LyricAligner.shortfalls(LyricText.parseLines('la'), slots), isNull);
    });

    test('a slur explains a short line', () {
      // Bar 2: a slur over its first two notes, so line 2 needs three words.
      final slots = _slots(_xml(2, 1, bar: (n) => n == 1
          ? List.filled(4, _quarter).join()
          : '<note><pitch><step>C</step><octave>5</octave></pitch>'
              '<duration>2</duration><type>quarter</type><notations>'
              '<slur type="start" number="1"/></notations></note>'
              '<note><pitch><step>D</step><octave>5</octave></pitch>'
              '<duration>2</duration><type>quarter</type><notations>'
              '<slur type="stop" number="1"/></notations></note>'
              '$_quarter$_quarter'));
      expect(
          LyricAligner.shortfalls(
              LyricText.parseLines('la la la la\nstar how I'), slots),
          [0, 0]);
    });
  });

  group('ScannedLyrics.writeInto', () {
    test('writes each verse by system', () {
      final xml = _xml(2, 1);
      final r = ScannedLyrics.writeInto(
          xml, ['Twin-kle twin\nlit-tle star how', 'la la la la\nla la la la']);
      expect(r.written, [1, 2]);
      final notes = MusicXmlParser()
          .parse(r.xml)
          .measures
          .expand((m) => m.notes)
          .toList();
      expect(notes[3].lyrics[1], isNull);
      expect(notes[4].lyrics[1], const Lyric('lit', syllabic: 'begin'));
      expect(notes[7].lyrics[2], const Lyric('la'));
    });

    test('leaves out a verse longer than the piece', () {
      final r = ScannedLyrics.writeInto(
          _xml(1, 1), [List.filled(5, 'la').join(' ')]);
      expect(r.written, isEmpty);
    });
  });
}
