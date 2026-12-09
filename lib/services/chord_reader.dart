import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:homr_flutter/homr_flutter.dart';
import 'package:image/image.dart' as img;
import 'package:musicxml_tools/musicxml_tools.dart';

import 'title_recognizer.dart';

/// Reads the chord names printed above a scanned page's staves into its
/// score (plan.md §8, 2.5), with [TextReader] (the title's PaddleOCR
/// models) for the names and the page image for the barlines; where each
/// goes is [ScannedChords.place]. Never fails a scan: any error leaves the
/// score as it was.
///
/// Measured on a mandolin arrangement's page (the chord probe,
/// `integration_test/chord_ocr_probe_test.dart`): every chord name read at
/// confidence 1.00, about half a staff height above its staff.
class ChordReader {
  ChordReader._();

  /// How far above a staff, in staff heights, chord names are looked for.
  static const reach = 2.5;

  /// Chord names sit within this many staff heights above their staff:
  /// half a staff height on a lead sheet, under a staff height over a
  /// mandolin tab. A previous line's lyrics are further up (1.9 on a song
  /// sheet).
  static const row = 1.6;

  /// Of the lines of words in [row] over the staves, at least this share
  /// must be chord names, or the page's letters are something else: a
  /// beginner's fingerings ("D1", "AL2", "REST") and open-string names, or
  /// rehearsal letters, which read as chords one by one.
  static const chordShare = 0.5;

  /// A page with fewer chord names than this has none.
  static const minNames = 2;

  /// [musicXml] with the chords printed on [pages] (the crops recognition
  /// read) written in, over the staves homr read. Prints counts only.
  ///
  /// [onLine] sees what was read for each staff, for evaluations.
  static Future<String> read(
      List<Uint8List> pages, List<OmrStaff> staves, String musicXml,
      {@visibleForTesting
      void Function(int staff, List<OcrLine> read, ScannedChordLine line)? onLine}) async =>
      (await readAll(pages, staves, [musicXml], onLine: onLine)).single;

  /// [read] for each of [parts], the scores of one page's joined staves
  /// (StaffSplitter): the page is read once, and every part gets its
  /// chords, as they name the harmony of the whole system.
  ///
  /// A system of joined staves ([OmrStaff.staves]) is searched above each
  /// of its staves, the lower ones bounded by the staff above: a duet's
  /// chord names sit between its two staves, above the lower one. The
  /// staff whose row holds the most names is the system's line.
  static Future<List<String>> readAll(
      List<Uint8List> pages, List<OmrStaff> staves, List<String> parts,
      {@visibleForTesting
      void Function(int staff, List<OcrLine> read, ScannedChordLine line)? onLine}) async {
    if (staves.isEmpty) return parts;
    final sw = Stopwatch()..start();
    final reader = TextReader(TitleRecognizer.ocrModels);
    try {
      final images = <int, img.Image>{};
      final lines = <ScannedChordLine>[];
      var words = 0, chordLines = 0, textLines = 0;
      for (var i = 0; i < staves.length; i++) {
        final s = staves[i];
        final image = images[s.page] ??= img.grayscale(img.decodeImage(pages[s.page])!);
        final prevSystem = i > 0 && staves[i - 1].page == s.page ? staves[i - 1].box : null;
        ScannedChordLine? best;
        List<OcrLine> bestRead = const [];
        for (final (k, box) in s.staves.indexed) {
          final above = k > 0 ? s.staves[k - 1] : prevSystem;
          final band = ui.Rect.fromLTRB(
              math.max(0, box.left - 0.03),
              math.max(above?.bottom ?? 0, box.top - reach * box.height),
              math.min(1, box.right + 0.03),
              box.top + 0.1 * box.height);
          final read = <OcrLine>[];
          if (band.height > 0) {
            for (final tile in tiles(band, image.width / image.height)) {
              read.addAll(await _readStretched(reader, image, tile));
            }
          }
          final line = lineFor(box, image.width, image.height,
              barlineCandidates(image, box),
              looseBarlines: barlineCandidates(image, box, miss: 0.2),
              [for (final l in read) (text: l.text, box: l.box, confidence: l.confidence)]);
          for (final l in read) {
            if (!_inRow((text: l.text, box: l.box, confidence: l.confidence), box) || !l.text.contains(RegExp('[A-Za-z]'))) continue;
            textLines++;
            if (ScannedChords.chordWords(l.text.trim()) != null) chordLines++;
          }
          if (best == null || line.words.length > best.words.length) {
            best = line;
            bestRead = read;
          }
        }
        final line = best!;
        onLine?.call(i, bestRead, line);
        words += line.words.length;
        lines.add(line);
      }
      // One name alone is a label more often than a chord: a song
      // collection's "A" over its first version, say.
      if (words < minNames) {
        debugPrint('[chords] ${staves.length} systems, $words names read, '
            'too few to place, ${sw.elapsedMilliseconds} ms');
        return parts;
      }
      if (chordLines < chordShare * textLines) {
        debugPrint('[chords] ${staves.length} systems, $chordLines of $textLines lines over '
            'the staves are chords: not a chord sheet, ${sw.elapsedMilliseconds} ms');
        return parts;
      }
      final result = <String>[];
      for (final musicXml in parts) {
        try {
          final piece = MusicXmlParser().parse(musicXml);
          final edits = ScannedChords.place(piece, musicXml, lines);
          debugPrint('[chords] ${staves.length} systems, $words names read, '
              '${edits.length} placed, ${sw.elapsedMilliseconds} ms');
          result.add(edits.isEmpty ? musicXml : ChordXmlInjector.setChords(musicXml, edits));
        } catch (e) {
          debugPrint('[chords] placing failed: $e');
          result.add(musicXml);
        }
      }
      return result;
    } catch (e) {
      debugPrint('[chords] reading failed: $e');
      return parts;
    } finally {
      await reader.dispose();
    }
  }

  /// The text in [region] of [page] (grayscale), read from a copy with
  /// its contrast stretched, paper to white and ink to black: a photo's
  /// thin grey chord letters are otherwise lost to the detector (Salt
  /// Creek). Boxes come back normalised to the whole page.
  static Future<List<OcrLine>> _readStretched(
      TextReader reader, img.Image page, ui.Rect region) async {
    final x = (region.left * page.width).round(), y = (region.top * page.height).round();
    final w = (region.width * page.width).round(), h = (region.height * page.height).round();
    if (w < 8 || h < 8) return const [];
    final crop = stretch(img.copyCrop(page, x: x, y: y, width: w, height: h));
    final lines = await reader.readText(Uint8List.fromList(img.encodePng(crop)));
    return [
      for (final l in lines)
        OcrLine(
          l.text,
          l.confidence,
          ui.Rect.fromLTRB((x + l.box.left * w) / page.width, (y + l.box.top * h) / page.height,
              (x + l.box.right * w) / page.width, (y + l.box.bottom * h) / page.height),
        ),
    ];
  }

  /// [image] (grayscale) with its levels stretched so the darkest 2% are
  /// black and the paper (the 60th percentile up) white.
  @visibleForTesting
  static img.Image stretch(img.Image image) {
    final levels = <num>[
      for (var yy = 0; yy < image.height; yy += 2)
        for (var xx = 0; xx < image.width; xx += 2) image.getPixel(xx, yy).r,
    ]..sort();
    final lo = levels[(levels.length * 0.02).floor()].toDouble();
    final hi = levels[(levels.length * 0.6).floor()].toDouble();
    if (hi - lo < 16) return image;
    final out = img.Image.from(image);
    for (final p in out) {
      final v = ((p.r - lo) / (hi - lo) * 255).clamp(0, 255).round();
      p
        ..r = v
        ..g = v
        ..b = v;
    }
    return out;
  }

  /// Whether [l] was read with confidence, in the chord row over [staff].
  static bool _inRow(({String text, ui.Rect box, double confidence}) l, ui.Rect staff) =>
      l.confidence >= 0.7 &&
      l.box.bottom <= staff.top + 0.15 * staff.height &&
      staff.top - l.box.bottom <= row * staff.height;

  /// [band] in overlapping pieces no wider than [aspect] × their height
  /// ([pageAspect] is the page's width over its height). The detector
  /// shrinks what it reads to 960 px, so a whole page-wide band leaves a
  /// photo's thin chord letters too small to find: on a Salt Creek page it
  /// found 4 names of 15.
  @visibleForTesting
  static List<ui.Rect> tiles(ui.Rect band, double pageAspect, {double aspect = 3.5}) {
    final ratio = band.width * pageAspect / band.height;
    final n = math.max(1, (ratio / aspect).ceil());
    if (n == 1) return [band];
    final step = band.width / n, overlap = 0.15 * step;
    return [
      for (var i = 0; i < n; i++)
        ui.Rect.fromLTRB(math.max(band.left, band.left + i * step - overlap), band.top,
            math.min(band.right, band.left + (i + 1) * step + overlap), band.bottom),
    ];
  }

  /// The [ScannedChordLine] of a staff at [box] (normalised to a page of
  /// [width] × [height] px), from the text [read] above it: the lines that
  /// are chord names only, read with confidence, and ending above the
  /// staff, each word placed by its share of the line's characters.
  @visibleForTesting
  static ScannedChordLine lineFor(ui.Rect box, int width, int height,
      List<double> barlines, List<({String text, ui.Rect box, double confidence})> read,
      {List<double> looseBarlines = const []}) {
    final words = <ScannedChordWord>[];
    for (final l in read) {
      if (!_inRow(l, box)) continue;
      final text = l.text.trim();
      final names = ScannedChords.chordWords(text);
      if (names == null) continue;
      var from = 0;
      for (final n in names) {
        final at = text.indexOf(n, from);
        from = at + n.length;
        final left = l.box.left + l.box.width * (at / math.max(1, text.length));
        // Tiles overlap, so a name can be read twice, or cut short at a
        // tile's edge once: keep the longest reading at a place.
        final same = words.indexWhere((w) => (w.left - left).abs() < 0.5 * box.height * height / width);
        if (same < 0) {
          words.add(ScannedChordWord(n, left));
        } else if (n.length > words[same].text.length) {
          words[same] = ScannedChordWord(n, left);
        }
      }
    }
    words.sort((a, b) => a.left.compareTo(b.left));
    return ScannedChordLine(
      left: box.left,
      right: box.right,
      staffHeight: box.height * height / width,
      barlineCandidates: barlines,
      looseCandidates: looseBarlines,
      words: words,
    );
  }

  /// The columns of [page] (grayscale) dark from the top of the staff at
  /// [box] to its bottom, normalised to the page's width: barlines, the
  /// system's edges, and any stem as long as the staff. A repeat sign's
  /// thick and thin lines come out as one. A column may lean a pixel or so
  /// either way, for a photographed page that isn't quite square. [miss]
  /// is the share of the staff's height a column may be light for: a
  /// curved photo's barlines leave its straight box at one end.
  @visibleForTesting
  static List<double> barlineCandidates(img.Image page, ui.Rect box, {double miss = 0.08}) {
    final w = page.width, h = page.height;
    final top = (box.top * h).round(), bottom = (box.bottom * h).round();
    final staffPx = bottom - top;
    if (staffPx < 8) return const [];
    final y0 = top + (0.08 * staffPx).round(), y1 = bottom - (0.08 * staffPx).round();
    final x0 = math.max(0, ((box.left - 0.01) * w).round());
    final x1 = math.min(w - 1, ((box.right + 0.01) * w).round());

    // Stretched as for reading, so a photo's faint grey barlines are ink
    // too: paper white, ink black, and dark is anything under the middle.
    final area = stretch(img.copyCrop(page,
        x: x0, y: top, width: x1 - x0 + 1, height: bottom - top + 1));
    const ink = 128;
    final lean = math.max(1, (0.015 * staffPx).round());

    final dark = <int>[];
    for (var x = x0; x <= x1; x++) {
      var missed = 0;
      final allowed = miss * (y1 - y0);
      for (var y = y0; y <= y1 && missed <= allowed; y++) {
        var hit = false;
        for (var dx = -lean; dx <= lean && !hit; dx++) {
          final xx = (x + dx).clamp(x0, x1);
          if (area.getPixel(xx - x0, y - top).r < ink) hit = true;
        }
        if (!hit) missed++;
      }
      if (missed <= allowed) dark.add(x);
    }

    // Runs of dark columns within a third of a staff height are one line.
    final out = <double>[];
    final gap = math.max(2, (0.35 * staffPx).round());
    var start = -1, last = -1;
    void flush() {
      if (start >= 0) out.add((start + last) / 2 / w);
    }

    for (final x in dark) {
      if (start < 0 || x - last > gap) {
        flush();
        start = x;
      }
      last = x;
    }
    flush();
    return out;
  }
}
