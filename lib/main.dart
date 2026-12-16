import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:marionette_flutter/marionette_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'app.dart';
import 'build_info.dart';
import 'debug/realign_all.dart';
import 'debug/open_files.dart';
import 'debug/reset_ui.dart';
import 'debug/scan_files.dart';
import 'services/app_audio_session.dart';
import 'services/bundled_licenses.dart';
import 'services/install_source.dart';
import 'services/instrument_setting.dart';
import 'package:score_view/score_view.dart';
import 'services/launch_timing.dart';
import 'services/piece_display_prefs.dart';
import 'services/providers.dart';
import 'services/storage_cleanup.dart';
import 'services/loudness_normalizer.dart';
import 'services/video_shrinker.dart';

Future<void> main() async {
  LaunchTiming.clock.start();
  if (kDebugMode) {
    MarionetteBinding.ensureInitialized();
  } else {
    WidgetsFlutterBinding.ensureInitialized();
  }
  // Engraves cached on disk by another build are dropped.
  engraveCacheStamp = kBuildRef;
  // Before any player exists, or just_audio's first play() switches the iOS
  // session to .playback — see configureAppAudioSession.
  await configureAppAudioSession();
  // Puts the bundled fonts, JS, soundfont and homr models on the licence page.
  registerBundledLicenses();
  // Opened before the first frame so per-piece display settings read
  // synchronously — see [sharedPreferencesProvider]. A failure just means
  // session-only settings, as before they were saved.
  SharedPreferences? prefs;
  try {
    prefs = await SharedPreferences.getInstance();
  } catch (_) {}
  LaunchTiming.mark('prefs ready');
  // Before the first frame, like the prefs: the instrument list is read
  // synchronously (instrumentsOfferedProvider).
  final prerelease = await isPrereleaseInstall();
  final container = ProviderContainer(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      experimentalInstrumentsProvider.overrideWithValue(prerelease),
    ],
  );
  // Load the piece list BEFORE the first frame, so the app opens on the list
  // rather than a spinner. Started after runApp, the load queued behind
  // building and painting that first frame, and the spinner stayed up ~120ms
  // on the phone (release) — now the first frame IS the list, ~43ms. Capped, so a slow disk falls back to the spinner rather
  // than holding the launch screen; errors surface in the list as before.
  try {
    await Future.wait([
      container.read(piecesProvider.future),
      container.read(libraryProvider.future),
    ]).timeout(const Duration(milliseconds: 600));
  } catch (_) {}
  // Swaps in videos shrunk during an earlier session, before any piece's
  // media list is read. After the dev-library merge, which writes the same
  // rows. Capped like the load above; a miss just waits for the next launch.
  try {
    await container.read(devLibraryProvider.future);
    await VideoShrinker.instance
        .applyFinishedShrinks()
        .timeout(const Duration(milliseconds: 300));
  } catch (_) {}
  // And recordings brought to the common loudness, likewise.
  try {
    await LoudnessNormalizer.instance
        .applyFinishedLevels()
        .timeout(const Duration(milliseconds: 300));
  } catch (_) {}
  if (kDebugMode) {
    registerRealignAll(container);
    registerScanFiles(container);
    registerResetUi();
    registerOpenFiles();
  }
  LaunchTiming.mark('pieces ready, runApp');
  runApp(UncontrolledProviderScope(
    container: container,
    child: const ViolinPracticeApp(),
  ));
  // Spawn the engraver's worker once the list is up, off the first tap's path.
  WidgetsBinding.instance.addPostFrameCallback((_) {
    LaunchTiming.mark('first frame');
    VerovioEngraver.instance.warmUp();
    VideoShrinker.instance.scheduleLaunchPass();
    LoudnessNormalizer.instance.scheduleLaunchPass();
    StorageCleanup.instance.scheduleLaunchSweep();
  });
}
