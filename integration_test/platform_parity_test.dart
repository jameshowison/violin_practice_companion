// Feature parity, on a real platform: each test drives one native-backed
// feature through the same services and providers the screens use, and
// checks what came out (a file that decodes, a clock that moves, a pitch
// that's heard), not just that nothing threw. The same file runs on both
// platforms, so passing on both is the parity claim:
//
//   flutter test integration_test/platform_parity_test.dart -d dev-iphone-se
//   flutter test integration_test/platform_parity_test.dart -d emulator-5554
//
// `flutter test` reinstalls the app and wipes its data. Don't point it at a
// device whose library matters (PaperT); use the emulator or a simulator.
// What each platform does and doesn't have: docs/android-parity.md.
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:audio_decoder/audio_decoder.dart';
import 'package:camera/camera.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:violin_practice_companion/services/app_audio_session.dart';
import 'package:violin_practice_companion/services/audio_output.dart';
import 'package:violin_practice_companion/services/drone_player.dart';
import 'package:violin_practice_companion/services/loudness_normalizer_io.dart';
import 'package:violin_practice_companion/services/media_tools.dart';
import 'package:violin_practice_companion/services/media_transport.dart';
import 'package:violin_practice_companion/services/providers.dart';
import 'package:violin_practice_companion/services/rendered_score_playback_service.dart';
import 'package:violin_practice_companion/services/sync_calibrator.dart';
import 'package:violin_practice_companion/services/teacher_recording_capture.dart';
import 'package:violin_practice_companion/services/tuner_input.dart';
import 'package:wav/wav.dart';

/// A 1080p clip with a 440 Hz tone, made on the host by scripts/parity_test.sh.
const _video = String.fromEnvironment('PARITY_VIDEO');

/// Set on hardware with a speaker and microphone that can hear each other
/// (a phone or tablet, not an emulator or simulator): then the tuner must
/// hear the drone, not just run.
const _hear = bool.fromEnvironment('PARITY_HEAR');

/// Frequency of a mono signal by counting rising zero crossings.
double _zeroCrossingHz(Float64List s, double rate) {
  var crossings = 0;
  for (var i = 1; i < s.length; i++) {
    if (s[i - 1] < 0 && s[i] >= 0) crossings++;
  }
  return crossings / (s.length / rate);
}

double _rms(Float64List s) {
  var sum = 0.0;
  for (final v in s) {
    sum += v * v;
  }
  return math.sqrt(sum / math.max(1, s.length));
}

Future<Directory> _scratch(String name) async {
  final dir = Directory('${(await getTemporaryDirectory()).path}/parity_$name');
  if (dir.existsSync()) dir.deleteSync(recursive: true);
  return dir..createSync(recursive: true);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // What main() does before anything plays or listens. Without it the iOS
  // session is configured natively but inactive, and the tuner's `record`
  // fails with "Format conversion is not possible" (tuner_input_io.dart).
  setUpAll(configureAppAudioSession);

  // Rendered score and recordings are encoded and decoded natively:
  // MediaToolsPlugin's encodeAac, the audio_decoder plugin.
  testWidgets('AAC encode, then decode back: same length and pitch',
      (tester) async {
    await tester.runAsync(() async {
      final dir = await _scratch('aac');
      const rate = 44100, seconds = 3.0, hz = 440.0;
      final n = (rate * seconds).round();
      final tone = Float64List(n);
      for (var i = 0; i < n; i++) {
        tone[i] = 0.5 * math.sin(2 * math.pi * hz * i / rate);
      }
      final wav = '${dir.path}/tone.wav', mp4 = '${dir.path}/tone.mp4';
      await Wav([tone], rate, WavFormat.pcm16bit).writeFile(wav);

      await MediaTools.channel.invokeMethod<void>(
          'encodeAac', {'input': wav, 'output': mp4, 'bitRate': 64000});
      expect(File(mp4).existsSync(), isTrue, reason: 'no encoded file');
      expect(File(mp4).lengthSync(), lessThan(File(wav).lengthSync() ~/ 4),
          reason: 'not compressed');

      final pcm = await const AudioDecoder().decodeFile(mp4);
      expect(pcm, isNotNull, reason: 'decoder returned nothing');
      // AAC priming and padding may add or trim a frame or two either end.
      expect(pcm!.durationSeconds, closeTo(seconds, 0.1));
      // Skip the edges, where priming lives.
      final mid = Float64List.sublistView(pcm.samples,
          (pcm.sampleRate * 0.5).round(), (pcm.sampleRate * 2.5).round());
      expect(_zeroCrossingHz(mid, pcm.sampleRate), closeTo(hz, 3));
      expect(_rms(mid), closeTo(0.5 / math.sqrt2, 0.08));
    });
  });

  // A backing track runs minutes, in stereo at 48 kHz. Android's decoder
  // once held such a file about four times over and ran a 200 s mp3 out of
  // a 192 MB Java heap (OutOfMemoryError, killing the app). It now mixes to
  // mono as it goes. Tone left, silence right: the mixdown must average the
  // channels (half the amplitude), not take one.
  testWidgets('a long stereo recording decodes to mono without running out',
      (tester) async {
    await tester.runAsync(() async {
      final dir = await _scratch('long');
      const rate = 48000, seconds = 240.0, hz = 440.0;
      final n = (rate * seconds).round();
      final left = Float64List(n);
      for (var i = 0; i < n; i++) {
        left[i] = 0.5 * math.sin(2 * math.pi * hz * i / rate);
      }
      final wav = '${dir.path}/long.wav', mp4 = '${dir.path}/long.mp4';
      await Wav([left, Float64List(n)], rate, WavFormat.pcm16bit)
          .writeFile(wav);
      await MediaTools.channel.invokeMethod<void>(
          'encodeAac', {'input': wav, 'output': mp4, 'bitRate': 128000});
      File(wav).deleteSync();

      final pcm = await const AudioDecoder().decodeFile(mp4);
      expect(pcm, isNotNull, reason: 'decoder returned nothing');
      expect(pcm!.sampleRate, rate);
      expect(pcm.durationSeconds, closeTo(seconds, 0.2));
      final mid = Float64List.sublistView(pcm.samples,
          (pcm.sampleRate * 100).round(), (pcm.sampleRate * 102).round());
      expect(_zeroCrossingHz(mid, pcm.sampleRate), closeTo(hz, 3));
      expect(_rms(mid), closeTo(0.25 / math.sqrt2, 0.04));
    });
  });

  // Every recording is brought to one loudness by the native leveler
  // (MediaToolsPlugin levelAudio: AVAssetWriter on iOS, Media3 Transformer on
  // Android): a gain, then a look-ahead peak limiter for the peaks the gain
  // would push past full scale. Here: quiet noise with three sharp bursts,
  // turned up 14 dB, which takes the clicks ~5 dB past the ceiling. The copy
  // must be that much louder, keep its peaks under full scale, and keep
  // every sample where it was, or the cached alignment would drift.
  testWidgets('loudness leveling: gain, peaks limited, timing kept',
      (tester) async {
    await tester.runAsync(() async {
      final dir = await _scratch('level');
      const rate = 44100, seconds = 4.0, gainDb = 14.0;
      final n = (rate * seconds).round();
      // Noise, low-passed (an 8-tap average, so nothing near the top of the
      // band that AAC would drop), with a 5 ms burst of 1 kHz at 0.3 peak at
      // 1, 2 and 3 s: everything inside what the encoder keeps.
      final x = Float64List(n);
      var seed = 12345;
      final taps = List<double>.filled(8, 0);
      for (var i = 0; i < n; i++) {
        seed = (seed * 1103515245 + 12345) & 0x7fffffff;
        taps[i % 8] = seed / 0x7fffffff * 2 - 1;
        x[i] = 0.12 * taps.reduce((a, b) => a + b) / 8;
      }
      for (final t in [1.0, 2.0, 3.0]) {
        final at = (rate * t).round();
        for (var i = 0; i < (rate * 0.005).round(); i++) {
          x[at + i] = 0.3 * math.sin(2 * math.pi * 1000 * i / rate);
        }
      }
      final wav = '${dir.path}/source.wav', out = '${dir.path}/level.m4a';
      await Wav([x], rate, WavFormat.pcm16bit).writeFile(wav);

      final sw = Stopwatch()..start();
      var info = await MediaTools.channel.invokeMapMethod<String, Object?>(
          'levelAudio', {'source': wav, 'destination': out, 'gainDb': gainDb});
      debugPrintParity('level: ${sw.elapsedMilliseconds} ms, $info');
      // As LoudnessNormalizer does: check the copy's timing with the app's
      // decoder, and make it again moved by what was found if it is off.
      final first = await LoudnessNormalizer.decodeAndCompareTiming(wav, out);
      debugPrintParity('level: first copy ${first?.frames} frames late');
      expect(first, isNotNull, reason: "the copy's timing couldn't be checked");
      if (first!.frames != 0) {
        info = await MediaTools.channel.invokeMapMethod<String, Object?>(
            'levelAudio', {
          'source': wav,
          'destination': out,
          'gainDb': gainDb,
          'advanceFrames': first.frames,
          'advanceRate': first.rate,
        });
        debugPrintParity('level: made again, $info');
      }
      final second = await LoudnessNormalizer.decodeAndCompareTiming(wav, out);
      expect(second?.frames, 0, reason: 'the levelled copy moved the sound');
      expect(File(out).existsSync(), isTrue, reason: 'no levelled file');
      final limited = (info?['limitedDb'] as num?)?.toDouble() ?? 0;
      // 0.3 × 5.01 = 1.5, held under −1 dBFS (0.89): about 4.5 dB.
      expect(limited, inInclusiveRange(4.0, 5.5));
      expect(info?['clipped'], 0);

      final before = await const AudioDecoder().decodeFile(wav);
      final after = await const AudioDecoder().decodeFile(out);
      expect(before, isNotNull);
      expect(after, isNotNull, reason: 'the levelled file does not decode');
      expect(after!.sampleRate, before!.sampleRate);
      expect(after.durationSeconds, closeTo(before.durationSeconds, 0.1));

      // Timing: noise between the bursts (out of the limiter's reach)
      // cross-correlated against the original, over ±100 ms.
      final a = before.samples, b = after.samples;
      final from = (rate * 1.4).round(), len = (rate * 0.4).round();
      final reach = (rate * 0.1).round();
      var best = 0.0, lag = 0;
      for (var d = -reach; d <= reach; d++) {
        var sum = 0.0;
        for (var i = 0; i < len; i++) {
          sum += a[from + i] * b[from + i + d];
        }
        if (sum > best) {
          best = sum;
          lag = d;
        }
      }
      final rmsA = _rms(Float64List.sublistView(a, from, from + len));
      final rmsB = _rms(Float64List.sublistView(b, from + lag, from + lag + len));
      final levelDb = 20 * math.log(rmsB / rmsA) / math.ln10;
      var peak = 0.0;
      for (final v in b) {
        peak = math.max(peak, v.abs());
      }
      final peakDb = 20 * math.log(peak) / math.ln10;
      debugPrintParity('level: lag $lag samples, '
          '${levelDb.toStringAsFixed(2)} dB louder, peak '
          '${peakDb.toStringAsFixed(2)} dBFS, limited '
          '${limited.toStringAsFixed(2)} dB');
      expect(lag, 0, reason: 'the levelled copy moved the sound');
      expect(levelDb, closeTo(gainDb, 0.5));
      // The limiter holds −1 dBFS; AAC may overshoot it a little.
      expect(peakDb, lessThan(0));
      expect(peakDb, greaterThan(-3), reason: 'the peaks were not turned up');

      // A video: the picture copied across, the sound levelled.
      if (_video.isNotEmpty) {
        final source = '${dir.path}/video.mp4';
        File(_video).copySync(source);
        final videoOut = '${dir.path}/level.mp4';
        final v = await MediaTools.channel.invokeMapMethod<String, Object?>(
            'levelAudio', {'source': source, 'destination': videoOut, 'gainDb': -6.0});
        debugPrintParity('level video: $v');
        final pcm = await const AudioDecoder().decodeFile(videoOut);
        expect(pcm, isNotNull, reason: 'the levelled video lost its sound');
        final mid = Float64List.sublistView(pcm!.samples,
            (pcm.sampleRate * 1).round(), (pcm.sampleRate * 3).round());
        expect(_zeroCrossingHz(mid, pcm.sampleRate), closeTo(440, 5));
      }
    });
  });

  // The score's Play button: render the piece to a file, then play it
  // through the recording player (NativeTransport on iOS, just_audio on
  // Android). Checked by the player's own clock, which is what the cursor
  // follows.
  testWidgets('rendered score: renders a bundled piece and plays on time',
      (tester) async {
    await tester.runAsync(() async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final pieces = await container.read(piecesProvider.future);
      final piece = pieces.firstWhere((p) => p.title == 'Lightly Row',
          orElse: () => fail('Lightly Row is not in the bundled library'));
      container.read(selectedPieceProvider.notifier).state = piece;
      final parsed = await container.read(parsedPieceProvider.future);
      expect(parsed, isNotNull);

      // The provider's own service, but not through the provider: that one
      // configures itself at the saved tempo and would supersede this call.
      final service = RenderedScorePlaybackService(
        container.read(midiGeneratorProvider),
        cache: container.read(renderedScoreCacheProvider),
      );
      addTearDown(service.dispose);
      final sw = Stopwatch()..start();
      await service.configure(piece: parsed!, performanceBpm: 100, bpm: 100);
      expect(service.loadedRender.value, isNotNull,
          reason: 'no render loaded after ${sw.elapsedMilliseconds} ms');
      debugPrintParity('render+load ${sw.elapsedMilliseconds} ms, '
          'render ${service.loadedRender.value} bpm');

      service.play();
      final start = DateTime.now();
      await Future<void>.delayed(const Duration(milliseconds: 600));
      final p0 = service.rawAudioPosition;
      final t0 = DateTime.now();
      await Future<void>.delayed(const Duration(seconds: 2));
      final p1 = service.rawAudioPosition;
      final t1 = DateTime.now();
      service.stop();

      final wall = t1.difference(t0).inMilliseconds / 1000;
      final media = (p1 - p0).inMilliseconds / 1000;
      final rate = 100 / service.loadedRender.value!;
      debugPrintParity('clock: ${media.toStringAsFixed(3)} s of audio in '
          '${wall.toStringAsFixed(3)} s (rate ${rate.toStringAsFixed(3)}), '
          'first ${t0.difference(start).inMilliseconds} ms to ${p0.inMilliseconds} ms');
      expect(p0, greaterThan(Duration.zero), reason: 'never started');
      // The clock moves at the playback rate, within 5%.
      expect(media / wall, closeTo(rate, 0.05 * rate));
    });
  });
  // A recording slowed down: Android stretches it with Rubber Band
  // (TimeStretchAudioProcessor.kt), iOS with AVPlayer's .spectral. The
  // sound is judged by ear; what a test can hold is the clock the cursor
  // follows, which must move at the speed asked for, and the end, which
  // must still arrive (the stretcher's tail at the end of the stream).
  testWidgets('recording: slowed playback keeps time and reaches the end',
      (tester) async {
    await tester.runAsync(() async {
      final dir = await _scratch('slowed');
      // 12 s of a stereo A-major chord, struck every half second.
      const rate = 44100, seconds = 12.0;
      final n = (rate * seconds).round();
      final left = Float64List(n), right = Float64List(n);
      for (var i = 0; i < n; i++) {
        final t = i / rate;
        final env = math.exp(-6 * (t % 0.5));
        final s = math.sin(2 * math.pi * 220 * t) +
            math.sin(2 * math.pi * 277.18 * t) +
            math.sin(2 * math.pi * 329.63 * t);
        left[i] = 0.2 * env * s;
        right[i] = 0.18 * env * s;
      }
      final wav = '${dir.path}/chords.wav';
      await Wav([left, right], rate, WavFormat.pcm16bit).writeFile(wav);

      final transport = await NativeTransport.open(wav, picture: false);
      expect(transport, isNotNull, reason: 'no native transport');
      addTearDown(transport!.dispose);
      await transport.setSource(file: wav);

      for (final speed in [0.75, 0.5]) {
        await transport.seek(Duration.zero);
        await transport.setSpeed(speed);
        await transport.play();
        await Future<void>.delayed(const Duration(milliseconds: 700));
        final p0 = transport.position;
        final t0 = DateTime.now();
        await Future<void>.delayed(const Duration(milliseconds: 2500));
        final p1 = transport.position;
        final t1 = DateTime.now();
        await transport.pause();
        final wall = t1.difference(t0).inMilliseconds / 1000;
        final media = (p1 - p0).inMilliseconds / 1000;
        debugPrintParity('slowed ${speed}x: ${media.toStringAsFixed(3)} s '
            'of audio in ${wall.toStringAsFixed(3)} s '
            '(${(media / wall).toStringAsFixed(3)}), from ${p0.inMilliseconds} ms');
        expect(p0, greaterThan(Duration.zero), reason: 'never started');
        expect(transport.failed, isFalse);
        expect(media / wall, closeTo(speed, 0.03 * speed));
      }

      // The tail: the last second at 0.75 takes ~1.33 s and must complete.
      await transport.seek(const Duration(seconds: 11));
      await transport.setSpeed(0.75);
      await transport.play();
      await Future<void>.delayed(const Duration(milliseconds: 2500));
      debugPrintParity('slowed tail: completed ${transport.completed} '
          'at ${transport.position.inMilliseconds} ms');
      expect(transport.completed, isTrue, reason: 'never reached the end');
      await transport.pause();
    });
  });

  // The tuner's microphone (`record`, 48 kHz): frames must arrive, and their
  // timestamps must keep pace with the wall clock, or every pitch is off by
  // the same ratio (the decoder's wrong-sample-rate trap, for the mic). With
  // the drone playing, also what the tuner hears of it.
  testWidgets('tuner: the microphone runs at its sample rate (and hears the drone)',
      (tester) async {
    await tester.runAsync(() async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final drone = container.read(dronePlayerFactoryProvider)();
      final tuner = container.read(tunerInputFactoryProvider)();
      addTearDown(() async {
        await tuner.dispose();
        await drone.dispose();
      });
      await drone.play(440);
      final frames = <TunerFrame>[];
      final arrived = <int>[]; // wall clock, µs, as each frame came in
      final sw = Stopwatch()..start();
      final stream = await tuner.start(minHz: 150, maxHz: 1400);
      final sub = stream.listen((f) {
        frames.add(f);
        arrived.add(sw.elapsedMicroseconds);
      });
      await Future<void>.delayed(const Duration(seconds: 4));
      final wall = sw.elapsedMilliseconds / 1000;
      await sub.cancel();
      await tuner.stop();
      await drone.stop();

      expect(frames, isNotEmpty, reason: 'no frames from the microphone');
      // The mic's clock against the wall clock, between the first frame
      // after the start-up second (the recorder may hand over a burst) and
      // the last. Frames come in buffers, so arrival jitters by a buffer.
      final i0 = frames.indexWhere((f) => f.at.inMilliseconds > 1000);
      final micSpan = (frames.last.at - frames[i0].at).inMicroseconds / 1e6;
      final wallSpan = (arrived.last - arrived[i0]) / 1e6;
      final ratio = micSpan / wallSpan;
      final perSecond = (frames.length - i0) / micSpan;
      final heard = frames
          .where((f) => f.pitch != null && (f.pitch!.hz / 440 - 1).abs() < 0.02)
          .length;
      final voiced = frames.where((f) => f.pitch != null).length;
      debugPrintParity('tuner: ${frames.length} frames in '
          '${wall.toStringAsFixed(2)} s wall, mic clock '
          '${(frames.last.at.inMilliseconds / 1000).toStringAsFixed(2)} s, '
          '${perSecond.toStringAsFixed(1)} frames/s, mic/wall '
          '${ratio.toStringAsFixed(3)}; voiced $voiced, at 440 Hz ±2%: $heard');
      // A wrong sample rate would be off by 48/44.1 (9%) or more.
      expect(ratio, closeTo(1, 0.04));
      if (_hear) {
        expect(heard, greaterThan(frames.length ~/ 4),
            reason: 'the tuner did not hear the drone at 440 Hz');
      }
    });
  });

  // Recording a teacher demo: camera + microphone into an .mp4 whose sound
  // the decoder can read (it's aligned to the score afterwards).
  testWidgets('teacher demo: records video with sound that decodes',
      (tester) async {
    await tester.runAsync(() async {
      if ((await availableCameras()).isEmpty) {
        markTestSkipped('no camera here (the iOS Simulator has none)');
        return;
      }
      final capture = TeacherRecordingCapture();
      addTearDown(capture.dispose);
      await capture.initialize();
      final id = 'parity_${DateTime.now().millisecondsSinceEpoch}';
      await capture.start(id, 'demo');
      await Future<void>.delayed(const Duration(seconds: 3));
      final result = await capture.stop();
      final file = File(result.videoPath);
      expect(file.existsSync(), isTrue);
      final pcm = await const AudioDecoder().decodeFile(result.videoPath);
      expect(pcm, isNotNull, reason: 'the recording has no decodable sound');
      debugPrintParity('demo: ${(file.lengthSync() / 1e6).toStringAsFixed(2)} MB, '
          'sound ${pcm!.durationSeconds.toStringAsFixed(2)} s at '
          '${pcm.sampleRate.round()} Hz');
      expect(pcm.durationSeconds, closeTo(3, 0.6));
      file.parent.deleteSync(recursive: true);
    });
  });

  // An imported video is shrunk to 720p (MediaToolsPlugin shrinkVideo:
  // AVAssetWriter on iOS, Media3 Transformer on Android), keeping its sound.
  testWidgets('video shrink: 1080p in, 720p out, sound intact', (tester) async {
    await tester.runAsync(() async {
      if (_video.isEmpty) {
        markTestSkipped('no PARITY_VIDEO (scripts/parity_test.sh makes one)');
        return;
      }
      final dir = await _scratch('shrink');
      // Into the app's own storage first, as an import does: on Android the
      // probe goes through the media service, which can't read
      // /data/local/tmp, and reported a valid clip there as having no video.
      final source = '${dir.path}/video.mp4';
      File(_video).copySync(source);
      final out = '${dir.path}/video_720.mp4';
      final sw = Stopwatch()..start();
      final info = await MediaTools.channel.invokeMapMethod<String, Object?>(
          'shrinkVideo', {
        'source': source,
        'destination': out,
        'shortSide': 720,
        'bitrate': 2000000,
      });
      debugPrintParity('shrink: ${sw.elapsedMilliseconds} ms, $info, from '
          '${(File(_video).lengthSync() / 1e6).toStringAsFixed(2)} MB');
      expect(info?['skipped'], isNull, reason: 'skipped: ${info?['skipped']}');
      expect(File(out).existsSync(), isTrue);
      final w = (info?['width'] as num?)?.toInt(),
          h = (info?['height'] as num?)?.toInt();
      if (w != null && h != null) expect(math.min(w, h), 720);
      final pcm = await const AudioDecoder().decodeFile(out);
      expect(pcm, isNotNull, reason: 'the shrunk video lost its sound');
      final mid = Float64List.sublistView(pcm!.samples,
          (pcm.sampleRate * 1).round(), (pcm.sampleRate * 3).round());
      expect(_zeroCrossingHz(mid, pcm.sampleRate), closeTo(440, 5));
    });
  });
  // Where the sound is going (AudioRoutePlugin, both platforms): with a route
  // reported, the tray shows the speaker button and its audio sheet, and each
  // speaker keeps its own calibration.
  testWidgets('speaker route: reported, so the speaker button shows',
      (tester) async {
    await tester.runAsync(() async {
      await AudioOutput.ensureStarted();
      final route = await AudioOutput.fetchRoute();
      debugPrintParity('route: $route');
      expect(route, isNotNull, reason: 'no route: the speaker button is hidden');
      expect(route!.portType, isNotEmpty);
      expect(AudioOutput.canPick, isTrue);
    });
  });

  // The calibration's microphone (AudioCalibrationPlugin): a click envelope
  // in 1 ms hops, placed on the wall clock. Checked for shape and timing on
  // any device; with PARITY_HEAR, a whole calibration must measure a delay.
  testWidgets('calibration: the microphone envelope is on the wall clock',
      (tester) async {
    await tester.runAsync(() async {
      const channel = MethodChannel('violin_practice_companion/audio_calibration');
      final before = DateTime.now().microsecondsSinceEpoch / 1e6;
      final info = await channel.invokeMapMethod<Object?, Object?>('start');
      debugPrintParity('calibration mic: $info');
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      final capture = await channel.invokeMapMethod<Object?, Object?>('stop');
      final after = DateTime.now().microsecondsSinceEpoch / 1e6;
      expect(capture, isNotNull);
      final energy = capture!['energy'];
      expect(energy, isA<Float32List>());
      final hop = (capture['hop'] as num).toDouble();
      final start = (capture['startWall'] as num).toDouble();
      final seconds = (energy as Float32List).length * hop;
      debugPrintParity('calibration capture: ${energy.length} hops of '
          '${(hop * 1000).toStringAsFixed(2)} ms = ${seconds.toStringAsFixed(2)} s, '
          'starts ${((start - before) * 1000).round()} ms after start(), '
          'clock valid ${capture['hostTimeValid']}, '
          'drift ${((capture['driftSeconds'] as num? ?? 0) * 1000).toStringAsFixed(1)} ms');
      expect(hop, closeTo(0.001, 0.0002));
      expect(seconds, closeTo(after - before, 0.6));
      // The first frame was captured after start() was asked for, and well
      // before the capture ended.
      expect(start, greaterThan(before - 0.3));
      expect(start, lessThan(after - 1.0));

      if (_hear) {
        final result = await SyncCalibrator.calibrate();
        debugPrintParity('calibration: $result');
        expect(result.ok, isTrue, reason: '$result');
      }
    });
  });
}

/// Measurements go to the test log, prefixed so they can be grepped out.
// ignore: avoid_print
void debugPrintParity(String line) => print('[parity] $line');
