import 'dart:io';
import 'dart:math' as math;

import 'package:audio_decoder/audio_decoder.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pitch_tuner/pitch_tuner.dart' show encodeWav16;

import '../models/piece_media.dart';
import 'agent_alignment.dart';
import 'media_paths.dart';
import 'media_tools.dart';

/// The files "Ask an agent" shares, in a fresh folder under the temporary
/// directory (swept with the piece shares' leftovers, `share_out_*`).
class AgentAlignmentExport {
  final List<String> paths;

  /// The attached recording's file name and length, for the briefing.
  final String audioFile;
  final double audioSeconds;

  const AgentAlignmentExport(this.paths, this.audioFile, this.audioSeconds);
}

/// Writes the score, the recording cut to its trim (mono AAC, or a WAV
/// where there is no encoder) and the tables, named after [fileBase].
/// Throws when the recording can't be read.
Future<AgentAlignmentExport> exportAlignmentForAgent({
  required String fileBase,
  required String musicXml,
  required PieceMedia media,
  required String timelineCsv,
  String? Function(double offsetSeconds)? appAlignmentCsv,
}) async {
  final ref = media.analysis ?? media.audio;
  final path = ref == null ? null : await absolutePathOf(ref);
  if (path == null) throw StateError('The recording has no file to send');
  final pcm = await const AudioDecoder().decodeFile(path);
  if (pcm == null || pcm.samples.isEmpty) {
    throw StateError("The recording couldn't be read");
  }

  final w = AgentAlignment.windowOf(media, pcm.durationSeconds);
  final from = (w.start * pcm.sampleRate).round();
  final to = math.min(pcm.samples.length, (w.end * pcm.sampleRate).round());
  // Scaled to fit: an equal-power stereo mixdown can exceed full scale.
  var peak = 0.0;
  for (var i = from; i < to; i++) {
    peak = math.max(peak, pcm.samples[i].abs());
  }
  final scale = peak > 1 ? 1 / peak : 1.0;
  final cut = Float32List(to - from);
  for (var i = 0; i < cut.length; i++) {
    cut[i] = pcm.samples[from + i] * scale;
  }

  final dir = Directory('${(await getTemporaryDirectory()).path}/'
      'share_out_align_${DateTime.now().millisecondsSinceEpoch}');
  await dir.create(recursive: true);
  final out = <String>[];
  Future<void> write(String name, String text) async {
    final f = File('${dir.path}/$name');
    await f.writeAsString(text);
    out.add(f.path);
  }

  await write('$fileBase.musicxml', musicXml);

  final wav = File('${dir.path}/$fileBase.wav');
  await wav.writeAsBytes(encodeWav16(cut, pcm.sampleRate.round()));
  var audio = wav;
  final m4a = File('${dir.path}/$fileBase.m4a');
  try {
    await MediaTools.channel.invokeMethod<void>('encodeAac', {
      'input': wav.path,
      'output': m4a.path,
      'bitRate': 64000,
    });
    await wav.delete();
    audio = m4a;
  } on MissingPluginException {
    // No encoder here: the WAV goes, only larger.
  } on PlatformException catch (e) {
    debugPrint('[agent-align] AAC encode failed, sending the WAV: $e');
  }
  out.add(audio.path);

  await write('timeline.csv', timelineCsv);
  final app = appAlignmentCsv?.call(w.start);
  if (app != null) await write('app_alignment.csv', app);

  return AgentAlignmentExport(
      out, audio.path.split('/').last, cut.length / pcm.sampleRate);
}
