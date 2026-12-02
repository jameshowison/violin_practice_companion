/// Turns a line of lyrics as OCR reads it off a page into the editor's
/// typed form ([LyricText], ABC's `w:` convention), before it reaches the
/// text box (plan.md §8, Phase 4.4).
///
/// Printed lyrics put a spaced hyphen between syllables ("pea - nuts") and
/// a rule after a held syllable; OCR reads them as they look. Left alone,
/// the editor would drop the lone `-` and split the word in two.
class LyricOcrCleanup {
  static const _nbsp = ' ';
  static const _letter = r"[A-Za-zÀ-ÖØ-öø-ÿ']";

  /// [line], cleaned:
  /// - curly quotes straightened;
  /// - a printed extender (a run of `_`, two or more dashes, or an em dash)
  ///   after a syllable becomes one `_` hold;
  /// - a hyphen between syllables, spaced or not, or a bullet or middle dot
  ///   OCR read for one, joins them: `pea-nuts`;
  /// - a verse number ("1.", "2)") stays on the first syllable, joined by a
  ///   no-break space, so it takes no note of its own;
  /// - look-alike glyphs: a lone `|`, `l` or `1` is "I", a `0` inside a word
  ///   is "o", a `1` or `|` inside one is "l";
  /// - anything else that is neither a word nor punctuation (stray digits,
  ///   symbols) is dropped, and spaces are collapsed.
  static String clean(String line) {
    var s = line
        .replaceAll(RegExp('[‘’‛`´]'), "'")
        .replaceAll(RegExp('[“”„]'), '"');

    // A verse number at the start, kept aside so the digit fixes can't
    // touch it.
    String? verse;
    s = s.replaceFirstMapped(RegExp(r'^\s*(\d{1,2})\s*[.)]\s*'), (m) {
      verse = '${m[1]}.';
      return '';
    });

    // Extenders: after a syllable, before a space or the end.
    s = s.replaceAllMapped(
        RegExp(r'(\S)\s*(?:_+|[-–—]{2,}|—)(?=\s|$)'), (m) => '${m[1]} _');

    // Hyphens between syllables, spaced or not; bullets read for them.
    s = s.replaceAllMapped(
        RegExp('($_letter)\\s*[-–•·‧∙]\\s*(?=$_letter)'), (m) => '${m[1]}-');

    // Look-alikes inside words.
    s = s.replaceAllMapped(
        RegExp('(?<=$_letter)0(?=$_letter)'), (_) => 'o');
    s = s.replaceAllMapped(
        RegExp('(?<=$_letter)[1|](?=$_letter)'), (_) => 'l');

    final words = <String>[];
    for (var w in s.split(RegExp(r'\s+'))) {
      if (w.isEmpty) continue;
      if (w == '|' || w == 'l' || w == '1') {
        words.add('I');
        continue;
      }
      if (w == '_' || w == '*') {
        // A hold needs a syllable before it.
        if (words.isNotEmpty) words.add(w);
        continue;
      }
      // Keep words and their punctuation; drop the rest.
      w = w.replaceAll(RegExp('[^A-Za-zÀ-ÖØ-öø-ÿ\'.,;:!?"()\\-]'), '');
      if (!RegExp(_letter).hasMatch(w) || !RegExp('[A-Za-zÀ-ÖØ-öø-ÿ]').hasMatch(w)) {
        // A lone hyphen at a line's end: the word goes on to the next line.
        if (w == '-' && words.isNotEmpty) {
          words[words.length - 1] = '${words.last}-';
        }
        continue;
      }
      words.add(w);
    }
    if (verse != null && words.isNotEmpty && words.first != '_') {
      words[0] = '$verse$_nbsp${words[0]}';
    }
    return words.join(' ');
  }

  /// Whether [line], already [clean]ed, reads as words to sing rather than
  /// other text under a staff: chord names, dynamics, tempo words, a stray
  /// letter or two. At least two words with a letter, one of them longer
  /// than a letter, and not every word a chord name or a performance
  /// direction.
  static bool looksSung(String line) {
    final words = [
      for (final w in line.split(RegExp(r'\s+')))
        if (RegExp('[A-Za-zÀ-ÖØ-öø-ÿ]').hasMatch(w)) w,
    ];
    if (words.length < 2) return false;
    if (!words.any((w) => w.replaceAll(RegExp('[^A-Za-zÀ-ÖØ-öø-ÿ]'), '').length > 1)) {
      return false;
    }
    return !isOnlyDirections(line);
  }

  /// Whether every word of [line] is a chord name ("G7", "D/F#") or a
  /// performance direction ("cresc.", "mf", "D.C. al Fine"): text that sits
  /// between staves but is not sung. A line with no words is too.
  static bool isOnlyDirections(String line) => line
      .split(RegExp(r'\s+'))
      .where((w) => RegExp('[A-Za-zÀ-ÖØ-öø-ÿ]').hasMatch(w))
      // A lone "A" or "a" may be sung: it counts as neither.
      .every((w) => w != 'A' && (_chord.hasMatch(w) || _direction.hasMatch(w)));

  static final _chord = RegExp(
      r'^\(?[A-G][#b♯♭]?(?:m|maj|min|dim|aug|sus|add|°|ø|\+)?\d*(?:/[A-G][#b♯♭]?)?\)?[.,]?$');
  static final _direction = RegExp(
      r'^(?:p+|f+|mp|mf|sfz?|fp|cresc\.?|dim\.?|rit\.?|rall\.?|tempo|'
      r'D\.?C\.?|D\.?S\.?|al|Fine|Coda|pizz\.?|arco|Refrain|Chorus|Verse)$',
      caseSensitive: false);
}
