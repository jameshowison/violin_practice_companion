// Practice reusing a recording's pass (PlayingPlan.practiceTimes,
// docs/plan.md §10.1): the cursor follows the score as written while the
// player seeks back to the recording's one pass at the :| seam.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:score_sync/score_sync.dart';
import 'package:violin_practice_companion/models/piece_media.dart';
import 'package:violin_practice_companion/services/media_playback_service.dart';
import 'package:violin_practice_companion/services/media_transport.dart';
import 'package:violin_practice_companion/services/midi_generator.dart';
import 'package:violin_practice_companion/services/playback_service_base.dart';
import 'package:violin_practice_companion/services/practice_seams.dart';

/// A player whose position the test moves by hand.
class _FakeTransport implements MediaTransport {
  final _changes = StreamController<void>.broadcast();
  final seeks = <double>[];
  final freshSeeks = <double>[];
  final ends = <double?>[];
  double pos = 0;
  bool _playing = false;
  bool _completed = false;

  void moveTo(double seconds) => pos = seconds;

  /// Stops at the clip end, as the native player does, and says so.
  void complete() {
    pos = ends.isEmpty || ends.last == null ? pos : ends.last!;
    _completed = true;
    _changes.add(null);
  }

  @override
  Future<void> setSource(
      {String? asset,
      String? file,
      Duration? end,
      Duration? initialPosition}) async {
    ends.add(end == null ? null : end.inMicroseconds / 1e6);
    _completed = false;
    if (initialPosition != null) pos = initialPosition.inMicroseconds / 1e6;
  }

  @override
  Future<void> seek(Duration position) async {
    seeks.add(position.inMicroseconds / 1e6);
    pos = position.inMicroseconds / 1e6;
    _completed = false;
  }

  @override
  Future<void> seekFresh(Duration position) async {
    freshSeeks.add(position.inMicroseconds / 1e6);
    await seek(position);
  }

  @override
  Future<void> play() async => _playing = true;
  @override
  Future<void> pause() async => _playing = false;
  @override
  Future<void> setSpeed(double speed) async {}
  @override
  Duration get position => Duration(microseconds: (pos * 1e6).round());
  @override
  Duration? get duration => const Duration(seconds: 40);
  @override
  bool get playing => _playing;
  @override
  bool get completed => _completed;
  @override
  bool get failed => false;
  @override
  Stream<void> get changes => _changes.stream;
  @override
  ValueListenable<VideoPicture?> get picture => ValueNotifier(null);
  @override
  Future<void> dispose() async {}
}

NoteEvent _quarter(int midi) => NoteEvent(
      pitch: 'X',
      midiNumber: midi,
      octave: 4,
      noteValue: NoteValue.quarter,
      dotted: false,
      isRest: false,
    );

/// A 4-bar round with one `:|` at bar 4. Three quarters a bar at 60 bpm:
/// each bar 3 s, a pass 12 s.
ParsedPiece _round() => ParsedPiece(
      keySignature: 'C',
      keyFifths: 0,
      keyMode: KeyMode.major,
      beatsPerMeasure: 3,
      measures: [
        for (var b = 1; b <= 4; b++)
          Measure(
            number: b,
            notes: [_quarter(60 + b), _quarter(64 + b), _quarter(67 + b)],
            repeatEnd: b == 4,
          ),
      ],
    );

/// Recorded once (a 10 s intro, then the one pass, 12 s), practised twice.
const _onceTwice = PlayingPlan(repeatTimes: {4: 1}, practiceTimes: {4: 2});
const _anchors = [ScoreAudioAnchor(0, 10), ScoreAudioAnchor(12000, 22)];

PieceMedia _media(PlayingPlan plan) => PieceMedia(
      id: 'ilm',
      label: 'Mountains',
      kind: MediaKind.imported,
      alignmentKey: 'ilm',
      playingPlan: plan,
    );

void main() {
  group('PracticeSeams.build', () {
    final gen = MidiGenerator.forTest();
    final practice = gen.generate(_round(), 60);
    final recorded = gen.generate(_round(), 60, plan: _onceTwice);

    test('one pass practised twice: two segments on the same pass', () {
      final s = PracticeSeams.build(
          practice, recorded, [0, 1, 2, 3, 0, 1, 2, 3])!;
      expect(s.segments, [
        (practiceStart: 0.0, practiceEnd: 12.0, recordedStart: 0.0),
        (practiceStart: 12.0, practiceEnd: 24.0, recordedStart: 0.0),
      ]);
      expect(s.indexAt(12), 1);
      expect(s.indexAt(12, end: true), 0);
      expect(s.toRecorded(19.5, 1), 7.5);
      expect(s.recordedEnd(0), 12);
    });

    test('the identity is no reuse', () {
      final written = gen.generate(_round(), 60);
      expect(
          PracticeSeams.build(
              written, written, [for (var i = 0; i < 8; i++) i]),
          isNull);
    });
  });

  group('playback across the seam', () {
    late _FakeTransport player;
    late MediaPlaybackService service;

    Future<void> load(PlayingPlan plan) async {
      player = _FakeTransport();
      service = MediaPlaybackService(MidiGenerator.forTest(),
          heardDelay: () => 0, transport: player);
      await service.debugLoad(
          piece: _round(),
          media: _media(plan),
          anchors: _anchors,
          generationBpm: 60);
    }

    Future<void> at(WidgetTester tester, double audioSec) async {
      player.moveTo(audioSec);
      service.debugTick();
      await tester.pump(const Duration(milliseconds: 1));
    }

    ({int bar, int slot}) cursor() {
      final e = service.currentHighlightNotifier.value!;
      return (bar: e.measureNumber, slot: e.slot);
    }

    Future<void> finish(WidgetTester tester) async {
      service.stop();
      await tester.pump(const Duration(seconds: 5));
      service.dispose();
    }

    testWidgets('the cursor goes on to bar 1 of pass 2 while the audio seeks '
        'back', (tester) async {
      await load(_onceTwice);
      expect(service.reusesPasses, isTrue);
      // Practice lays out the score as written: two passes.
      expect(service.highlightEvents.last.slot, 7);

      service.play(fromMeasure: 1);
      await tester.pump(const Duration(milliseconds: 1));
      // From the top: the intro plays, and the player stops at the seam.
      expect(player.pos, 0);
      expect(player.ends.last, 22);

      await at(tester, 17.5);
      expect(cursor(), (bar: 3, slot: 2));

      player.complete();
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump(const Duration(milliseconds: 1));
      // Back to the pass's start, unclipped now (the last segment).
      expect(player.pos, 10);
      expect(player.ends.last, isNull);
      service.debugTick();
      expect(cursor(), (bar: 1, slot: 4));

      await at(tester, 17.5);
      expect(cursor(), (bar: 3, slot: 6));
      expect(service.playbackState, PlaybackState.playing);
      await finish(tester);
    });

    testWidgets('a looped selection across the seam goes round both sides',
        (tester) async {
      await load(_onceTwice);
      service.loopEnabled = true;
      // Bar 3 of pass 1 to bar 2 of pass 2: practice 6–18 s.
      service.play(fromMeasure: 3, fromIndex: 2, toMeasure: 2, toIndex: 5);
      await tester.pump(const Duration(milliseconds: 1));
      expect(service.startOffsetSeconds, 6);
      expect(player.pos, 16);
      expect(player.ends.last, 22); // the seam first

      player.complete();
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump(const Duration(milliseconds: 1));
      expect(player.pos, 10);
      expect(player.ends.last, 16); // then the selection's end, bar 2's
      service.debugTick();
      expect(cursor(), (bar: 1, slot: 4));

      await at(tester, 14.5);
      expect(cursor(), (bar: 2, slot: 5));

      player.complete();
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump(const Duration(milliseconds: 1));
      // Round again: from bar 3 of pass 1, clipped at the seam again.
      expect(service.loopPassNotifier.value, 1);
      expect(player.pos, 16);
      expect(player.ends.last, 22);
      service.debugTick();
      expect(cursor(), (bar: 3, slot: 2));
      await finish(tester);
    });

    testWidgets('a bar of pass 2 starts in the recording\'s one pass',
        (tester) async {
      await load(_onceTwice);
      service.play(fromMeasure: 2, fromIndex: 5);
      await tester.pump(const Duration(milliseconds: 1));
      expect(service.startOffsetSeconds, 15);
      expect(player.pos, 13);
      expect(service.debugClipEndAudioSec, isNull);
      await at(tester, 13.5);
      expect(cursor(), (bar: 2, slot: 5));
      await finish(tester);
    });

    testWidgets('played as recorded, nothing seeks', (tester) async {
      await load(const PlayingPlan(repeatTimes: {4: 1}));
      expect(service.reusesPasses, isFalse);
      expect(service.highlightEvents.last.slot, 3);
      service.play(fromMeasure: 1);
      await tester.pump(const Duration(milliseconds: 1));
      expect(service.debugClipEndAudioSec, isNull);
      expect(player.freshSeeks, isEmpty);
      await at(tester, 17.5);
      expect(cursor(), (bar: 3, slot: 2));
      await finish(tester);
    });
  });
  // A noise cut off the start (a button push) and a tail cut off the end.
  group('a trimmed recording', () {
    late _FakeTransport player;
    late MediaPlaybackService service;

    Future<void> load(List<ScoreAudioAnchor> anchors) async {
      player = _FakeTransport();
      service = MediaPlaybackService(MidiGenerator.forTest(),
          heardDelay: () => 0, transport: player);
      await service.debugLoad(
          piece: _round(),
          media: _media(PlayingPlan.asWritten)
              .withContentWindow(startSeconds: 1.2, endSeconds: 30),
          anchors: anchors,
          generationBpm: 60);
    }

    Future<void> finish(WidgetTester tester) async {
      service.stop();
      await tester.pump(const Duration(seconds: 5));
      service.dispose();
    }

    testWidgets('aligned: the whole piece plays the trim only',
        (tester) async {
      await load(const [ScoreAudioAnchor(0, 10), ScoreAudioAnchor(24000, 22)]);
      service.play(fromMeasure: 1);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump(const Duration(milliseconds: 1));
      expect(player.pos, 1.2);
      expect(player.ends.last, 30);
      await finish(tester);
    });

    testWidgets('unaligned (an orchestra, a piano part): the trim still holds',
        (tester) async {
      await load(const []);
      expect(service.isAligned, isFalse);
      service.play(fromMeasure: 1);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump(const Duration(milliseconds: 1));
      expect(player.pos, 1.2);
      expect(player.ends.last, 30);
      await finish(tester);
    });
  });
}
