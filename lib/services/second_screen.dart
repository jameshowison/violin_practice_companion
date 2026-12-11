import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A second screen (Android): a TV reached by Miracast — Roku's "screen
/// mirroring" — HDMI or USB-C, while the score stays on the device. The
/// native half is `android/.../SecondScreenPlugin.kt`.
///
/// While [screen] names a display, the recording's own player (one ExoPlayer
/// for sound and picture, `NativeTransport`) draws its picture there, and the
/// video window says "Playing on …" (`MediaTransport.pictureOnTv`). One
/// player, so over Miracast picture and sound leave together and the TV keeps
/// them in step, as on iOS an AirPlay TV does. A missing native side (iOS,
/// tests) just means [screen] stays null.
class SecondScreen {
  SecondScreen._();

  static const _channel = MethodChannel('vpc/second_screen');
  static const _events = EventChannel('vpc/second_screen/events');

  /// The second screen's name while one is connected, else null.
  static final ValueNotifier<String?> screen = ValueNotifier(null);

  /// Mirror the whole screen instead: no video window of our own on the TV,
  /// so it shows the score, cursor and video just as the device does. For
  /// someone who reads everything off the TV. Remembered.
  static final ValueNotifier<bool> mirror = ValueNotifier(false);
  static const _mirrorKey = 'secondScreen.mirror';

  /// Mirroring to a TV right now: everything seen is on the TV, delayed by
  /// the link as much as the sound is, so no delay is subtracted for it
  /// (AudioOutput.heardDelaySeconds).
  static bool get mirroring => mirror.value && screen.value != null;

  static Future<void> setMirror(bool on) async {
    mirror.value = on;
    unawaited(_sendMirror());
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_mirrorKey, on);
    } catch (_) {
      // Session-only then.
    }
  }

  /// Tells the native side, which then keeps the picture off the TV while
  /// mirroring (the TV shows the whole screen, video window included).
  /// False when there is no native side at all (iOS, tests).
  static Future<bool> _sendMirror() async {
    try {
      await _channel.invokeMethod<void>('setMirror', {'on': mirror.value});
    } on MissingPluginException {
      return false; // No second screens here.
    } on PlatformException catch (e) {
      debugPrint('[second_screen] setMirror failed: $e');
    }
    return true;
  }

  static bool _started = false;

  /// Starts watching for a second screen; safe to call repeatedly.
  ///
  /// The events channel is listened to only once `setMirror` has shown there
  /// is a native side. Without one (iOS), listening throws a
  /// MissingPluginException that EventChannel reports through
  /// FlutterError.reportError, not the stream's onError, which failed the
  /// parity test's speaker-route check on iOS.
  static void ensureStarted() {
    if (_started) return;
    _started = true;
    unawaited(() async {
      try {
        final prefs = await SharedPreferences.getInstance();
        mirror.value = prefs.getBool(_mirrorKey) ?? false;
      } catch (_) {}
      if (!await _sendMirror()) return;
      // Kept for the app's life.
      _events.receiveBroadcastStream().listen((e) {
        if (e is Map) {
          available.value = true;
          final name = e['name'] as String?;
          if (screen.value != name) {
            debugPrint('[second_screen] ${name ?? 'none'}');
          }
          screen.value = name;
        }
      }, onError: (Object _) {
        // The native side went away.
      });
    }());
  }

  /// Whether this platform has second screens at all (Android): set once the
  /// native side has reported. Where it hasn't, there's nothing to offer.
  static final ValueNotifier<bool> available = ValueNotifier(false);

  /// Opens the device's own picker for a TV (or to stop casting to one); the
  /// app can't connect one itself. False if there is no such picker.
  static Future<bool> pick() async {
    try {
      return await _channel.invokeMethod<bool>('pick') ?? false;
    } on MissingPluginException {
      return false;
    }
  }
}
