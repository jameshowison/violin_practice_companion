import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/services.dart';

/// Forces [isPrereleaseInstall] true: for a build that can't tell by itself,
/// such as an Android build for a Play testing track.
const kExperimentalInstruments = bool.fromEnvironment('EXPERIMENTAL_INSTRUMENTS');

const _channel = MethodChannel('stringlings/install_source');

/// Whether this install is a prerelease one: a debug build, a TestFlight or
/// development install on iOS, a debuggable (debug or profile) build on
/// Android, or one built with `--dart-define=EXPERIMENTAL_INSTRUMENTS=true`.
/// An App Store or Play release install is not. The native sides are
/// `registerInstallSource` in AppDelegate.swift and the `install_source`
/// channel in MainActivity.kt. Any failure reads as a release install, so
/// what is still being tried out never leaks into one.
Future<bool> isPrereleaseInstall() async {
  if (kDebugMode || kExperimentalInstruments) return true;
  try {
    return await _channel.invokeMethod<bool>('isPrerelease') ?? false;
  } catch (_) {
    return false;
  }
}
