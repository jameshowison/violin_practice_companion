import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// A recording's picture on a second screen (Android): a TV reached by
/// Miracast — Roku's "screen mirroring" — HDMI or USB-C, while the score
/// stays on the device. The native half is
/// `android/.../SecondScreenPlugin.kt`; iOS sends the picture to an AirPlay
/// TV through the recording's own player instead (VideoTransportPlugin.swift).
///
/// While [screen] names a display, the video window hands its picture here
/// ([show]) and keeps it in step with the sound ([sync], as it corrects its
/// own muted player), and says "Playing on …" in its place. A missing native
/// side (iOS, tests) just means [screen] stays null.
class SecondScreen {
  SecondScreen._();

  static const _channel = MethodChannel('vpc/second_screen');
  static const _events = EventChannel('vpc/second_screen/events');

  /// The second screen's name while one is connected, else null.
  static final ValueNotifier<String?> screen = ValueNotifier(null);

  static StreamSubscription<Object?>? _sub;

  /// Starts watching for a second screen; safe to call repeatedly.
  static void ensureStarted() {
    _sub ??= _events.receiveBroadcastStream().listen((e) {
      if (e is Map) {
        final name = e['name'] as String?;
        if (screen.value != name) debugPrint('[second_screen] ${name ?? 'none'}');
        screen.value = name;
      }
    }, onError: (Object _) {
      // No native side on this platform.
    });
  }

  /// Shows [path] on the second screen; false if there is none (or it
  /// can't open there).
  static Future<bool> show(String path) async {
    try {
      return await _channel.invokeMethod<bool>('show', {'path': path}) ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException catch (e) {
      debugPrint('[second_screen] show failed: $e');
      return false;
    }
  }

  /// Where the picture should be now, whether it should be moving, and how
  /// fast; it seeks only when it has drifted.
  static Future<void> sync(Duration position,
      {required bool playing, required double speed}) async {
    try {
      await _channel.invokeMethod<void>('sync', {
        'positionMs': position.inMilliseconds,
        'playing': playing,
        'speed': speed,
      });
    } on MissingPluginException {
      // Nothing to keep in step.
    }
  }

  static Future<void> hide() async {
    try {
      await _channel.invokeMethod<void>('hide');
    } on MissingPluginException {
      // Nothing showing.
    }
  }
}
