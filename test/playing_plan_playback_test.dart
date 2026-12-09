// A recording's PlayingPlan in the app: stored on the medium (and with its
// alignment), laid out by MidiGenerator, and followed by the playback cursor,
// which goes round the written bars once per pass.

import 'package:flutter_test/flutter_test.dart';
import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:score_sync/score_sync.dart';
import 'package:violin_practice_companion/models/piece_media.dart';
import 'package:violin_practice_companion/services/media_alignment_store.dart';
import 'package:violin_practice_companion/services/midi_generator.dart';
import 'package:violin_practice_companion/services/playback_service_base.dart';

class _FakeClockPlaybackService extends PlaybackServiceBase {
  _FakeClockPlaybackService(super.generator);

  double? fakeSeconds;
  PlayingPlan? plan;

  @override
  PlayingPlan? get playingPlan => plan;

  @override
  double? currentPlaybackSeconds() => fakeSeconds;

  @override
  void onPlayStarted(MidiData data, double startOffsetSeconds) {}

  @override
  void onStopped() {}

  @override
  void onTick(double playbackTime, MidiData data) {}

  double? get selectionEnd => selectionEndSeconds;
}

NoteEvent _quarter(int midi) => NoteEvent(
      pitch: 'X',
      midiNumber: midi,
      octave: 4,
      noteValue: NoteValue.quarter,
      dotted: false,
      isRest: false,
    );

/// A 4-bar round with one `:|` at bar 4: written to play twice. Three
/// quarters a bar at 60 bpm, so each bar is 3 s and a pass 12 s.
ParsedPiece _round() => ParsedPiece(
      keySignature: 'C',
      keyFifths: 0,
      keyMode: KeyMode.major,
      beatsPerMeasure: 3,
      measures: [
        for (var b = 1; b <= 4; b++)
          Measure(
            number: b,
            notes: [
              _quarter(60 + b),
              _quarter(64 + b),
              _quarter(67 + b),
            ],
            repeatEnd: b == 4,
          ),
      ],
    );

const _sixTimes = PlayingPlan(repeatTimes: {4: 6});

void main() {
  group('PieceMedia.playingPlan', () {
    const media = PieceMedia(
      id: 'm1',
      label: 'Mountains (YouTube)',
      kind: MediaKind.imported,
      alignmentKey: 'k1',
    );

    test('round-trips through JSON', () {
      final planned = media.withPlayingPlan(_sixTimes);
      final json = planned.toJson();
      expect(json['playingPlan'], {
        'repeatTimes': {'4': 6},
      });
      final back = PieceMedia.fromJson(json)!;
      expect(back.playingPlan, _sixTimes);
      expect(back, planned);
    });

    test('practice counts round-trip, and change the medium', () {
      const reuse =
          PlayingPlan(repeatTimes: {4: 1}, practiceTimes: {4: 2});
      final planned = media.withPlayingPlan(reuse);
      final json = planned.toJson();
      expect(json['playingPlan'], {
        'repeatTimes': {'4': 1},
        'practiceTimes': {'4': 2},
      });
      expect(PieceMedia.fromJson(json), planned);
      expect(planned == media.withPlayingPlan(reuse.recorded), isFalse);
    });

    test('as written is no field, and a row without one reads as written', () {
      expect(media.toJson().containsKey('playingPlan'), isFalse);
      expect(media.withPlayingPlan(PlayingPlan.asWritten).playingPlan, isNull);
      final old = PieceMedia.fromJson({
        'id': 'm1',
        'label': 'x',
        'kind': 'imported',
        'alignmentKey': 'k1',
        'avOffsetMs': 0,
      })!;
      expect(old.playingPlan, isNull);
      expect(old, media.copyWith(label: 'x'));
    });

    test('survives the other copies', () {
      final planned = media.withPlayingPlan(_sixTimes);
      expect(planned.withContentWindow(startSeconds: 3).playingPlan, _sixTimes);
      expect(planned.copyWith(label: 'y').playingPlan, _sixTimes);
      expect(planned.withPlayer('p').playingPlan, _sixTimes);
      expect(planned.withAlignmentRating(null).playingPlan, _sixTimes);
      expect(planned.withPlayingPlan(null).playingPlan, isNull);
      expect(planned == media, isFalse);
    });
  });

  group('MediaAlignment.playingPlan', () {
    test('is stored with the anchors, and an old entry is as written', () {
      const anchors = [ScoreAudioAnchor(0, 1), ScoreAudioAnchor(1000, 2)];
      final a = MediaAlignment(
          anchors: anchors, generationBpm: 90, playingPlan: _sixTimes.key);
      expect(a.isForPlan(_sixTimes), isTrue);
      expect(a.isForPlan(null), isFalse);
      const old = MediaAlignment(anchors: anchors, generationBpm: 90);
      expect(old.isForPlan(null), isTrue);
      expect(old.isForPlan(PlayingPlan.asWritten), isTrue);
      expect(old.isForPlan(_sixTimes), isFalse);
      expect(
          MediaAlignmentStore.decode('{"generationBpm":90,"anchors":'
                  '[{"scoreMs":0,"audioSec":1},{"scoreMs":1000,"audioSec":2}]}')!
              .playingPlan,
          '');
    });
  });

  group('MidiGenerator with a plan', () {
    final gen = MidiGenerator.forTest();

    test('lays out six passes, folding each onto the written order', () {
      final written = gen.generate(_round(), 60);
      final planned = gen.generate(_round(), 60, plan: _sixTimes);
      expect(written.measureNumbers.length, 8);
      expect(written.isPlanned, isFalse);
      expect(planned.measureNumbers,
          [for (var p = 0; p < 6; p++) ...[1, 2, 3, 4]]);
      expect(planned.totalDurationSeconds, 6 * 12.0);
      expect(planned.passOfSlot,
          [for (var p = 0; p < 6; p++) ...[p, p, p, p]]);
      // The k-th time round a bar is its (k mod 2)-th written occurrence.
      expect(planned.writtenIndexOfSlot, [
        for (var p = 0; p < 6; p++) ...[
          for (var b = 0; b < 4; b++) (p.isOdd ? 4 : 0) + b
        ]
      ]);
      final last = planned.highlightEvents.last;
      expect(last.measureNumber, 4);
      expect(last.slot, 23);
      expect(last.performanceIndex, 7);
    });

    test('as written, slot and performance index agree', () {
      final d = gen.generate(_round(), 60, plan: PlayingPlan.asWritten);
      expect(d.isPlanned, isFalse);
      for (final e in d.highlightEvents) {
        expect(e.slot, e.performanceIndex);
      }
    });
  });

  group('the cursor across passes', () {
    late _FakeClockPlaybackService service;

    setUp(() async {
      service = _FakeClockPlaybackService(MidiGenerator.forTest())
        ..plan = _sixTimes;
      await service.loadPieceAtBpm(_round(), 60);
    });

    tearDown(() => service.dispose());

    testWidgets('goes round the written bars once per pass', (tester) async {
      service.play(fromMeasure: 1);
      final seen = <(int, int)>[];
      for (var t = 0.5; t < 72; t += 3) {
        service.fakeSeconds = t;
        await tester.pump(const Duration(milliseconds: 50));
        final ev = service.currentHighlightNotifier.value!;
        seen.add((ev.measureNumber, ev.slot));
      }
      expect(seen, [for (var s = 0; s < 24; s++) (s % 4 + 1, s)]);
      service.stop();
    });

    testWidgets('a bar asked for after Stop plays in the pass being heard',
        (tester) async {
      service.play(fromMeasure: 1);
      service.fakeSeconds = 12.0 * 3 + 7.5; // pass 4, bar 3
      await tester.pump(const Duration(milliseconds: 50));
      expect(service.currentHighlightNotifier.value!.slot, 14);
      service.stopKeepingPass();
      expect(service.currentHighlightNotifier.value, isNull,
          reason: 'the pass is remembered, not read off a left-over cursor');

      // Bar 2 as written (the first time through, index 1): pass 4 still.
      expect(service.startOffsetFor(fromMeasure: 2, fromIndex: 1),
          12.0 * 3 + 3);
      service.play(fromMeasure: 2, toMeasure: 3, fromIndex: 1, toIndex: 2);
      expect(service.startOffsetSeconds, 12.0 * 3 + 3);
      // The selection ends after bar 3 of that same pass.
      expect(service.selectionEnd, 12.0 * 3 + 9);
      service.stop();
    });

    testWidgets('Stop leaves no cursor behind, and the hard stop forgets the pass',
        (tester) async {
      // A cursor left on the bar a stop was in misled every reader of it:
      // the chord-melody panel ignored taps on other bars.
      service.play(fromMeasure: 1);
      service.fakeSeconds = 12.0 * 3 + 7.5; // pass 4, bar 3
      await tester.pump(const Duration(milliseconds: 50));
      service.stopKeepingPass();
      expect(service.playbackState, PlaybackState.stopped);
      expect(service.currentHighlightNotifier.value, isNull);
      expect(service.currentMeasureNotifier.value, isNull);
      // stop() (a source switch, a bar edit) starts over on the first pass.
      service.stop();
      expect(service.startOffsetFor(fromMeasure: 2, fromIndex: 1), 3.0);
    });

    test('from a stop, the first pass', () {
      service.play(fromMeasure: 3);
      expect(service.startOffsetSeconds, 6.0);
      service.stop();
    });

    test('slotForBar falls back to the written occurrence, then the bar', () {
      final d = MidiGenerator.forTest().generate(_round(), 60, plan: _sixTimes);
      // No pass known: the written pin's first slot (bar 2's second written
      // occurrence is index 5, first played at slot 5).
      expect(PlaybackServiceBase.slotForBar(d, 2, 5, -1), 5);
      expect(PlaybackServiceBase.slotForBar(d, 2, -1, -1), 1);
      expect(PlaybackServiceBase.slotForBar(d, 2, -1, 4), 17);
      expect(PlaybackServiceBase.slotForBar(d, 9, -1, 2), -1);
    });
  });
}
