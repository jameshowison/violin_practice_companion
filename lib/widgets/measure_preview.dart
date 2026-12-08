import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:jovial_svg/jovial_svg.dart';
import 'package:score_view/score_view.dart';

import '../services/measure_edit_session.dart';
import '../theme/app_skin.dart' show scoreFontsProvider;

/// The bar open in the measure editor, engraved alone
/// ([measurePreviewXmlProvider]), so an edit (a bow mark, a pitch, a
/// repeat) shows at once without engraving the whole piece, which waits for
/// Save.
///
/// The clef, key and time in force at the bar are engraved apart and drawn
/// well off to the left of the bar, which is centred: a bar drawn with its
/// own clef and key looks like a bar that changes them. Both are engraved like
/// [PreamblePreview] (`breaks: 'none'`, tight, so each viewBox is its own
/// ink), then drawn at one scale with their staff top lines level, so the two
/// staves read as one. The last images stay up while the next engrave, so
/// an edit doesn't flash the band empty.
class MeasurePreview extends ConsumerStatefulWidget {
  const MeasurePreview({super.key, this.height = 100});

  final double height;

  /// The least room between the preamble and the bar, in logical px.
  static const gap = 16.0;

  @override
  ConsumerState<MeasurePreview> createState() => _MeasurePreviewState();
}

class _Engraved {
  _Engraved(EngravedScore score)
      : image = ScalableImage.fromSvgString(score.svg,
            currentColor: Colors.black, warnF: (_) {}),
        size = score.viewBox,
        staffTop =
            score.staffLines.isEmpty ? 0 : score.staffLines.first.top;

  final ScalableImage image;
  final Size size;

  /// The staff's top line, in viewBox units from the top.
  final double staffTop;
}

class _MeasurePreviewState extends ConsumerState<MeasurePreview> {
  String? _engravedFor;
  _Engraved? _preamble;
  _Engraved? _bar;

  Future<EngravedScore> _engraveOne(String xml, ScoreFonts fonts) =>
      VerovioEngraver.instance.engrave(
        xml,
        widthPx: 400,
        scale: 100,
        pageMarginTop: 0,
        breaks: 'none',
        tight: true,
        fonts: fonts,
        // A throwaway: every edit makes a new one.
        useCache: false,
      );

  Future<void> _engrave(
      ({String preamble, String bar}) xml, ScoreFonts fonts, String key) async {
    try {
      final scores = await Future.wait(
          [_engraveOne(xml.preamble, fonts), _engraveOne(xml.bar, fonts)]);
      if (!mounted || _engravedFor != key) return;
      setState(() {
        _preamble = _Engraved(scores[0]);
        _bar = _Engraved(scores[1]);
      });
    } catch (e) {
      debugPrint('[measure-preview] engrave failed: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final xml = ref.watch(measurePreviewXmlProvider).valueOrNull;
    final fonts = ref.watch(scoreFontsProvider);
    if (xml != null) {
      final key = '$fonts|${xml.preamble}|${xml.bar}';
      if (key != _engravedFor) {
        _engravedFor = key;
        _engrave(xml, fonts, key);
      }
    }
    final p = _preamble;
    final b = _bar;
    return SizedBox(
      key: const ValueKey('measure_preview'),
      height: widget.height,
      child: p == null || b == null
          ? null
          : Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              // The score is drawn black on white, as in the piece above.
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: LayoutBuilder(
                    builder: (context, c) => _pair(p, b, c),
                  ),
                ),
              ),
            ),
    );
  }

  /// [b] centred, [p] off to its left, at the largest scale that fits [c]
  /// with staff tops level. The preamble stands about a bar's width away,
  /// so it reads as context, not as part of the bar; where the band is too
  /// narrow for that (a phone) it sits against the left edge instead. A bar
  /// too long to centre moves right, keeping at least [MeasurePreview.gap].
  Widget _pair(_Engraved p, _Engraved b, BoxConstraints c) {
    final above = math.max(p.staffTop, b.staffTop);
    final below = math.max(
        p.size.height - p.staffTop, b.size.height - b.staffTop);
    final unitsTall = above + below;
    final unitsWide = p.size.width + b.size.width;
    if (unitsTall <= 0 || unitsWide <= 0) return const SizedBox.shrink();
    final w = c.maxWidth;
    final s = math.min(
        c.maxHeight / unitsTall, (w - MeasurePreview.gap) / unitsWide);
    final pw = p.size.width * s;
    final bw = b.size.width * s;
    final barLeft = math.max((w - bw) / 2, pw + MeasurePreview.gap);
    final preambleLeft = math.max(0.0, barLeft - bw - pw);
    Widget place(_Engraved e, double left) => Positioned(
          left: left,
          top: (above - e.staffTop) * s,
          width: e.size.width * s,
          height: e.size.height * s,
          child: ScalableImageWidget(si: e.image, fit: BoxFit.fill),
        );
    return Center(
      child: SizedBox(
        width: w,
        height: unitsTall * s,
        child: Stack(children: [
          place(p, preambleLeft),
          place(b, barLeft),
        ]),
      ),
    );
  }
}
