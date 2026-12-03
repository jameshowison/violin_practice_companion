import 'dart:math' as math;

import 'package:xml/xml.dart';

import '../models/chord_symbol.dart';
import '../models/parsed_piece.dart';

/// A chord name read off a scanned page over a staff: its text and its left
/// edge, normalised to the page's width (0–1).
class ScannedChordWord {
  final String text;
  final double left;
  const ScannedChordWord(this.text, this.left);

  @override
  String toString() => '$text@${left.toStringAsFixed(3)}';
}

/// One printed line of a scan, as the chord reader saw it. Every x is
/// normalised to the page's width.
class ScannedChordLine {
  /// Where the staff's lines start and end.
  final double left, right;

  /// The staff's height, in the same units as x (so a staff space is a
  /// quarter of it).
  final double staffHeight;

  /// Columns dark across the whole staff, left to right: the barlines, and
  /// perhaps a stem or two that also spans it ([ScannedChords.bars] sorts
  /// them out).
  final List<double> barlineCandidates;

  /// The same, found less strictly (a column light for a fifth of the
  /// staff): used only when [barlineCandidates] are too few, as on a
  /// photo whose staves curve. More stems get in too.
  final List<double> looseCandidates;

  /// The chord names printed above the staff.
  final List<ScannedChordWord> words;

  const ScannedChordLine({
    required this.left,
    required this.right,
    required this.staffHeight,
    required this.barlineCandidates,
    this.looseCandidates = const [],
    required this.words,
  });
}

/// Puts the chord names printed on a scanned page into its score (plan.md
/// §8, 2.5): each name falls in a bar by the barlines either side of it,
/// and on a note by how far across the bar it sits. Pure, so it is tested
/// without the OCR models or an image.
class ScannedChords {
  ScannedChords._();

  /// The chord names in a line of text, when the line is a line of chords:
  /// every word a chord name the app knows ("Am", "G7", "D/F#"), a
  /// section word ("Chorus", "Intro"), a bar or ending number, or "N.C."
  /// (no chord), and at least one a chord. The non-chords are left out.
  /// Null for any other line (a fingering "D1", "REST", a lyric).
  static List<String>? chordWords(String line) {
    final words = line.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    final out = <String>[];
    for (final w in words) {
      if (_noChord.hasMatch(w) || _section.hasMatch(w) || !w.contains(RegExp('[A-Za-z]'))) {
        continue;
      }
      if (ChordSymbol.parse(w)?.pitchClasses == null) return null;
      out.add(w);
    }
    return out.isEmpty ? null : out;
  }

  static final _noChord = RegExp(r'^N\.?C\.?$', caseSensitive: false);
  static final _section = RegExp(
      r'^(?:Intro|Chorus|Verse|Refrain|Bridge|Coda|Fine|Solo|Tag|Ending|Outro|'
      r'D\.?C\.?|D\.?S\.?|al|rit\.?|rall\.?|tempo)[.:,]?$',
      caseSensitive: false);

  /// Roughly how wide a line's clef and key are, and its time signature
  /// when [timeShown] (the first line): the part of its first bar that
  /// holds no notes. In staff spaces, measured on scanned pages: a
  /// lead sheet's first line opens about 9 spaces in, with one sharp.
  static double openingWidth(double staffHeight, int fifths, {bool timeShown = false}) =>
      staffHeight / 4 * (5 + 1.2 * fifths.abs() + (timeShown ? 2.5 : 0));

  /// The bar numbers on each printed line of [musicXml], in order: a bar
  /// whose `<print new-system="yes">` (or new-page) starts a line.
  static List<List<int>> systems(String musicXml) {
    final part = XmlDocument.parse(musicXml).findAllElements('part').firstOrNull;
    if (part == null) return const [];
    final out = <List<int>>[];
    for (final m in part.findElements('measure')) {
      final number = int.tryParse(m.getAttribute('number') ?? '');
      if (number == null) continue;
      final breaks = m.findElements('print').any((p) =>
          p.getAttribute('new-system') == 'yes' || p.getAttribute('new-page') == 'yes');
      if (out.isEmpty || breaks) out.add([]);
      out.last.add(number);
    }
    return out;
  }

  /// The bars' edges on [line], for [bars] bars of [units] 32nds each:
  /// `bars + 1` xs, from the staff's start to its end.
  ///
  /// The candidates that span the staff are barlines, the system's own
  /// edges, a repeat sign's thick and thin lines (merged already, by the
  /// reader) and now and then a stem. The barlines are the subset whose
  /// bars are most even for their length, counting the first bar's clef
  /// and key as not its own; a stem splits a bar in two uneven pieces. With
  /// too few candidates, the bars are spaced evenly by length.
  static List<double> bars(ScannedChordLine line, List<num> units,
      {int fifths = 0, bool timeShown = false}) {
    final n = units.length;
    final width = line.right - line.left;
    final near = 0.03 * width;
    final opening = openingWidth(line.staffHeight, fifths, timeShown: timeShown);
    // The clef, a time signature's digits and a repeat sign just after
    // them span the staff too, and lie inside the opening.
    ({double end, List<double> inner}) usable(List<double> found) {
      final cands = [...found]..sort();
      var end = line.right;
      if (cands.isNotEmpty && (line.right - cands.last).abs() < near) end = cands.last;
      return (
        end: end,
        inner: [
          for (final x in cands)
            if (x > line.left + math.max(near, 0.9 * opening) && x < end - near) x,
        ],
      );
    }

    var (:end, :inner) = usable(line.barlineCandidates);
    if (inner.length < n - 1 && line.looseCandidates.isNotEmpty) {
      (:end, :inner) = usable(line.looseCandidates);
    }

    List<double> even() {
      final total = units.fold<num>(0, (a, b) => a + b);
      final start = line.left + opening;
      final out = [line.left];
      num t = 0;
      for (var i = 0; i < n; i++) {
        t += units[i];
        out.add(start + (end - start) * t / total);
      }
      out[n] = end;
      return out;
    }

    final need = n - 1;
    if (need < 0) return [line.left];
    if (inner.length < need || inner.length > 16) return even();
    if (need == 0) return [line.left, end];

    // Every way to keep `need` of the inner candidates, scored by how even
    // the bars' widths per 32nd are.
    List<double>? best;
    var bestScore = double.infinity;
    final pick = <double>[];
    void choose(int from) {
      if (pick.length == need) {
        final edges = [line.left, ...pick, end];
        final rates = [
          for (var i = 0; i < n; i++)
            (edges[i + 1] - edges[i] - (i == 0 ? opening : 0)) / units[i],
        ];
        if (rates.any((r) => r <= 0)) return;
        final mean = rates.reduce((a, b) => a + b) / n;
        final score = rates.fold<double>(0, (s, r) => s + (r / mean - 1) * (r / mean - 1));
        if (score < bestScore) (best, bestScore) = (edges, score);
        return;
      }
      for (var i = from; i <= inner.length - (need - pick.length); i++) {
        pick.add(inner[i]);
        choose(i + 1);
        pick.removeLast();
      }
    }

    choose(0);
    return best ?? even();
  }

  /// The chord edits (bar number, note index) → name for [piece], from
  /// [lines] (one per printed line, in order, as [systems] lists the bars
  /// of [musicXml]). Empty when the lines and the score's systems don't
  /// match one to one, rather than guess.
  static Map<(int, int), String> place(
      ParsedPiece piece, String musicXml, List<ScannedChordLine> lines) {
    final systems = ScannedChords.systems(musicXml);
    if (systems.length != lines.length) return const {};
    final byNumber = {for (final m in piece.measures) m.number: m};
    final out = <(int, int), String>{};
    for (var s = 0; s < lines.length; s++) {
      final line = lines[s];
      if (line.words.isEmpty) continue;
      final measures = [for (final b in systems[s]) byNumber[b]];
      if (measures.any((m) => m == null) || measures.isEmpty) continue;
      final units = [
        for (final m in measures)
          m!.notes.where((n) => !n.isChord).fold<double>(0, (a, n) => a + n.units),
      ];
      if (units.any((u) => u <= 0)) continue;
      final edges = bars(line, units, fifths: piece.keyFifths, timeShown: s == 0);
      final opening = openingWidth(line.staffHeight, piece.keyFifths, timeShown: s == 0);
      for (final w in line.words) {
        // Left of where the first note can be: a rehearsal letter or a
        // bar number, not a chord.
        if (w.left < line.left + 0.8 * openingWidth(line.staffHeight, piece.keyFifths)) continue;
        var bar = -1;
        for (var i = 0; i < measures.length; i++) {
          if (w.left >= edges[i] - 0.01 * (line.right - line.left) && w.left < edges[i + 1]) {
            bar = i;
            break;
          }
        }
        if (bar < 0) continue;
        final m = measures[bar]!;
        // The bar's notes sit between a little after its left edge (after
        // the clef and key, on a line's first bar) and a little before its
        // right.
        final pad = line.staffHeight / 4;
        final from = edges[bar] + pad + (bar == 0 ? opening : 0);
        final to = edges[bar + 1] - pad;
        final f = to <= from ? 0.0 : ((w.left - from) / (to - from)).clamp(0.0, 1.0);
        final index = _nearestOnset(m, f, units[bar]);
        if (index != null) out[(m.number, index)] = ChordSymbol.parse(w.text)!.label;
      }
    }
    return out;
  }

  /// The note printed nearest fraction [f] of the bar's width, with the
  /// downbeat and the half bar preferred: chords change there far more
  /// than anywhere else. Notes are taken to be spaced as engravers space
  /// them, by the square root of their length (a quarter about 1.4 times an
  /// eighth's room, not twice): on Salt Creek's bar of eighths and a quarter,
  /// the D printed over the quarter is 0.54 of the way across, not 0.5.
  static int? _nearestOnset(Measure m, double f, double units) {
    final notes = [
      for (var i = 0; i < m.notes.length; i++)
        if (!m.notes[i].isChord) (index: i, units: m.notes[i].units),
    ];
    if (notes.isEmpty) return null;
    final room = [for (final n in notes) math.sqrt(math.max(1, n.units))];
    final total = room.reduce((a, b) => a + b);
    int? best;
    var bestCost = double.infinity;
    var x = 0.0, t = 0.0;
    for (var k = 0; k < notes.length; k++) {
      final at = x / total;
      final strong = t == 0 ? 0.1 : ((2 * t - units).abs() < 0.01 ? 0.05 : 0.0);
      final cost = (f - at).abs() - strong;
      if (cost < bestCost) (best, bestCost) = (notes[k].index, cost);
      x += room[k];
      t += notes[k].units;
    }
    return best;
  }
}
