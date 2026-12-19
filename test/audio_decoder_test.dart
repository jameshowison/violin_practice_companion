import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:audio_decoder/audio_decoder.dart';
import 'package:violin_practice_companion/services/piece_aligner.dart';
import 'package:violin_practice_companion/services/midi_generator.dart';
import 'package:musicxml_tools/musicxml_tools.dart';

import 'support/restricted_fixtures.dart';

/// Exercises the Dart half of the decoder — the contract with the native
/// plugins, and the WAV short-circuit that never reaches them.
///
/// The native decoders themselves (AVAssetReader on iOS, MediaCodec on
/// Android) cannot run here; what is pinned is the shape they must return and
/// what happens when they don't.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // The recording lives in the private restricted checkout, so the two tests that need
  // real audio skip when it isn't present — the same pattern as lightly_row_intro_align_test.
  final wavFile = restrictedFile(kLightlyRowMelodyWav) ?? File('kLightlyRowMelodyWav-missing');
  final xmlFile = File('assets/library/lightly_row/score.musicxml');
  final haveAudio = wavFile.existsSync() && xmlFile.existsSync();

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  void mockChannel(Future<Object?> Function(MethodCall call)? handler) {
    messenger.setMockMethodCallHandler(AudioDecoder.channel, handler);
  }

  // The channel is mocked, so the host may stand in for a phone; without
  // this the decoder rightly refuses (macOS/Linux have no plugin).
  setUp(() => AudioDecoder.debugPlatformSupported = true);
  tearDown(() {
    mockChannel(null);
    AudioDecoder.debugPlatformSupported = null;
  });

  group('the native contract', () {
    test('widens the platform\'s Float32 samples to what the extractor wants',
        () async {
      late MethodCall received;
      mockChannel((call) async {
        received = call;
        return <String, Object?>{
          'sampleRate': 44100,
          'samples': Float32List.fromList([0.0, 0.5, -0.5, 1.0]),
        };
      });

      final pcm = await const AudioDecoder().decodeFile('/tmp/lesson.m4a');

      expect(received.method, 'decodeToPcm');
      expect(received.arguments, {'path': '/tmp/lesson.m4a'});
      expect(pcm, isNotNull);
      expect(pcm!.sampleRate, 44100.0);
      expect(pcm.samples, isA<Float64List>());
      expect(pcm.samples.toList(), [0.0, 0.5, -0.5, 1.0]);
      expect(pcm.durationSeconds, closeTo(4 / 44100, 1e-9));
    });

    test('Android\'s samples file is read, then deleted', () async {
      // Android answers with a file rather than the samples: sending a
      // 200 s track's floats through the channel ran it out of Java heap.
      final dir = Directory.systemTemp.createTempSync('pcm_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/pcm_1.f32')
        ..writeAsBytesSync(
            Float32List.fromList([0.0, 0.25, -0.75]).buffer.asUint8List());
      mockChannel((call) async => <String, Object?>{
            'sampleRate': 48000,
            'samplesPath': file.path,
            'frames': 3,
          });

      final pcm = await const AudioDecoder().decodeFile('/tmp/backing.mp3');

      expect(pcm, isNotNull);
      expect(pcm!.sampleRate, 48000.0);
      expect(pcm.samples.toList(), [0.0, 0.25, -0.75]);
      expect(file.existsSync(), isFalse, reason: 'the samples file is left behind');
    });

    test('a decode failure is null, not a throw', () async {
      // Callers turn this into "plays, but the score won't follow" — an
      // outcome, not an error path. A throw here would have to be caught at
      // every call site and turned back into null.
      mockChannel((call) async =>
          throw PlatformException(code: 'decode_failed', message: 'no audio track'));

      expect(await const AudioDecoder().decodeFile('/tmp/silent.mp4'), isNull);
    });

    test('an unregistered plugin is null, not a throw', () async {
      mockChannel(null); // MissingPluginException
      expect(await const AudioDecoder().decodeFile('/tmp/lesson.m4a'), isNull);
    });

    test('a malformed reply is rejected rather than half-trusted', () async {
      for (final reply in <Map<String, Object?>>[
        {'sampleRate': 44100}, // no samples
        {'samples': Float32List.fromList([0.1])}, // no rate
        {'sampleRate': 0, 'samples': Float32List.fromList([0.1])},
        {'sampleRate': 44100, 'samples': Float32List(0)},
        {'sampleRate': 44100, 'samples': 'not samples'},
      ]) {
        mockChannel((call) async => reply);
        expect(await const AudioDecoder().decodeFile('/tmp/x.m4a'), isNull,
            reason: 'reply $reply should not produce audio');
      }
    });
  });

  group('WAV never reaches the platform', () {
    test('decodes in pure Dart, leaving the channel untouched', () async {
      var channelCalled = false;
      mockChannel((call) async {
        channelCalled = true;
        return null;
      });

      final pcm = await const AudioDecoder()
          .decodeBytes(wavFile.readAsBytesSync(), extension: 'wav');

      expect(channelCalled, isFalse,
          reason: 'a platform round trip for WAV would be pure overhead, and '
              'would take every alignment test off-device');
      expect(pcm, isNotNull);
      expect(pcm!.sampleRate, greaterThan(0));
      expect(pcm.samples, isNotEmpty);
    }, skip: haveAudio ? null : 'bundled audio not present');

    test('a corrupt WAV is null, not a throw', () async {
      final pcm = await const AudioDecoder()
          .decodeBytes(Uint8List.fromList([1, 2, 3, 4]), extension: 'wav');
      expect(pcm, isNull);
    });
  });

  test('decoded PCM aligns to a score exactly as WAV bytes do', () async {
    // The seam that makes an imported mp3 a first-class medium: whatever the
    // decoder produces goes through the same aligner as a bundled WAV, so the
    // two entry points must agree.
    final bytes = wavFile.readAsBytesSync();
    final piece = MusicXmlParser().parse(xmlFile.readAsStringSync());

    final decoded =
        await const AudioDecoder().decodeBytes(bytes, extension: 'wav');
    final aligner =
        AudioScoreAutoAligner(midiGenerator: MidiGenerator.forTest());

    final fromWav = aligner.align(piece, bytes);
    final fromPcm = aligner.alignPcm(piece, decoded!);

    expect(fromPcm.generationBpm, fromWav.generationBpm);
    expect(fromPcm.anchors.length, fromWav.anchors.length);
    for (var i = 0; i < fromWav.anchors.length; i++) {
      expect(fromPcm.anchors[i].audioSec, fromWav.anchors[i].audioSec);
      expect(fromPcm.anchors[i].scoreMs, fromWav.anchors[i].scoreMs);
    }
  }, skip: haveAudio ? null : 'bundled audio not present');
}
