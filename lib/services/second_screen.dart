import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_mirrorKey, on);
    } catch (_) {
      // Session-only then.
    }
  }

  /// How far ahead of the sound to show the TV's picture, for the connected
  /// TV, in ms. Miracast and the TV can delay the picture more than the sound
  /// (a Roku: visibly, all the time), which nothing on the device can
  /// measure, so it is set by eye in the speaker sheet and kept per TV.
  static final ValueNotifier<int> pictureLeadMs = ValueNotifier(0);
  static const _leadPrefix = 'secondScreen.leadMs.';

  static Future<void> setPictureLead(int ms) async {
    final name = screen.value;
    if (name == null) return;
    pictureLeadMs.value = ms;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt('$_leadPrefix$name', ms);
    } catch (_) {}
  }

  static Future<void> _loadLead(String? name) async {
    if (name == null) {
      pictureLeadMs.value = 0;
      return;
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      if (screen.value == name) {
        pictureLeadMs.value = prefs.getInt('$_leadPrefix$name') ?? 0;
      }
    } catch (_) {}
  }

  static StreamSubscription<Object?>? _sub;

  /// Starts watching for a second screen; safe to call repeatedly.
  static void ensureStarted() {
    if (_sub == null) {
      unawaited(() async {
        try {
          final prefs = await SharedPreferences.getInstance();
          mirror.value = prefs.getBool(_mirrorKey) ?? false;
        } catch (_) {}
      }());
    }
    _sub ??= _events.receiveBroadcastStream().listen((e) {
      if (e is Map) {
        available.value = true;
        final name = e['name'] as String?;
        if (screen.value != name) {
          debugPrint('[second_screen] ${name ?? 'none'}');
          unawaited(_loadLead(name));
        }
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

  static Future<void> hide() async {
    try {
      await _channel.invokeMethod<void>('hide');
    } on MissingPluginException {
      // Nothing showing.
    }
  }
}
