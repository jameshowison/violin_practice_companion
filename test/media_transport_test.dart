import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:violin_practice_companion/services/media_transport.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('no native video transport (no plugin) → null, so the service keeps '
      'the sound-only player and the overlay its own video', () async {
    expect(await NativeTransport.open('/nonexistent/video.mp4'), isNull);
  });

  test('a portrait capture turned 90° shows tall', () {
    const landscape = VideoPicture(1, 1920, 1080, 0);
    const portrait = VideoPicture(1, 1920, 1080, 90);
    expect(landscape.aspectRatio, closeTo(16 / 9, 1e-9));
    expect(portrait.aspectRatio, closeTo(9 / 16, 1e-9));
    expect(const VideoPicture(1, 0, 0, 0).aspectRatio, 16 / 9);
  });

  test('a picture sent to an AirPlay TV shows as on the TV until it comes '
      'back or the player goes, and the picker lists TVs first meanwhile',
      () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const methods = MethodChannel('vpc/video_transport');
    const events = EventChannel('vpc/video_transport/events');
    MockStreamHandlerEventSink? sink;
    messenger.setMockStreamHandler(events,
        MockStreamHandler.inline(onListen: (_, s) => sink = s));
    messenger.setMockMethodCallHandler(methods, (call) async {
      if (call.method == 'create') {
        return {'id': 1, 'textureId': 7, 'durationMs': 1000,
          'width': 1920.0, 'height': 1080.0, 'rotation': 0};
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(methods, null);
      messenger.setMockStreamHandler(events, null);
    });

    final player = await NativeTransport.open('/video.mp4');
    expect(player, isNotNull);
    expect(MediaTransport.anyPicture, isTrue);
    expect(MediaTransport.pictureOnTv.value, isFalse);

    void send(bool external) => sink!.success({'id': 1, 'positionUs': 0,
      'rate': 0.0, 'wallUs': 0, 'completed': false, 'failed': false,
      'external': external});
    send(true);
    await Future<void>.delayed(Duration.zero);
    expect(MediaTransport.pictureOnTv.value, isTrue);
    send(false);
    await Future<void>.delayed(Duration.zero);
    expect(MediaTransport.pictureOnTv.value, isFalse);

    send(true);
    await Future<void>.delayed(Duration.zero);
    await player!.dispose();
    expect(MediaTransport.pictureOnTv.value, isFalse);
    expect(MediaTransport.anyPicture, isFalse);
  });
}
