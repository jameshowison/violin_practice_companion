import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:violin_practice_companion/models/alignment_hints.dart';
import 'package:violin_practice_companion/models/piece_media.dart';
import 'package:violin_practice_companion/screens/recording_alignment_screen.dart';
import 'package:violin_practice_companion/services/media_transport.dart';
import 'package:violin_practice_companion/services/providers.dart';
import 'package:violin_practice_companion/services/recording_loudness.dart';
import 'package:violin_practice_companion/services/trim_window.dart';

class _FakeTransport implements MediaTransport {
  final seeks = <double>[];
  int plays = 0, pauses = 0;
  Duration _pos = Duration.zero;
  bool _playing = false;

  @override
  Future<void> seek(Duration position) async {
    seeks.add(position.inMilliseconds / 1000);
    _pos = position;
  }

  @override
  Future<void> seekFresh(Duration position) => seek(position);
  @override
  Future<void> play() async {
    plays++;
    _playing = true;
  }

  @override
  Future<void> pause() async {
    pauses++;
    _playing = false;
  }

  @override
  Future<void> setSource(
      {String? asset, String? file, Duration? end, Duration? initialPosition}) async {}
  @override
  Future<void> setSpeed(double speed) async {}
  @override
  Duration get position => _pos;
  @override
  Duration? get duration => const Duration(seconds: 60);
  @override
  bool get playing => _playing;
  @override
  bool get completed => false;
  @override
  bool get failed => false;
  @override
  Stream<void> get changes => const Stream.empty();
  @override
  ValueListenable<VideoPicture?> get picture => ValueNotifier(null);
  @override
  Future<void> dispose() async {}
}

class _FakeActions extends MediaActions {
  _FakeActions(super.ref);
  final calls = <({double? start, double? end})>[];
  final plans = <PlayingPlan?>[];

  /// The medium each setter was given, in order.
  final given = <PieceMedia>[];

  @override
  Future<void> setContentWindow(String pieceId, PieceMedia media,
      {double? startSeconds, double? endSeconds}) async {
    given.add(media);
    calls.add((start: startSeconds, end: endSeconds));
  }

  @override
  Future<void> setPlayingPlan(
      String pieceId, PieceMedia media, PlayingPlan? plan) async {
    given.add(media);
    plans.add(plan);
  }

  final hints = <AlignmentHints?>[];

  final timings = <String?>[];

  @override
  Future<void> setTimingFrom(
      String pieceId, PieceMedia media, String? fromId) async {
    given.add(media);
    timings.add(fromId);
  }

  @override
  Future<void> setAlignmentHints(
      String pieceId, PieceMedia media, AlignmentHints? hints) async {
    given.add(media);
    this.hints.add(hints);
  }
}

PieceMedia _media(
        {double? start,
        double? end,
        PlayingPlan? plan,
        AlignmentHints? hints}) =>
    PieceMedia(
      id: 'imp1',
      label: 'Teacher',
      kind: MediaKind.imported,
      alignmentKey: 'imp1',
      audio: const MediaRef.appFile('media/p/imp1/a.m4a'),
      analysis: const MediaRef.appFile('media/p/imp1/a.m4a'),
      contentStartSeconds: start,
      contentEndSeconds: end,
      playingPlan: plan,
      alignmentHints: hints,
    );

final _envelope = LoudnessEnvelope(
  levels: Float32List.fromList(List.filled(3000, 0.5)),
  hopSeconds: 0.02,
  durationSeconds: 60,
  snapPoints: const [10.0],
);

double _secondsOf(WidgetTester tester, String key) {
  final text = tester.widget<Text>(find.byKey(Key(key))).data!;
  final parts = text.split(':');
  return int.parse(parts[0]) * 60 + double.parse(parts[1]);
}

NoteEvent _whole() => const NoteEvent(
      pitch: 'A4',
      midiNumber: 69,
      octave: 4,
      noteValue: NoteValue.whole,
      dotted: false,
      isRest: false,
    );

ParsedPiece _piece(List<Measure> measures) => ParsedPiece(
      keySignature: 'C',
      keyFifths: 0,
      keyMode: KeyMode.major,
      beatsPerMeasure: 4,
      measures: measures,
    );

/// A round written to play twice (one :| at bar 4), as I Love The
/// Mountains is (16 bars there).
ParsedPiece _round() => _piece([
      for (var b = 1; b <= 4; b++)
        Measure(number: b, notes: [_whole()], repeatEnd: b == 4),
    ]);

/// `|: 1 2 [1 3 :| [2 4` then 5.
ParsedPiece _endings() => _piece([
      Measure(number: 1, notes: [_whole()], repeatStart: true),
      Measure(number: 2, notes: [_whole()]),
      Measure(number: 3, notes: [_whole()], endings: {1}, repeatEnd: true),
      Measure(number: 4, notes: [_whole()], endings: {2}),
      Measure(number: 5, notes: [_whole()]),
    ]);

void main() {
  late _FakeTransport transport;
  _FakeActions? actions;
  AlignmentOutcome? popped;

  Future<void> open(WidgetTester tester,
      {PieceMedia? media,
      ParsedPiece? piece,
      TargetPlatform platform = TargetPlatform.iOS,
      bool unfold = true,
      List<PieceMedia>? others,
      Map<String, double> seconds = const {}}) async {
    tester.view.physicalSize = const Size(750, 1334); // iPhone SE, 2x
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    transport = _FakeTransport();
    popped = null;
    actions = null;
    await tester.pumpWidget(ProviderScope(
      overrides: [
        mediaActionsProvider.overrideWith((ref) => actions = _FakeActions(ref)),
        if (others != null)
          pieceMediaProvider('p')
              .overrideWith((ref) async => [media ?? _media(), ...others]),
      ],
      child: MaterialApp(
        theme: ThemeData(platform: platform),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () async {
                  popped = await Navigator.of(context)
                      .push<AlignmentOutcome>(
                    MaterialPageRoute(
                      builder: (_) => RecordingAlignmentScreen(
                        pieceId: 'p',
                        media: media ?? _media(),
                        piece: piece,
                        loadEnvelope: (m) async => seconds[m.id] == null
                            ? _envelope
                            : LoudnessEnvelope(
                                levels: _envelope.levels,
                                hopSeconds: _envelope.hopSeconds,
                                durationSeconds: seconds[m.id]!,
                              ),
                        openTransport: (_) async => transport,
                      ),
                    ),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    // Unfold "Advanced alignment tweaks…" unless it opened unfolded.
    final fold = find.byKey(const Key('align_advanced'));
    if (unfold &&
        fold.evaluate().isNotEmpty &&
        find.byKey(const Key('repeats_summary')).evaluate().isEmpty) {
      await tester.ensureVisible(fold);
      await tester.tap(fold);
      await tester.pumpAndSettle();
    }
  }

  Future<void> settle(WidgetTester tester) async {
    // Let any audition run out, so its timer stops.
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  }

  testWidgets('opens on the whole recording, fitting an iPhone SE',
      (tester) async {
    await open(tester);
    expect(tester.takeException(), isNull);
    expect(_secondsOf(tester, 'trim_start_value'), 0);
    expect(_secondsOf(tester, 'trim_end_value'), 60);
    expect(find.byKey(const Key('trim_reset')), findsOneWidget);
    expect(find.byKey(const Key('trim_play')), findsOneWidget);
  });

  testWidgets('dragging the start tab moves the start, seeks and plays there',
      (tester) async {
    await open(tester);
    final strip = tester.getRect(find.byKey(const Key('trim_strip')));
    const pad = 44.0;
    final perPixel = 60 / (strip.width - 2 * pad);
    await tester.dragFrom(
        tester.getCenter(find.byKey(const Key('trim_tab_start'))),
        const Offset(100, 0));
    await tester.pump();
    final start = _secondsOf(tester, 'trim_start_value');
    expect(start, closeTo(100 * perPixel, 0.3));
    expect(transport.seeks, isNotEmpty);
    expect(transport.plays, greaterThan(0));
    // Let go: plays the kept part from its start.
    expect(transport.seeks.last, closeTo(start, 0.06));
    await settle(tester);
  });

  testWidgets('the end clamps at the minimum gap after the start',
      (tester) async {
    await open(tester, media: _media(start: 20));
    await tester.dragFrom(
        tester.getCenter(find.byKey(const Key('trim_tab_end'))),
        const Offset(-1000, 0));
    await tester.pump();
    expect(_secondsOf(tester, 'trim_end_value'), 20 + TrimWindow.minGap);
    // And the start can't pass the end.
    await tester.dragFrom(
        tester.getCenter(find.byKey(const Key('trim_tab_start'))),
        const Offset(1000, 0));
    await tester.pump();
    expect(_secondsOf(tester, 'trim_start_value'), 20);
    await settle(tester);
  });

  testWidgets('an edge near an onset snaps onto it, with a selection haptic',
      (tester) async {
    final haptics = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform, (call) async {
      if (call.method == 'HapticFeedback.vibrate') {
        haptics.add(call.arguments as String);
      }
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));
    await open(tester, media: _media(start: 9.8));
    final gesture = await tester.startGesture(
        tester.getCenter(find.byKey(const Key('trim_tab_start'))));
    // Past the touch slop, then back to just past the onset.
    await gesture.moveBy(const Offset(30, 0));
    await tester.pump();
    await gesture.moveBy(const Offset(-29, 0));
    await tester.pump();
    expect(_secondsOf(tester, 'trim_start_value'), 10.0);
    expect(find.text('START · on a note'), findsOneWidget);
    expect(haptics, contains('HapticFeedbackType.selectionClick'));
    await gesture.up();
    await settle(tester);
  });

  testWidgets('nudge buttons move an edge by exactly their step',
      (tester) async {
    await open(tester, media: _media(start: 5, end: 30));
    await tester.tap(find.byKey(const Key('trim_nudge_start_0.1')));
    await tester.tap(find.byKey(const Key('trim_nudge_start_0.1')));
    await tester.tap(find.byKey(const Key('trim_nudge_start_1.0')));
    await tester.pump();
    expect(_secondsOf(tester, 'trim_start_value'), closeTo(6.2, 1e-9));
    await tester.tap(find.byKey(const Key('trim_nudge_end_-1.0')));
    await tester.pump();
    expect(_secondsOf(tester, 'trim_end_value'), 29);
    await settle(tester);
  });

  testWidgets('Realign saves the window through setContentWindow',
      (tester) async {
    await open(tester, media: _media(end: 50));
    await tester.tap(find.byKey(const Key('trim_nudge_start_1.0')));
    await tester.tap(find.byKey(const Key('trim_nudge_start_1.0')));
    await tester.tap(find.byKey(const Key('trim_nudge_end_0.1')));
    await tester.pump();
    await tester.tap(find.text('Realign'));
    await tester.pumpAndSettle();
    expect(actions!.calls, [(start: 2.0, end: 50.1)]);
    expect(actions!.plans, isEmpty);
    expect(popped, AlignmentOutcome.saved);
  });

  testWidgets('Reset to whole recording clears both ends', (tester) async {
    await open(tester, media: _media(start: 5, end: 40));
    await tester.tap(find.byKey(const Key('trim_reset')));
    await tester.pump();
    expect(_secondsOf(tester, 'trim_start_value'), 0);
    expect(_secondsOf(tester, 'trim_end_value'), 60);
    await tester.tap(find.byKey(const Key('align_realign')));
    await tester.pumpAndSettle();
    expect(actions!.calls, [(start: null, end: null)]);
    expect(popped, AlignmentOutcome.saved);
  });

  testWidgets('nothing changed: no save, a realign as it stands',
      (tester) async {
    await open(tester, media: _media(start: 5, end: 40));
    await tester.tap(find.byKey(const Key('align_realign')));
    await tester.pumpAndSettle();
    expect(actions?.calls ?? const [], isEmpty);
    expect(popped, AlignmentOutcome.realignAsIs);
  });

  testWidgets('iOS: Cancel and Realign as text', (tester) async {
    await open(tester);
    expect(find.text('Cancel'), findsOneWidget);
    expect(find.text('Realign'), findsOneWidget);
    await tester.tap(find.byKey(const Key('align_cancel')));
    await tester.pumpAndSettle();
    expect(popped, isNull);
  });

  testWidgets('Android: a close button and Realign, same controls',
      (tester) async {
    await open(tester, platform: TargetPlatform.android);
    expect(tester.takeException(), isNull);
    expect(find.byIcon(Icons.close), findsOneWidget);
    expect(find.text('Realign'), findsOneWidget);
    await tester.tap(find.byKey(const Key('trim_nudge_start_1.0')));
    await tester.pump();
    await tester.tap(find.text('Realign'));
    await tester.pumpAndSettle();
    expect(actions!.calls, [(start: 1.0, end: null)]);
  });

  testWidgets('play from start seeks to the start edge and plays',
      (tester) async {
    await open(tester, media: _media(start: 12));
    transport.seeks.clear();
    await tester.tap(find.byKey(const Key('trim_play_from_start')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(transport.seeks.last, 12);
    expect(transport.plays, greaterThan(0));
    await tester.tap(find.byKey(const Key('trim_play')));
    await tester.pump();
    expect(transport.pauses, greaterThan(0));
    await settle(tester);
  });

  /// Opens "Custom repeat structure…" from the alignment screen.
  Future<void> openCustom(WidgetTester tester) async {
    await tester.ensureVisible(find.byKey(const Key('repeats_custom')));
    await tester.tap(find.byKey(const Key('repeats_custom')));
    await tester.pumpAndSettle();
  }

  Future<void> tick(WidgetTester tester, RecordingDifference d) async {
    final f = find.byKey(Key('diff_${d.name}'));
    await tester.ensureVisible(f);
    await tester.tap(f);
    await tester.pumpAndSettle();
  }

  Future<void> tapKey(WidgetTester tester, String key) async {
    await tester.ensureVisible(find.byKey(Key(key)));
    await tester.tap(find.byKey(Key(key)));
    await tester.pumpAndSettle();
  }

  String textOf(WidgetTester tester, String key) =>
      tester.widget<Text>(find.byKey(Key(key))).data!;

  group('repeats, folded', () {
    testWidgets('folded under Advanced alignment tweaks until asked',
        (tester) async {
      await open(tester, piece: _round(), unfold: false);
      expect(find.byKey(const Key('repeats_summary')), findsNothing);
      await tester.ensureVisible(find.byKey(const Key('align_advanced')));
      await tester.tap(find.byKey(const Key('align_advanced')));
      await tester.pumpAndSettle();
      expect(textOf(tester, 'repeats_summary_title'),
          'Plays the repeats as the score does');
      expect(tester.takeException(), isNull);
    });

    testWidgets('opens unfolded when the recording differs',
        (tester) async {
      await open(tester,
          piece: _round(),
          unfold: false,
          media: _media(plan: const PlayingPlan(repeatTimes: {4: 1})));
      expect(find.byKey(const Key('repeats_summary')), findsOneWidget);
    });

    testWidgets('as written: one line saying so, no steppers',
        (tester) async {
      await open(tester, piece: _round());
      expect(textOf(tester, 'repeats_summary_title'),
          'Plays the repeats as the score does');
      expect(textOf(tester, 'repeats_summary_line'), 'Bars 1–4 twice');
      expect(find.byKey(const Key('repeat_4_minus')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a piece with no repeats says the tune', (tester) async {
      await open(tester, piece: _piece([
        for (var b = 1; b <= 3; b++) Measure(number: b, notes: [_whole()]),
      ]));
      expect(textOf(tester, 'repeats_summary_title'),
          'Plays the tune as the score does');
      await openCustom(tester);
      // Nothing to skip or count: those two choices aren't offered.
      expect(find.byKey(const Key('diff_skipsRepeats')), findsNothing);
      expect(find.byKey(const Key('diff_partCount')), findsNothing);
      expect(find.byKey(const Key('diff_wholeMore')), findsOneWidget);
    });

    testWidgets('a stored plan opens with its choice ticked', (tester) async {
      await open(tester,
          piece: _round(),
          media: _media(plan: const PlayingPlan(repeatTimes: {4: 6})));
      expect(textOf(tester, 'repeats_summary_title'), 'Bars 1–4 6 times');
      await openCustom(tester);
      final box = tester.widget<CheckboxListTile>(
          find.byKey(const Key('diff_partCount')));
      expect(box.value, isTrue);
      expect(textOf(tester, 'repeat_4_times'), '6×');
    });

    testWidgets('skipping the repeats, and unticking it, puts the counts '
        'back', (tester) async {
      await open(tester, piece: _round());
      await openCustom(tester);
      await tick(tester, RecordingDifference.skipsRepeats);
      expect(textOf(tester, 'repeats_follows'), 'Bars 1–4 once');
      await tick(tester, RecordingDifference.skipsRepeats);
      expect(textOf(tester, 'repeats_follows'), 'Bars 1–4 twice');
      await tick(tester, RecordingDifference.wholeMore);
      expect(textOf(tester, 'repeats_follows'),
          'Bars 1–4 twice, the whole tune twice');
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(textOf(tester, 'repeats_summary_title'),
          'Bars 1–4 twice, the whole tune twice');
      await tester.tap(find.byKey(const Key('align_realign')));
      await tester.pumpAndSettle();
      expect(actions!.plans, [const PlayingPlan(passes: 2)]);
      expect(actions!.hints.single!.differences,
          {RecordingDifference.wholeMore});
      expect(popped, AlignmentOutcome.saved);
    });

    testWidgets('words alone are kept without a realign', (tester) async {
      await open(tester, piece: _round());
      await openCustom(tester);
      await tick(tester, RecordingDifference.other);
      await tester.enterText(find.byKey(const Key('diff_other_text')),
          '  The piano plays 4 bars first  ');
      await tester.pump();
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(textOf(tester, 'repeats_summary_line'),
          '“The piano plays 4 bars first”');
      await tester.tap(find.byKey(const Key('align_realign')));
      await tester.pumpAndSettle();
      expect(actions!.plans, isEmpty);
      expect(actions!.hints.single,
          const AlignmentHints(
              differences: {RecordingDifference.other},
              notes: 'The piano plays 4 bars first'));
      expect(popped, AlignmentOutcome.realignAsIs);
    });

    testWidgets('Cancel throws the custom structure away', (tester) async {
      await open(tester, piece: _round());
      await openCustom(tester);
      await tick(tester, RecordingDifference.skipsRepeats);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('align_cancel')));
      await tester.pumpAndSettle();
      expect(actions, isNull);
      expect(popped, isNull);
    });
  });

  group('what the recording plays, and practice', () {
    for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
      testWidgets('${platform.name}: recorded once, practised twice as the '
          'score does (preselected), saved with the window', (tester) async {
        await open(tester, piece: _round(), platform: platform);
        expect(tester.takeException(), isNull);
        // The strip and its tabs stay near the top of an iPhone SE.
        expect(tester.getRect(find.byKey(const Key('trim_strip'))).bottom,
            lessThan(667 / 2));
        await openCustom(tester);
        await tick(tester, RecordingDifference.partCount);
        expect(find.byKey(const Key('align_reuse_line')), findsNothing);

        await tapKey(tester, 'repeat_4_minus');
        expect(textOf(tester, 'repeat_4_times'), '1×');
        expect(textOf(tester, 'align_reuse_line'),
            'The score plays bars 1–4 2×. When practising:');
        expect(find.text('Play this recording 2×, as the score does'),
            findsOneWidget);
        final group = tester.widget<RadioGroup<bool>>(
            find.byType(RadioGroup<bool>));
        expect(group.groupValue, isTrue);
        expect(tester.takeException(), isNull);
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(textOf(tester, 'repeats_summary_line'),
            'practised as the score does');

        await tester.ensureVisible(find.byKey(const Key('trim_nudge_end_-1.0')));
        await tester.tap(find.byKey(const Key('trim_nudge_end_-1.0')));
        await tester.pump();
        await tester.tap(find.byKey(const Key('align_realign')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        const plan =
            PlayingPlan(repeatTimes: {4: 1}, practiceTimes: {4: 2});
        expect(actions!.plans, [plan]);
        expect(actions!.calls, [(start: null, end: 59.0)]);
        // The window is set on the medium that already carries the plan.
        expect(actions!.given.last.playingPlan, plan);
        expect(popped, AlignmentOutcome.saved);
      });
    }

    testWidgets('"as recorded" stores no practice count', (tester) async {
      await open(tester, piece: _round());
      await openCustom(tester);
      await tick(tester, RecordingDifference.partCount);
      await tapKey(tester, 'repeat_4_minus');
      await tapKey(tester, 'align_reuse_recorded');
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('align_realign')));
      await tester.pumpAndSettle();
      expect(actions!.plans, [const PlayingPlan(repeatTimes: {4: 1})]);
    });

    testWidgets('a stored "as recorded" opens as it was', (tester) async {
      await open(tester,
          piece: _round(),
          media: _media(plan: const PlayingPlan(repeatTimes: {4: 1})));
      await openCustom(tester);
      final group =
          tester.widget<RadioGroup<bool>>(find.byType(RadioGroup<bool>));
      expect(group.groupValue, isFalse);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('align_realign')));
      await tester.pumpAndSettle();
      // The choice ticked to show the stored plan is now said, as a hint.
      expect(actions!.plans, isEmpty);
      expect(popped, AlignmentOutcome.realignAsIs);
    });

    testWidgets('played more times than written: no practice choice',
        (tester) async {
      await open(tester,
          piece: _round(),
          media: _media(plan: const PlayingPlan(repeatTimes: {4: 6})));
      await openCustom(tester);
      expect(textOf(tester, 'repeat_4_times'), '6×');
      expect(find.byKey(const Key('align_reuse_line')), findsNothing);
      expect(find.byType(RadioGroup<bool>), findsNothing);
    });

    for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
      testWidgets('${platform.name}: endings recorded once are refused',
          (tester) async {
        await open(tester, piece: _endings(), platform: platform);
        await openCustom(tester);
        await tick(tester, RecordingDifference.partCount);
        await tapKey(tester, 'repeat_3_minus');
        expect(tester.takeException(), isNull);
        expect(find.byType(RadioGroup<bool>), findsNothing);
        expect(
            textOf(tester, 'align_reuse_refused_3'),
            "This recording doesn't play the first ending of bars 1–3, so it "
            "can't be repeated.");
        await tester.pageBack();
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('align_realign')));
        await tester.pumpAndSettle();
        expect(actions!.plans, [const PlayingPlan(repeatTimes: {3: 1})]);
      });
    }

    testWidgets('a bundled track: just the explanation and Realign',
        (tester) async {
      await open(tester,
          piece: _round(),
          media: const PieceMedia(
            id: 'bundled',
            label: 'Backing',
            kind: MediaKind.bundled,
            alignmentKey: 'bundled',
            audio: MediaRef.asset('assets/x.mp3'),
          ));
      expect(find.byKey(const Key('trim_strip')), findsNothing);
      expect(find.byKey(const Key('repeats_custom')), findsNothing);
      await tester.tap(find.byKey(const Key('align_realign')));
      await tester.pumpAndSettle();
      expect(popped, AlignmentOutcome.realignAsIs);
    });
  });

  group('timing from the same session', () {
    final melody = PieceMedia(
      id: 'mel',
      label: 'Melody 60 bpm',
      kind: MediaKind.imported,
      alignmentKey: 'mel',
      audio: const MediaRef.appFile('media/p/mel/a.mp3'),
      analysis: const MediaRef.appFile('media/p/mel/a.mp3'),
    );

    testWidgets('no other recording: no timing section', (tester) async {
      await open(tester, others: const []);
      expect(find.byKey(const Key('align_timing_from')), findsNothing);
    });

    testWidgets('picking the melody track suggests the passes and saves both',
        (tester) async {
      // A 60 s backing track beside a 22 s melody track: three times.
      await open(tester, others: [melody], seconds: {'mel': 22});
      final pick = find.byKey(const Key('align_timing_from'));
      await tester.ensureVisible(pick);
      await tester.tap(pick);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Melody 60 bpm').last);
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(find.byKey(const Key('align_timing_passes'))).data,
          'Plays the tune 3 times');
      await tester.ensureVisible(find.byKey(const Key('align_timing_fewer')));
      await tester.tap(find.byKey(const Key('align_timing_fewer')));
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(find.byKey(const Key('align_timing_passes'))).data,
          'Plays the tune twice');
      await tester.tap(find.byKey(const Key('align_realign')));
      await settle(tester);
      expect(actions!.timings, ['mel']);
      expect(actions!.plans, [const PlayingPlan(passes: 2)]);
      // The plan is saved on the medium with the timing already set.
      expect(actions!.given.last.timingFrom, 'mel');
      expect(popped, AlignmentOutcome.saved);
    });
  });
}
