import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:musicxml_tools/musicxml_tools.dart';

/// The editor's aligner against lyrics placed by hand, in the public-domain
/// fixtures. A transcriber's `_` holds a syllable over notes no slur or tie
/// marks, which plain words can't say; typed with those holds, and nothing
/// else, every verse must land exactly where it was written. How many land
/// right without them is printed, not tested: these fixtures have no
/// slurs (the ABC converter drops the triplets' slurs), so plain words
/// go one to a note.
void main() {
  for (final name in ['amazing_grace', 'circle']) {
    test('$name: words with their holds land where they were written', () {
      final xml = File('test/fixtures/$name.musicxml').readAsStringSync();
      final slots = LyricAligner.slots(MusicXmlParser()
          .parse(MusicXmlNormalizer.toSoundingPitch(xml)));
      final verses = {for (final s in slots) ...s.note.lyrics.keys};
      expect(verses, isNotEmpty);
      for (final v in verses) {
        final written = LyricAligner.existing(slots, v);
        final want = [
          for (var k = 0; k < written.tokens.length; k++) written.pins[k]!
        ];
        // The words, with a `_` for each unsung note between two syllables
        // that no slur carries on to.
        final words = StringBuffer();
        for (var k = 0; k < written.tokens.length; k++) {
          final t = written.tokens[k];
          if (k > 0) {
            final prev = written.tokens[k - 1];
            words.write(prev.syllabic == 'begin' || prev.syllabic == 'middle'
                ? '-'
                : ' ');
            for (var j = want[k - 1] + 1; j < want[k]; j++) {
              if (!slots[j].inSlur) words.write('_ ');
            }
          }
          words.write(t.text);
        }
        final tokens = LyricText.parse(words.toString());
        final at = LyricAligner.align(tokens, slots)!;
        final syllableAt = [
          for (var k = 0; k < tokens.length; k++)
            if (tokens[k].isSyllable) at[k]
        ];
        expect(syllableAt, want, reason: 'verse $v: $words');

        final plain = LyricText.parse(LyricText.format(
            [for (final t in written.tokens) Lyric(t.text, syllabic: t.syllabic)]));
        final bare = LyricAligner.align(plain, slots)!;
        final right = [for (var k = 0; k < bare.length; k++) bare[k] == want[k]]
            .where((b) => b)
            .length;
        // ignore: avoid_print
        print('$name verse $v: $right/${want.length} placed right from '
            'plain words');
      }
    });
  }
}
