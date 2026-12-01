/// Splits English words into sung syllables, for lyrics typed or pasted
/// without hyphens (plan.md §8, Phase 4).
///
/// A heuristic, not a dictionary: vowel groups are syllables (a silent final
/// "e", "-es" and "-ed" aside), and the consonants between two groups split
/// V-CV, VC-CV, or before a cluster that can start a syllable ("bl", "tr", …).
/// It gets most words of a song right and some wrong ("ne-ver" for
/// "nev-er"); the player sees the hyphens and corrects them, so it never has
/// the last word. No hyphenation patterns are bundled, so there is no
/// licence to carry.
class Syllabifier {
  static final _letters = RegExp(r"[A-Za-z']");

  /// [word]'s syllables, in order, joined they give [word] back. Leading and
  /// trailing punctuation stay on the first and last syllable. A word that
  /// already has a hyphen inside it is the writer's own split and is only
  /// split there.
  static List<String> split(String word) {
    final inner = RegExp(r'^(.*?[A-Za-z])-+([A-Za-z].*)$');
    if (word.contains('-') && inner.hasMatch(word)) {
      return [
        for (final p in word.split(RegExp(r'-+'))) if (p.isNotEmpty) p,
      ];
    }
    var start = 0, end = word.length;
    while (start < end && !_letters.hasMatch(word[start])) {
      start++;
    }
    while (end > start && !_letters.hasMatch(word[end - 1])) {
      end--;
    }
    if (end - start < 4) return [word];
    final cuts = _cuts(word.substring(start, end).toLowerCase());
    if (cuts.isEmpty) return [word];
    final out = <String>[];
    var from = 0;
    for (final c in cuts) {
      out.add(word.substring(from, start + c));
      from = start + c;
    }
    out.add(word.substring(from));
    return out;
  }

  static bool _isVowelAt(String w, int i) {
    final c = w[i];
    if ('aeiou'.contains(c)) return true;
    if (c != 'y' || i == 0) return false;
    // A "y" before a vowel starts a syllable, as a consonant ("play-ing").
    return !(i + 1 < w.length && 'aeiou'.contains(w[i + 1]));
  }

  /// Offsets into [w] (lower case, letters and apostrophes) to cut before.
  static List<int> _cuts(String w) {
    // "-ing" after a vowel or a doubled consonant: "play-ing", "run-ning".
    if (w.length > 5 && w.endsWith('ing')) {
      final base = w.substring(0, w.length - 3);
      final n = base.length;
      if (_groups(base).isNotEmpty) {
        final head = n >= 2 && base[n - 1] == base[n - 2] &&
                !'aeiouls'.contains(base[n - 1])
            ? n - 1
            : n;
        final inner = _cuts(w.substring(0, head));
        return [...inner, head];
      }
    }
    // A sounded "-ed" after t or d is a syllable: "want-ed", "need-ed".
    if (w.length > 4 && (w.endsWith('ted') || w.endsWith('ded'))) {
      final base = w.substring(0, w.length - 2);
      if (_groups(base).isNotEmpty) return [..._cuts(base), base.length];
    }
    final groups = _groups(w);
    if (groups.length < 2) return const [];
    final cuts = <int>[];
    for (var g = 0; g + 1 < groups.length; g++) {
      final a = groups[g].$2, b = groups[g + 1].$1; // consonants in [a, b)
      final cons = w.substring(a, b);
      if (cons.isEmpty) {
        cuts.add(a); // two vowel groups meeting: "li-on"
        continue;
      }
      // "-le" after a consonant is a syllable of its own: "ta-ble", "lit-tle".
      if (g + 2 == groups.length &&
          b == w.length - 1 &&
          w.endsWith('le') &&
          cons.length >= 2) {
        cuts.add(b - 2);
        continue;
      }
      cuts.add(a + _splitConsonants(cons));
    }
    return cuts;
  }

  /// The vowel groups of [w] that are sounded, as [start, end) offsets.
  static List<(int, int)> _groups(String w) {
    final out = <(int, int)>[];
    var i = 0;
    while (i < w.length) {
      if (!_isVowelAt(w, i)) {
        i++;
        continue;
      }
      final s = i;
      while (i < w.length && _isVowelAt(w, i)) {
        i++;
      }
      // "io"/"ia"/"eo" are two syllables except in "-tion", "-cious", "-gion".
      final g = w.substring(s, i);
      if (g.length == 2 &&
          (g == 'ia' || g == 'io' || g == 'eo' || g == 'iu') &&
          !(s > 0 && 'tcsg'.contains(w[s - 1]))) {
        out.add((s, s + 1));
        out.add((s + 1, i));
      } else {
        out.add((s, i));
      }
    }
    if (out.length < 2) return out;
    final last = out.last;
    final tail = w.substring(last.$1);
    final before = last.$1 > 0 ? w[last.$1 - 1] : '';
    final silent = switch (tail) {
      // A silent final e ("game", "shame"), but not "-le" ("ta-ble").
      'e' => !(before == 'l' &&
          last.$1 >= 2 &&
          !_isVowelAt(w, last.$1 - 2)),
      // "strikes", "jacks"; but "box-es", "wish-es".
      'es' => !(RegExp(r'(s|x|z|ch|sh|ce|ge)$')
          .hasMatch(w.substring(0, last.$1))),
      // "played", but "want-ed", "need-ed".
      'ed' => !(before == 't' || before == 'd'),
      _ => false,
    };
    if (silent) out.removeLast();
    return out;
  }

  static const _onsets = {
    'bl', 'br', 'cl', 'cr', 'dr', 'fl', 'fr', 'gl', 'gr', 'pl', 'pr', 'tr',
    'sc', 'sk', 'sl', 'sm', 'sn', 'sp', 'st', 'sw', 'tw', 'qu', //
    'ch', 'sh', 'th', 'ph', 'wh',
  };

  /// Where to cut a run of consonants between two vowel groups, as an offset
  /// into [c].
  static int _splitConsonants(String c) {
    if (c.length == 1) return c == 'x' ? 1 : 0; // V-CV ("pea-nuts"), "tax-i"
    // "ck" and "ng" stay with the vowel before: "crack-er", "sing-er".
    if (c.startsWith('ck') || c.startsWith('ng')) return 2;
    if (c.length == 2) {
      return _onsets.contains(c) && c != 'st' && c != 'sk' ? 0 : 1;
    }
    // Three or more: keep the longest start a syllable can have.
    final last2 = c.substring(c.length - 2);
    return _onsets.contains(last2) ? c.length - 2 : c.length - 1;
  }
}
