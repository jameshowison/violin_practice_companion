import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:homr_flutter/homr_flutter.dart';
import 'package:musicxml_tools/musicxml_tools.dart';

import 'title_recognizer.dart';

/// A line of text read off a page: its text and where it is, normalised to
/// the page (0–1, top-left origin).
class PageText {
  final String text;
  final ui.Rect box;
  const PageText(this.text, this.box);
}

/// Which text under a scanned page's staves is lyrics, and which verse
/// (plan.md §8, Phase 4.3). Pure, so it is tested without the OCR models.
///
/// A line is lyrics when a staff is the first thing above it, within
/// [reach] staff heights (as in the scan spike); lines stacked under one
/// staff are verses 1, 2, …, top down. A line a staff runs through is
/// noteheads misread, and is dropped, as are lines of chord names or
/// directions only. Plain stanzas printed after the music lie beyond
/// [reach] of the last staff and are left out.
class LyricScanLayout {
  /// How far below a staff, in staff heights, a lyric line may start.
  static const reach = 3.0;

  /// The region to read under [staff], down to [next] (the staff below on
  /// the same page, if any).
  static ui.Rect band(ui.Rect staff, ui.Rect? next) {
    final h = staff.height;
    final bottom =
        math.min(next?.top ?? 1.0, staff.bottom + (reach + 1.5) * h);
    return ui.Rect.fromLTRB(math.max(0, staff.left - 0.03), staff.bottom,
        math.min(1, staff.right + 0.03), math.min(1, bottom));
  }

  /// The rows of lyrics in [lines] under [staff], top down, each cleaned
  /// ([LyricOcrCleanup.clean]): one per verse.
  ///
  /// Measured on the lyrics corpus (word-free, `lyric_scan_eval_test.dart`):
  /// OCR reads one printed line as several pieces at slightly different
  /// heights, so rows are pieces that overlap vertically; glyphs hanging
  /// just under the staff (stems, ledger-line notes) start within
  /// [minDrop] staff heights of it; and verses are stacked close, so a row
  /// further than its own height below the last verse is something else
  /// (chord names over the next staff, a stanza printed after the music).
  static List<String> rows(ui.Rect staff, ui.Rect? next, List<PageText> lines) {
    final h = staff.height;
    final kept = [
      for (final l in lines)
        if (l.box.top >= staff.bottom + minDrop * h &&
            l.box.top - staff.bottom < reach * h &&
            (next == null || l.box.bottom <= next.top + 0.15 * h) &&
            !LyricOcrCleanup.isOnlyDirections(LyricOcrCleanup.clean(l.text)))
          l,
    ]..sort((a, b) => a.box.top.compareTo(b.box.top));
    final groups = <({double top, double bottom, List<PageText> lines})>[];
    for (final l in kept) {
      final g = groups.isEmpty ? null : groups.last;
      final overlap = g == null
          ? 0.0
          : math.min(g.bottom, l.box.bottom) - math.max(g.top, l.box.top);
      if (g != null &&
          overlap > 0.5 * math.min(l.box.height, g.bottom - g.top)) {
        g.lines.add(l);
        groups.last = (
          top: g.top,
          bottom: math.max(g.bottom, l.box.bottom),
          lines: g.lines,
        );
      } else {
        groups.add((top: l.box.top, bottom: l.box.bottom, lines: [l]));
      }
    }
    final out = <String>[];
    double? lastBottom, lastHeight;
    for (final g in groups) {
      final height = g.bottom - g.top;
      if (lastBottom != null &&
          g.top - lastBottom > math.max(height, lastHeight!)) {
        break;
      }
      final r = _row(g.lines);
      if (r.isEmpty || LyricOcrCleanup.isOnlyDirections(r)) continue;
      out.add(r);
      lastBottom = g.bottom;
      lastHeight = height;
    }
    return out;
  }

  /// Below a staff, the band where stems and low notes hang, in staff
  /// heights: text that starts there is the music's, not words.
  static const minDrop = 0.15;

  static String _row(List<PageText> g) {
    final byX = [...g]..sort((a, b) => a.box.left.compareTo(b.box.left));
    return LyricOcrCleanup.clean(byX.map((l) => l.text).join(' '));
  }

  /// The verses in [rowsPerSystem] ([rows] of each printed system, in
  /// order), each as one line per system, a system with no row for it an
  /// empty line. Empty when the page doesn't look sung: fewer than half
  /// its systems have a row of words ([LyricOcrCleanup.looksSung]), so an
  /// instrumental page's stray text opens no editor.
  static List<String> verses(List<List<String>> rowsPerSystem) {
    final sung =
        rowsPerSystem.where((r) => r.any(LyricOcrCleanup.looksSung)).length;
    if (sung == 0 || sung * 2 < rowsPerSystem.length) return const [];
    final count = rowsPerSystem.map((r) => r.length).reduce(math.max);
    return [
      for (var v = 0; v < count; v++)
        [for (final r in rowsPerSystem) v < r.length ? r[v] : ''].join('\n'),
    ];
  }
}

/// Reads the lyrics under the staves homr read ([OmrStaff]), band by band,
/// with [TextReader] (the title's PaddleOCR models). Never fails a scan:
/// any error gives no lyrics.
class LyricReader {
  /// The verses on [pages] (the crops recognition read, in page order),
  /// as [LyricScanLayout.verses] gives them. Prints counts and timings
  /// only, never the words.
  ///
  /// [onBand] sees every line read under each staff, before any is
  /// dropped, for evaluations.
  static Future<List<String>> read(List<Uint8List> pages, List<OmrStaff> staves,
      {@visibleForTesting
      void Function(int system, List<PageText> lines)? onBand}) async {
    if (staves.isEmpty) return const [];
    final sw = Stopwatch()..start();
    final reader = TextReader(TitleRecognizer.ocrModels);
    try {
      final rows = <List<String>>[];
      for (var i = 0; i < staves.length; i++) {
        final s = staves[i];
        final next = i + 1 < staves.length && staves[i + 1].page == s.page
            ? staves[i + 1].box
            : null;
        final lines = await reader.readText(pages[s.page],
            region: LyricScanLayout.band(s.box, next));
        final texts = [for (final l in lines) PageText(l.text, l.box)];
        onBand?.call(i, texts);
        rows.add(LyricScanLayout.rows(s.box, next, texts));
      }
      final verses = LyricScanLayout.verses(rows);
      debugPrint('[lyrics] ${staves.length} systems, rows per system '
          '${rows.map((r) => r.length).toList()}, ${verses.length} verses, '
          '${sw.elapsedMilliseconds} ms');
      return verses;
    } catch (e) {
      debugPrint('[lyrics] reading failed: $e');
      return const [];
    } finally {
      await reader.dispose();
    }
  }
}
