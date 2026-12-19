// The first alignment after a cold start (docs/plan.md §16, fixed
// 2026-12-18): picking a recording before anything else had initialised the
// shared MidiGenerator sent an uninitialised one to the aligner, whose
// generate() asserted "Call init() before generate()". The alignment was
// lost and the recording played without the score following it.

import 'dart:async';
import 'dart:math' as math;

import 'package:audio_decoder/audio_decoder.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:violin_practice_companion/models/piece_media.dart';
import 'package:violin_practice_companion/services/media_alignment_store.dart';
import 'package:violin_practice_companion/services/media_playback_service.dart';
import 'package:violin_practice_companion/services/media_transport.dart';
import 'package:violin_practice_companion/services/midi_generator.dart';

/// Nothing cached; remembers what gets saved.
class _MemoryStore extends MediaAlignmentStore {
  final saved = <String, MediaAlignment>{};

  @override
  Future<MediaAlignment?> load(String alignmentKey) async =>
      saved[alignmentKey];

  @override
  Future<void> save(String alignmentKey, MediaAlignment alignment) async =>
      saved[alignmentKey] = alignment;
}

/// Hands back [pcm] whatever it is given.
class _FakeDecoder implements AudioDecoderBase {
  _FakeDecoder(this.pcm);
  final PcmAudio pcm;
  int calls = 0;

  @override
  bool get isSupported => true;
  @override
  Future<PcmAudio?> decodeFile(String absolutePath) async {
    calls++;
    return pcm;
  }

  @override
  Future<PcmAudio?> decodeBytes(Uint8List bytes,
      {required String extension}) async {
    calls++;
    return pcm;
  }
}

class _IdleTransport implements MediaTransport {
  final _changes = StreamController<void>.broadcast();
  @override
  Future<void> setSource(
      {String? asset,
      String? file,
      Duration? end,
      Duration? initialPosition}) async {}
  @override
  Future<void> seek(Duration position) async {}
  @override
  Future<void> seekFresh(Duration position) async {}
  @override
  Future<void> play() async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> setSpeed(double speed) async {}
  @override
  Duration get position => Duration.zero;
  @override
  Duration? get duration => const Duration(seconds: 12);
  @override
  bool get playing => false;
  @override
  bool get completed => false;
  @override
  bool get failed => false;
  @override
  Stream<void> get changes => _changes.stream;
  @override
  ValueListenable<VideoPicture?> get picture => ValueNotifier(null);
  @override
  Future<void> dispose() async {}
}

NoteEvent _quarter(int midi) => NoteEvent(
      pitch: 'X',
      midiNumber: midi,
      octave: 4,
      noteValue: NoteValue.quarter,
      dotted: false,
      isRest: false,
    );

const _midis = [60, 62, 64, 65, 67, 69, 71, 72, 71, 69, 67, 65];

/// Four bars of three quarters: at 60 bpm, one note a second.
ParsedPiece _scale() => ParsedPiece(
      keySignature: 'C',
      keyFifths: 0,
      keyMode: KeyMode.major,
      beatsPerMeasure: 3,
      measures: [
        for (var b = 0; b < 4; b++)
          Measure(
            number: b + 1,
            notes: [for (var i = 0; i < 3; i++) _quarter(_midis[b * 3 + i])],
          ),
      ],
    );

/// The piece played as plain tones with a few harmonics, a note a second.
PcmAudio _played() {
  const rate = 22050.0;
  final samples = Float64List(rate.toInt() * _midis.length);
  for (var n = 0; n < _midis.length; n++) {
    final f = 440 * math.pow(2, (_midis[n] - 69) / 12);
    for (var i = 0; i < rate; i++) {
      final t = i / rate;
      var s = 0.0;
      for (var h = 1; h <= 4; h++) {
        s += math.sin(2 * math.pi * f * h * t) / h;
      }
      samples[n * rate.toInt() + i] = 0.3 * s;
    }
  }
  return PcmAudio(samples, rate);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a recording aligned first on a fresh service is aligned', () async {
    final failures = <String>[];
    final oldPrint = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {
      if (message != null && message.contains('alignment failed')) {
        failures.add(message);
      }
    };
    addTearDown(() => debugPrint = oldPrint);

    final store = _MemoryStore();
    final decoder = _FakeDecoder(_played());
    // The production constructor, never initialised: as at a cold start.
    final service = MediaPlaybackService(MidiGenerator(),
        store: store,
        decoder: decoder,
        heardDelay: () => 0,
        transport: _IdleTransport());
    // Any bundled asset stands in for the file: the fake decoder ignores
    // its bytes. Not a WAV, so the decoder is asked.
    const file = MediaRef.asset('assets/engine/lookup_tables/midi_patch.json');
    const media = PieceMedia(
      id: 'cold',
      label: 'Cold start',
      kind: MediaKind.imported,
      alignmentKey: 'cold',
      audio: file,
      analysis: file,
    );

    // The step load() takes for a medium with nothing cached.
    final alignment = await service.debugAlignmentFor(_scale(), media);

    expect(decoder.calls, 1);
    expect(failures, isEmpty);
    expect(alignment, isNotNull);
    expect(alignment!.anchors.length, greaterThanOrEqualTo(2));
    expect(store.saved['cold'], same(alignment));
    service.dispose();
  });
}
