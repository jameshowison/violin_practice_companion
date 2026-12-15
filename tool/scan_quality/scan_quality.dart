// Scan-quality measures for a photo of printed music, in pure Dart (the
// `image` package only), so the same code could run on iOS and Android.
// A spike for docs/document-scanner-plan.md, not yet used by the app.
//
// Everything is measured at the recogniser's working width (1920 px), on
// luminance, and normalised by local contrast so exposure doesn't move it:
//
//   lapMedian   median over ink-bearing tiles of var(4-neighbour Laplacian)
//               / contrast^2. Defocus and shake both lower it.
//   lapP10      10th percentile of the same: a blurred corner or band.
//   d2x, d2y    mean squared 2nd derivative along x and along y over the ink
//               tiles, / contrast^2. Horizontal shake smears stems and bar
//               lines (d2x falls), vertical shake smears staff lines (d2y).
//   noise       paper noise: MAD of the Laplacian on blank tiles, as a
//               fraction of contrast.
//   white       paper level, 95th percentile of luminance (0-255).
//   contrast    median ink-tile contrast (p95 - p5 of the tile).
//   staffFrac   estimated staff height (4 spaces + 5 lines) / image width,
//               from the commonest vertical dark and light run lengths.
//
// An ink-bearing tile is a 64x64 tile with 1-40% of its pixels darker than
// halfway between the paper level and the 1st-percentile ink level.
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

const int kWorkingWidth = 1920;
const int _tile = 64;

class ScanQuality {
  final int width, height, inkTiles;
  final double lapMedian, lapP10, d2x, d2y, noise, white, contrast;
  final double? staffFrac;
  const ScanQuality({
    required this.width,
    required this.height,
    required this.inkTiles,
    required this.lapMedian,
    required this.lapP10,
    required this.d2x,
    required this.d2y,
    required this.noise,
    required this.white,
    required this.contrast,
    required this.staffFrac,
  });

  Map<String, Object?> toJson() => {
        'w': width,
        'h': height,
        'inkTiles': inkTiles,
        'lapMedian': _r(lapMedian),
        'lapP10': _r(lapP10),
        'd2x': _r(d2x),
        'd2y': _r(d2y),
        'noise': _r(noise),
        'white': _r(white),
        'contrast': _r(contrast),
        'staffFrac': staffFrac == null ? null : _r(staffFrac!),
      };

  static double? _r(double v) =>
      v.isFinite ? double.parse(v.toStringAsPrecision(4)) : null;
}

/// Luminance at [kWorkingWidth] (or the image's own width if narrower).
(Float32List, int, int) workingLuma(img.Image src) {
  final s = src.width > kWorkingWidth
      ? img.copyResize(src,
          width: kWorkingWidth, interpolation: img.Interpolation.average)
      : src;
  final w = s.width, h = s.height;
  final out = Float32List(w * h);
  var i = 0;
  for (final p in s) {
    out[i++] = 0.299 * p.r + 0.587 * p.g + 0.114 * p.b;
  }
  return (out, w, h);
}

double _percentile(List<double> v, double q) {
  if (v.isEmpty) return double.nan;
  final s = [...v]..sort();
  return s[((s.length - 1) * q).round()];
}

ScanQuality measure(img.Image src) {
  final (y, w, h) = workingLuma(src);

  // Global paper and ink levels from a coarse histogram.
  final hist = List<int>.filled(256, 0);
  for (final v in y) {
    hist[v.clamp(0, 255).toInt()]++;
  }
  double histPct(double q) {
    final target = q * y.length;
    var acc = 0;
    for (var i = 0; i < 256; i++) {
      acc += hist[i];
      if (acc >= target) return i.toDouble();
    }
    return 255;
  }

  final white = histPct(0.95);
  final ink = histPct(0.01);
  final thr = (white + ink) / 2;

  final lapVars = <double>[], contrasts = <double>[], blankMad = <double>[];
  var sx = 0.0, sy = 0.0, nInk = 0;
  for (var ty = 1; ty + _tile < h - 1; ty += _tile) {
    for (var tx = 1; tx + _tile < w - 1; tx += _tile) {
      var dark = 0;
      final vals = <double>[];
      for (var yy = ty; yy < ty + _tile; yy += 2) {
        for (var xx = tx; xx < tx + _tile; xx += 2) {
          final v = y[yy * w + xx];
          vals.add(v);
          if (v < thr) dark++;
        }
      }
      final frac = dark / vals.length;
      if (frac > 0.01 && frac < 0.40) {
        vals.sort();
        final c = math.max(8.0,
            vals[(vals.length * 0.95).floor()] - vals[(vals.length * 0.05).floor()]);
        var sum = 0.0, sum2 = 0.0, ex = 0.0, ey = 0.0;
        final n = _tile * _tile;
        for (var yy = ty; yy < ty + _tile; yy++) {
          final row = yy * w;
          for (var xx = tx; xx < tx + _tile; xx++) {
            final i = row + xx;
            final dxx = y[i - 1] - 2 * y[i] + y[i + 1];
            final dyy = y[i - w] - 2 * y[i] + y[i + w];
            final lap = dxx + dyy;
            sum += lap;
            sum2 += lap * lap;
            ex += dxx * dxx;
            ey += dyy * dyy;
          }
        }
        final mean = sum / n;
        final c2 = c * c;
        lapVars.add((sum2 / n - mean * mean) / c2);
        contrasts.add(c);
        sx += ex / n / c2;
        sy += ey / n / c2;
        nInk++;
      } else if (dark == 0) {
        // Blank paper: noise from the Laplacian's median absolute value.
        final laps = <double>[];
        for (var yy = ty; yy < ty + _tile; yy += 2) {
          for (var xx = tx; xx < tx + _tile; xx += 2) {
            final i = yy * w + xx;
            laps.add((y[i - 1] + y[i + 1] + y[i - w] + y[i + w] - 4 * y[i]).abs());
          }
        }
        laps.sort();
        // sigma ~ 1.4826 * MAD / sqrt(20) for the 4-neighbour Laplacian.
        blankMad.add(1.4826 * laps[laps.length ~/ 2] / math.sqrt(20));
      }
    }
  }
  final contrast = _percentile(contrasts, 0.5);
  return ScanQuality(
    width: w,
    height: h,
    inkTiles: nInk,
    lapMedian: _percentile(lapVars, 0.5),
    lapP10: _percentile(lapVars, 0.1),
    d2x: nInk == 0 ? double.nan : sx / nInk,
    d2y: nInk == 0 ? double.nan : sy / nInk,
    noise: blankMad.isEmpty || contrast.isNaN
        ? double.nan
        : _percentile(blankMad, 0.5) / contrast,
    white: white,
    contrast: contrast,
    staffFrac: _staffFrac(y, w, h, thr),
  );
}

/// Staff height / width from the commonest vertical dark run (line
/// thickness) and light run (space), sampled every 8th column. Null when
/// there are too few runs to say.
double? _staffFrac(Float32List y, int w, int h, double thr) {
  final darkRuns = <int, int>{}, lightRuns = <int, int>{};
  for (var x = 0; x < w; x += 8) {
    var run = 0;
    bool? isDark;
    for (var yy = 0; yy < h; yy++) {
      final d = y[yy * w + x] < thr;
      if (d == isDark) {
        run++;
      } else {
        if (isDark != null && run < 200) {
          final m = isDark ? darkRuns : lightRuns;
          m[run] = (m[run] ?? 0) + 1;
        }
        isDark = d;
        run = 1;
      }
    }
  }
  int mode(Map<int, int> m, int minLen) {
    var best = -1, bestN = 0;
    m.forEach((k, n) {
      if (k >= minLen && n > bestN) {
        best = k;
        bestN = n;
      }
    });
    return best;
  }

  final line = mode(darkRuns, 1);
  // A space is longer than a line; ignore 1-2 px light gaps from noise.
  final space = mode(lightRuns, math.max(3, line + 1));
  if (line < 0 || space < 0) return null;
  return (4 * space + 5 * line) / w;
}
