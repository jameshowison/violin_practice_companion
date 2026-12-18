import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' show Rect, Size, Offset;

import 'package:flutter/foundation.dart';
import 'package:verovio_flutter/verovio_flutter.dart';

import 'engrave_disk_cache.dart';
import 'staff_zoom.dart'
    show
        lineContentOf,
        measuresPerLineOf,
        staffHeightUnits,
        staffScaleProbe,
        systemLinesOf,
        verovioPageHeightMax,
        verovioPageMarginTopDefault,
        verovioSideMargin;

/// The typefaces a score is engraved in: a Verovio music font for the
/// glyphs, and a font family for Verovio's text (lyrics, tempo, fingerings).
///
/// The music font only has to be one Verovio bundles: its glyphs come back as
/// paths in the SVG, so the renderer needs nothing. The text font is the
/// app's to supply — a Flutter font family, written into the SVG in place of
/// Times ([VerovioEngraver.resolveTextFont]). Verovio still spaces text with
/// Times metrics, so pick one about Times' width or lyrics run together.
@immutable
class ScoreFonts {
  const ScoreFonts({this.music = 'Leipzig', this.text, this.rough = false});

  /// A music font Verovio bundles (Leipzig, Bravura, Gootville, Leland,
  /// Petaluma).
  final String music;

  /// A font family the app bundles, or null for Times.
  final String? text;

  /// Lines drawn as if by hand ([VerovioEngraver.roughenLines]): staff and
  /// ledger lines thicker and slightly wavy, stems and barlines heavier.
  final bool rough;

  /// Verovio's own: Leipzig, with Times for text.
  static const standard = ScoreFonts();

  /// Petaluma, Verovio's handwritten music font, with rough lines and
  /// Comic Neue for words (both SIL OFL; Comic Neue is bundled by the app).
  static const handwritten =
      ScoreFonts(music: 'Petaluma', text: 'Comic Neue', rough: true);

  /// Whether Verovio must treat [music] as a handwritten font
  /// (`handwrittenFont`). Petaluma's time-signature digits are about twice
  /// Leipzig's height (its "4" is 981 units to Leipzig's 501), so placed the
  /// usual way, two spaces apart, a 4/4 or 3/4 overlaps into one glyph; as a
  /// handwritten font each digit sits on the top or bottom line instead.
  bool get handwrittenMusic => music == 'Petaluma';

  /// The cache key's term: empty for [standard], so its entries outlive this.
  /// `2`: since [handwrittenMusic], so engraves with overlapped digits miss.
  String get keyTerm =>
      this == standard ? '' : 'f2$music:${text ?? ''}${rough ? ':r' : ''}|';

  @override
  bool operator ==(Object other) =>
      other is ScoreFonts &&
      other.music == music &&
      other.text == text &&
      other.rough == rough;

  @override
  int get hashCode => Object.hash(music, text, rough);

  @override
  String toString() =>
      'ScoreFonts($music, ${text ?? 'Times'}${rough ? ', rough' : ''})';
}

/// Native staff engraving via the Verovio toolkit (FFI worker isolate).
///
/// Verovio does layout/coordinates; a Flutter renderer (jovial_svg) draws the
/// returned SVG and native overlays draw selection/highlight/cursor on top.
/// The migration plan itself is gone; the surviving record of what the spike
/// established is `docs/explore.md` §10.
///
/// Phase 0 proved jovial_svg renders Verovio's SVG faithfully and that
/// `hitMap` bboxes are in the OUTER page viewBox space (shared with the render),
/// so no hand-written Canvas painter is needed.
///
/// One long-lived [VerovioAsyncService] is shared (the toolkit is single-score
/// and not thread-safe; the worker isolate serializes calls). [engrave] is
/// additionally serialized so two concurrent callers can't interleave a
/// `loadData`/`renderPageWithHitMap` pair against different scores.
class VerovioEngraver {
  VerovioEngraver._();
  static final VerovioEngraver instance = VerovioEngraver._();

  /// Verbose correlation/diagnostics logging (debug only).
  static bool debugLogging = false;

  /// Per-stage timing lines (`[timing] …`) for the piece-open path. Debug only.
  static bool timingLogging = false;

  /// Engraves actually run (cache misses) — read by the `[open]` timing line.
  static int engraveCount = 0;

  /// Started by the piece list on tap, so `[open]` can report tap → first paint.
  static final openClock = Stopwatch();

  VerovioAsyncService? _svc;
  Future<VerovioAsyncService>? _spawning;

  /// The interactive default (`note`, `rest`, `measure`) plus the meter
  /// signature, which is an ANCHOR rather than a hit target: the count-in
  /// display is specified as sitting just above the time signature, and only the
  /// hit map knows where the engraver put it. Cheap — one more element per meter
  /// change, and the parse is already walking the whole page.
  ///
  /// Plus `fing` and `harm` — Verovio's own engraved fingerings and chord
  /// symbols. Those are captured for their ANCHOR only; see [AnnotationAnchor]
  /// for why their reported extent is useless and why that doesn't matter.
  ///
  /// Plus `keyAccid` — each sharp/flat of a key signature, so the vocabulary can
  /// name them in place (see [EngravedScore.keyAccids]).
  static const _hitMapConfig = ParseConfig(
    captureClasses: {
      'note',
      'rest',
      'measure',
      'meterSig',
      'fing',
      'harm',
      'keyAccid',
      'ending',
    },
  );

  // Small LRU-ish cache keyed by (xmlHash, widthBucket, scale). Reflow on
  // rotation/resize and the live measure editor re-engrave hit the cache when
  // the inputs are unchanged. Sized to hold a handful of zoom levels alongside
  // the width buckets and the tab/non-tab variants.
  final _cache = <String, EngravedScore>{};
  // One piece open fills 3–5 entries (probe, real, frozen, preamble…) of a few
  // hundred KB each, so this keeps roughly the last dozen pieces instant.
  static const _maxCache = 48;

  // Serializes full engrave round-trips (the worker serializes individual
  // calls, but a score swap spans several calls that must stay atomic).
  Future<void> _tail = Future<void>.value();

  Future<VerovioAsyncService> _ensureService() {
    final svc = _svc;
    if (svc != null) return Future.value(svc);
    return _spawning ??= () async {
      final resourcePath =
          await VerovioResourceManager.ensureVerovioAssetsReady();
      final svc = await VerovioAsyncService.spawn(resourcePath: resourcePath);
      _svc = svc;
      _spawning = null;
      return svc;
    }();
  }

  /// Starts the worker isolate ahead of the first engrave, so the first piece
  /// opened doesn't wait on it. Idempotent; a failure resurfaces on the real
  /// engrave, which awaits the same future.
  void warmUp() => _ensureService().ignore();

  /// Width bucket so sub-pixel resize jitter doesn't re-engrave. ~48px steps.
  static int _bucketOf(double widthPx) => (widthPx / 48).round();

  static String _keyFor(
    String xml,
    double widthPx,
    double scale,
    String variant,
  ) =>
      '${xml.hashCode}|${_bucketOf(widthPx)}|${scale.toStringAsFixed(1)}|$variant';

  /// Engrave [musicXml] targeting [widthPx] logical pixels of render width.
  ///
  /// Returns an [EngravedScore]: the jovial-ready SVG, the page viewBox, and
  /// index-based geometric anchors for measures and notes. The score is
  /// domain-free — callers map a measure's document [index] to their model
  /// measure number.
  ///
  /// Tab-view options (see the tab-view plan / [TabScoreGenerator]):
  /// - [tabFingerLabels]: when non-null, each rendered tab fret `<text>` (in
  ///   document order) is replaced with the corresponding label — the violin
  ///   fingering. Null leaves Verovio's native fret numbers (fret mode).
  /// - [tabMode]: the score has a second (tab) staff; exclude its notes/rests
  ///   from the note anchors so the highlight/cursor stay on the melody staff.
  /// - [stripRepeatClefs]: keep the single-staff practice view's "clef on the
  ///   first system only" trim (the key signature repeats). Set false for the tab view so the small
  ///   "T-A-B" clef repeats per system (standard tab engraving).
  ///
  /// Zoom options (see `staff_zoom.dart`):
  /// - [scale]: Verovio's percentage scale. Because [widthPx] pins the page
  ///   width, this simultaneously sets glyph size and how many measures fit per
  ///   system. [staffScaleProbe] is the un-zoomed baseline.
  /// - [mnumInterval]: Verovio's bar-number interval. 0 (the default) does NOT
  ///   draw none: it numbers the first bar of each system (measured headlessly:
  ///   Old Joe Clark, 7 systems, 7 `mNum` groups). No view wants them, since an
  ///   engraved bar number sits in the same strip of whitespace the annotation
  ///   lanes are drawn in, so [stripMeasureNumbers] cuts them from the SVG
  ///   whatever this is. The reader's position cues are the section minimap and
  ///   the A/B part markers, neither of which collides with anything. Kept as a
  ///   parameter because it is a legitimate Verovio option, not because
  ///   anything passes it.
  /// - [spacingSystem]: vertical gap between systems in MEI units, passed to
  ///   Verovio verbatim: the "Staff spacing" preference
  ///   (`verovioSpacingSystemFor`) plus the annotation-room reserve
  ///   (`annotationReserveFor`), clamped to 48 — composed by the caller
  ///   (`staff_view_verovio.dart`).
  /// - [pageMarginTop]: the page's top margin in MEI units — the room system 0's
  ///   annotation rows are drawn in, there being no system above it to borrow
  ///   from. Callers pass [verovioPageMarginTopDefault] plus the reserve's
  ///   `pageMarginTopUnits`, clamped to 500 (`verovioPageMarginTopMax`).
  /// - [breaks]: Verovio's line-breaking mode. `'auto'` (the default) lets
  ///   Verovio choose its own break points, which is what every zoom level
  ///   solves a `scale` to approximately steer (see `staff_zoom.dart`).
  ///   `'encoded'` instead honors explicit `<print new-system="yes"/>` markers
  ///   already present in [musicXml] (see `insertSystemBreaks`) — the
  ///   mechanism behind a guaranteed-exact "lock to N measures per line".
  /// - [minLastJustification]: Verovio's threshold (fraction of the page) at
  ///   or above which the LAST system is stretched to the full width; null
  ///   keeps Verovio's 0.8. 0 always justifies it, 1 never does. The section
  ///   layout sets it so the last line matches the others' note density (see
  ///   `justifyLastSectionLine`).
  /// - [spacingLinear]: Verovio's linear note spacing, how much room each note
  ///   gets in proportion to its length; null keeps Verovio's 0.25. Lower packs
  ///   the notes closer, so a bar is narrower and the same line engraves at a
  ///   bigger scale (`spacingLinearForSize`). Keyed only when set, so engraves
  ///   at the default keep hitting the entries they always had.
  /// - [fonts]: the music and text fonts ([ScoreFonts]). Keyed only when not
  ///   [ScoreFonts.standard], for the same reason.
  /// - [useCache]: false engraves without reading or filling either cache: for
  ///   throwaway scores, such as the measure editor's one-bar preview, which
  ///   changes on every edit and would otherwise push whole pieces out.
  Future<EngravedScore> engrave(
    String musicXml, {
    required double widthPx,
    double scale = staffScaleProbe,
    int mnumInterval = 0,
    int spacingSystem = 12,
    int pageMarginTop = verovioPageMarginTopDefault,
    List<String>? tabFingerLabels,
    bool tabMode = false,
    bool stripRepeatClefs = true,
    String breaks = 'auto',
    bool tight = false,
    double? minLastJustification,
    double? spacingLinear,
    ScoreFonts fonts = ScoreFonts.standard,
    bool useCache = true,
  }) {
    if (!useCache) {
      final result = _tail.then((_) => _engraveNow(
            musicXml,
            widthPx: widthPx,
            scale: scale,
            mnumInterval: mnumInterval,
            spacingSystem: spacingSystem,
            pageMarginTop: pageMarginTop,
            tabFingerLabels: tabFingerLabels,
            tabMode: tabMode,
            stripRepeatClefs: stripRepeatClefs,
            breaks: breaks,
            tight: tight,
            minLastJustification: minLastJustification,
            spacingLinear: spacingLinear,
            fonts: fonts,
          ));
      _tail = result.then((_) {}, onError: (_) {});
      return result;
    }
    // Both lane flags go in the key, not just their count: a chords-only and a
    // fingering-only score engrave identically, but the bands are read back off
    // the returned object, so they must not share an entry.
    final variant =
        '${stripRepeatClefs ? 1 : 0}${tabMode ? 1 : 0}'
        '|$mnumInterval|$spacingSystem|$pageMarginTop|$breaks'
        '|${tight ? 1 : 0}|'
        '${minLastJustification == null ? '' : 'mlj$minLastJustification|'}'
        '${spacingLinear == null ? '' : 'sl$spacingLinear|'}'
        '${fonts.keyTerm}'
        '${tabFingerLabels == null ? '-' : tabFingerLabels.join(',').hashCode}';
    final key = _keyFor(musicXml, widthPx, scale, variant);
    final cached = _cache[key];
    if (cached != null) {
      // Touch for LRU.
      _cache.remove(key);
      _cache[key] = cached;
      return Future.value(cached);
    }
    return _fromDiskOrEngrave(key, () => _engraveNow(
          musicXml,
          widthPx: widthPx,
          scale: scale,
          mnumInterval: mnumInterval,
          spacingSystem: spacingSystem,
          pageMarginTop: pageMarginTop,
          tabFingerLabels: tabFingerLabels,
          tabMode: tabMode,
          stripRepeatClefs: stripRepeatClefs,
          breaks: breaks,
          tight: tight,
          minLastJustification: minLastJustification,
          spacingLinear: spacingLinear,
          fonts: fonts,
        ), diskKey: () => _diskKeyFor(musicXml, widthPx, scale, variant));
  }

  /// A memory miss: the disk copy from an earlier launch if there is one,
  /// otherwise a real engrave (which is then kept on disk too). Same key, so a
  /// disk hit is exactly what the engrave would have produced.
  Future<EngravedScore> _fromDiskOrEngrave(
    String key,
    Future<EngravedScore> Function() engraveNow, {
    required String Function() diskKey,
  }) async {
    final dk = diskKey();
    try {
      final json = await readEngrave(dk);
      if (timingLogging) {
        debugPrint('[timing] disk ${json == null ? 'miss' : 'hit'} $dk');
      }
      if (json != null) {
        final score = EngravedScore.fromJson(
            jsonDecode(json) as Map<String, dynamic>);
        _remember(key, score);
        return score;
      }
    } catch (e) {
      if (debugLogging) debugPrint('[engraver] disk entry unreadable: $e');
    }
    // Chain onto the serialization tail.
    final result = _tail.then((_) async {
      final again = _cache[key];
      if (again != null) return again;
      final score = await engraveNow();
      _remember(key, score);
      writeEngrave(dk, jsonEncode(score.toJson())).ignore();
      return score;
    });
    // Keep the tail alive even if this engrave throws.
    _tail = result.then((_) {}, onError: (_) {});
    return result;
  }

  void _remember(String key, EngravedScore score) {
    _cache[key] = score;
    if (_cache.length > _maxCache) {
      _cache.remove(_cache.keys.first);
    }
  }

  /// Bump whenever what is derived from an engrave (the anchors, not just the
  /// SVG) changes meaning: cached engraves outlive the code that made them, so
  /// without this a fix to the anchors is invisible on every score opened
  /// before it. 2: notes under spilling ink go to the bar they start in.
  /// 3: measure rects end where the next bar on the system begins.
  /// 4: grace notes take no noteIndex.
  /// 5: volta brackets are recorded ([EngravedScore.endings]) and their ink cut.
  /// 6: each measure's staff top line ([EngravedScore.staffLines]).
  /// 7: side margins of [verovioSideMargin], down from Verovio's 50.
  /// 8: a volta bracket broken across systems is one ending per system
  /// ([VerovioEngraver.endingSegments]), not one box over both.
  /// 9: ...including a continuation drawn with no hook at either end.
  static const _diskFormat = 9;

  /// [_keyFor], made stable across launches (`String.hashCode` is not
  /// guaranteed to be) and safe as a file name.
  static String _diskKeyFor(
    String xml,
    double widthPx,
    double scale,
    String variant,
  ) =>
      _stableHash('$_diskFormat|${_stableHash(xml)}|${_bucketOf(widthPx)}|'
          '${scale.toStringAsFixed(1)}|$variant');

  /// Two independent 32-bit hashes (FNV-1a and djb2) plus the length, as hex.
  /// 32-bit so the constants also compile for the web, where this is unused.
  static String _stableHash(String s) {
    var a = 0x811c9dc5, b = 5381;
    for (final c in s.codeUnits) {
      a = ((a ^ c) * 0x01000193) & 0xffffffff;
      b = ((b * 33) + c) & 0xffffffff;
    }
    return '${a.toRadixString(16)}${b.toRadixString(16)}${s.length.toRadixString(16)}';
  }

  Future<EngravedScore> _engraveNow(
    String musicXml, {
    required double widthPx,
    required double scale,
    required int mnumInterval,
    required int spacingSystem,
    required int pageMarginTop,
    List<String>? tabFingerLabels,
    bool tabMode = false,
    bool stripRepeatClefs = true,
    String breaks = 'auto',
    bool tight = false,
    double? minLastJustification,
    double? spacingLinear,
    ScoreFonts fonts = ScoreFonts.standard,
  }) async {
    final spawnSw = Stopwatch()..start();
    final svc = await _ensureService();
    final spawnMs = spawnSw.elapsedMilliseconds;
    engraveCount++;
    final sw = Stopwatch()..start();

    // pageWidth is in MEI units; rendered viewBox px ≈ pageWidth * scale / 100.
    final pageWidthUnits = (widthPx * 100 / scale).round();
    final options = <String, Object>{
      'scale': scale.round(),
      'pageWidth': pageWidthUnits,
      // Force everything onto a single page: without an explicit pageHeight
      // Verovio uses its ~A4 default, so once stacked systems exceed it the
      // overflow spills to page 2+ — which we never render (we only ask for
      // page 1). That's invisible in landscape (wide → few systems → fits) but
      // clips the bottom of the score in portrait (narrow → many systems), and
      // zooming in makes it far easier to hit. A generous page guarantees one
      // page; adjustPageHeight then crops the slack. It has to be Verovio's
      // maximum and no more — see `verovioPageHeightMax`.
      'pageHeight': verovioPageHeightMax,
      'adjustPageHeight': true,
      'breaks': breaks,
      'footer': 'none',
      'header': 'none',
      'mnumInterval': mnumInterval,
      // Vertical gap between systems — the "Staff spacing" preference plus the
      // caller's annotation-room reserve. One unit is half a staff space; see
      // `spacesPerSpacingSystemUnit`.
      'spacingSystem': spacingSystem,
      // System 0's annotation rows sit in the page's top margin, which has no
      // gap above it to borrow from, so the reserve has to be asked for here
      // separately — and at 1/18 of a space per unit, in very different money.
      'pageMarginTop': pageMarginTop,
      'svgViewBox': true, // root viewBox so the renderer can scale
      // Verovio's OWN geometry, for the one measurement we cannot compute:
      // where a system's ink really ends. See [systemInkBoxes]. The groups are
      // cut back out before the SVG is rendered ([stripBoundingBoxes]), so this
      // costs a bigger string through the worker and nothing else — it does not
      // move the layout (verified: identical viewBox and system count with it
      // on and off).
      'svgBoundingBoxes': true,
      // Every option an engrave may vary is sent on EVERY engrave, with
      // Verovio's own default when the caller has no value. The toolkit is
      // shared and never reset, and its options are cumulative: an option left
      // out keeps whatever the previous engrave set. Leaving these out when
      // "default" meant a Flowing engrave inherited the section layout's last-
      // line justification, an engrave at the default note spacing inherited
      // Fit's squeeze (Lightly Row's natural width measured the same at 0.25
      // as at 0.2), and every engrave after the title bar's preamble inherited
      // its zero side margins. Defaults read from Verovio 6.2's getOptions.
      'minLastJustification': minLastJustification ?? 0.8,
      'spacingLinear': spacingLinear ?? 0.25,
      // For an engrave that is nothing but its glyphs (the title bar's
      // clef/key/time): no side margins, and a measure only as wide as what's
      // in it. Measured headlessly, with the barline the preview also drops,
      // this takes the preview from 415 to 187 units wide.
      // Otherwise [verovioSideMargin], not Verovio's default of 50.
      'pageMarginLeft': tight ? 0 : verovioSideMargin,
      'pageMarginRight': tight ? 0 : verovioSideMargin,
      'measureMinWidth': tight ? 1 : 15,
      // Sent every time, like the rest: options are cumulative.
      'font': fonts.music,
      'handwrittenFont': [if (fonts.handwrittenMusic) fonts.music],
    };
    await svc.setOptionsJson(jsonEncode(options));
    final tOpts = sw.elapsedMilliseconds;
    await svc.loadData(stripPartLabels(musicXml));
    final tLoad = sw.elapsedMilliseconds;

    final res = await svc.renderPageWithHitMap(1, config: _hitMapConfig);
    final tRender = sw.elapsedMilliseconds;
    // Only page 1 is drawn, so a second page is music the reader never sees.
    // That takes more systems than `verovioPageHeightMax` holds (a very long
    // piece, zoomed far in), and there is no larger page to ask for, so at
    // least say so rather than clip in silence.
    final pages = await svc.pageCount;
    if (pages > 1) {
      debugPrint('[engrave] page overflow: $pages pages, only page 1 drawn '
          '(scale=$scale width=${widthPx.round()})');
    }
    var hitMap = res.hitMap;
    // Verovio draws a note's lyric INSIDE the note's group, so with lyrics the
    // hit map's note (and measure) boxes take in the syllable and, for a held
    // one, its extender line. Everything positioned off those boxes then
    // drifts: fingering chips sit over the word rather than the notehead, and
    // a note whose extender runs on over a tie is counted into the next bar
    // (Gundagai's "gai", held through `G2-|G8-|G4`, took the chips after it
    // along). So the hit map is read from a copy without lyrics, and every
    // box is the one it would be with no words at all. Their vertical room is
    // accounted for separately — see [systemInkBoxes].
    //
    // Under page 0, which is never rendered: the plugin caches a parsed page
    // WITH the svg it was given, and a cached page 1 would hand the lyric-free
    // copy back as the score to draw.
    if (res.svg.contains('class="verse"')) {
      hitMap = await svc.parseHitMap(withoutLyrics(res.svg),
          pageIndex: 0, config: _hitMapConfig);
    }

    // Optional timemap → qstamp per sounding note (cursor fallback).
    final qstampById = <String, double>{};
    try {
      final tm = jsonDecode(await svc.renderToTimemap()) as List;
      for (final entry in tm) {
        if (entry is! Map) continue;
        final q = (entry['qstamp'] as num?)?.toDouble();
        final on = entry['on'];
        if (q == null || on is! List) continue;
        for (final id in on) {
          if (id is String) qstampById[id] = q;
        }
      }
    } catch (e) {
      if (debugLogging) debugPrint('[engraver] timemap skipped: $e');
    }

    // Grace notes are `<g class="note">` like any other in the SVG, but the
    // parser skips them, so they must not take a positional noteIndex. Only
    // the toolkit can say which they are: the native build ignores
    // `svgAdditionalAttribute` (no `data-grace` in its SVG, though the wasm
    // build writes one; both checked 2026-11-17 on the Gossec Gavotte, native
    // on dev-iphone). One call per note, so only for a score that has any.
    final graceIds = <String>{};
    if (musicXml.contains('<grace')) {
      for (final h in hitMap.byType) {
        if (h.type != 'note' || h.id.startsWith(_bboxIdPrefix)) continue;
        try {
          if (isGraceAttr(await svc.getElementAttr(h.id))) graceIds.add(h.id);
        } catch (_) {}
      }
    }

    final vrvMs = sw.elapsedMilliseconds;
    if (timingLogging) {
      debugPrint('[timing]   opts=${tOpts}ms load=${tLoad - tOpts}ms '
          'render+hit=${tRender - tLoad}ms rest=${vrvMs - tRender}ms');
    }
    final buildSw = Stopwatch()..start();
    final score = _buildScore(
      svg: res.svg,
      hitMap: hitMap,
      qstampById: qstampById,
      graceIds: graceIds,
      pageWidthUnits: pageWidthUnits,
      renderMs: sw.elapsedMilliseconds,
      tabFingerLabels: tabFingerLabels,
      tabMode: tabMode,
      stripRepeatClefs: stripRepeatClefs,
      textFont: fonts.text,
      rough: fonts.rough,
    );
    if (timingLogging) {
      debugPrint('[timing] engrave spawn=${spawnMs}ms vrv=${vrvMs}ms '
          'build=${buildSw.elapsedMilliseconds}ms svgKB=${res.svg.length >> 10} '
          'breaks=$breaks tight=$tight');
    }
    if (debugLogging) {
      debugPrint(
        '[engraver] engraved viewBox=${score.viewBox.width.toInt()}'
        '×${score.viewBox.height.toInt()} measures=${score.measures.length} '
        'notes=${score.notes.length} scale=${scale.toStringAsFixed(1)} '
        'pageW=$pageWidthUnits lines=${score.lineCount} '
        'mpl=${measuresPerLineOf(score.measureLine)} ${score.renderMs}ms',
      );
      // Where Verovio put its own annotations, per system — the register the
      // app draws on. `fing`/`harm` counts of 0 in the annotated view mean the
      // injection didn't land, which is the first thing to check if the row
      // goes missing. Offsets are in staff spaces above the system's ink top,
      // which is the scale-invariant way to read them.
      final c = score.lineContent;
      final space = score.staffSpaceViewBox;
      String reg(double? y, int l) => (y == null || space <= 0 || l >= c.length)
          ? '-'
          : ((c[l].top - y) / space).toStringAsFixed(2);
      // Per system, the two registers the app draws on and the room above them.
      // This is the line that diagnoses a bad annotation layout: `harm`/`fing`
      // absent means the injection didn't land on that system, and roomAboveFing
      // is the budget `annotationStackFor` has to divide between the chord bar
      // and the fingering row. A row that looks present at the top and bottom of
      // a page and missing in the middle is this number varying.
      //
      // With the reserve applied this should read at or just above what the
      // stack wants — 6.03 spaces for a score carrying both rows, 3.16 for one
      // carrying fingerings alone. Materially under that means the reserve did
      // not reach Verovio: check `scoreReservesAnnotationRoom` said yes for this
      // xml, that `annotationReserveFor` was given the probe's rooms and not the
      // real engrave's, and that pageMarginTop came out at or under 500, past
      // which Verovio silently ignores it. Materially OVER it means we are
      // buying whitespace, which is the bug this all exists to remove.
      for (var l = 0; l < score.lineCount; l++) {
        final h = score.harmRegister(l);
        final f = score.fingRegister(l);
        final prev = l == 0 ? 0.0 : score.lineContent[l - 1].bottom;
        debugPrint('[engraver] L$l inkTop=${c[l].top.toStringAsFixed(1)} '
            'harm=${h?.toStringAsFixed(1) ?? "-"} '
            'fing=${f?.toStringAsFixed(1) ?? "-"} '
            'prevBot=${prev.toStringAsFixed(1)} '
            'roomAboveFing=${f == null ? "-" : ((f - prev) / space).toStringAsFixed(2)}sp');
      }
      debugPrint(
        '[engraver] annot fing=${score.fingAnchors.length} '
        'harm=${score.harmAnchors.length} space=${space.toStringAsFixed(2)} '
        'fingReg0=${reg(score.fingRegister(0), 0)} '
        'harmReg0=${reg(score.harmRegister(0), 0)} '
        'top0=${c.isEmpty ? -1 : c.first.top.toStringAsFixed(1)} '
        'gap1=${c.length > 1 ? (c[1].top - c[0].bottom).toStringAsFixed(1) : '-'} '
        'sysH=${score.systemHeightViewBox.toStringAsFixed(1)}',
      );
    }
    return score;
  }

  EngravedScore _buildScore({
    required String svg,
    required PageHitMap hitMap,
    required Map<String, double> qstampById,
    required Set<String> graceIds,
    required int pageWidthUnits,
    required int renderMs,
    List<String>? tabFingerLabels,
    bool tabMode = false,
    bool stripRepeatClefs = true,
    String? textFont,
    bool rough = false,
  }) {
    // `svgBoundingBoxes` makes Verovio emit a `<g class="note bounding-box">`
    // beside every `<g class="note">`, and the hit map types an element by its
    // FIRST class token — so every captured class would be counted twice, with
    // the phantom sitting on the real one. They all carry a `bbox-` id prefix,
    // which is the only thing distinguishing them. Filtered once, here, so no
    // consumer below has to know.
    final hits = hitMap.byType
        .where((h) => !h.id.startsWith(_bboxIdPrefix))
        .toList();

    final bboxById = <String, Rect>{for (final h in hits) h.id: h.bbox};

    // Measures in document order (byType preserves DFS / document order).
    final measureHits = hits
        .where((h) => h.type == 'measure')
        .toList();
    final measures = <MeasureAnchor>[
      for (var i = 0; i < measureHits.length; i++)
        MeasureAnchor(
          index: i,
          id: measureHits[i].id,
          rect: clipToNextMeasure(
            measureHits[i].bbox,
            i + 1 < measureHits.length ? measureHits[i + 1].bbox : null,
          ),
        ),
    ];

    // Tab view: the second staff duplicates the melody. Exclude its notes/rests
    // from the anchors so positional noteIndex (and thus the highlight/cursor,
    // which map a model note → anchor) stays on the melody staff.
    final tabIds = tabMode ? _tabStaffElementIds(svg) : const <String>{};
    // Grace notes too ([graceIds]): the parser skips them, so counting them
    // here would put every later note in the bar one anchor early — the
    // highlight lands on the grace note while its main note sounds, then on
    // the main note while the next one sounds (Gossec's F#5 grace before G5).

    // Assign each note/rest to the measure whose bbox contains its center,
    // then rank within the measure by x to get our positional noteIndex
    // (which counts rests). This is robust to qstamp/tick alignment quirks.
    final noteHits = hits
        .where(
          (h) =>
              (h.type == 'note' || h.type == 'rest') &&
              !tabIds.contains(h.id) &&
              !graceIds.contains(h.id),
        )
        .toList();
    final perMeasure = <int, List<ElementHit>>{};
    for (final h in noteHits) {
      final mi = _measureIndexFor(h.bbox, measures);
      if (mi < 0) continue;
      (perMeasure[mi] ??= <ElementHit>[]).add(h);
    }
    final notes = <NoteAnchor>[];
    for (final entry in perMeasure.entries) {
      final list = entry.value
        ..sort((a, b) => a.bbox.left.compareTo(b.bbox.left));
      for (var ni = 0; ni < list.length; ni++) {
        final h = list[ni];
        final q = qstampById[h.id];
        notes.add(
          NoteAnchor(
            id: h.id,
            measureIndex: entry.key,
            noteIndex: ni,
            isRest: h.type == 'rest',
            rect: h.bbox,
            // beatPosition is in whole-note units (our HighlightEvent convention);
            // Verovio qstamp is in quarter-note units → divide by 4.
            beatPosition: q == null ? null : q / 4,
          ),
        );
      }
    }

    // Meter signatures in document order. Normally exactly one (Verovio engraves
    // it on the first system only unless the meter changes mid-piece), so the
    // count-in anchors to `meterSigs.first` and falls back to a measure's left
    // edge when the score has none.
    final meterSigs = <Rect>[
      for (final h in hits)
        if (h.type == 'meterSig') h.bbox,
    ];

    final measureRects = [for (final m in measures) m.rect];
    final keyAccidRects = [
      for (final h in hits)
        if (h.type == 'keyAccid') h.bbox,
    ];
    final (measureLine, lineBands) = systemLinesOf(measureRects);
    // Verovio's own per-system extent where the SVG carries it, the hit map's
    // measure union as the fallback. The two disagree by ~2 staff spaces and
    // Verovio is the one telling the truth — see [systemInkBoxes]. Guarded on
    // the counts matching, so a disagreement about how many systems there are
    // falls back rather than pairing a box with the wrong band.
    final inkBoxes = systemInkBoxes(svg);
    // Per-measure staff top line, kept only when it pairs one-to-one with
    // the hit map's measures — a mismatch would label the wrong bar.
    final staffLines = measureStaffLines(svg);
    final lineContent = (inkBoxes != null && inkBoxes.length == lineBands.length)
        ? inkBoxes
        : lineContentOf(measureRects, measureLine);

    // Verovio's own annotations, reduced to their anchors and assigned to a
    // system by the TILED band their baseline falls in.
    //
    // Bands rather than measure containment. Both work — an engraved annotation
    // is inside its measure's bbox, on one staff or two
    // (`verovio_annotation_anchor_test.dart` pins that) — but the bands tile the
    // page with no gaps, so every baseline lands in exactly one and there is no
    // "belongs to no measure" case to decide what to do about. Anything above the
    // first band belongs to the first system, there being nothing above it.
    int lineForY(double y) {
      for (var l = 0; l < lineBands.length; l++) {
        if (y <= lineBands[l].bottom) return l;
      }
      return lineBands.isEmpty ? 0 : lineBands.length - 1;
    }

    List<AnnotationAnchor> anchorsOf(String type) => [
      for (final h in hits)
        if (h.type == type)
          (line: lineForY(h.bbox.top), x: h.bbox.left, y: h.bbox.top),
    ];
    final fingAnchors = anchorsOf('fing');
    final harmAnchors = anchorsOf('harm');
    // Volta brackets: Verovio's box (exact — paths, not text) plus what to
    // redraw, read from the raw SVG before [stripEndings] cuts the ink.
    // A bracket broken across systems (a section split inside an ending, or
    // a long ending) is one ending group with a segment on each system; its
    // hit box covers both, and drawn as one bracket it came out a system tall
    // with a giant label. Those are taken segment by segment from the paths.
    final segments = endingSegments(svg);
    final seenEndings = <String>{};
    final endings = <EngravedEnding>[
      for (final h in hits)
        if (h.type == 'ending' && seenEndings.add(h.id))
          if ((segments[h.id]?.length ?? 0) > 1)
            for (final seg in segments[h.id]!)
              EngravedEnding(
                line: lineForY(seg.rect.bottom),
                rect: seg.rect,
                label: seg.label,
                closedRight: seg.closedRight,
                openLeft: seg.openLeft,
              )
          else
            EngravedEnding(
              line: lineForY(h.bbox.bottom),
              rect: h.bbox,
              label: endingLabelOf(svg, h.id),
              closedRight: endingClosedOf(svg, h.id),
            ),
    ];

    // The measuring boxes have served their purpose (above); out they go before
    // any other surgery, so everything downstream — and everything the renderer
    // sees — is the same SVG it was before this option was turned on.
    var processedSvg = stripBoundingBoxes(svg);
    processedSvg = stripMeasureNumbers(processedSvg);
    // After the hit map: the anchors are already recorded, and the reserved
    // space stays. See [stripAnnotationGlyphs].
    processedSvg = stripAnnotationGlyphs(processedSvg);
    processedSvg = stripEndings(processedSvg);
    if (stripRepeatClefs)
      processedSvg = clefFirstSystemOnly(processedSvg);
    if (tabFingerLabels != null) {
      processedSvg = _swapTabFingerings(processedSvg, tabFingerLabels);
    }
    processedSvg = resolveTextFont(processedSvg, textFont: textFont);
    if (rough) processedSvg = roughenLines(processedSvg);
    processedSvg = flattenForRenderer(processedSvg);

    return EngravedScore(
      viewBox: hitMap.viewBox,
      svg: processedSvg,
      bboxById: bboxById,
      measures: measures,
      notes: notes,
      meterSigs: meterSigs,
      keyAccids: keyAccidRects,
      measureLine: measureLine,
      lineBands: lineBands,
      lineContent: lineContent,
      fingAnchors: fingAnchors,
      harmAnchors: harmAnchors,
      endings: endings,
      staffLines: staffLines != null && staffLines.length == measures.length
          ? staffLines
          : const [],
      pageWidthUnits: pageWidthUnits,
      renderMs: renderMs,
    );
  }

  /// The ending group [id]'s number as engraved (`1`, `2`, `1, 2`): the text of
  /// its innermost `<tspan>`. Empty when there is none.
  @visibleForTesting
  static String endingLabelOf(String svg, String id) {
    final body = _groupBody(svg, id);
    if (body == null) return '';
    final m = RegExp(r'<tspan[^>]*>([^<]+)</tspan>').firstMatch(body);
    return m?.group(1)?.trim() ?? '';
  }

  /// Whether the ending group [id] closes with a hook on its right: Verovio
  /// draws one vertical stroke for an open (`discontinue`) bracket and two
  /// for a closed one.
  @visibleForTesting
  static bool endingClosedOf(String svg, String id) {
    final body = _groupBody(svg, id);
    if (body == null) return false;
    var verticals = 0;
    for (final m in RegExp(r'd="M(-?[\d.]+) -?[\d.]+ L(-?[\d.]+) -?[\d.]+"')
        .allMatches(body)) {
      if (m.group(1) == m.group(2)) verticals++;
    }
    return verticals >= 2;
  }

  /// Every volta bracket's segments, keyed by its ending id, in viewBox
  /// coordinates: one per system the bracket is drawn on.
  ///
  /// Verovio draws a bracket that runs over a system break as the ending
  /// group (`<g id="X" class="ending …">`) on the first system and a
  /// `<g class="ending id-X spanning">` on the next, each with its own
  /// `voltaBracket`: a horizontal stroke, a vertical hook at each closed end
  /// and the label ("2" on the first, "(2)" on the continuation). The first is
  /// open on the right, the continuation on the left.
  ///
  /// Coordinates follow [systemInkBoxes]'s chain: the paths are in the
  /// `definition-scale` viewBox under `page-margin`'s translate.
  @visibleForTesting
  static Map<String,
          List<({Rect rect, String label, bool closedRight, bool openLeft})>>
      endingSegments(String svg) {
    final out = <String,
        List<({Rect rect, String label, bool closedRight, bool openLeft})>>{};
    final root = RegExp(r'<svg[^>]*viewBox="0 0 ([\d.]+) ([\d.]+)"')
        .firstMatch(svg);
    final inner = RegExp(
      r'class="definition-scale"[^>]*viewBox="0 0 ([\d.]+) ([\d.]+)"',
    ).firstMatch(svg);
    if (root == null || inner == null) return out;
    final innerWidth = double.parse(inner.group(1)!);
    if (innerWidth <= 0) return out;
    final factor = double.parse(root.group(1)!) / innerWidth;
    final translate = RegExp(
      r'class="page-margin" transform="translate\(\s*(-?[\d.]+),\s*(-?[\d.]+)\s*\)"',
    ).firstMatch(svg);
    final dx = translate == null ? 0.0 : double.parse(translate.group(1)!);
    final dy = translate == null ? 0.0 : double.parse(translate.group(2)!);

    final opener = RegExp(
        r'<g (?:id="([^"]+)" class="ending[ "]|class="ending id-([^\s"]+)[ "])');
    final line = RegExp(
        r'd="M(-?[\d.]+) (-?[\d.]+) L(-?[\d.]+) (-?[\d.]+)"');
    final label = RegExp(r'<tspan[^>]*>([^<]+)</tspan>');
    for (final m in opener.allMatches(svg)) {
      final id = m.group(1) ?? m.group(2)!;
      if (id.startsWith(_bboxIdPrefix)) continue;
      // The group's own bracket: the first one after it, provided no other
      // ending starts first (the ending group also wraps the bars under it).
      final b = svg.indexOf('class="voltaBracket"', m.end);
      if (b < 0) continue;
      final between = opener
          .allMatches(svg.substring(m.end, b))
          .where((o) => !(o.group(1) ?? '').startsWith(_bboxIdPrefix));
      if (between.isNotEmpty) continue;
      final bOpen = svg.lastIndexOf('<g', b);
      final bClose = _matchCloseG(svg, bOpen);
      if (bClose < 0) continue;
      final body = svg.substring(bOpen, bClose);
      double? left, right, top, bottom;
      final verticalXs = <double>[];
      for (final p in line.allMatches(body)) {
        final x1 = double.parse(p.group(1)!), y1 = double.parse(p.group(2)!);
        final x2 = double.parse(p.group(3)!), y2 = double.parse(p.group(4)!);
        if (y1 == y2) {
          left = math.min(x1, x2);
          right = math.max(x1, x2);
          top = y1;
        } else if (x1 == x2) {
          verticalXs.add(x1);
          bottom = math.max(bottom ?? y1, math.max(y1, y2));
        }
      }
      if (left == null || right == null || top == null) continue;
      // A continuation open at both ends is its stroke alone, with no hook to
      // say how low it reaches: a second ending carried onto a system it
      // runs to the end of (Billy in the Lowground on an iPhone SE). Taken as
      // the line itself; skipped, it left one segment, and the bracket fell
      // back to one box over both systems with a system-tall label.
      bottom ??= top;
      double vx(double x) => (x + dx) * factor;
      double vy(double y) => (y + dy) * factor;
      (out[id] ??= []).add((
        rect: Rect.fromLTRB(vx(left), vy(top), vx(right), vy(bottom)),
        label: label.firstMatch(body)?.group(1)?.trim() ?? '',
        closedRight: verticalXs.any((x) => (x - right!).abs() < 1),
        openLeft: !verticalXs.any((x) => (x - left!).abs() < 1),
      ));
    }
    return out;
  }

  /// The markup inside the `<g id="[id]">` group, balanced; null if absent.
  static String? _groupBody(String svg, String id) {
    final open = svg.indexOf('<g id="$id"');
    if (open < 0) return null;
    final close = _matchCloseG(svg, open);
    return close < 0 ? null : svg.substring(open, close);
  }

  /// A measure's ink box [rect], cut off where the [next] measure starts when
  /// that one is on the same system.
  ///
  /// Verovio's measure bbox is its INK, and ink spills rightward over the
  /// barline — Happy Farmer's "Allegro giocoso" carries the pickup's box over
  /// bar 1's first note. Selection shading, tap targets and the note-to-bar
  /// assignment all want the bar itself, which ends where the next one begins.
  @visibleForTesting
  static Rect clipToNextMeasure(Rect rect, Rect? next) {
    if (next == null) return rect;
    final sameSystem = next.top < rect.bottom && next.bottom > rect.top;
    if (!sameSystem || next.left <= rect.left || next.left >= rect.right) {
      return rect;
    }
    return Rect.fromLTRB(rect.left, rect.top, next.left, rect.bottom);
  }

  static int _measureIndexFor(Rect box, List<MeasureAnchor> measures) =>
      measureIndexFor(box, measures);

  /// The measure a note/rest with bounding [box] belongs to.
  ///
  /// A measure's bbox is its INK, not its barlines, and ink spills rightward
  /// out of the bar that owns it: a tempo mark, a dynamic or a slur drawn
  /// from the first bar can reach well over the next bar's first notes. Happy
  /// Farmer's "Allegro giocoso" did exactly that, claiming bar 1's opening G
  /// for the pickup — which slid every fingering, string line and highlight in
  /// bar 1 one note over. So of the measures whose ink covers the note, the
  /// owner is the one that STARTED last at or before it. A note inside no
  /// measure's box goes to the nearest by horizontal centre on its system
  /// (notes can sit a hair outside the staff bbox); -1 if none overlaps.
  @visibleForTesting
  static int measureIndexFor(Rect box, List<MeasureAnchor> measures) {
    final c = box.center;
    MeasureAnchor? owner;
    for (final m in measures) {
      // Containing the centre already puts m's left edge at or before it.
      if (m.rect.contains(c) &&
          (owner == null || m.rect.left > owner.rect.left)) {
        owner = m;
      }
    }
    if (owner != null) return owner.index;
    var best = -1;
    var bestDist = double.infinity;
    for (final m in measures) {
      // Same system (vertical overlap) and nearest in x.
      final vOverlap = box.top < m.rect.bottom && box.bottom > m.rect.top;
      if (!vOverlap) continue;
      final dx = (m.rect.center.dx - c.dx).abs();
      if (dx < bestDist) {
        bestDist = dx;
        best = m.index;
      }
    }
    return best;
  }

  /// Removes the instrument labels Verovio engraves at the left of each system
  /// (the full `<part-name>` on the first system, the `<part-abbreviation>` on
  /// later ones). For a single-instrument practice score these add no
  /// information and just eat horizontal space, so we blank them at the source
  /// rather than indenting around them. We empty the elements (and mark them
  /// `print-object="no"`) instead of deleting, so the part structure is
  /// untouched. `<instrument-name>` isn't engraved but is blanked for symmetry.
  static String stripPartLabels(String xml) {
    var out = xml;
    // `print-object="no"` is the canonical MusicXML way to suppress a label;
    // emptying the text also gives Verovio zero label width to indent for.
    for (final tag in const ['part-name', 'part-abbreviation']) {
      out = out.replaceAllMapped(
        RegExp('<$tag\\b[^>]*>.*?</$tag>', dotAll: true),
        (_) => '<$tag print-object="no"></$tag>',
      );
    }
    // `instrument-name` isn't engraved, but blank it too for symmetry.
    out = out.replaceAll(
      RegExp('<instrument-name\\b[^>]*>.*?</instrument-name>', dotAll: true),
      '<instrument-name></instrument-name>',
    );
    return out;
  }

  /// Keeps the clef only on the FIRST system, stripping the copies Verovio
  /// re-engraves at the start of every subsequent system. This is a
  /// deliberate departure from standard engraving (which repeats the clef per
  /// line) for this single-staff practice view. The notes keep their engraved
  /// x positions, so later systems carry a small leading indent where the
  /// removed glyphs were — hitMap coordinates are untouched, so overlays,
  /// the cursor, and taps stay aligned.
  ///
  /// Only the clef: the key signature and time signature are left in. The key
  /// repeats on every system, standard engraving practice, so a player can
  /// tell the key from wherever they land on the page. This is mostly a
  /// fallback for `breaks: 'auto'` (no explicit system breaks): the usual
  /// "locked measures per line" path already hides the repeated clef and
  /// time at the MusicXML source, keeping the key, see `_hidePreamble` in
  /// `system_break_injector.dart`.
  static String clefFirstSystemOnly(String svg) => _removeGroups(svg, [
    ..._repeatedGroupRanges(svg, 'clef'),
  ]);

  /// Removes Verovio's engraved bar numbers.
  ///
  /// They cannot stay: a bar number is drawn into the strip of whitespace above
  /// the staff, which is the same strip the annotation lanes are drawn in, so it
  /// lands among the fingering numbers. Nor is the `mnumInterval` option a way
  /// out — 0 does not mean "none", it means "number the first bar of each
  /// system", which just moves the collision to the left margin (where it also
  /// gets clipped by the page edge).
  ///
  /// Position is still cued, by things that cannot collide: the section minimap
  /// and the A/B part markers down the side.
  ///
  /// Both spellings are removed because the class is Verovio's MEI element name
  /// and the two releases in play disagree on it; whichever is absent costs one
  /// failed substring scan.
  static String stripMeasureNumbers(String svg) => _removeGroups(svg, [
    ..._allGroupRanges(svg, 'mNum'),
    ..._allGroupRanges(svg, 'measureNum'),
  ]);

  /// Prefix Verovio puts on the id of every box it emits for `svgBoundingBoxes`.
  static const _bboxIdPrefix = 'bbox-';

  // Attributes may follow the class: a coloured note's box carries the note's
  // `color`/`fill` too, and a box that escaped here was painted in that colour
  // over its notehead (jovial ignores the rect's `fill="transparent"`).
  static final _bboxGroupWithRect = RegExp(
    r'<g id="bbox-[^"]*" class="[^"]*bounding-box[^"]*"[^>]*>\s*<rect[^>]*/>\s*</g>',
  );
  static final _bboxGroupEmpty = RegExp(
    r'<g id="bbox-[^"]*" class="[^"]*bounding-box[^"]*"[^>/]*/>',
  );

  /// Per-system ink extent in viewBox px, read from **Verovio's own** bounding
  /// boxes instead of computed from the hit map.
  ///
  /// Why this exists. `lineContentOf` unions the hit map's `measure` boxes, and
  /// those are computed client-side by `verovio_flutter`, which gets `<text>`
  /// wrong twice (see `docs/verovio-flutter-text-bbox-bug.md`): it treats the
  /// `y` attribute as the box's TOP when `y` is the BASELINE and glyphs extend
  /// UPWARD, and it falls back to a 16-unit font size because Verovio writes
  /// `font-size="0px"` on the `<text>` and puts the real size on the child
  /// `<tspan>`. Measured against Verovio's own boxes on Old Joe Clark, that puts
  /// a measure's TOP 20.6 viewBox px — 1.5 staff spaces — too low.
  ///
  /// The union's BOTTOM is wrong too, and by more: on the 6-system iPad-portrait
  /// layout it landed at 250.6 viewBox px where the rendered ink stopped at
  /// 220.5 (confirmed off the framebuffer, and Verovio's own box says 221.2) —
  /// 2.2 staff spaces of phantom depth. Honest caveat: that one is NOT explained
  /// by the `<text>` arithmetic above. Re-engraved headlessly, the union's bottom
  /// comes out 2 to 9 px too SHALLOW, the opposite sign, so something else is in
  /// play on the many-systems layouts — most likely measure-to-system
  /// assignment, which is not proven. The measurement is what the app depends on
  /// and it is now taken from Verovio, so the remaining question is academic
  /// here; it is written down so nobody re-derives half of it.
  ///
  /// Either way the bottom is what the annotation reserve was paying for. The
  /// room above a system's fingering register is read as
  /// `register - previousSystemBottom`; the phantom depth ate into it,
  /// `annotationStackFor` shrank the rows to fit what was left, and the shortfall
  /// was bought back through `spacingSystem` — where it lands as a band of white
  /// between the systems, which is what a reader notices.
  ///
  /// Verovio emits a box per LEAF (`staff`, `note`, `stem`, `beam`, `barLine`,
  /// `text`, …) and emits the CONTAINER boxes (`system`, `measure`, `layer`)
  /// empty. So a system's extent is the union of every box inside it and no
  /// class whitelist is needed: anything carrying a rect counts, which also
  /// means a future Verovio drawing something new is included for free.
  ///
  /// Coordinates. The rects live in the `definition-scale` inner viewBox, under
  /// `page-margin`'s translate, so the chain is
  /// `(y + translateY) * rootWidth / innerWidth`. All three terms are read out
  /// of this SVG rather than assumed, because they move with the engrave.
  ///
  /// Lyrics are the exception to "anything carrying a rect": Verovio emits the
  /// `verse`/`syl` boxes, and the `text` boxes inside them, EMPTY (Verovio 6.2,
  /// checked on Gundagai: 84 of 84). Left out, a system's bottom stopped at its
  /// notes and the next system's chord bars were drawn over the words. So each
  /// syllable is added by hand, from its `<text>` baseline plus
  /// [_lyricDescent] of its font size — the extenders and hyphens drawn between
  /// syllables sit above the baseline, so the text alone bounds the line.
  ///
  /// Returns null when [svg] carries no boxes, so callers can fall back: test
  /// fixtures recorded before `svgBoundingBoxes` was turned on have none.
  static List<({double top, double bottom})>? systemInkBoxes(String svg) {
    if (!svg.contains('bounding-box')) return null;
    // The root <svg> comes first in the document, so firstMatch is the root and
    // not the definition-scale one nested inside it.
    final root = RegExp(
      r'<svg[^>]*viewBox="0 0 ([\d.]+) ([\d.]+)"',
    ).firstMatch(svg);
    final inner = RegExp(
      r'class="definition-scale"[^>]*viewBox="0 0 ([\d.]+) ([\d.]+)"',
    ).firstMatch(svg);
    if (root == null || inner == null) return null;
    final innerWidth = double.parse(inner.group(1)!);
    if (innerWidth <= 0) return null;
    final factor = double.parse(root.group(1)!) / innerWidth;
    final translate = RegExp(
      r'class="page-margin" transform="translate\(\s*(-?[\d.]+),\s*(-?[\d.]+)\s*\)"',
    ).firstMatch(svg);
    final dy = translate == null ? 0.0 : double.parse(translate.group(2)!);

    // `class="system">` with the closing bracket: `system bounding-box` and
    // `systemMilestoneEnd` must not match. Systems are siblings, so slicing
    // between consecutive starts gives each one its own block.
    const marker = 'class="system">';
    final starts = <int>[];
    for (var i = svg.indexOf(marker); i >= 0; i = svg.indexOf(marker, i + 1)) {
      starts.add(i);
    }
    if (starts.isEmpty) return null;

    final rectGeom = RegExp(
      r'<rect[^>]*\by="(-?[\d.]+)"[^>]*\bheight="([\d.]+)"',
    );
    final out = <({double top, double bottom})>[];
    for (var s = 0; s < starts.length; s++) {
      final end = s + 1 < starts.length ? starts[s + 1] : svg.length;
      double? top, bottom;
      final spanners = <({double top, double bottom})>[];
      for (final g in _bboxGroupWithRect.allMatches(svg, starts[s])) {
        if (g.start >= end) break;
        final r = rectGeom.firstMatch(g.group(0)!);
        if (r == null) continue;
        final y = double.parse(r.group(1)!);
        final h = double.parse(r.group(2)!);
        if (_spannerBox.hasMatch(g.group(0)!)) {
          spanners.add((top: y, bottom: y + h));
          continue;
        }
        if (top == null || y < top) top = y;
        if (bottom == null || y + h > bottom) bottom = y + h;
      }
      // A tie or slur that crosses a system break is drawn in two halves but
      // boxed once, in the system it starts in, at the CONTINUATION's position
      // (Verovio 6.2, Gundagai at 8 bars a line: the first half's path at
      // y 1955 on system 0, its box at y 4415 on system 1's staff). Counted,
      // it pushed a system's bottom past the next one's top, the room above
      // that system's fingerings came out negative, and the annotation reserve
      // opened every gap on the page by ~10 spaces. A real tie or slur hugs
      // its notes, so only one touching the rest of the system's ink counts.
      if (top != null && bottom != null) {
        final (noteTop, noteBottom) = (top, bottom);
        for (final b in spanners) {
          if (b.bottom < noteTop || b.top > noteBottom) continue;
          if (b.top < top!) top = b.top;
          if (b.bottom > bottom!) bottom = b.bottom;
        }
      }
      // A system with no boxes at all means the option did not take; falling
      // back wholesale beats returning one bogus band among good ones.
      if (top == null || bottom == null) return null;
      var inkBottom = bottom;
      for (final m in _sylText.allMatches(svg, starts[s])) {
        if (m.start >= end) break;
        final lyricBottom = double.parse(m.group(1)!) +
            double.parse(m.group(2)!) * _lyricDescent;
        if (lyricBottom > inkBottom) inkBottom = lyricBottom;
      }
      out.add((top: (top + dy) * factor, bottom: (inkBottom + dy) * factor));
    }
    return out;
  }

  /// Each measure's staff TOP LINE, in document order, viewBox px: its y
  /// (the line's centre) and the x span of the staff under that measure —
  /// barline to barline, or from the system's start for a system's first bar.
  ///
  /// Read from Verovio's own `<g class="staff">` paths rather than the hit
  /// map, whose `staff` box includes the notes. Verovio draws a measure's
  /// staff as five horizontal paths, top line first; the first one is taken.
  /// In the tab view a measure holds two staves and the first, the melody's,
  /// is the one wanted. Only the first staff in each measure is read.
  ///
  /// The measure-number labels on a selection hang off this: it is the only
  /// place the engraving says where the staff itself is, as opposed to the
  /// ink on and around it.
  ///
  /// Same coordinate chain as [systemInkBoxes]. Null when the SVG has no
  /// measures or its viewBoxes can't be read; a measure whose staff can't be
  /// found makes the whole result null, so it never pairs a line with the
  /// wrong measure.
  static List<({double top, double left, double right})>? measureStaffLines(
      String svg) {
    final root = RegExp(r'<svg[^>]*viewBox="0 0 ([\d.]+) ([\d.]+)"')
        .firstMatch(svg);
    final inner = RegExp(
      r'class="definition-scale"[^>]*viewBox="0 0 ([\d.]+) ([\d.]+)"',
    ).firstMatch(svg);
    if (root == null || inner == null) return null;
    final innerWidth = double.parse(inner.group(1)!);
    if (innerWidth <= 0) return null;
    final factor = double.parse(root.group(1)!) / innerWidth;
    final translate = RegExp(
      r'class="page-margin" transform="translate\(\s*(-?[\d.]+),\s*(-?[\d.]+)\s*\)"',
    ).firstMatch(svg);
    final dx = translate == null ? 0.0 : double.parse(translate.group(1)!);
    final dy = translate == null ? 0.0 : double.parse(translate.group(2)!);

    // `class="measure">` with the bracket, so `measure bounding-box` doesn't
    // count. Measures are siblings within a system, so each runs to the next.
    const marker = 'class="measure">';
    final starts = <int>[];
    for (var i = svg.indexOf(marker); i >= 0; i = svg.indexOf(marker, i + 1)) {
      starts.add(i);
    }
    if (starts.isEmpty) return null;
    final line = RegExp(
      r'<path d="M(-?[\d.]+) (-?[\d.]+) L(-?[\d.]+) (-?[\d.]+)"',
    );
    final out = <({double top, double left, double right})>[];
    for (var m = 0; m < starts.length; m++) {
      final end = m + 1 < starts.length ? starts[m + 1] : svg.length;
      final staff = svg.indexOf('class="staff">', starts[m]);
      if (staff < 0 || staff >= end) return null;
      final p = line.firstMatch(svg.substring(staff, end));
      if (p == null) return null;
      final x1 = double.parse(p.group(1)!), y1 = double.parse(p.group(2)!);
      final x2 = double.parse(p.group(3)!), y2 = double.parse(p.group(4)!);
      if (y1 != y2) return null; // not a staff line
      out.add((
        top: (y1 + dy) * factor,
        left: ((x1 < x2 ? x1 : x2) + dx) * factor,
        right: ((x1 < x2 ? x2 : x1) + dx) * factor,
      ));
    }
    return out;
  }

  /// The box of a tie or slur — see the cross-system note in [systemInkBoxes].
  /// A volta bracket broken across systems is the same story: one box, in
  /// the system it starts in, at the continuation's position on the next
  /// (Verovio 6.2, `test/fixtures/verovio_ending_split.svg`: system 0's
  /// group, system 1's y). Counted, the bar split by a section break pushed
  /// that system's bottom into the next, and the chords there overlapped it.
  static final _spannerBox =
      RegExp(r'class="(?:tie|slur|ending) bounding-box');

  /// A lyric syllable's baseline and font size: `<g class="syl">` … `<text y>`
  /// … `<tspan font-size>`, all inside the one group.
  static final _sylText = RegExp(
    r'class="syl">(?:(?!</g>\s*</g>)[\s\S])*?<text[^>]*\by="(-?[\d.]+)"[^>]*>'
    r'[\s\S]*?<tspan font-size="([\d.]+)px"',
  );

  /// How far below the baseline a lyric's ink can reach, as a fraction of its
  /// font size: Times' descender (g, p, y) is about 0.22 em, rounded up so
  /// the next system's chord bar clears it rather than touching.
  static const _lyricDescent = 0.3;

    /// [svg] with every lyric `<g class="verse">` cut out — the input for a hit
  /// map whose boxes don't include the words. Bounding-box groups go first:
  /// they nest inside the verses, and [_removeGroups] can't take overlapping
  /// ranges.
  static String withoutLyrics(String svg) {
    final bare = stripBoundingBoxes(svg);
    return _removeGroups(bare, _allGroupRanges(bare, 'verse'));
  }

    /// Names the serif Verovio laid its text out in by a family the platform
  /// actually has.
  ///
  /// Verovio spaces lyrics (and sizes all its text) with Times metrics and
  /// writes `font-family="Times, serif"` once, on its inner `<svg>`. Drawn in
  /// the wider system sans instead, neighbouring words that Verovio had spaced
  /// for Times ran together ("soundThat"). Three things stood between the name
  /// and the glyphs: [flattenForRenderer] used to drop the attribute with the
  /// inner `<svg>`; jovial_svg only ever passed it as a font FALLBACK (patched —
  /// see packages/jovial_svg/CHANGELOG.md); and on iOS neither name resolves —
  /// the family there is "Times New Roman", and Flutter has no `serif` generic
  /// on iOS. Putting the real family first fixes iOS and macOS; Android still
  /// falls through to `serif`.
  ///
  /// A [textFont] (a family the app bundles, [ScoreFonts.text]) goes in front
  /// of those, so the text is drawn in it where it has the glyph.
  static String resolveTextFont(String svg, {String? textFont}) =>
      svg.replaceAll('font-family="Times, serif"',
          'font-family="${textFont == null ? '' : '$textFont, '}Times New Roman, Times, serif"');

  /// Every straight line Verovio draws, `<path d="M x1 y1 L x2 y2"
  /// stroke-width="w"/>`: staff and ledger lines (horizontal), stems and
  /// barlines (vertical), hairpins (neither).
  static final _straightLine = RegExp(
      r'<path d="M(-?[\d.]+) (-?[\d.]+) L(-?[\d.]+) (-?[\d.]+)" '
      r'stroke-width="([\d.]+)"\s*/>');

  /// The Handwritten look's lines ([ScoreFonts.rough]): horizontal ones
  /// (staff and ledger lines) 1.8× thicker and gently wavy, vertical ones
  /// (stems, barlines) 1.7× thicker, all with round ends. The wave is a few
  /// percent of a staff space, so everything placed off Verovio's geometry
  /// (the highlight, the selection, the rows above) still lines up. It is
  /// seeded by the line's own coordinates, so an engrave always comes out the
  /// same, and the disk cache holds what a fresh engrave would draw.
  static String roughenLines(String svg) =>
      svg.replaceAllMapped(_straightLine, (m) {
        final x1 = double.parse(m[1]!), y1 = double.parse(m[2]!);
        final x2 = double.parse(m[3]!), y2 = double.parse(m[4]!);
        final w = double.parse(m[5]!);
        String r(double v) => v.toStringAsFixed(1);
        if (y1 == y2 && x2 != x1) {
          return '<path d="${_wavy(x1, x2, y1)}" fill="none" '
              'stroke-width="${r(w * 1.8)}" stroke-linecap="round" />';
        }
        if (x1 == x2) {
          return '<path d="M${r(x1)} ${r(y1)} L${r(x2)} ${r(y2)}" '
              'stroke-width="${r(w * 1.7)}" stroke-linecap="round" />';
        }
        return m[0]!;
      });

  /// A horizontal line from [x1] to [x2] at [y] as a chain of quadratic
  /// curves, wandering by about 7 units (4% of Verovio's 180-unit staff
  /// space) on a slow wave plus a little noise.
  static String _wavy(double x1, double x2, double y) {
    final rnd = math.Random((x1 * 31 + y * 17 + x2).round());
    const amp = 7.0;
    final n = math.max(2, ((x2 - x1) / 260).round());
    final phase = rnd.nextDouble() * 2 * math.pi;
    final pts = [
      for (var i = 0; i <= n; i++)
        (
          x: x1 + (x2 - x1) * i / n,
          y: i == 0 || i == n
              ? y
              : y + amp * math.sin(phase + i * 0.9) +
                  (rnd.nextDouble() * 2 - 1) * amp * 0.5,
        ),
    ];
    String r(double v) => v.toStringAsFixed(1);
    final b = StringBuffer('M${r(pts[0].x)} ${r(pts[0].y)}');
    for (var i = 1; i < pts.length; i++) {
      final a = pts[i - 1], c = pts[i];
      b.write(' Q${r((a.x + c.x) / 2)} ${r(a.y + (c.y - a.y) * 1.4)} '
          '${r(c.x)} ${r(c.y)}');
    }
    return b.toString();
  }

  /// Cuts Verovio's `svgBoundingBoxes` groups back out. They are all one of two
  /// shallow shapes — empty, or a single `<rect/>` — and none nests a `<g>`
  /// (523 of them checked on Old Joe Clark), so a regex is sufficient here where
  /// the other strippers need balanced matching.
  static String stripBoundingBoxes(String svg) => svg
      .replaceAll(_bboxGroupWithRect, '')
      .replaceAll(_bboxGroupEmpty, '');

  /// Cuts Verovio's volta brackets. The staff view redraws them above the
  /// annotation rows from [EngravedScore.endings]: Verovio places a bracket
  /// over its own (per-note) fingerings, but the app flattens those into one
  /// row per system, which can sit higher and run through the bracket. The
  /// space Verovio reserved for the bracket stays, as with the annotations.
  static String stripEndings(String svg) =>
      _removeGroups(svg, _allGroupRanges(svg, 'ending'));

  /// Removes Verovio's engraved fingerings and chord symbols, keeping the space
  /// they reserved.
  ///
  /// The elements are injected precisely so Verovio will lay them out and grow
  /// the page for them; their INK is then unwanted, because the app draws its own
  /// coloured chips and bars in that space. Cutting the glyphs out of the SVG
  /// after the hit map has been read leaves the reservation intact — the layout
  /// is already decided, and `AnnotationAnchor` already recorded where each one
  /// went.
  ///
  /// Must run AFTER the hit map parse, which is why it lives here in
  /// `_buildScore` rather than in `_engraveNow`.
  static String stripAnnotationGlyphs(String svg) => _removeGroups(svg, [
    ..._allGroupRanges(svg, 'fing'),
    ..._allGroupRanges(svg, 'harm'),
  ]);

  /// [svg] with every tempo mark, direction (`Allegretto`, `pizz.`,
  /// `D.C. al Fine`) and sign over a note (fermata, breath mark, trill, turn)
  /// that would sit inside its system's annotation stack moved up to sit just
  /// above it, or, where there is no room above, under the notes. And where
  /// two direction texts overlap each other, a technique word (`pizz.`) goes
  /// under the notes and the jump or tempo stays.
  ///
  /// The app draws the fingering channel (and the chord and note-name rows
  /// above it) FLAT across a system, on the system's highest fingering. But
  /// Verovio places each direction just above the fingering under it, so
  /// where that fingering is low the words land inside the flat channel, on
  /// top of its labels (Gossec's last line, 2026-11-30). This puts them where
  /// Verovio would have put them had every fingering been at the top.
  ///
  /// [stacks] gives, per system, the stack's top and bottom in viewBox units,
  /// null where the system has none; [lineContent] says which system a text
  /// is on. A text whose ink is clear of the stack, above it or below the
  /// staff, is left where it is.
  ///
  /// The texts' own `y` is in Verovio's inner units, inside its page-margin
  /// group's `translate`, which [flattenForRenderer]'s `scale(sx, sy)` group
  /// then maps onto the viewBox: `viewBox y = (y + margin) * sy`.
  static String liftDirections(
    String svg,
    List<({double top, double bottom})?> stacks,
    List<({double top, double bottom})> lineContent,
  ) {
    if (lineContent.isEmpty) return svg;
    final sy = double.tryParse(
            _innerScaleRe.firstMatch(svg)?.group(1) ?? '') ??
        1.0;
    final margin = double.tryParse(
            _pageMarginRe.firstMatch(svg)?.group(1) ?? '') ??
        0.0;
    final viewBoxHeight =
        double.tryParse(_viewBoxHeightRe.firstMatch(svg)?.group(1) ?? '') ??
            double.infinity;
    int lineOf(double y) {
      var best = 0;
      var bestDist = double.infinity;
      for (var l = 0; l < lineContent.length; l++) {
        final c = lineContent[l];
        final d = y < c.top ? c.top - y : (y > c.bottom ? y - c.bottom : 0.0);
        if (d < bestDist) {
          bestDist = d;
          best = l;
        }
      }
      return best;
    }

    // What may move, in document order. Texts: [y] is the baseline and [top]
    // its cap height above it. Signs: [y] is the glyph's origin, and an
    // upright one is drawn up from it to [top].
    final marks = <_LiftMark>[];
    for (final m in _directionTextRe.allMatches(svg)) {
      final tagEnd = svg.indexOf('>', m.end);
      final tag = svg.substring(m.start, tagEnd < 0 ? m.end : tagEnd);
      final after = svg.substring(m.end, math.min(svg.length, m.end + 600));
      // The text's own size is "0px"; the size is on its tspan.
      final size = _fontSizeRe
          .allMatches(after)
          .map((f) => double.parse(f.group(1)!))
          .firstWhere((v) => v > 0, orElse: () => 0);
      if (size <= 0) continue;
      final words = _wordsRe.firstMatch(after)?.group(1)?.trim() ?? '';
      // Width, roughly: half an em a character suits the italic and bold text
      // fonts here, and errs wide on lower case.
      final width = words.length * 0.5 * size;
      final x = double.tryParse(_textXRe.firstMatch(tag)?.group(1) ?? '') ?? 0;
      final anchor = _textAnchorRe.firstMatch(tag)?.group(1) ?? 'start';
      final left = switch (anchor) {
        'end' => x - width,
        'middle' => x - width / 2,
        _ => x,
      };
      final classes = m[2]!.split(' ').toSet();
      final y = (double.parse(m[3]!) + margin) * sy;
      marks.add(_LiftMark(
        start: m.start + m[1]!.length,
        end: m.end,
        isText: true,
        y: y,
        height: 0.72 * size * sy,
        pad: 0.2 * size * sy,
        left: left,
        right: left + width,
        // A jump or a tempo is where the score says it is; a technique word
        // (`pizz.`, `arco`) can go under the notes instead.
        movable: classes.intersection(_fixedDirectionClasses).isEmpty,
        line: lineOf(y),
      ));
    }
    for (final m in _signRe.allMatches(svg)) {
      final code = int.parse(m[3]!, radix: 16);
      // SMuFL's fermatas (U+E4C0–E4CD) pair above (even) with below (odd).
      final fermata = m[2] == 'fermata' && code >= 0xE4C0 && code <= 0xE4CD;
      if (fermata && code.isOdd) continue; // already below the staff
      final glyphScale = double.parse(m[7]!);
      // A staff space is 250 font units, and none of these glyphs (fermata,
      // breath mark, trill, turn, mordent) is over 1.4 spaces tall.
      final space = 250 * glyphScale * sy;
      final y = (double.parse(m[6]!) + margin) * sy;
      final x = double.parse(m[5]!);
      marks.add(_LiftMark(
        start: m.start,
        end: m.end,
        isText: false,
        y: y,
        height: 1.4 * space,
        pad: 0.3 * space,
        left: x,
        right: x + 2.4 * 250 * glyphScale,
        movable: true,
        line: lineOf(y),
        turns: fermata,
        glyphHead: '${m[1]}${m[3]}${m[4]}${m[5]}, ',
        glyphScale: '${m[7]}, ${m[8]}',
      ));
    }
    if (marks.isEmpty) return svg;
    // Each sign's measure, so the fermatas of one bar can share a height.
    final measures = _allGroupRanges(svg, 'measure');
    int measureOf(int at) =>
        measures.indexWhere((r) => r.$1 <= at && at < r.$2);

    // How far down the system's room goes: to the next system's ink, or its
    // stack where that reaches higher, or the page's foot.
    double floorBelow(int l) {
      if (l + 1 >= lineContent.length) return viewBoxHeight;
      final next = l + 1 < stacks.length ? stacks[l + 1] : null;
      return math.min(lineContent[l + 1].top, next?.top ?? double.infinity);
    }

    for (var l = 0; l < lineContent.length; l++) {
      final stack = l < stacks.length ? stacks[l] : null;
      // The marks above the staff: up to the stack's floor, or with no stack,
      // in the system's upper half. A dynamic's words below stay put.
      final c = lineContent[l];
      final above = stack?.bottom ?? (c.top + c.bottom) / 2;
      final onLine = [
        for (final m in marks)
          if (m.line == l && m.top < above) m,
      ];

      // 1. Out of the stack. One move for the whole system, so marks Verovio
      // stacked to keep apart stay apart.
      if (stack != null) {
        final hits = [
          for (final m in onLine)
            if (m.top < stack.bottom && m.bottom > stack.top) m,
        ];
        if (hits.isNotEmpty) {
          final pad = hits.map((m) => m.pad).reduce(math.max);
          final lowest = hits.map((m) => m.bottom).reduce(math.max);
          final highest = hits.map((m) => m.top).reduce(math.min);
          // Above the stack where there is room for it: below the system
          // above's ink (or the page top).
          final up = stack.top - pad - lowest;
          final ceiling = l == 0 ? 0.0 : lineContent[l - 1].bottom;
          if (highest + up >= ceiling) {
            for (final m in onLine) {
              m.y += up;
            }
          } else {
            // No room above (a tempo mark on the first system): texts go just
            // below the stack, between it and the staff, where Verovio had
            // already left them most of the room they need. A sign (a fermata,
            // a trill) has no such room, as it sits on its note, so it goes
            // under the notes.
            final down = stack.bottom + pad - highest;
            for (final m in onLine) {
              if (m.isText) {
                m.y += down;
              } else if (m.top < stack.bottom) {
                m.under(lineContent[l].bottom, floorBelow(l));
              }
            }
          }
        }
      }

      // 2. One height for a bar's fermatas (over a held note and the rest
      // after it), the highest: Verovio sets each just clear of its own note.
      final byMeasure = <int, List<_LiftMark>>{};
      for (final m in marks) {
        if (m.line == l && m.turns && !m.isUnder) {
          byMeasure.putIfAbsent(measureOf(m.start), () => []).add(m);
        }
      }
      for (final e in byMeasure.entries) {
        if (e.key < 0 || e.value.length < 2) continue;
        final y = e.value.map((m) => m.y).reduce(math.min);
        for (final m in e.value) {
          m.y = y;
        }
      }

      // 3. Clear of each other: where two texts overlap, the one that can go
      // under the notes does (`pizz.` beside `D.C. al Fine` at phone width).
      final texts = [
        for (final m in onLine)
          if (m.isText && !m.isUnder) m,
      ];
      for (var i = 0; i < texts.length; i++) {
        for (var j = i + 1; j < texts.length; j++) {
          final a = texts[i], b = texts[j];
          if (a.isUnder || b.isUnder) continue;
          final overlap = a.left < b.right &&
              b.left < a.right &&
              a.top < b.bottom &&
              b.top < a.bottom;
          if (!overlap) continue;
          final mover = a.movable ? a : (b.movable ? b : null);
          mover?.under(lineContent[l].bottom, floorBelow(l));
        }
      }
    }

    final out = StringBuffer();
    var at = 0;
    for (final m in marks) {
      if (!m.moved) continue;
      out
        ..write(svg.substring(at, m.start))
        ..write(m.rewrite(sy, margin));
      at = m.end;
    }
    out.write(svg.substring(at));
    return out.toString();
  }

  static const _fixedDirectionClasses = {
    'tempo',
    'dacapo',
    'dalsegno',
    'fine',
    'coda',
    'segno',
    'tocoda',
  };
  static final _directionTextRe = RegExp(
      r'(<g\b[^>]*\bclass="((?:tempo|dir)\b[^"]*)"[^>]*>\s*<text\b[^>]*?\s)y="(-?[\d.]+)"');
  static final _textXRe = RegExp(r'\sx="(-?[\d.]+)"');
  static final _textAnchorRe = RegExp(r'text-anchor="(\w+)"');
  static final _wordsRe = RegExp(r'>([^<]*[^<\s][^<]*)<');
  static final _signRe = RegExp(
      r'(<g\b[^>]*\bclass="(fermata|breath|trill|turn|mordent)\b[^"]*"[^>]*>\s*'
      r'<use\b[^>]*?xlink:href="#)'
      r'(E[0-9A-F]{3})([^"]*"[^>]*?transform="translate\()(-?[\d.]+), (-?[\d.]+)'
      r'\) scale\(([\d.]+), ([\d.]+)\)');
  static final _viewBoxHeightRe =
      RegExp(r'<svg\b[^>]*viewBox="[\d.-]+ [\d.-]+ [\d.]+ ([\d.]+)"');
  static final _fontSizeRe = RegExp(r'font-size="([\d.]+)px"');
  static final _pageMarginRe = RegExp(
      r'class="page-margin" transform="translate\(-?[\d.]+, (-?[\d.]+)\)"');
  static final _innerScaleRe =
      RegExp(r'<g transform="scale\([\d.]+, ([\d.]+)\)"');

  /// Cuts [ranges] (start, end-exclusive) out of [svg], back to front so earlier
  /// indices stay valid.
  static String _removeGroups(String svg, List<(int, int)> ranges) {
    if (ranges.isEmpty) return svg;
    ranges.sort((a, b) => b.$1.compareTo(a.$1));
    var out = svg;
    for (final (start, end) in ranges) {
      out = out.substring(0, start) + out.substring(end);
    }
    return out;
  }

  /// Balanced `<g … class="[cls]">…</g>` spans for every occurrence AFTER the
  /// first (Verovio emits one per system in document order; occurrence 0 is the
  /// first system, which we keep). Balanced matching handles nested groups
  /// (e.g. a keySig's `<g class="keyAccid">` children).
  static List<(int, int)> _repeatedGroupRanges(String svg, String cls) =>
      _groupRanges(svg, cls, skipFirst: true);

  /// Every balanced `<g … class="[cls]">…</g>` span, first included.
  static List<(int, int)> _allGroupRanges(String svg, String cls) =>
      _groupRanges(svg, cls, skipFirst: false);

  /// Matches on the class TOKEN, not the whole attribute: Verovio writes
  /// `class="mNum autogenerated"` for a bar number it invented itself (as opposed
  /// to one carried by the source), and an exact-value compare silently misses
  /// precisely those — which are all of them, on an ABC or MusicXML import with
  /// no explicit numbering. The class list also shows `pageMilestoneEnd <id>` and
  /// `systemMilestoneEnd <id>` in the same two-token shape.
  static List<(int, int)> _groupRanges(
    String svg,
    String cls, {
    required bool skipFirst,
  }) {
    final out = <(int, int)>[];
    const attr = 'class="';
    var search = 0;
    var first = true;
    while (true) {
      final ci = svg.indexOf(attr, search);
      if (ci < 0) break;
      final vStart = ci + attr.length;
      final vEnd = svg.indexOf('"', vStart);
      if (vEnd < 0) break;
      if (!_hasClassToken(svg.substring(vStart, vEnd), cls)) {
        search = vEnd + 1;
        continue;
      }
      final open = svg.lastIndexOf('<g', ci);
      // The attribute must belong to THIS `<g`'s opening tag: a class on a
      // `<path>` or `<use>` would otherwise resolve back to the enclosing group
      // and take the whole system with it.
      final inOpeningTag = open >= 0 && svg.indexOf('>', open) > ci;
      if (!inOpeningTag) {
        search = vEnd + 1;
        continue;
      }
      final close = _matchCloseG(svg, open);
      search = close < 0 ? vEnd + 1 : close;
      if (first) {
        first = false;
        if (skipFirst) continue;
      }
      if (close > open) out.add((open, close));
    }
    return out;
  }

  /// Whether [attrValue] (an SVG `class` attribute's contents) carries [cls] as a
  /// whitespace-delimited token.
  static bool _hasClassToken(String attrValue, String cls) {
    if (attrValue == cls) return true;
    for (final token in attrValue.split(' ')) {
      if (token == cls) return true;
    }
    return false;
  }

  /// Index just past the `</g>` that closes the group opening at [open] (the
  /// index of its `<g`), accounting for nested `<g>`…`</g>`. Returns -1 if
  /// unbalanced.
  ///
  /// A childless group is written self-closing (`<g … />`) — Verovio's writer
  /// collapses empty nodes, and an empty `<g class="keySig"/>` is exactly what a
  /// score with no accidentals gets. Such a group ends at its own `/>`; scanning
  /// on for a `</g>` would run into the following siblings and return the close
  /// of the next non-empty one (the staff's `<g class="layer">`, i.e. every note
  /// on that system).
  static int _matchCloseG(String s, int open) {
    var depth = 0;
    var i = open;
    while (i < s.length) {
      if (s.startsWith('</g>', i)) {
        depth--;
        i += 4;
        if (depth == 0) return i;
        if (depth < 0) return -1; // closed past our own group: malformed
        continue;
      }
      if (s.startsWith('<g', i) &&
          (i + 2 >= s.length || s[i + 2] == ' ' || s[i + 2] == '>')) {
        final gt = s.indexOf('>', i);
        if (gt < 0) return -1;
        if (s[gt - 1] == '/') {
          // Self-closing `<g/>` opens nothing. If it's the group we were asked
          // about, its own tag is the whole range.
          if (i == open) return gt + 1;
        } else {
          depth++;
        }
        i = gt + 1;
        continue;
      }
      i++;
    }
    return -1;
  }

  /// Tab view (fingering mode): replace each rendered tab fret number with the
  /// corresponding violin fingering label. Verovio's `tab.guitar` engraving
  /// draws frets as `<text><tspan>DIGIT</tspan></text>` inside a
  /// `<g class="note">` (melody noteheads are `<use>` glyphs, never `<text>`),
  /// so the Nth such group in document order is the Nth tab note — matching the
  /// order of [labels] from `TabScoreGenerator`. `text-anchor="middle"` keeps a
  /// multi-character label (e.g. "2L") centered.
  static final _tabFretRe = RegExp(
    r'(<g id="[^"]+" class="note"[^>]*>\s*<text\b[^>]*>\s*<tspan\b[^>]*>)([^<]*)(</tspan>)',
    dotAll: true,
  );

  static String _swapTabFingerings(String svg, List<String> labels) {
    var i = 0;
    return svg.replaceAllMapped(_tabFretRe, (m) {
      final label = i < labels.length ? labels[i] : m.group(2)!;
      i++;
      return '${m.group(1)}$label${m.group(3)}';
    });
  }

  /// Tints the NOTEHEAD of each note in [fillById] (SVG note id → `#rrggbb`),
  /// leaving its stem, flag, accidental and beam black — the string colour as a
  /// cue on the note itself, without turning the page into a colouring book.
  ///
  /// Verovio writes `<g id="…" class="note"><g class="notehead"><use …/></g>…`;
  /// the notehead group has no id, so it is found inside its note's balanced
  /// range. `fill` colours the glyph and `color` its `currentColor` stroke.
  /// A pure SVG rewrite on the cached engrave: applying or changing it is a
  /// re-parse, never a re-layout.
  static String colourNoteheads(String svg, Map<String, String> fillById) {
    if (fillById.isEmpty) return svg;
    final inserts = <(int, String)>[];
    for (final m in _noteOpenRe.allMatches(svg)) {
      final fill = fillById[m.group(1)!];
      if (fill == null) continue;
      final close = _matchCloseG(svg, m.start);
      if (close < 0) continue;
      final head = svg.indexOf(_noteheadOpen, m.end);
      if (head < 0 || head >= close) continue;
      inserts.add((
        head + _noteheadOpen.length,
        ' fill="$fill" color="$fill"',
      ));
    }
    if (inserts.isEmpty) return svg;
    final out = StringBuffer();
    var at = 0;
    for (final (i, text) in inserts) {
      out
        ..write(svg.substring(at, i))
        ..write(text);
      at = i;
    }
    out.write(svg.substring(at));
    return out.toString();
  }

  static final _noteOpenRe = RegExp(r'<g id="([^"]+)" class="note"');

  /// Whether `getElementAttr`'s JSON for a note marks it a grace note, e.g.
  /// `{"dur":"8","grace":"unacc","oct":"5","pname":"f",…}`.
  @visibleForTesting
  static bool isGraceAttr(String attrJson) {
    try {
      final m = jsonDecode(attrJson);
      return m is Map && (m['grace'] as Object?) != null;
    } catch (_) {
      return false;
    }
  }
  static const _noteheadOpen = '<g class="notehead"';

  /// Ids of every note/rest element on a tab (second) staff. The SVG nests
  /// `measure > staff > layer`; each measure emits its staves in order, so the
  /// odd-indexed `<g class="staff">` groups (0-based) are the tab staff. Returns
  /// the ids of the `<g class="note">`/`<g class="rest">` within those groups.
  static Set<String> _tabStaffElementIds(String svg) {
    final ids = <String>{};
    final elemRe = RegExp(r'<g id="([^"]+)" class="(?:note|rest)"');
    var search = 0;
    var staffIndex = 0;
    while (true) {
      final ci = svg.indexOf('class="staff"', search);
      if (ci < 0) break;
      final open = svg.lastIndexOf('<g', ci);
      final close = open < 0 ? -1 : _matchCloseG(svg, open);
      search = close < 0 ? ci + 13 : close;
      if (open < 0 || close < 0) {
        staffIndex++;
        continue;
      }
      if (staffIndex.isOdd) {
        for (final m in elemRe.allMatches(svg.substring(open, close))) {
          ids.add(m.group(1)!);
        }
      }
      staffIndex++;
    }
    return ids;
  }

  /// jovial_svg shim: jovial parses `<style>`/`currentColor` (the two things
  /// flutter_svg dropped), so the only normalization needed is collapsing
  /// Verovio's nested `<svg class="definition-scale" viewBox="0 0 18000 …">`
  /// into a `<g transform="scale(...)">` — jovial throws "Second `<svg>` tag in
  /// file". The CSS `<style>` block is preserved verbatim. Returns the SVG
  /// ready for `ScalableImage.fromSvgString(..., currentColor: Colors.black)`.
  static String flattenForRenderer(String svg) {
    var out = svg;
    final outerVb = RegExp(
      r'<svg[^>]*viewBox="0 0 ([\d.]+) ([\d.]+)"',
    ).firstMatch(out);
    final innerOpen = RegExp(
      r'<svg class="definition-scale"[^>]*viewBox="0 0 ([\d.]+) ([\d.]+)"[^>]*>',
    ).firstMatch(out);
    if (outerVb != null && innerOpen != null) {
      final ow = double.parse(outerVb.group(1)!);
      final oh = double.parse(outerVb.group(2)!);
      final iw = double.parse(innerOpen.group(1)!);
      final ih = double.parse(innerOpen.group(2)!);
      final sx = (ow / iw).toStringAsFixed(6);
      final sy = (oh / ih).toStringAsFixed(6);
      // Carry the inner svg's font-family across: it is the only place
      // Verovio names a text font, and every `<text>` inherits it from there.
      // Dropping it left all engraved text in the platform default — see
      // [resolveTextFont].
      final font =
          RegExp(r'font-family="[^"]*"').firstMatch(innerOpen.group(0)!)?.group(0);
      out = out.replaceFirst(
        innerOpen.group(0)!,
        '<g transform="scale($sx, $sy)"${font == null ? '' : ' $font'}>',
      );
      // First </svg> closes the (removed) inner svg; outer </svg> stays.
      out = out.replaceFirst('</svg>', '</g>');
    }
    out = _unscopeStyleSelectors(out);
    return out;
  }

  /// Rewrites Verovio's ID-scoped CSS selectors into bare element selectors.
  ///
  /// Verovio namespaces its stylesheet with the root SVG's generated id so that
  /// several scores on one HTML page can't bleed into each other:
  ///
  /// ```css
  /// #jspm2ir ellipse, #jspm2ir path, … {stroke:currentColor}
  /// ```
  ///
  /// jovial_svg cannot match that. Its stylesheet is keyed by tag name or by
  /// `#id` only (`svg_parser.dart` splits a selector on `.` and nothing else), so
  /// a descendant selector becomes a key like `"#jspm2ir path"` that no lookup
  /// ever asks for — the rule is silently dropped.
  ///
  /// That matters because staff lines, stems and barlines are bare
  /// `<path d="…" stroke-width="13"/>` with no stroke attribute of their own:
  /// this rule is the only thing that makes them visible. They happened to
  /// render anyway on iOS and in host tests (seen before this fix) but not
  /// under CanvasKit on web, so the
  /// stylesheet has to actually apply rather than be relied on by accident.
  ///
  /// We render exactly one score per widget, so the id namespacing is redundant
  /// and dropping it yields `ellipse, path, … {stroke:currentColor}` — selectors
  /// jovial keys by tag name and applies. Scoped strictly to the `<style>` block
  /// so `xlink:href="#E050-…"` glyph references are untouched.
  static String _unscopeStyleSelectors(String svg) {
    return svg.replaceAllMapped(
      RegExp(r'<style\b[^>]*>(.*?)</style>', dotAll: true),
      (m) {
        final body = m
            .group(1)!
            .replaceAllMapped(
              // `#<id>` followed by whitespace and then a tag name.
              RegExp(r'#[A-Za-z][\w-]*\s+(?=[A-Za-z])'),
              (_) => '',
            );
        return m.group(0)!.replaceFirst(m.group(1)!, body);
      },
    );
  }

  Future<void> dispose() async {
    final svc = _svc;
    _svc = null;
    _cache.clear();
    await svc?.dispose();
  }
}

/// Where Verovio put one of its own annotations — and nothing else.
///
/// The position only, deliberately. The hit map's reported WIDTH and HEIGHT for
/// any text element are meaningless: its walker has no `<tspan>` handling and
/// reads `font-size` off the `<text>`, which Verovio always writes as `"0px"`, so
/// it falls back to 16 units and describes a ~0.6x0.7px box for a glyph that
/// really inks ~12px. The `x` and `y` attributes, by contrast, are read straight
/// off the element and correctly transformed, so they are exact.
///
/// That asymmetry is fine, because size is not wanted here: annotation type is
/// sized from the staff space by `annotationFontSizeFor`, which is
/// scale-invariant and independent of anything Verovio chose. What is wanted is
/// the one thing only Verovio knows — how far it pushed the annotation off the
/// staff, and therefore how much room it reserved.
///
/// `x` is the glyph's horizontal ANCHOR, which is its centre for `fing`
/// (`text-anchor="middle"`) and its left edge for `harm`. Nothing reads it today;
/// the fingering chips take their x from the notehead they belong to, via
/// `noteAt`, so a chip stays put whether or not the engrave carried fingerings.
/// It is kept because it is the honest record of what the engraver said.
///
/// Pinned by `test/verovio_annotation_anchor_test.dart` against real Verovio
/// output, so a toolkit or plugin upgrade that changes any of this fails there
/// rather than quietly moving the annotations.
typedef AnnotationAnchor = ({int line, double x, double y});

/// One volta bracket as Verovio engraved it: its box (viewBox coords, from
/// the paths, so exact), the system [line] it sits over, the number it shows
/// and whether it closes with a hook on the right. A bracket broken across
/// systems is one of these per system; the continuation has no hook on the
/// left ([openLeft]).
class EngravedEnding {
  final int line;
  final Rect rect;
  final String label;
  final bool closedRight;
  final bool openLeft;

  const EngravedEnding({
    required this.line,
    required this.rect,
    required this.label,
    required this.closedRight,
    this.openLeft = false,
  });
}

/// One engraved page: the renderer-ready SVG plus geometric anchors in page
/// viewBox coordinates. Domain-free — anchors carry document indices, which the
/// widget maps to model measure numbers via its `measureNumbers` list.
@immutable
class EngravedScore {
  final Size viewBox;

  /// SVG flattened for jovial_svg (see [VerovioEngraver.flattenForRenderer]).
  final String svg;

  /// Every captured element id → its bbox (viewBox coords).
  final Map<String, Rect> bboxById;

  /// Measures in document order.
  final List<MeasureAnchor> measures;

  /// Notes & rests, each tagged with its measure index and positional index
  /// within that measure (rests counted — matching `HighlightEvent.noteIndex`).
  final List<NoteAnchor> notes;

  /// Engraved meter signatures (viewBox coords) in document order — normally one,
  /// on the first system. The count-in display anchors to these; see
  /// [meterSigOnLine].
  final List<Rect> meterSigs;

  /// Every system's key-signature accidentals (viewBox coords), in document
  /// order — within a system F C G… for sharps, B E A… for flats. Empty in C.
  /// The key repeats on every line; see [keyAccidsOnLine] for one line's.
  final List<Rect> keyAccids;

  /// Per measure index → its system-line index.
  final List<int> measureLine;

  /// One tiled vertical band per system line (viewBox coords); adjacent bands
  /// touch with zero gap/overlap. Index with [measureLine].
  final List<({double top, double bottom})> lineBands;

  /// Per system line, the RAW content extent (viewBox coords) — Verovio's own
  /// boxes ([VerovioEngraver.systemInkBoxes], lyrics included) when the SVG
  /// carries them, else the union of that line's measure boxes
  /// (`lineContentOf`). Unlike [lineBands] these are not tiled, so
  /// `lineContent[l].top - lineContent[l-1].bottom` is the true whitespace
  /// between two systems.
  final List<({double top, double bottom})> lineContent;

  /// Where Verovio engraved its own fingerings and chord symbols, per system.
  /// Empty when the engrave carried none. See [AnnotationAnchor], and
  /// [fingRegister] / [harmRegister] for the register these collapse to.
  final List<AnnotationAnchor> fingAnchors;
  final List<AnnotationAnchor> harmAnchors;

  /// Verovio's volta brackets (first/second endings), whose ink is cut from
  /// [svg] for the staff view to redraw — see [VerovioEngraver.stripEndings].
  final List<EngravedEnding> endings;

  /// Per measure index, the staff's top line under it — y, and the staff's x
  /// span (viewBox coords). See [VerovioEngraver.measureStaffLines]. Empty
  /// when the engrave couldn't supply one per measure; read it through
  /// [staffLineAt].
  final List<({double top, double left, double right})> staffLines;

  /// The Verovio `pageWidth` (MEI units) this score was laid out for. Together
  /// with the achieved measures-per-line it yields the piece's scale-invariant
  /// `unitsPerMeasure` — see `staff_zoom.dart`.
  final int pageWidthUnits;

  final int renderMs;

  const EngravedScore({
    required this.viewBox,
    required this.svg,
    required this.bboxById,
    required this.measures,
    required this.notes,
    required this.measureLine,
    required this.lineBands,
    required this.lineContent,
    required this.pageWidthUnits,
    this.fingAnchors = const [],
    this.harmAnchors = const [],
    this.endings = const [],
    this.staffLines = const [],
    required this.renderMs,
    this.meterSigs = const [],
    this.keyAccids = const [],
  });

  /// For the on-disk engrave cache (`engrave_disk_cache.dart`). Everything the
  /// constructor takes; the getters below are all derived from it.
  Map<String, dynamic> toJson() => {
        'vb': [viewBox.width, viewBox.height],
        'svg': svg,
        'bbox': {for (final e in bboxById.entries) e.key: _rectOut(e.value)},
        'm': [for (final m in measures) [m.index, m.id, ..._rectOut(m.rect)]],
        'n': [
          for (final n in notes)
            [n.id, n.measureIndex, n.noteIndex, n.isRest ? 1 : 0,
              ..._rectOut(n.rect), n.beatPosition],
        ],
        'meter': [for (final r in meterSigs) _rectOut(r)],
        'keyAcc': [for (final r in keyAccids) _rectOut(r)],
        'line': measureLine,
        'bands': [for (final b in lineBands) [b.top, b.bottom]],
        'content': [for (final b in lineContent) [b.top, b.bottom]],
        'fing': [for (final a in fingAnchors) [a.line, a.x, a.y]],
        'harm': [for (final a in harmAnchors) [a.line, a.x, a.y]],
        'end': [
          for (final e in endings)
            [
              e.line,
              ..._rectOut(e.rect),
              e.label,
              e.closedRight ? 1 : 0,
              e.openLeft ? 1 : 0,
            ],
        ],
        'staff': [for (final s in staffLines) [s.top, s.left, s.right]],
        'pw': pageWidthUnits,
        'ms': renderMs,
      };

  factory EngravedScore.fromJson(Map<String, dynamic> j) {
    List<dynamic> l(String k) => j[k] as List<dynamic>;
    ({double top, double bottom}) band(dynamic b) =>
        (top: _d(b[0]), bottom: _d(b[1]));
    AnnotationAnchor anchor(dynamic a) =>
        (line: a[0] as int, x: _d(a[1]), y: _d(a[2]));
    return EngravedScore(
      viewBox: Size(_d(l('vb')[0]), _d(l('vb')[1])),
      svg: j['svg'] as String,
      bboxById: {
        for (final e in (j['bbox'] as Map<String, dynamic>).entries)
          e.key: _rectIn(e.value as List<dynamic>),
      },
      measures: [
        for (final m in l('m'))
          MeasureAnchor(
              index: m[0] as int, id: m[1] as String, rect: _rectIn(m, 2)),
      ],
      notes: [
        for (final n in l('n'))
          NoteAnchor(
            id: n[0] as String,
            measureIndex: n[1] as int,
            noteIndex: n[2] as int,
            isRest: n[3] == 1,
            rect: _rectIn(n, 4),
            beatPosition: n[8] == null ? null : _d(n[8]),
          ),
      ],
      meterSigs: [for (final r in l('meter')) _rectIn(r as List<dynamic>)],
      keyAccids: [for (final r in l('keyAcc')) _rectIn(r as List<dynamic>)],
      measureLine: [for (final i in l('line')) i as int],
      lineBands: [for (final b in l('bands')) band(b)],
      lineContent: [for (final b in l('content')) band(b)],
      fingAnchors: [for (final a in l('fing')) anchor(a)],
      harmAnchors: [for (final a in l('harm')) anchor(a)],
      endings: [
        for (final e in (j['end'] as List<dynamic>? ?? const []))
          EngravedEnding(
            line: e[0] as int,
            rect: _rectIn(e as List<dynamic>, 1),
            label: e[5] as String,
            closedRight: e[6] == 1,
            openLeft: e.length > 7 && e[7] == 1,
          ),
      ],
      staffLines: [
        for (final s in (j['staff'] as List<dynamic>? ?? const []))
          (top: _d(s[0]), left: _d(s[1]), right: _d(s[2])),
      ],
      pageWidthUnits: j['pw'] as int,
      renderMs: j['ms'] as int,
    );
  }

  static double _d(dynamic v) => (v as num).toDouble();
  static List<double> _rectOut(Rect r) => [r.left, r.top, r.right, r.bottom];
  static Rect _rectIn(List<dynamic> v, [int at = 0]) =>
      Rect.fromLTRB(_d(v[at]), _d(v[at + 1]), _d(v[at + 2]), _d(v[at + 3]));

  /// Number of system lines engraved.
  int get lineCount => lineBands.length;

  /// The register line for system [l]: the topmost baseline Verovio used for
  /// that class of annotation on that system, or null when it engraved none
  /// there.
  ///
  /// The TOPMOST rather than the mean, because a drawn label grows upward from
  /// its baseline: sitting every label on the highest baseline the engraver
  /// chose puts the row clear of every notehead on the system, which drawing at
  /// the mean would not. Verovio anchors each fingering to its own note, so the
  /// baselines vary a little with pitch — measured at 1.7-1.8 staff spaces of
  /// spread, against a hard floor of +0.61 spaces above the staff. Chord symbols
  /// already share one baseline exactly, so for those this is a no-op.
  ///
  /// Per system, which is the whole point: the old `laneSqueeze` took the
  /// tightest gap in the entire score, so one cramped system flattened every
  /// label on every other one.
  double? fingRegister(int l) => _register(fingAnchors, l);
  double? harmRegister(int l) => _register(harmAnchors, l);

  /// Where to draw the chord bar on system [l] — [harmRegister], or the system's
  /// own ink top when Verovio engraved no chord symbol there.
  ///
  /// The fallback is not an edge case. MusicXML declares `<harmony>` only where
  /// the chord CHANGES, so a run that carries across a system break leaves the
  /// continuation system with nothing engraved: measured on Old Joe Clark at three
  /// measures a line, the A established in bar 9 continues through bars 10-12 and
  /// that whole system had `harmRegister == null`, so every segment handed to the
  /// chord painter was skipped and the bar simply wasn't there. The run itself was
  /// fine — runs come from the parsed model, not the engraved xml — it had no
  /// anchor to hang on.
  ///
  /// The ink top is the right stand-in because on every system that DOES carry a
  /// chord symbol, that symbol IS the ink top (measured: the register sits exactly
  /// at `lineContent[l].top` on all of them, since it is the highest thing
  /// Verovio drew). So the bar keeps the same relationship to the music either
  /// way.
  ///
  /// The cost, stated plainly: on a continuation system the ink top is the topmost
  /// NOTE rather than a chord symbol, so a system with a high note carries its bar
  /// a little higher than its neighbours. Uneven, but present — and a missing bar
  /// reads as a bug where a slightly high one does not. Pinning it to the staff
  /// instead would need a staff reference this class does not carry: the
  /// `class="staff"` bbox includes the notes, so it is not one.
  double? chordRegister(int l) =>
      harmRegister(l) ??
      (l >= 0 && l < lineContent.length ? lineContent[l].top : null);

  static double? _register(List<AnnotationAnchor> anchors, int l) {
    double? top;
    for (final a in anchors) {
      if (a.line != l) continue;
      if (top == null || a.y < top) top = a.y;
    }
    return top;
  }

  /// The Verovio `scale` this score came out of, recovered from its own geometry:
  /// the page is `pageWidthUnits` MEI units wide and renders `viewBox.width`
  /// pixels wide, and `viewBox.width = pageWidthUnits × scale / 100`.
  ///
  /// Derived rather than stored so it cannot disagree with the SVG it describes.
  double get engravedScale =>
      pageWidthUnits <= 0 ? 0 : viewBox.width * 100 / pageWidthUnits;

  /// Height of the five-line staff, in viewBox px. See `staffHeightUnits`.
  double get staffHeightViewBox => staffHeightUnits * engravedScale / 100;

  /// One staff space, in viewBox px — **the yardstick for annotation type**.
  ///
  /// A notehead is one space tall, so this is the size the reader compares a
  /// fingering digit or a chord label against. Note what it is NOT:
  /// [contentHeightViewBox], which the lane heights are fractions of, is the
  /// system's whole INK extent and therefore moves with the melody's range — a
  /// tune with wide leaps has a taller content box and would get bigger labels
  /// for no reason the reader can see. Type size should follow the staff.
  double get staffSpaceViewBox => staffHeightViewBox / 4;

  /// Average height of one system in viewBox coordinates, gap included. The
  /// bands tile the content, so their mean is content-height / lines — the right
  /// per-system figure for predicting how tall another layout would be. Falls
  /// back to the whole viewBox when there are no bands.
  ///
  /// NOTE the units: viewBox coordinates, i.e. **logical pixels at the scale
  /// this score was engraved at** (the page is engraved to the render width, so
  /// `viewBox.width ≈ widthPx`). It is NOT in MEI units and it is NOT
  /// scale-invariant — a consumer must divide by the engraving scale to compare
  /// across zoom levels. See `staff_zoom.dart`.
  double get systemHeightViewBox {
    if (lineBands.isEmpty) return viewBox.height;
    var sum = 0.0;
    for (final b in lineBands) {
      sum += b.bottom - b.top;
    }
    return sum / lineBands.length;
  }

  /// Mean height of one system's INK (viewBox coords), gap excluded — the mean of
  /// [lineContent]. Unlike [systemHeightViewBox] this doesn't move when the staff
  /// spacing preference changes, which makes it the right yardstick for sizing
  /// decorations: the chord lane should track the note size, not the gap.
  double get contentHeightViewBox {
    if (lineContent.isEmpty) return viewBox.height;
    var sum = 0.0;
    for (final c in lineContent) {
      sum += c.bottom - c.top;
    }
    return sum / lineContent.length;
  }

  /// The staff top line under measure [index], or null when out of range or
  /// the engrave carried none.
  ({double top, double left, double right})? staffLineAt(int index) =>
      (index < 0 || index >= staffLines.length) ? null : staffLines[index];

  MeasureAnchor? measureAt(int index) =>
      (index < 0 || index >= measures.length) ? null : measures[index];

  /// The system line a measure sits on, or -1 if out of range.
  int lineOfMeasure(int index) =>
      (index < 0 || index >= measureLine.length) ? -1 : measureLine[index];

  /// The tiled vertical band (top/bottom, viewBox coords) for a measure's
  /// system line, or null if out of range.
  ///
  /// The outer edges of the first and last lines have no neighbour to tile
  /// against, so [lineBands] stops them at the measure boxes — which come from
  /// a lyric-free hit map, leaving the last line's words outside its band
  /// while every other line's fall in the gap its band reaches into. Those two
  /// edges reach out to [lineContent], which counts the lyrics.
  ({double top, double bottom})? bandForMeasure(int index) {
    final l = lineOfMeasure(index);
    if (l < 0 || l >= lineBands.length) return null;
    final band = lineBands[l];
    final content = l < lineContent.length ? lineContent[l] : null;
    if (content == null) return band;
    return (
      top: l == 0 && content.top < band.top ? content.top : band.top,
      bottom: l == lineBands.length - 1 && content.bottom > band.bottom
          ? content.bottom
          : band.bottom,
    );
  }

  /// The meter signature engraved on system line [l], or null when that line has
  /// none — which is every line but the first, since Verovio only re-states the
  /// meter where it changes.
  ///
  /// Matched by vertical overlap rather than by index, so a mid-piece meter
  /// change resolves to whichever system actually carries it.
  Rect? meterSigOnLine(int l) {
    if (l < 0 || l >= lineContent.length) return null;
    final c = lineContent[l];
    for (final r in meterSigs) {
      if (r.center.dy >= c.top && r.center.dy <= c.bottom) return r;
    }
    return null;
  }

  /// The key-signature accidentals engraved on system line [l], in engraved
  /// order; empty in C or when [l] is out of range. Matched by vertical
  /// overlap, like [meterSigOnLine].
  List<Rect> keyAccidsOnLine(int l) {
    if (l < 0 || l >= lineContent.length) return const [];
    final c = lineContent[l];
    return [
      for (final r in keyAccids)
        if (r.center.dy >= c.top && r.center.dy <= c.bottom) r,
    ];
  }

  /// Anchor for the note at document measure [measureIndex], positional
  /// [noteIndex]. Null when out of range (e.g. a stale highlight).
  NoteAnchor? noteAt(int measureIndex, int noteIndex) {
    for (final n in notes) {
      if (n.measureIndex == measureIndex && n.noteIndex == noteIndex) return n;
    }
    return null;
  }
}

@immutable
class MeasureAnchor {
  final int index; // document order
  final String id;
  final Rect rect; // viewBox coords
  const MeasureAnchor({
    required this.index,
    required this.id,
    required this.rect,
  });
}

@immutable
class NoteAnchor {
  final String id;
  final int measureIndex;
  final int noteIndex; // positional within measure, rests counted
  final bool isRest;
  final Rect rect; // viewBox coords
  final double? beatPosition; // whole-note units (qstamp/4), if known
  const NoteAnchor({
    required this.id,
    required this.measureIndex,
    required this.noteIndex,
    required this.isRest,
    required this.rect,
    this.beatPosition,
  });

  Offset get center => rect.center;
}

/// One mark [VerovioEngraver.liftDirections] may move: a direction's text, or
/// a sign over a note (a fermata, a trill, a breath mark). Positions are viewBox units; [left]/[right] are Verovio's inner
/// units, which is all an overlap test needs.
class _LiftMark {
  _LiftMark({
    required this.start,
    required this.end,
    required this.isText,
    required this.y,
    required this.height,
    required this.pad,
    required this.left,
    required this.right,
    required this.movable,
    required this.line,
    this.turns = false,
    this.glyphHead = '',
    this.glyphScale = '',
  }) : _y0 = y;

  /// The span of the SVG that [rewrite] replaces.
  final int start, end;
  final bool isText;
  double y;
  final double _y0;
  final double height, pad, left, right;
  final bool movable;
  final int line;
  // A sign's `<use>`, up to its translate's y, and its scale.
  final String glyphHead, glyphScale;

  /// A fermata, printed turned over below a note. Other signs (a trill, a
  /// breath mark) go under the notes upright.
  final bool turns;
  bool isUnder = false;

  /// Ink extent. An upright fermata and a text both rise from [y]; a fermata
  /// turned under the notes hangs from it.
  double get top => turns && isUnder ? y : y - height;
  double get bottom => turns && isUnder ? y + height : y;
  bool get moved => y != _y0 || isUnder;

  /// Under the system's ink, if it fits above [floor]; a fermata is turned
  /// over, as it is printed below a note. Turned by a negative y scale, since
  /// the SVG defines only the glyphs Verovio used, and SMuFL's fermata below is
  /// the one above mirrored.
  void under(double inkBottom, double floor) {
    final target = turns ? inkBottom + pad : inkBottom + pad + height;
    if (target + (turns ? height + pad : pad) > floor) return;
    y = target;
    isUnder = true;
  }

  String rewrite(double sy, double margin) {
    final inner = (y / sy - margin).toStringAsFixed(1);
    return isText
        ? 'y="$inner"'
        : '$glyphHead$inner) scale('
            '${turns && isUnder ? glyphScale.replaceFirst(', ', ', -') : glyphScale})';
  }
}
