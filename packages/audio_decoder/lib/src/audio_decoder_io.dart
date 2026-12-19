import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:wav/wav.dart';

import 'audio_decoder_base.dart';

/// Decodes through the host platform: `AVAssetReader` on iOS,
/// `MediaExtractor`+`MediaCodec` on Android (this package's
/// `ios/Classes/AudioDecoderPlugin.swift` and
/// `android/src/main/kotlin/.../AudioDecoderPlugin.kt`). Both hand back
/// mono `Float32` at the source sample rate; everything about what to do with
/// it lives here.
///
/// WAV never reaches the channel. `package:wav` already reads it in pure Dart,
/// which is faster than a platform round trip, works in `flutter test` with no
/// device, and keeps every existing alignment test running exactly as it did.
class AudioDecoder implements AudioDecoderBase {
  /// Matches the channel name registered in both native plugins.
  static const MethodChannel channel =
      MethodChannel('audio_decoder');

  const AudioDecoder();

  /// Only iOS and Android have a plugin. Elsewhere WAV still decodes, but
  /// nothing else. Add a platform here only once it has a plugin.
  @override
  bool get isSupported =>
      debugPlatformSupported ?? (Platform.isIOS || Platform.isAndroid);

  /// Lets a host test exercise the channel contract with a mocked plugin,
  /// whatever machine it runs on. Null outside tests.
  @visibleForTesting
  static bool? debugPlatformSupported;

  @override
  Future<PcmAudio?> decodeFile(String absolutePath) async {
    final extension = _extensionOf(absolutePath);
    if (extension == 'wav') {
      try {
        return _decodeWavBytes(await File(absolutePath).readAsBytes());
      } catch (e) {
        debugPrint('AudioDecoder: WAV decode failed for $absolutePath — $e');
        return null;
      }
    }
    if (!isSupported) return null;
    return _decodeViaPlatform(absolutePath);
  }

  @override
  Future<PcmAudio?> decodeBytes(Uint8List bytes,
      {required String extension}) async {
    if (extension == 'wav') {
      try {
        return _decodeWavBytes(bytes);
      } catch (e) {
        debugPrint('AudioDecoder: WAV decode failed — $e');
        return null;
      }
    }
    if (!isSupported) return null;
    // The native decoders read files, not buffers: both APIs want a URL, and
    // handing them one avoids copying the whole compressed file across the
    // channel only for the platform to need it on disk anyway. In Stringlings,
    // asset-backed media are the only callers (a bundled track's mp3).
    final temporary = File('${(await getTemporaryDirectory()).path}/'
        'decode_${DateTime.now().microsecondsSinceEpoch}.$extension');
    try {
      await temporary.writeAsBytes(bytes);
      return await _decodeViaPlatform(temporary.path);
    } finally {
      try {
        if (await temporary.exists()) await temporary.delete();
      } catch (_) {
        // An undeleted temp file is cache noise the OS will reclaim.
      }
    }
  }

  Future<PcmAudio?> _decodeViaPlatform(String absolutePath) async {
    try {
      final result = await channel.invokeMapMethod<String, Object?>(
        'decodeToPcm',
        {'path': absolutePath},
      );
      if (result == null) return null;
      final samples = result['samples'] ?? await _readSamplesFile(result);
      final sampleRate = (result['sampleRate'] as num?)?.toDouble() ?? 0;
      if (samples is! Float32List || sampleRate <= 0) return null;
      if (samples.isEmpty) return null;
      // Widened here rather than natively: the channel moves half as many
      // bytes as Float64 would, and the extractor wants Float64.
      final widened = Float64List(samples.length);
      for (var i = 0; i < samples.length; i++) {
        widened[i] = samples[i];
      }
      return PcmAudio(widened, sampleRate,
          mixGain: (result['mixGain'] as num?)?.toDouble() ?? 1);
    } on MissingPluginException {
      // The plugin isn't registered — an older build of the native side, or a
      // platform this was never wired up for. Same outcome as an unreadable
      // file: no analysis source.
      debugPrint('AudioDecoder: no native decoder registered on this platform.');
      return null;
    } on PlatformException catch (e) {
      debugPrint('AudioDecoder: native decode failed — ${e.code}: ${e.message}');
      return null;
    }
  }

  /// Android answers with a file of native-order `Float32` (`samplesPath`)
  /// instead of the samples themselves: the channel's codec needs about
  /// three times the array's size in Java heap to send a float array, and a
  /// 200 s backing track ran the app out of memory doing it. iOS still
  /// sends `samples`. The file is this call's to delete.
  static Future<Float32List?> _readSamplesFile(Map<String, Object?> result) async {
    final path = result['samplesPath'];
    if (path is! String) return null;
    final file = File(path);
    try {
      final bytes = await file.readAsBytes();
      final count = bytes.lengthInBytes ~/ Float32List.bytesPerElement;
      // A fresh list starts at offset 0; copy only if one ever doesn't.
      final aligned = bytes.offsetInBytes % Float32List.bytesPerElement == 0
          ? bytes
          : Uint8List.fromList(bytes);
      return Float32List.view(aligned.buffer, aligned.offsetInBytes, count);
    } finally {
      try {
        await file.delete();
      } catch (_) {
        // Cache noise the OS will reclaim.
      }
    }
  }

  PcmAudio _decodeWavBytes(Uint8List bytes) {
    final wav = Wav.read(bytes);
    return PcmAudio(wav.toMono(), wav.samplesPerSecond.toDouble());
  }

  static String _extensionOf(String path) {
    final dot = path.lastIndexOf('.');
    final slash = path.lastIndexOf(Platform.pathSeparator);
    if (dot <= slash + 1) return '';
    return path.substring(dot + 1).toLowerCase();
  }
}
