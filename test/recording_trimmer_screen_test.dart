import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:violin_practice_companion/models/piece_media.dart';
import 'package:violin_practice_companion/screens/recording_trimmer_screen.dart';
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

  @override
  Future<void> setContentWindow(String pieceId, PieceMedia media,
      {double? startSeconds, double? endSeconds}) async {
    calls.add((start: startSeconds, end: endSeconds));
  }
}

PieceMedia _media({double? start, double? end}) => PieceMedia(
      id: 'imp1',
      label: 'Teacher',
      kind: MediaKind.imported,
      alignmentKey: 'imp1',
      audio: const MediaRef.appFile('media/p/imp1/a.m4a'),
      analysis: const MediaRef.appFile('media/p/imp1/a.m4a'),
      contentStartSeconds: start,
      contentEndSeconds: end,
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

void main() {
  late _FakeTransport transport;
  _FakeActions? actions;
  bool? popped;

  Future<void> open(WidgetTester tester,
      {PieceMedia? media, TargetPlatform platform = TargetPlatform.iOS}) async {
    tester.view.physicalSize = const Size(750, 1334); // iPhone SE, 2x
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    transport = _FakeTransport();
    popped = null;
    actions = null;
    await tester.pumpWidget(ProviderScope(
      overrides: [
        mediaActionsProvider.overrideWith((ref) => actions = _FakeActions(ref)),
      ],
      child: MaterialApp(
        theme: ThemeData(platform: platform),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () async {
                  popped = await Navigator.of(context).push<bool>(
                    MaterialPageRoute(
                      builder: (_) => RecordingTrimmerScreen(
                        pieceId: 'p',
                        media: media ?? _media(),
                        loadEnvelope: (_) async => _envelope,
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
    expect(find.text('Reset to whole recording'), findsOneWidget);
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

  testWidgets('Done saves the window through setContentWindow and pops true',
      (tester) async {
    await open(tester, media: _media(end: 50));
    await tester.tap(find.byKey(const Key('trim_nudge_start_1.0')));
    await tester.tap(find.byKey(const Key('trim_nudge_start_1.0')));
    await tester.tap(find.byKey(const Key('trim_nudge_end_0.1')));
    await tester.pump();
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(actions!.calls, [(start: 2.0, end: 50.1)]);
    expect(popped, isTrue);
  });

  testWidgets('Reset to whole recording clears both ends', (tester) async {
    await open(tester, media: _media(start: 5, end: 40));
    await tester.tap(find.byKey(const Key('trim_reset')));
    await tester.pump();
    expect(_secondsOf(tester, 'trim_start_value'), 0);
    expect(_secondsOf(tester, 'trim_end_value'), 60);
    await tester.tap(find.byKey(const Key('trim_save')));
    await tester.pumpAndSettle();
    expect(actions!.calls, [(start: null, end: null)]);
    expect(popped, isTrue);
  });

  testWidgets('nothing changed: no save, pops false', (tester) async {
    await open(tester, media: _media(start: 5, end: 40));
    await tester.tap(find.byKey(const Key('trim_save')));
    await tester.pumpAndSettle();
    expect(actions?.calls ?? const [], isEmpty);
    expect(popped, isFalse);
  });

  testWidgets('iOS: Cancel and Done as text', (tester) async {
    await open(tester);
    expect(find.text('Cancel'), findsOneWidget);
    expect(find.text('Done'), findsOneWidget);
    await tester.tap(find.byKey(const Key('trim_cancel')));
    await tester.pumpAndSettle();
    expect(popped, isFalse);
  });

  testWidgets('Android: a close button and Save, same controls',
      (tester) async {
    await open(tester, platform: TargetPlatform.android);
    expect(tester.takeException(), isNull);
    expect(find.byIcon(Icons.close), findsOneWidget);
    expect(find.text('Save'), findsOneWidget);
    await tester.tap(find.byKey(const Key('trim_nudge_start_1.0')));
    await tester.pump();
    await tester.tap(find.text('Save'));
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
}
