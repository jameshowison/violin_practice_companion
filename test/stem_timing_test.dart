// A backing track timed from its session's melody track
// (lib/services/stem_timing.dart): the melody's anchors once per pass, the
// recording's pass shorter than the score's by the pickup it plays inside
// the last bar.

import 'package:flutter_test/flutter_test.dart';
import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:score_sync/score_sync.dart' show ScoreAudioAnchor;
import 'package:violin_practice_companion/services/midi_generator.dart';
import 'package:violin_practice_companion/services/stem_timing.dart';

import 'support/restricted_fixtures.dart';

NoteEvent _n(int midi, NoteValue value) => NoteEvent(
      pitch: 'X',
      midiNumber: midi,
      octave: 4,
      noteValue: value,
      dotted: false,
      isRest: false,
    );

const _q = NoteValue.quarter;

/// Four full bars of 4/4, after a quarter pickup when [pickup], the last
/// bar three quarters (written short to make up the pickup) when
/// [shortLast].
ParsedPiece _tune({required bool pickup, bool shortLast = false}) {
  final bars = <List<NoteEvent>>[
    if (pickup) [_n(64, _q)],
    [for (final m in [67, 69, 71, 72]) _n(m, _q)],
    [for (final m in [74, 72, 71, 69]) _n(m, _q)],
    [for (final m in [76, 74, 72, 71]) _n(m, _q)],
    shortLast
        ? [for (final m in [69, 71, 67]) _n(m, _q)]
        : [_n(69, _q), _n(71, _q), _n(67, NoteValue.half)],
  ];
  return ParsedPiece(
    keySignature: 'G',
    keyFifths: 1,
    keyMode: KeyMode.major,
    measures: [
      for (var b = 0; b < bars.length; b++)
        Measure(number: b + 1, notes: bars[b]),
    ],
  );
}

/// A melody track's anchors for [onePass]: one per bar, the recording
/// running at [rate] recording seconds per score second from [start].
List<ScoreAudioAnchor> _melody(MidiData onePass,
        {double start = 3.5, double rate = 1.0}) =>
    [
      for (final t in onePass.measureOnsetSeconds)
        ScoreAudioAnchor(t * 1000, start + t * rate),
    ];

void main() {
  final gen = MidiGenerator.forTest();

  group('passPeriodScoreSeconds', () {
    test('a pickup is played inside the last bar, so a pass loses it', () {
      final one = gen.generate(_tune(pickup: true), 120);
      expect(one.totalDurationSeconds, closeTo(8.5, 1e-9));
      expect(passPeriodScoreSeconds(one), closeTo(8.0, 1e-9));
    });

    test('a last bar written short already makes up the pickup', () {
      final one = gen.generate(_tune(pickup: true, shortLast: true), 120);
      expect(one.totalDurationSeconds, closeTo(8.0, 1e-9));
      expect(passPeriodScoreSeconds(one), closeTo(8.0, 1e-9));
    });

    test('with no pickup a pass is the whole tune', () {
      final one = gen.generate(_tune(pickup: false), 120);
      expect(passPeriodScoreSeconds(one), closeTo(8.0, 1e-9));
    });
  });

  group('stemAnchors', () {
    test('later passes land on the score timeline the plan lays out', () {
      final piece = _tune(pickup: true);
      final one = gen.generate(piece, 120);
      final three = gen.generate(piece, 120, plan: PlayingPlan(passes: 3));
      final anchors = stemAnchors(_melody(one), one, 3)!;
      expect(anchors, hasLength(three.measureOnsetSeconds.length));
      for (var i = 0; i < anchors.length; i++) {
        expect(anchors[i].scoreMs / 1000,
            closeTo(three.measureOnsetSeconds[i], 1e-6),
            reason: 'slot $i');
      }
    });

    test('and come round in the recording a pass less the pickup apart', () {
      final one = gen.generate(_tune(pickup: true), 120);
      final melody = _melody(one, start: 3.5);
      final anchors = stemAnchors(melody, one, 3)!;
      final n = melody.length;
      // Pass 1 is the melody's own anchors.
      for (var i = 0; i < n; i++) {
        expect(anchors[i].audioSec, melody[i].audioSec);
      }
      // Each later pickup is 8 s (four bars) after the one before, not 8.5.
      expect(anchors[n].audioSec, closeTo(3.5 + 8.0, 1e-9));
      expect(anchors[2 * n].audioSec, closeTo(3.5 + 16.0, 1e-9));
      // The first downbeat of pass 3.
      expect(anchors[2 * n + 1].audioSec, closeTo(3.5 + 0.5 + 16.0, 1e-9));
    });

    test('the recording pass follows the melody track\'s tempo', () {
      final one = gen.generate(_tune(pickup: true), 120);
      final anchors = stemAnchors(_melody(one, rate: 1.5), one, 2)!;
      expect(anchors[one.measureOnsetSeconds.length].audioSec,
          closeTo(3.5 + 8.0 * 1.5, 1e-9));
    });

    test('one pass is the melody\'s anchors as they are', () {
      final one = gen.generate(_tune(pickup: true), 120);
      final melody = _melody(one);
      final anchors = stemAnchors(melody, one, 1)!;
      expect([for (final a in anchors) (a.scoreMs, a.audioSec)],
          [for (final a in melody) (a.scoreMs, a.audioSec)]);
    });

    test('too few anchors give none', () {
      final one = gen.generate(_tune(pickup: true), 120);
      expect(stemAnchors(const [ScoreAudioAnchor(0, 1)], one, 3), isNull);
    });
  });

  group('suggestedPasses', () {
    test('from the two files\' lengths', () {
      // The two measured sets: three passes of 64 s, melody one pass.
      expect(suggestedPasses(200.0, 72.07), 3);
      expect(suggestedPasses(198.02, 72.88), 3);
      expect(suggestedPasses(72.0, 72.0), 1);
      expect(suggestedPasses(140.0, 72.0), 2);
      expect(suggestedPasses(10, 0), 1);
    });
  });

  test('a scanned 32-bar tune with a pickup repeats every 32 bars',
      skip: skipUnlessRestricted(kBillyMelodyScore), () {
    final piece = MusicXmlParser().parse(
        MusicXmlNormalizer.toSoundingPitch(readRestricted(kBillyMelodyScore)));
    final one = gen.generate(piece, 120);
    // At 120 quarters a minute: the pickup's half second and 32 bars of 2 s,
    // and the backing tracks' passes measured 64 s apart.
    expect(one.totalDurationSeconds, closeTo(64.5, 1e-6));
    expect(passPeriodScoreSeconds(one), closeTo(64.0, 1e-6));
  });
}
