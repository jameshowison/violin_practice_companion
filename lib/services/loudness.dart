import 'dart:math' as math;
import 'dart:typed_data';

/// How loud a piece of mono audio sounds: ITU-R BS.1770 integrated loudness,
/// gated as EBU R 128 does, plus the sample peak.
///
/// Every source the app plays is measured on the same footing, the mono mix
/// the decoder makes ((L+R)/2, `packages/audio_decoder`), so a stereo
/// recording and the mono rendered score compare as they sound from one
/// speaker. Figures are therefore about 3 LU below what a stereo meter
/// (`ffmpeg -af ebur128`) reports for the same stereo file.
class Loudness {
  /// Integrated loudness in LUFS (mono). [double.negativeInfinity] for
  /// silence, or audio shorter than one 400 ms block.
  final double lufs;

  /// The largest absolute sample, in dBFS.
  final double peakDb;

  const Loudness(this.lufs, this.peakDb);

  /// What every source is brought to. Recordings measured on the mono mix sit
  /// at −17 to −23 (median −19.5, 32 dev-library recordings, 2026-12-09); the
  /// rendered score came out at about −25 before it was scaled to this.
  static const double targetLufs = -20.0;

  /// A source within this of [targetLufs] is left alone: most recordings
  /// are, and re-encoding one costs a lossy generation for a change nobody
  /// would hear.
  static const double toleranceDb = 1.5;

  /// Where peaks start to need limiting once the gain is applied. The native
  /// leveler's limiter holds each channel under −1 dBFS
  /// (`PeakLimiter.defaultCeilingDb`); the mono mix's peak can be below a
  /// single channel's, so this sits a little lower.
  static const double peakCeilingDb = -1.5;

  /// The most a boost may lean on the limiter: how far past [peakCeilingDb]
  /// it may push the peak. A few dB of limiting is inaudible; much more
  /// starts to squash the notes' attacks, so a recording that would need more
  /// (one recorded far too quietly, with a mic bump) stops short of the
  /// target rather than sounding worse than quiet.
  static const double maxLimitDb = 6.0;

  /// The gain, in dB, that brings this to [targetLufs] without a boost taking
  /// its peak more than [maxLimit] past [ceiling]. 0 within [toleranceDb],
  /// and for silence. The cap only ever limits a boost: a quiet source whose
  /// peak is already over it is left as it is, not turned down further.
  double gainToTarget({
    double target = targetLufs,
    double tolerance = toleranceDb,
    double ceiling = peakCeilingDb,
    double maxLimit = maxLimitDb,
  }) {
    if (!lufs.isFinite) return 0;
    var gain = target - lufs;
    final cap = ceiling + maxLimit;
    if (gain > 0 && peakDb.isFinite && peakDb + gain > cap) {
      gain = math.max(0, cap - peakDb);
    }
    if (gain.abs() < tolerance) return 0;
    return gain;
  }

  @override
  String toString() =>
      'Loudness(${lufs.toStringAsFixed(1)} LUFS, peak ${peakDb.toStringAsFixed(1)} dBFS)';

  /// Measures [samples] at [sampleRate] Hz.
  static Loudness measure(List<double> samples, double sampleRate) {
    var peak = 0.0;
    for (final s in samples) {
      final a = s.abs();
      if (a > peak) peak = a;
    }
    final peakDb = peak > 0 ? 20 * math.log(peak) / math.ln10 : double.negativeInfinity;

    final weighted = _kWeight(samples, sampleRate);
    // 400 ms blocks every 100 ms, as mean squares: built from 100 ms steps.
    final step = (sampleRate * 0.1).round();
    if (step <= 0 || weighted.length < step * 4) {
      return Loudness(double.negativeInfinity, peakDb);
    }
    final steps = weighted.length ~/ step;
    final stepEnergy = Float64List(steps);
    for (var i = 0; i < steps; i++) {
      var sum = 0.0;
      final base = i * step;
      for (var j = 0; j < step; j++) {
        final v = weighted[base + j];
        sum += v * v;
      }
      stepEnergy[i] = sum;
    }
    final blocks = <double>[];
    for (var i = 0; i + 4 <= steps; i++) {
      blocks.add((stepEnergy[i] + stepEnergy[i + 1] + stepEnergy[i + 2] +
              stepEnergy[i + 3]) /
          (4 * step));
    }

    double loudnessOf(double meanSquare) =>
        -0.691 + 10 * math.log(meanSquare) / math.ln10;
    double meanOf(Iterable<double> xs) {
      var sum = 0.0;
      var n = 0;
      for (final x in xs) {
        sum += x;
        n++;
      }
      return n == 0 ? 0 : sum / n;
    }

    // Absolute gate at −70 LUFS, then a relative gate 10 LU below the
    // loudness of what passed it.
    final absGated = blocks.where((z) => z > 0 && loudnessOf(z) > -70).toList();
    if (absGated.isEmpty) return Loudness(double.negativeInfinity, peakDb);
    final relative = loudnessOf(meanOf(absGated)) - 10;
    final gated = absGated.where((z) => loudnessOf(z) > relative);
    return Loudness(loudnessOf(meanOf(gated)), peakDb);
  }

  /// BS.1770's K-weighting (a high shelf, then a high pass), its two biquads
  /// derived for [fs] rather than taken from the 48 kHz table, so any
  /// decoder rate works. The derivation is libebur128's.
  static Float64List _kWeight(List<double> x, double fs) {
    // Stage 1: the shelf, modelling the head.
    const f0 = 1681.974450955533;
    const gainDb = 3.999843853973347;
    const q = 0.7071752369554196;
    var k = math.tan(math.pi * f0 / fs);
    final vh = math.pow(10, gainDb / 20).toDouble();
    final vb = math.pow(vh, 0.4996667741545416).toDouble();
    var a0 = 1 + k / q + k * k;
    final s1b0 = (vh + vb * k / q + k * k) / a0;
    final s1b1 = 2 * (k * k - vh) / a0;
    final s1b2 = (vh - vb * k / q + k * k) / a0;
    final s1a1 = 2 * (k * k - 1) / a0;
    final s1a2 = (1 - k / q + k * k) / a0;

    // Stage 2: the high pass (RLB weighting).
    const f1 = 38.13547087602444;
    const q1 = 0.5003270373238773;
    k = math.tan(math.pi * f1 / fs);
    a0 = 1 + k / q1 + k * k;
    final s2a1 = 2 * (k * k - 1) / a0;
    final s2a2 = (1 - k / q1 + k * k) / a0;

    final out = Float64List(x.length);
    var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0; // stage 1 state
    var u1 = 0.0, u2 = 0.0, z1 = 0.0, z2 = 0.0; // stage 2 state
    for (var i = 0; i < x.length; i++) {
      final xi = x[i];
      final y = s1b0 * xi + s1b1 * x1 + s1b2 * x2 - s1a1 * y1 - s1a2 * y2;
      x2 = x1;
      x1 = xi;
      y2 = y1;
      y1 = y;
      // Stage 2's numerator is 1, −2, 1.
      final z = y - 2 * u1 + u2 - s2a1 * z1 - s2a2 * z2;
      u2 = u1;
      u1 = y;
      z2 = z1;
      z1 = z;
      out[i] = z;
    }
    return out;
  }
}
