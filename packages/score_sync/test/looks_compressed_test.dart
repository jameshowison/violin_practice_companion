import 'package:score_sync/score_sync.dart';
import 'package:test/test.dart';

// The "alignment may be off" flag ([ScoreAligner.looksCompressed]) against a
// real pause, which it must excuse, and the two failures it exists for, which
// it must still catch.

/// A note, for a score made up in the test.
class _Note implements TimedNote {
  @override
  final double onsetSeconds;
  @override
  final double offsetSeconds;
  @override
  final int midiNote = 69;
  _Note(this.onsetSeconds, this.offsetSeconds);
}

/// [bars] bars of [barSec] each, a note on every half bar except over
/// [restHalves] (half-bar indices).
class _Score implements TimedScore {
  @override
  final List<TimedNote> notes;
  @override
  final List<double> measureOnsetSeconds;
  @override
  final List<int> measureNumbers;
  @override
  final double totalDurationSeconds;

  _Score(int bars, double barSec, {Set<int> restHalves = const {}})
      : notes = [
          for (var h = 0; h < bars * 2; h++)
            if (!restHalves.contains(h))
              _Note(h * barSec / 2, (h + 1) * barSec / 2),
        ],
        measureOnsetSeconds = [for (var b = 0; b < bars; b++) b * barSec],
        measureNumbers = [for (var b = 0; b < bars; b++) b + 1],
        totalDurationSeconds = bars * barSec;
}

/// A bar of 2/4 at 81 bpm, the tempo the recording below was aligned at.
const _barSec = 2 * 60 / 81;

/// (bar position, audio seconds) as stored for the teacher video of Sounds
/// of Hanukkah (dev library, 2026-11-17): the performer stops for ~12 s in
/// the rests from bar 43's second beat to bar 44's first, and
/// [ScoreAligner.restsAbsorbPauses] has put the pause there (the anchors at
/// 42.5 and 43.5). The user played it through: the alignment is right.
const _hanukkah = [
  (0.0, 12.3811), (1.0, 13.8446), (2.0, 15.3545), (3.0, 16.8411), (4.0,
  18.3278), (5.0, 19.8377), (6.0, 21.3244), (7.0, 22.8343), (8.0,
  24.3209), (9.0, 25.8308), (10.0, 27.3175), (11.0, 28.8274), (12.0,
  30.3141), (13.0, 31.8007), (14.0, 33.3106), (15.0, 34.8205), (16.0,
  36.284), (17.0, 37.7706), (18.0, 39.2573), (19.0, 40.7904), (20.0,
  42.3003), (21.0, 43.787), (22.0, 45.2969), (23.0, 46.7835), (24.0,
  48.2934), (25.0, 49.7801), (26.0, 51.29), (27.0, 52.7767), (28.0,
  54.2633), (29.0, 55.7732), (30.0, 57.2831), (31.0, 58.7698), (32.0,
  60.2797), (33.0, 61.8128), (34.0, 63.2995), (35.0, 64.7629), (36.0,
  66.2496), (37.0, 67.7362), (38.0, 69.2229), (39.0, 70.7096), (40.0,
  72.2195), (41.0, 73.7526), (42.0, 75.2625), (42.5, 76.0174), (43.0,
  81.8131), (43.5, 87.6088), (44.0, 88.3637), (45.0, 90.1989), (46.0,
  91.7087), (47.0, 93.1722), (48.0, 94.7285), (49.0, 96.192), (50.0,
  97.6786), (51.0, 99.1885), (52.0, 100.7217), (53.0, 102.1619), (54.0,
  103.695), (55.0, 105.2049), (56.0, 106.6916), (57.0, 108.155), (58.0,
  109.6881), (59.0, 111.198), (60.0, 112.7079), (61.0, 114.1714), (62.0,
  115.658), (63.0, 117.1215), (64.0, 118.6546), (65.0, 120.1412), (66.0,
  121.6744), (67.0, 123.161), (68.0, 124.6709), (69.0, 126.1111), (70.0,
  127.621), (71.0, 129.1309), (72.0, 130.7105), (73.0, 132.1275), (74.0,
  133.6374), (75.0, 135.1241), (76.0, 136.6804), (77.0, 138.1439), (78.0,
  139.6073), (79.0, 141.1172), (80.0, 142.6039), (81.0, 144.1137), (82.0,
  145.6236), (83.0, 147.1103), (84.0, 148.6202), (85.0, 150.1301), (86.0,
  151.6168), (87.0, 153.1034), (88.0, 154.6133), (89.0, 156.1232)
];

List<ScoreAudioAnchor> _anchors(List<(double, double)> pairs) => [
      for (final (bar, sec) in pairs)
        ScoreAudioAnchor(bar * _barSec * 1000, sec),
    ];

void main() {
  // Bars 1-90; the rests are the half bars at 42.5 and 43.0 (zero-based).
  final withRests = _Score(90, _barSec, restHalves: {85, 86});
  final noRests = _Score(90, _barSec);

  test('a pause the rests absorbed is not flagged', () {
    expect(ScoreAligner.looksCompressed(_anchors(_hanukkah), withRests),
        isFalse);
  });

  test('the same anchors before the pass that absorbed the pause', () {
    // What alignChroma judges: barlines only, the pause spread evenly over
    // the two bars either side of the barline it crosses.
    final placed = _anchors(_hanukkah)
        .where((a) => (a.scoreMs / (_barSec * 1000)) % 1 == 0)
        .toList();
    expect(ScoreAligner.looksCompressed(placed, withRests), isFalse);
    // The old rule flagged it, which was the bug.
    expect(ScoreAligner.hasCompressedRun(placed), isTrue);
  });

  test('a slow run with no rest to take the pause is still flagged', () {
    expect(
        ScoreAligner.looksCompressed(_anchors(_hanukkah), noRests), isTrue);
  });

  test('a squeezed run is still flagged', () {
    // Steady 1.5 s bars, but bars 20 and 21 crushed to 0.2 s each, as a
    // score with duplicated bars aligns (Salt Creek).
    final pairs = <(double, double)>[];
    var t = 10.0;
    for (var b = 0; b < 60; b++) {
      pairs.add((b.toDouble(), t));
      t += (b == 20 || b == 21) ? 0.2 : 1.5;
    }
    expect(ScoreAligner.looksCompressed(_anchors(pairs), withRests), isTrue);
  });

  test('a steady performance is not flagged', () {
    final steady = [for (var b = 0; b < 60; b++) (b.toDouble(), 5 + b * 1.5)];
    expect(
        ScoreAligner.looksCompressed(_anchors(steady), withRests), isFalse);
  });
}
