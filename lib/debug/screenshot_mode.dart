import 'package:flutter/foundation.dart';

/// Set by `--dart-define=SCREENSHOTS=true` when capturing App Store
/// screenshots (README, "App Store screenshots"). The app has to stay a debug
/// build for Marionette, so this hides what debug mode adds to the chrome.
const bool kScreenshotMode = bool.fromEnvironment('SCREENSHOTS');

/// Debug-only chrome — the build stamp under titles, the taller toolbar that
/// makes room for it, the DEBUG banner. Off in release and in screenshot mode.
const bool kShowDevChrome = kDebugMode && !kScreenshotMode;

/// Set by `--dart-define=SCREENSHOT_CAMERA=/abs/photo.jpg` (debug builds
/// only): the teacher-demo recorder shows that still photo, read from the
/// Mac's disk, where its camera picture would be, and Record runs the timer
/// without recording. The simulators have no camera; this is how the App
/// Store screenshot of recording a teacher is staged (README, "App Store
/// screenshots").
const String kScreenshotCameraImage =
    kDebugMode ? String.fromEnvironment('SCREENSHOT_CAMERA') : '';

/// Set by `--dart-define=TUNER_RECORDING=true`: the tuner's developer session
/// recording (a long press on its title). Without it the switch, the REC label
/// and the recorder aren't in the build at all.
const bool kTunerRecording = bool.fromEnvironment('TUNER_RECORDING');
