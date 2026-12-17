import 'dart:io';

import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:test/test.dart';

// Words here are public domain (Jane Taylor, 1806) or nonsense syllables.

/// One part of one-voice notes: each entry is (pitch, type, extras), where
/// extras is MusicXML put inside the note (ties, slurs, rests).
String _xml(List<List<(String, String, String)>> bars, {String time = '4/4'}) {
  final b = StringBuffer('<?xml version="1.0"?><score-partwise><part-list>'
      '<score-part id="P1"><part-name>V</part-name></score-part></part-list>'
      '<part id="P1">');
  for (var m = 0; m < bars.length; m++) {
    b.write('<measure number="${m + 1}">');
    if (m == 0) {
      final ts = time.split('/');
      b.write('<attributes><divisions>2</divisions><key><fifths>0</fifths>'
          '</key><time><beats>${ts[0]}</beats><beat-type>${ts[1]}</beat-type>'
          '</time><clef><sign>G</sign><line>2</line></clef></attributes>');
    }
    for (final (pitch, type, extra) in bars[m]) {
      final dur = {'whole': 8, 'half': 4, 'quarter': 2, 'eighth': 1}[type]!;
      final body = pitch == 'R'
          ? '<rest/>'
          : '<pitch><step>${pitch[0]}</step><octave>${pitch[1]}</octave></pitch>';
      b.write('<note>$body<duration>$dur</duration>$extra<type>$type</type>'
          '</note>');
    }
    b.write('</measure>');
  }
  b.write('</part></score-partwise>');
  return b.toString();
}

ParsedPiece _parse(String xml) => MusicXmlParser().parse(xml);

void main() {
  group('Syllabifier', () {
    final cases = {
      'twinkle': 'twin-kle',
      'little': 'lit-tle',
      'table': 'ta-ble',
      'peanuts': 'pea-nuts',
      'crackerjacks': 'crack-er-jacks',
      'game': 'game',
      'shame': 'shame',
      'strikes': 'strikes',
      'wondered': 'won-dered',
      'wanted': 'want-ed',
      'boxes': 'box-es',
      'playing': 'play-ing',
      'running': 'run-ning',
      'diamond': 'di-a-mond',
      'nation': 'na-tion',
      'Christmas': 'Christ-mas',
      'above': 'a-bove',
      'up': 'up',
    };
    cases.forEach((word, want) {
      test(word, () => expect(Syllabifier.split(word).join('-'), want));
    });

    test('keeps punctuation on its syllable', () {
      expect(Syllabifier.split('"Twinkle,'), ['"Twin', 'kle,']);
    });

    test("a writer's hyphen is the only split", () {
      expect(Syllabifier.split('ball-game'), ['ball', 'game']);
    });
  });

  group('LyricText', () {
    test('parses words, hyphens, holds and skips', () {
      final t = LyricText.parse('Twin-kle  twin-kle\nlit-tle star_ * how');
      expect([for (final x in t) x.text],
          ['Twin', 'kle', 'twin', 'kle', 'lit', 'tle', 'star', '_', '*', 'how']);
      expect([for (final x in t) x.syllabic].take(7),
          ['begin', 'end', 'begin', 'end', 'begin', 'end', 'single']);
      expect(t[7].kind, LyricTokenKind.hold);
      expect(t[8].kind, LyricTokenKind.skip);
    });

    test('hyphenate splits only words without a hyphen', () {
      expect(LyricText.hyphenate('Twinkle twinkle lit-tle star'),
          'Twin-kle twin-kle lit-tle star');
    });

    test('format is the inverse of parse for syllables', () {
      const text = 'Twin-kle twin-kle lit-tle star';
      final lyrics = [
        for (final t in LyricText.parse(text)) Lyric(t.text, syllabic: t.syllabic)
      ];
      expect(LyricText.format(lyrics), text);
    });
  });

  group('LyricAligner', () {
    test('one syllable per note; ties held, rests passed over', () {
      final p = _parse(_xml([
        [('C4', 'quarter', ''), ('C4', 'quarter', ''), ('G4', 'quarter', ''), ('G4', 'quarter', '')],
        [('A4', 'quarter', ''), ('A4', 'quarter', ''), ('G4', 'half', '<tie type="start"/>')],
        [('G4', 'half', '<tie type="stop"/>'), ('R', 'half', '')],
      ]));
      final slots = LyricAligner.slots(p);
      expect(slots, hasLength(7), reason: 'the tied G and the rest are not slots');
      final tokens = LyricText.parse('Twin-kle twin-kle lit-tle star');
      final at = LyricAligner.align(tokens, slots)!;
      expect(at, [0, 1, 2, 3, 4, 5, 6]);
      final lyrics = LyricAligner.lyricsAt(tokens, at, slots);
      expect(lyrics[(2, 2)], const Lyric('star'));
      expect(lyrics[(3, 0)], isNull);
    });

    test('a slurred pair takes one syllable: the melisma', () {
      final p = _parse(_xml([
        [
          ('C4', 'quarter', ''),
          ('D4', 'quarter', '<notations><slur type="start"/></notations>'),
          ('E4', 'quarter', '<notations><slur type="stop"/></notations>'),
          ('F4', 'quarter', ''),
        ],
      ]));
      final slots = LyricAligner.slots(p);
      expect([for (final s in slots) s.inSlur], [false, false, true, false]);
      final tokens = LyricText.parse('la la la');
      final at = LyricAligner.align(tokens, slots)!;
      expect(at, [0, 1, 3]);
      final lyrics = LyricAligner.lyricsAt(tokens, at, slots);
      expect(lyrics[(1, 1)], const Lyric('la', extend: true));
    });

    test('a verse typed in part lands at the start', () {
      final p = _parse(_xml([
        [('C4', 'quarter', ''), ('D4', 'quarter', ''), ('E4', 'quarter', ''), ('F4', 'quarter', '')],
        [('G4', 'quarter', ''), ('A4', 'quarter', ''), ('B4', 'quarter', ''), ('C5', 'quarter', '')],
      ]));
      final at = LyricAligner.align(
          LyricText.parse('la la la'), LyricAligner.slots(p))!;
      expect(at, [0, 1, 2]);
    });

    test('pins move a syllable and the rest follow', () {
      final p = _parse(_xml([
        [('C4', 'quarter', ''), ('D4', 'quarter', ''), ('E4', 'quarter', ''), ('F4', 'quarter', '')],
        [('G4', 'quarter', ''), ('A4', 'quarter', ''), ('B4', 'quarter', ''), ('C5', 'quarter', '')],
      ]));
      final slots = LyricAligner.slots(p);
      final tokens = LyricText.parse('do re mi');
      expect(LyricAligner.align(tokens, slots, pins: {0: 4}), [4, 5, 6]);
      expect(LyricAligner.align(tokens, slots, pins: {1: 3}), [0, 3, 4]);
      // Words before a pin stay put; the gap opens just before it.
      expect(LyricAligner.align(LyricText.parse('a b c d e'), slots,
          pins: {3: 4}), [0, 1, 2, 4, 5]);
      expect(LyricAligner.align(tokens, slots, pins: {0: 5, 1: 2}), isNull);
      expect(LyricAligner.alignRelaxed(tokens, slots, {0: 5, 1: 2}), [5, 6, 7]);
    });

    test('holds and skips take a note each', () {
      final p = _parse(_xml([
        [('C4', 'quarter', ''), ('D4', 'quarter', ''), ('E4', 'quarter', ''), ('F4', 'quarter', '')],
      ]));
      final slots = LyricAligner.slots(p);
      final tokens = LyricText.parse('oh _ * la');
      final at = LyricAligner.align(tokens, slots)!;
      expect(at, [0, 1, 2, 3]);
      final lyrics = LyricAligner.lyricsAt(tokens, at, slots);
      expect(lyrics.keys, [(1, 0), (1, 3)]);
      expect(lyrics[(1, 0)]!.extend, isTrue);
    });

    test('carryPins keeps pins either side of an edit', () {
      final before = LyricText.parse('a b c d');
      final after = LyricText.parse('a x y c d');
      expect(
          LyricAligner.carryPins({0: 0, 1: 2, 2: 5, 3: 6}, before, after),
          {0: 0, 3: 5, 4: 6});
    });

    test('too many syllables for the notes gives null', () {
      final p = _parse(_xml([
        [('C4', 'half', ''), ('D4', 'half', '')],
      ]));
      expect(
          LyricAligner.align(
              LyricText.parse('a b c'), LyricAligner.slots(p)),
          isNull);
    });

    // Four bars of two halves; ABC lines start at bars 1 and 3.
    String abcLines() => _xml([
          for (final p in ['C4', 'D4', 'E4', 'F4'])
            [(p, 'half', ''), (p, 'half', '')],
        ]).replaceFirst(
            '<measure number="3">',
            '<measure number="3"><direction><direction-type>'
                '<other-direction>abc-line</other-direction>'
                '</direction-type></direction>');

    test('with no printed systems, ABC lines start the lines', () {
      final slots = LyricAligner.slots(_parse(abcLines()));
      expect(LyricAligner.systemStarts(slots), [0, 4]);
      final lines = LyricText.parseLines('a b c\nd e f g');
      expect(LyricAligner.alignBySystem(lines, slots), [0, 1, 2, 4, 5, 6, 7]);
    });

    test('printed systems win over ABC lines', () {
      final xml = abcLines().replaceFirst('<measure number="2">',
          '<measure number="2"><print new-system="yes"/>');
      final slots = LyricAligner.slots(_parse(xml));
      expect(LyricAligner.systemStarts(slots), [0, 2]);
    });

    test('words that run over are shown as far as they go, line by line', () {
      final slots = LyricAligner.slots(_parse(abcLines()));
      final lines = LyricText.parseLines('a b c d e f\ng h i');
      expect(LyricAligner.overflows(lines, slots), [2, 0]);
      expect(LyricAligner.alignBySystem(lines, slots), isNull);
      expect(LyricAligner.fitting(lines, slots),
          [0, 1, 2, 3, null, null, 4, 5, 6]);
    });

    test('with no lines to go by, the last words are left over', () {
      final slots = LyricAligner.slots(_parse(_xml([
        [('C4', 'half', ''), ('D4', 'half', '')],
      ])));
      expect(LyricAligner.fitting(LyricText.parseLines('a b c'), slots),
          [0, 1, null]);
    });
  });

  group('LyricXmlInjector.setVerse', () {
    test('writes a verse the parser reads back, other verses untouched', () {
      final xml = _xml([
        [('C4', 'quarter', ''), ('C4', 'quarter', ''), ('G4', 'quarter', ''), ('G4', 'quarter', '')],
      ]);
      final p = _parse(xml);
      final slots = LyricAligner.slots(p);
      final v1 = LyricText.parse('Twin-kle twin-kle');
      final v2 = LyricText.parse('la la la la');
      var out = LyricXmlInjector.setVerse(xml, 2,
          LyricAligner.lyricsAt(v2, LyricAligner.align(v2, slots)!, slots));
      out = LyricXmlInjector.setVerse(out, 1,
          LyricAligner.lyricsAt(v1, LyricAligner.align(v1, slots)!, slots));
      final back = _parse(out);
      final notes = back.measures.single.notes;
      expect(notes[0].lyrics[1], const Lyric('Twin', syllabic: 'begin'));
      expect(notes[1].lyrics[1], const Lyric('kle', syllabic: 'end'));
      expect(notes[3].lyrics[2], const Lyric('la'));
      expect(back.verseCount, 2);
      // Verse 1 is written before verse 2 in each note.
      expect(out.indexOf('number="1"'), lessThan(out.indexOf('number="2"')));

      final cleared = _parse(LyricXmlInjector.setVerse(out, 1, const {}));
      expect(cleared.measures.single.notes.every((n) => n.lyrics[1] == null),
          isTrue);
      expect(cleared.measures.single.notes[0].lyrics[2], const Lyric('la'));
    });

    test('opening the editor and saving changes nothing', () {
      final xml = File('../../assets/library/lightly_row/score.musicxml')
          .readAsStringSync();
      final p = _parse(xml);
      final slots = LyricAligner.slots(p);
      // Nonsense words, laid out once, then read back as the editor would.
      final tokens = LyricText.parse(List.filled(slots.length ~/ 2, 'la').join(' '));
      final written = LyricXmlInjector.setVerse(xml, 1,
          LyricAligner.lyricsAt(tokens, LyricAligner.align(tokens, slots)!, slots));
      final again = LyricAligner.slots(_parse(written));
      final e = LyricAligner.existing(again, 1);
      final at = LyricAligner.align(e.tokens, again, pins: e.pins)!;
      final rewritten = LyricXmlInjector.setVerse(
          written, 1, LyricAligner.lyricsAt(e.tokens, at, again));
      expect(rewritten, written);
    });
  });
}
