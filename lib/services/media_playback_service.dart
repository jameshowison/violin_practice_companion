import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'package:musicxml_tools/musicxml_tools.dart';
import '../models/piece_media.dart';
import 'audio_output.dart';
import 'package:audio_decoder/audio_decoder.dart';
import 'package:score_sync/score_sync.dart';
import 'piece_aligner.dart';
import 'stem_timing.dart';
import 'media_alignment_store.dart';
import 'media_paths.dart';
import 'media_transport.dart';
import 'midi_generator.dart';
import 'playback_service_base.dart';
import 'practice_seams.dart';

/// What [MediaPlaybackService.load] made of a medium.
enum MediaLoadOutcome {
  /// Playing, and driving the score highlight from its own clock.
  ready,

  /// Playing, but with no alignment — the decoder could not read it, or it has
  /// no audio track at all. The score does not follow.
  playsWithoutHighlight,

  /// The file this medium names is not on disk. Recoverable by re-importing or
  /// re-recording; nothing here can fix it.
  missing,

  /// The medium is structurally unplayable (no audio ref), or the player
  /// rejected it.
  failed,
}

/// Where a recording's count-in comes from when the recording itself doesn't
/// supply enough lead-in before the first note: silence, or the bars before.
enum RecordingLeadInMode { silent, preroll }

/// How a recording's play-through is started so a count-in lands on its entry.
/// All in the RECORDING's seconds except [waitRealSec]. See
/// [MediaPlaybackService.recordingLeadIn].
typedef LeadInPlan = ({
  /// Where the audio is sought to before it plays.
  double seekAudioSec,

  /// How long the audio is held, in wall-clock seconds, before it plays — the
  /// silent part of the count.
  double waitRealSec,

  /// The recording position the count's first beat corresponds to (negative
  /// when it falls before the file starts, i.e. in the silent wait).
  double countStartAudioSec,

  /// The recording position of the first note — the count's landing.
  double entryAudioSec,

  /// Score-seconds per recording-second around the entry: the recording's
  /// local tempo, which is what the count is spaced at.
  double scorePerAudio,
});

class MediaLoadResult {
  final MediaLoadOutcome outcome;

  /// Non-null when something went wrong and the tray should say so.
  final String? message;

  const MediaLoadResult(this.outcome, [this.message]);

  bool get isPlayable =>
      outcome == MediaLoadOutcome.ready ||
      outcome == MediaLoadOutcome.playsWithoutHighlight;
}

/// Plays any [PieceMedia] that has a file behind it — a bundled backing track,
/// an imported file, or a recorded demo — and drives the score highlight from
/// its real playback position through the medium's cached DTW alignment.
///
/// This is the merge of `AudioSyncPlaybackService` and
/// `TeacherRecordingPlaybackService`. Those two classes were the same class:
/// the anchor sort, the degenerate-segment filter, both interpolators, both
/// bracket searches, the seek-target rule and all four `PlaybackServiceBase`
/// overrides were character-for-character identical, and the second one's
/// header said as much — *"kept as its own class rather than sharing
/// [AudioSyncPlaybackService] so neither feature risks the other"*. That was a
/// reasonable thing to do while teacher demos were new and might have needed
/// to diverge. They never did, and the cost of the split turned out to be real:
/// a fix to one interpolator is a fix that has to be remembered twice, and the
/// two stores drifted into holding the same anchors under different keys with
/// different migration behaviour.
///
/// The synthesized score plays here too, rendered to a file with its
/// alignment written at render time (`RenderedScorePlaybackService`, via
/// [loadAligned]; docs/rendered-score-plan.md), so it shares the recordings'
/// player, clock, clip end and count-in. (It replaced a live synth, removed
/// 2026-11-20; Silent is a clock-only player, `SilentPlaybackService`.)
class MediaPlaybackService extends PlaybackServiceBase {
  final MediaAlignmentStore _store;
  final AudioDecoderBase _decoder;
  /// Sound only, or — for a video that carries its own sound — sound and
  /// picture in one player (see [MediaTransport]). Swapped in [load].
  MediaTransport _player;

  // What [load] last gave the player, so [restartAudio] can give it again.
  String? _sourceAsset;
  String? _sourceFile;

  /// Where the player itself stops, in audio seconds; null plays to the end of
  /// the file. Set to the selection's end at each Play (see [onPlayStarted]):
  /// the native player then stops on that exact sample (AVPlayerItem's
  /// `forwardPlaybackEndTime`), where stopping it from the 40ms tick, after
  /// the heard position had got there, let the next note's attack through.
  double? _clipEndAudioSec;

  /// The file, clipped at [_clipEndAudioSec]. The clip's start is never set,
  /// so the player's position stays the file's own — every reader of it, the
  /// seeks and the video included, is unaffected. On iOS, moving the clip's
  /// end on the same file is cheap: just_audio 0.10.6 keeps the loaded
  /// AVPlayerItem and only resets its `forwardPlaybackEndTime` (`load:` in
  /// its AudioPlayer.m). Dropping the clip (no end) loads a fresh item.
  /// Android's native player re-sets its source, clipped, when the end moves
  /// (VideoTransportPlugin.kt, `setEnd`).
  Future<void> _setSource({Duration? initialPosition}) {
    final end = _clipEndAudioSec;
    return _player.setSource(
        asset: _sourceAsset,
        file: _sourceFile,
        end: end == null ? null : Duration(microseconds: (end * 1e6).round()),
        initialPosition: initialPosition);
  }

  /// The loaded video's picture when the medium's own player shows it (see
  /// [MediaTransport]). Null for sound only — and for a video the overlay
  /// must play itself: one that isn't the sound's own file (the old two-file
  /// demos, merged into one file in the dev library on 2026-11-18).
  final ValueNotifier<VideoPicture?> videoPicture = ValueNotifier(null);

  /// The native player for any recording that is a file, where the platform
  /// has one — a video's picture with it when the video is that same file;
  /// just_audio otherwise.
  Future<void> _useTransportFor(PieceMedia media, String? audioFile) {
    final audio = media.audio!, video = media.video;
    final oneFile = video != null &&
        video.storage == audio.storage &&
        video.path == audio.path;
    return _useTransport(audioFile, picture: oneFile);
  }

  /// Whether the current player shows its file's picture.
  bool _picture = false;

  Future<void> _useTransport(String? audioFile, {bool picture = false}) async {
    _picture = picture;
    NativeTransport? next;
    try {
      next = audioFile == null
          ? null
          : await NativeTransport.open(audioFile, picture: picture);
    } catch (e) {
      // Not fatal: the sound-only player and the overlay's own video remain.
      debugPrint('MediaPlaybackService: video transport failed — $e');
    }
    if (next == null && _player is JustAudioTransport) return;
    final old = _player;
    _player = next ?? JustAudioTransport();
    videoPicture.value = _player.picture.value;
    await old.dispose();
  }

  /// While stopped, shows the picture at [audioPosition] — where Play would
  /// start — by moving the player there. Nothing for a sound-only player.
  void showPictureAt(Duration audioPosition) {
    if (_player is! NativeTransport || playbackState == PlaybackState.playing) {
      return;
    }
    unawaited(_player.seek(audioPosition));
  }

  /// After the mic calibration has switched the audio session and back, the
  /// player can stay bound to the old route and play silently (seen with an
  /// AirPlay speaker). Giving it its source again rebuilds the item on the
  /// current route.
  @override
  Future<void> restartAudio() async {
    try {
      if (_player is NativeTransport && _sourceFile != null) {
        // A fresh AVPlayer on the current route, as a new source is below.
        final at = _player.position;
        // Always a new player for a video.
        await _useTransport(_sourceFile, picture: _picture);
        await _player.seek(at);
        await _watchForCompletion();
      }
      if (_sourceAsset != null || _sourceFile != null) {
        await _setSource();
      }
      await _player.setSpeed(playbackSpeed.value);
      debugPrint('[sync_cal] recording player reloaded: '
          'completed=${_player.completed} ${_player.duration}');
    } catch (e) {
      debugPrint('MediaPlaybackService: restartAudio failed — $e');
    }
  }

  List<ScoreAudioAnchor> _anchors = const [];
  PieceMedia? _media;

  // Practice reusing the recording's passes (PlayingPlan.practiceTimes,
  // docs/plan.md §10.1): the plan the cursor walks, and for each of its
  // slots the recorded slot it is heard in. Null when practice plays what
  // the recording holds (or can't be made to reuse it).
  ParsedPiece? _loadedPiece;
  PlayingPlan? _practicePlan;
  List<int>? _practiceMap;
  PracticeSeams? _seamsCache;
  MidiData? _seamsBuiltFor;
  // The segment of [_seams] being heard, set at each start and moved on at
  // each seam.
  int _seg = 0;
  // True from a seam's end until the seek back has landed: the player's
  // position is still the old segment's end meanwhile.
  bool _seamSeekPending = false;
  // Whether the player's clip end is a seam rather than the play-through's
  // own end: its completion seeks on instead of ending.
  bool _clipAtSeam = false;
  int _avOffsetMs = 0;
  StreamSubscription<void>? _playerStateSub;

  /// Where the count-in's lead-in comes from when the recording can't supply
  /// it — set by the transport from the app-wide preference before [play].
  RecordingLeadInMode leadInMode = RecordingLeadInMode.silent;

  // The current play-through's lead-in, while a count-in is being given.
  LeadInPlan? _leadIn;
  Timer? _leadInTimer;
  // Wall-clock second at which a silent lead-in ends and the audio starts.
  double? _leadInEndsAt;
  // True until the start seek has landed: until then the player's position is
  // wherever the previous run left it.
  bool _seekPending = false;
  // Bumped per play so a stale seek/timer can't start a later run's audio.
  int _playGeneration = 0;
  // The virtual position never runs backward across the hand-over from the
  // wall clock to the player's (which reports late for a moment on start).
  double _lastVirtualAudioSec = double.negativeInfinity;

  /// True while a one-time alignment is running — the first load of a medium
  /// with nothing cached, or an explicit [realign]. The tray shows "Aligning…"
  /// rather than controls while this is set.
  final ValueNotifier<bool> isAligning = ValueNotifier(false);

  /// Mirrors [AutoAlignmentResult.hasCompressedAnchors]; the UI surfaces
  /// [alignmentReviewMessage] rather than silently trusting the alignment.
  final ValueNotifier<bool> alignmentLooksUncertain = ValueNotifier(false);

  /// Current playback rate, mirrored here rather than living only in the
  /// tray's local state, so the floating video overlay — a different widget
  /// entirely — can match it without a second source of truth.
  final ValueNotifier<double> playbackSpeed = ValueNotifier(1.0);

  MediaPlaybackService(
    super.generator, {
    MediaAlignmentStore? store,
    AudioDecoderBase? decoder,
    double Function()? heardDelay,
    @visibleForTesting MediaTransport? transport,
  })  : _store = store ?? MediaAlignmentStore(),
        _player = transport ?? JustAudioTransport(),
        _decoder = decoder ?? const AudioDecoder(),
        _heardDelay = heardDelay ??
            (() => AudioOutput.heardDelaySeconds(AudioSyncSource.recording));

  /// Real seconds between the player reaching a position and that moment
  /// being heard, beyond what the player already allows for: AVPlayer's
  /// position is meant to be what is heard, so this is 0 until a calibration
  /// measures otherwise (see [AudioOutput.heardDelaySeconds]). Read live, so a
  /// route change or the sync slider applies mid-play.
  final double Function() _heardDelay;

  /// The aligner's parameters for the instrument the piece is viewed as
  /// (`InstrumentProfile.alignment`), set by whoever owns this service:
  /// `mediaPlaybackServiceProvider` follows the instrument setting. Read when
  /// an alignment is computed, so a change applies to the next one only.
  AlignmentProfile alignmentProfile = AlignmentProfile.bowedStrings;

  /// Semitones from the notes as shown to the source's own pitch: nonzero
  /// when the piece is shown in another key (`InstrumentView`), and then a
  /// recording is aligned in both keys ([_runAlignment]). Set by
  /// `mediaPlaybackServiceProvider`, like [alignmentProfile].
  int viewToSourceSemitones = 0;

  PieceMedia? get media => _media;
  List<ScoreAudioAnchor> get anchors => List.unmodifiable(_anchors);

  /// Absolute path of this medium's video, already resolved — null when the
  /// medium is audio-only. Read by the floating video overlay.
  String? get videoPath => videoPathNotifier.value;

  /// [videoPath], for the overlay to follow. It changes in [load], which runs
  /// after the screen has rebuilt for the new selection: an overlay that only
  /// read [videoPath] on rebuild kept the previous medium's video on screen
  /// while the new one's audio played.
  final ValueNotifier<String?> videoPathNotifier = ValueNotifier(null);
  int get avOffsetMs => _avOffsetMs;
  Duration get rawAudioPosition => _player.position;

  /// The recording position being HEARD now: [rawAudioPosition] less the
  /// output delay, in audio time (which runs at [playbackSpeed]). Everything
  /// shown — highlight, count-in, video — follows this one.
  double _heardAudioSec() =>
      _player.position.inMicroseconds / 1e6 -
      _heardDelay() * playbackSpeed.value;

  Duration get heardAudioPosition =>
      Duration(microseconds: (_heardAudioSec() * 1e6).round());

  /// Whether the recording is actually sounding: playing, and not inside a
  /// count-in's silent wait or the seek before it. True through a count-in
  /// only when the count is heard over the recording's own intro (a
  /// from-the-top start) or a preroll — which is when the video should run.
  bool get isSounding {
    if (!_player.playing || _seekPending || _seamSeekPending) return false;
    final endsAt = _leadInEndsAt;
    return endsAt == null || _wallNow() >= endsAt;
  }

  /// Whether the score highlight is being driven. False for a medium that
  /// plays but could not be aligned.
  bool get isAligned => _anchors.length >= 2;

  /// The loaded recording's own tempo in quarter-note bpm, measured from its
  /// alignment; null when it isn't aligned. See [recordingBpmFrom].
  double? get recordingBpm => recordingBpmFrom(_anchors, _generationBpm);
  int _generationBpm = 0;

  /// A recording's tempo, from its anchors: the score time they span (at
  /// [generationBpm], which every `scoreMs` was generated at) over the audio
  /// time they span. First to last anchor only, so a lead-in or a trailing
  /// piano outro doesn't count — which is what makes this better than
  /// [generationBpm] itself, an estimate from the file's whole duration.
  static double? recordingBpmFrom(
      List<ScoreAudioAnchor> anchors, int generationBpm) {
    if (anchors.length < 2 || generationBpm <= 0) return null;
    final scoreSec = (anchors.last.scoreMs - anchors.first.scoreMs) / 1000;
    final audioSec = anchors.last.audioSec - anchors.first.audioSec;
    if (scoreSec <= 0 || audioSec <= 0) return null;
    return generationBpm * scoreSec / audioSec;
  }

  /// Slowest and fastest a recording is played: past these the time-stretch
  /// is audibly smeared, and a preset that far from the recording is better
  /// served by the synthesized score.
  static const minSpeed = 0.5, maxSpeed = 2.0;

  /// The playback rate that plays a recording at [recordingBpm] at
  /// [targetBpm] — how the tray's shared Slow / Medium / Performance presets
  /// apply to a recording. 1.0 when the recording's tempo is unknown.
  static double speedFor(double targetBpm, double? recordingBpm) {
    if (recordingBpm == null || recordingBpm <= 0) return 1.0;
    return (targetBpm / recordingBpm).clamp(minSpeed, maxSpeed);
  }

  /// Sorts anchors by [ScoreAudioAnchor.audioSec], breaking ties on
  /// [ScoreAudioAnchor.scoreMs]. Salt Creek's B section is chroma-identical to
  /// A (chroma is octave-invariant), so the DTW cost matrix has little to
  /// discriminate on right at a repeat boundary and two anchors can land on
  /// equal/near-equal audioSec — `List.sort` isn't stable, so an explicit
  /// tie-break keeps [currentPlaybackSeconds]'s interpolation genuinely
  /// monotonic instead of occasionally inverted.
  static List<ScoreAudioAnchor> sortAnchors(List<ScoreAudioAnchor> anchors) {
    return [...anchors]..sort((a, b) {
        final byAudio = a.audioSec.compareTo(b.audioSec);
        return byAudio != 0 ? byAudio : a.scoreMs.compareTo(b.scoreMs);
      });
  }

  /// Drops anchors that would leave a zero-width segment, so every
  /// consecutive pair is strictly increasing in *both* components and the
  /// interpolators below can divide by their deltas unguarded.
  ///
  /// [sortAnchors] only fixes the *ordering* of the equal-`audioSec` anchors
  /// it describes; the pair is still there afterwards, and both
  /// [_scoreSecForAudioSec] and [_audioSecForScoreSec] divide by a segment's
  /// delta with no zero check — a tie made `t` infinite or NaN and threw the
  /// cursor to the end of the piece (or nowhere at all) for as long as that
  /// segment was the bracketed one. Real alignments do produce ties: Salt
  /// Creek's cached anchors have one and the Galopede teacher demo had three.
  ///
  /// Within a run of anchors sharing an `audioSec`, the *last* one survives —
  /// [sortAnchors] has already put the largest `scoreMs` last, and that
  /// instant is the earliest the audio can be said to have reached all of
  /// them. Keeping the earliest instead would stall the cursor at the start
  /// of the run until the next anchor.
  static List<ScoreAudioAnchor> dropDegenerateSegments(
      List<ScoreAudioAnchor> sorted) {
    if (sorted.length < 2) return sorted;
    final kept = <ScoreAudioAnchor>[];
    for (var i = 0; i < sorted.length; i++) {
      final isLastOfAudioRun =
          i == sorted.length - 1 || sorted[i + 1].audioSec != sorted[i].audioSec;
      if (!isLastOfAudioRun) continue;
      // A zero `scoreMs` delta breaks the inverse map the same way a zero
      // `audioSec` delta breaks the forward one.
      if (kept.isNotEmpty && sorted[i].scoreMs == kept.last.scoreMs) continue;
      kept.add(sorted[i]);
    }
    // Never hand back something the `>= 2` checks below can't work with; an
    // unusable pair still interpolates to *something*, where one anchor
    // disables highlight tracking entirely.
    return kept.length >= 2 ? kept : sorted;
  }

  /// Loads [media] for [piece], aligning it first if nothing is cached.
  ///
  /// Alignment runs at most once per [PieceMedia.alignmentKey] — so a piece's
  /// two bundled tracks cost one alignment between them, and switching
  /// between them afterwards is just a different file on the same timeline.
  ///
  /// [timingSource] is the recording [PieceMedia.timingFrom] names, for a
  /// backing track timed from its session's melody track: that one is
  /// aligned (or its cached alignment read) and this one's laid out from it.
  /// Without it such a medium plays unaligned.
  Future<MediaLoadResult> load({
    required ParsedPiece piece,
    required PieceMedia media,
    PieceMedia? timingSource,
  }) async {
    final audio = media.audio;
    if (audio == null) {
      return const MediaLoadResult(
          MediaLoadOutcome.failed, 'This medium has no audio.');
    }
    if (!await mediaExists(audio)) {
      return const MediaLoadResult(MediaLoadOutcome.missing,
          'The file for this recording is missing. Re-import or re-record it.');
    }

    _media = media;
    _avOffsetMs = media.avOffsetMs;
    // The player first, so the overlay knows whether to show its picture by
    // the time it hears of the video.
    await _useTransportFor(
        media, audio.isAsset ? null : await absolutePathOf(audio));
    videoPathNotifier.value =
        media.video == null ? null : await absolutePathOf(media.video!);

    final alignment = media.timingFrom != null
        ? await _stemAlignment(piece, media, timingSource)
        : await _alignmentFor(piece, media);
    _anchors = alignment == null
        ? const []
        : dropDegenerateSegments(sortAnchors(alignment.anchors));
    _generationBpm = alignment?.generationBpm ?? 0;
    _setReuse(piece, media.playingPlan);

    // The generation BPM matters only when there are anchors to be consistent
    // with; unaligned, the timeline is never consulted, and the current tempo
    // is as good a value as any.
    await loadPieceAtBpm(piece, alignment?.generationBpm ?? currentBpm);
    // Judged afresh rather than read from the store, which keeps whatever
    // rule was current when the medium was aligned: a stored flag from before
    // pauses in rests were excused would otherwise stay up until a realign.
    alignmentLooksUncertain.value = alignment != null &&
        ScoreAligner.looksCompressed(alignment.anchors,
            generator.generate(piece, alignment.generationBpm,
                plan: media.playingPlan?.recorded));

    try {
      if (audio.isAsset) {
        _sourceAsset = audio.path;
        _sourceFile = null;
      } else {
        _sourceFile = (await absolutePathOf(audio))!;
        _sourceAsset = null;
      }
      // A new file starts unclipped; the first Play sets its end.
      _clipEndAudioSec = null;
      await _setSource();
    } catch (e) {
      debugPrint('MediaPlaybackService: player rejected ${media.id} — $e');
      return MediaLoadResult(
          MediaLoadOutcome.failed, "This file can't be played.");
    }

    await _watchForCompletion();
    await setPlaybackSpeed(playbackSpeed.value);

    return isAligned
        ? const MediaLoadResult(MediaLoadOutcome.ready)
        : const MediaLoadResult(
            MediaLoadOutcome.playsWithoutHighlight,
            'This file plays, but it could not be matched to the score, so the '
            'notation will not follow along.',
          );
  }

  /// Loads a file whose alignment is already known exactly — the rendered
  /// score (`RenderedScorePlaybackService`), made from the note schedule
  /// at [generationBpm] — so there is no medium, no store and no DTW: the
  /// rest is a recording's path, from the player to the count-in.
  @protected
  Future<MediaLoadResult> loadAligned({
    required ParsedPiece piece,
    required String file,
    required List<ScoreAudioAnchor> anchors,
    required int generationBpm,
  }) async {
    _media = null;
    _avOffsetMs = 0;
    await _useTransport(file);
    videoPathNotifier.value = null;
    _anchors = sortAnchors(anchors);
    alignmentLooksUncertain.value = false;
    _generationBpm = generationBpm;
    _setReuse(piece, null);
    await loadPieceAtBpm(piece, generationBpm);
    try {
      _sourceFile = file;
      _sourceAsset = null;
      _clipEndAudioSec = null;
      await _setSource();
    } catch (e) {
      debugPrint('MediaPlaybackService: player rejected $file — $e');
      return MediaLoadResult(
          MediaLoadOutcome.failed, "This file can't be played.");
    }
    await _watchForCompletion();
    await setPlaybackSpeed(playbackSpeed.value);
    return const MediaLoadResult(MediaLoadOutcome.ready);
  }

  /// [load] for a test: [media] with [anchors] as its alignment, on the
  /// player given to the constructor, with no file, store or decoder.
  @visibleForTesting
  Future<void> debugLoad({
    required ParsedPiece piece,
    required PieceMedia media,
    required List<ScoreAudioAnchor> anchors,
    required int generationBpm,
  }) async {
    _media = media;
    _anchors = dropDegenerateSegments(sortAnchors(anchors));
    _generationBpm = generationBpm;
    _setReuse(piece, media.playingPlan);
    await loadPieceAtBpm(piece, generationBpm);
    _sourceFile = 'test';
    _sourceAsset = null;
    _clipEndAudioSec = null;
    await _watchForCompletion();
  }

  /// The player's clip end, in audio seconds, for a test.
  @visibleForTesting
  double? get debugClipEndAudioSec => _clipEndAudioSec;

  /// [load]'s own alignment step, without the player, for a test.
  @visibleForTesting
  Future<MediaAlignment?> debugAlignmentFor(
          ParsedPiece piece, PieceMedia media) =>
      _alignmentFor(piece, media);

  /// Cached alignment, or a fresh one, or null when this medium cannot be
  /// aligned at all.
  Future<MediaAlignment?> _alignmentFor(
      ParsedPiece piece, PieceMedia media) async {
    // Whatever instrument it was aligned for: a cached alignment is not
    // invalidated when [alignmentProfile] changes (see
    // InstrumentProfile.alignment). Realign to apply a new one.
    final cached = await _store.load(media.alignmentKey);
    // Anchors made for another playing plan are on another timeline: as
    // good as none (a plan synced from another device lands here).
    if (cached != null && cached.isForPlan(media.playingPlan)) return cached;

    final analysis = media.analysis;
    if (analysis == null) return null;

    isAligning.value = true;
    try {
      final result = await _runAlignment(piece, media);
      if (result == null) return null;
      final alignment = MediaAlignment(
        anchors: result.anchors,
        generationBpm: result.generationBpm,
        hasCompressedAnchors: result.hasCompressedAnchors,
        playingPlan: media.playingPlan?.key ?? '',
      );
      // Fewer than two anchors is not a usable alignment and must not be
      // cached — caching it would make every later load skip straight to a
      // result it can't interpolate with.
      if (alignment.anchors.length < 2) return null;
      await _store.save(media.alignmentKey, alignment);
      return alignment;
    } finally {
      isAligning.value = false;
    }
  }

  /// A backing track's alignment, laid out from its session's melody track
  /// [source] (`stem_timing.dart`): the melody's anchors once per pass of
  /// [media]'s plan. Made afresh on every load, never cached, so it follows
  /// a realign of the melody; it costs one timeline. Null when [source] is
  /// missing, can't be aligned, or plays the tune differently: more than one
  /// pass, or other repeats than [media] does.
  Future<MediaAlignment?> _stemAlignment(
      ParsedPiece piece, PieceMedia media, PieceMedia? source) async {
    if (source == null || source.timingFrom != null) {
      debugPrint('[align] ${media.alignmentKey}: timing source '
          '${media.timingFrom} ${source == null ? 'not found' : 'is itself timed from another'}');
      return null;
    }
    final melodyPlan = (source.playingPlan ?? PlayingPlan.asWritten).recorded;
    final plan = (media.playingPlan ?? PlayingPlan.asWritten).recorded;
    if (melodyPlan.passes != 1 || plan.withPasses(1) != melodyPlan) {
      debugPrint('[align] ${media.alignmentKey}: timing source '
          '${source.id} plays ${melodyPlan.key}, this ${plan.key}');
      return null;
    }
    final melody = await _alignmentFor(piece, source);
    if (melody == null) return null;
    await generator.init();
    final onePass =
        generator.generate(piece, melody.generationBpm, plan: melodyPlan);
    final melodyAnchors = dropDegenerateSegments(sortAnchors(melody.anchors));
    final anchors = stemAnchors(melodyAnchors, onePass, plan.passes);
    if (anchors == null || anchors.length < 2) return null;
    final pass = (passPeriodScoreSeconds(onePass) ?? 0) *
        (recordingSecondsPerScoreSecond(melodyAnchors) ?? 0);
    debugPrint('[align] ${media.alignmentKey}: from ${source.id}, '
        '${plan.passes} passes ${pass.toStringAsFixed(3)} s apart');
    return MediaAlignment(
      anchors: anchors,
      generationBpm: melody.generationBpm,
      playingPlan: media.playingPlan?.key ?? '',
    );
  }

  /// Runs DTW against [media]'s analysis source, decoding it first if it isn't
  /// already WAV, and telling the aligner where in the file the tune is if the
  /// user has said (see [PieceMedia.contentStartSeconds]).
  ///
  /// Returns null on any failure to obtain samples. That is not an error path
  /// so much as the ordinary answer for a file format the platform can't
  /// read — the medium still plays, it just doesn't drive the score.
  Future<AutoAlignmentResult?> _runAlignment(
      ParsedPiece piece, PieceMedia media) async {
    // Non-null by [_alignmentFor]'s own guard, which is where the "this medium
    // can't be aligned at all" answer is produced.
    final analysis = media.analysis!;
    try {
      // Here, not in each caller: the first alignment after a cold start
      // came from [load] before anything had initialised the generator, and
      // its generate() refused (docs/plan.md §16, fixed 2026-12-18). Once
      // done, init() returns at once.
      await generator.init();
      Uint8List? wavBytes;
      PcmAudio? pcm;
      if (analysis.isWav) {
        wavBytes = await readMediaBytes(analysis);
      } else {
        final path = await absolutePathOf(analysis);
        pcm = path != null
            ? await _decoder.decodeFile(path)
            : await _decoder.decodeBytes(await readMediaBytes(analysis),
                extension: analysis.extension);
        if (pcm == null || pcm.samples.isEmpty) return null;
      }
      Future<AutoAlignmentResult> alignWith(MidiGenerator g) =>
          AudioScoreAutoAligner(
                  midiGenerator: g,
                  profile: alignmentProfile,
                  plan: media.playingPlan?.recorded)
              .alignInBackground(
            piece,
            wavBytes: wavBytes,
            pcm: pcm,
            contentStartSeconds: media.contentStartSeconds,
            contentEndSeconds: media.contentEndSeconds,
          );
      final shown = await alignWith(generator);
      // A piece shown in another key than its source's (a key change, a
      // viola's fifth down): the recording may be in either, and chroma
      // can't match the wrong one. Align with both and keep the closer.
      // The anchors are times only, so either result fits the piece as
      // shown, and a cached one stays right when the key changes again.
      if (viewToSourceSemitones % 12 == 0) return shown;
      final source = generator.transposed(viewToSourceSemitones);
      await source.init();
      final other = await alignWith(source);
      debugPrint('[align] ${media.alignmentKey}: shown key cost '
          '${shown.averageDtwCost.toStringAsFixed(3)}, source key cost '
          '${other.averageDtwCost.toStringAsFixed(3)}');
      return other.averageDtwCost < shown.averageDtwCost ? other : shown;
    } catch (e) {
      debugPrint('MediaPlaybackService: alignment failed for $analysis — $e');
      return null;
    }
  }

  /// Computes a fresh alignment for [media] and replaces the cached one,
  /// without loading the file for playback — for realigning a whole library
  /// at once (`lib/debug/realign_all.dart`). Null when it can't be aligned,
  /// in which case the cached alignment is left as it was.
  Future<MediaAlignment?> recomputeAlignment(
      ParsedPiece piece, PieceMedia media) async {
    // Timed from another recording: nothing of its own to align.
    if (media.analysis == null || media.timingFrom != null) return null;
    final result = await _runAlignment(piece, media);
    if (result == null || result.anchors.length < 2) return null;
    final alignment = MediaAlignment(
      anchors: result.anchors,
      generationBpm: result.generationBpm,
      hasCompressedAnchors: result.hasCompressedAnchors,
      playingPlan: media.playingPlan?.key ?? '',
    );
    await _store.save(media.alignmentKey, alignment);
    return alignment;
  }

  /// Clears this medium's cached alignment and runs it again — for when the
  /// score itself has changed since the alignment was computed. A backing
  /// track timed from [timingSource] realigns that, which it follows.
  Future<MediaLoadResult> realign({
    required ParsedPiece piece,
    required PieceMedia media,
    PieceMedia? timingSource,
  }) async {
    await _store.clear(media.timingFrom != null && timingSource != null
        ? timingSource.alignmentKey
        : media.alignmentKey);
    return load(piece: piece, media: media, timingSource: timingSource);
  }

  /// Ends the play-through when the player runs out — of the file, or of the
  /// clip at the selection's end ([_clipEndAudioSec]): stop, or with Loop on
  /// go round again ([endReached]).
  ///
  /// The clip is what ends an aligned selection: the tick's own end check
  /// can't get there first, since the HEARD position trails the player's by
  /// the output delay and the clip holds the player at the end. So the end is
  /// taken once that delay has passed — when the last of the selection has
  /// actually been heard, rather than cut off in the speaker's buffer.
  ///
  /// Also needed for an unaligned medium, which has no score time: without
  /// this the transport would sit on "playing" after the audio finished.
  Future<void> _watchForCompletion() async {
    await _playerStateSub?.cancel();
    _playerStateSub = _player.changes.listen((_) {
      // The player gave up: the speaker wouldn't take the sound. Stop, so the
      // tray shows Play again; it offers the speaker picker
      // (MediaTransport.speakerFailures).
      if (_player.failed && playbackState == PlaybackState.playing) {
        stop();
        return;
      }
      if (!_player.completed ||
          playbackState != PlaybackState.playing) {
        return;
      }
      // No bars to loop: the end of the file is just the end.
      if (!isAligned) {
        stop();
        return;
      }
      // Only a completion AT the end. Going round a loop, the seek back to the
      // start is briefly still reported as "completed" (at the new position),
      // and taking that for an end restarted each pass ~0.1s in. And one end
      // at a time: an end already being waited out isn't re-armed.
      final endSec = _clipEndAudioSec ??
          (_player.duration?.inMicroseconds ?? 0) / 1e6;
      if (_player.position.inMicroseconds / 1e6 < endSec - 0.05 ||
          (_endTimer?.isActive ?? false)) {
        return;
      }
      final generation = _playGeneration;
      // A seam ends only the recording's pass, not the play-through.
      final seam = _clipAtSeam;
      _endTimer = Timer(
          Duration(microseconds: (_heardDelay() * 1e6).round()), () {
        if (generation != _playGeneration) return;
        seam ? _crossSeam(generation) : endReached();
      });
    });
  }

  Timer? _endTimer;

  Future<void> setPlaybackSpeed(double speed) async {
    playbackSpeed.value = speed;
    await _player.setSpeed(speed);
  }

  /// How to start a recording so a count of [countScoreSec] (score-seconds,
  /// at the alignment's generation tempo — the same seconds the anchors'
  /// `scoreMs` are in) lands on the note at [startScoreSec].
  ///
  /// The count is extended BACK from the known entry at the recording's local
  /// tempo, so it lines up with the recording's own pulse, intro or not:
  /// - from the beginning ([fromBeginning]) the file plays from 0 as it always
  ///   has, and an intro at least as long as the count simply carries it — no
  ///   wait at all. A shorter intro is topped up with silence first.
  /// - mid-piece, [preroll] starts the audio a count early, so the bars before
  ///   the entry play under it (silence for whatever falls before the file's
  ///   start); otherwise the audio waits at the entry for the whole count.
  ///
  /// The file's start is [fileStart]: where the user trimmed it to
  /// ([PieceMedia.contentStartSeconds]), so nothing before the trim plays.
  ///
  /// Null when there aren't two anchors to place anything with.
  static LeadInPlan? recordingLeadIn({
    required List<ScoreAudioAnchor> anchors,
    required double startScoreSec,
    required double countScoreSec,
    required bool fromBeginning,
    required bool preroll,
    double speed = 1.0,
    double fileStart = 0,
  }) {
    if (anchors.length < 2 || countScoreSec <= 0) return null;
    final entry = audioSecForScoreSec(anchors, startScoreSec);
    final slope = localScorePerAudio(anchors, startScoreSec,
        windowScoreSec: countScoreSec * 2);
    final countAudio = countScoreSec / slope;
    final countStart = entry - countAudio;
    final double seek;
    final start = math.min(fileStart, entry);
    if (fromBeginning) {
      seek = start;
    } else if (preroll) {
      seek = countStart < start ? start : countStart;
    } else {
      seek = entry;
    }
    final behind = seek - countStart;
    return (
      seekAudioSec: seek,
      waitRealSec: behind <= 0 ? 0 : behind / (speed <= 0 ? 1 : speed),
      countStartAudioSec: countStart,
      entryAudioSec: entry,
      scorePerAudio: slope,
    );
  }

  /// Score-seconds per recording-second just after [startScoreSec]: from the
  /// anchor at (or the last before) the start to the last within
  /// [windowScoreSec] past it. Forward only — what comes before the entry may
  /// be an intro the anchors don't describe. Falls back to the whole
  /// alignment's slope, and to 1, if that window is degenerate.
  static double localScorePerAudio(
      List<ScoreAudioAnchor> anchors, double startScoreSec,
      {required double windowScoreSec}) {
    double slopeOf(ScoreAudioAnchor a, ScoreAudioAnchor b) =>
        (b.scoreMs - a.scoreMs) / 1000 / (b.audioSec - a.audioSec);
    bool ok(double v) => v.isFinite && v > 0;

    final startMs = startScoreSec * 1000;
    final endMs = startMs + windowScoreSec * 1000;
    var i = 0;
    while (i + 2 < anchors.length && anchors[i + 1].scoreMs <= startMs) {
      i++;
    }
    var j = i + 1;
    while (j + 1 < anchors.length && anchors[j + 1].scoreMs <= endMs) {
      j++;
    }
    final local = slopeOf(anchors[i], anchors[j]);
    if (ok(local)) return local;
    final global = slopeOf(anchors.first, anchors.last);
    return ok(global) ? global : 1.0;
  }

  /// [anchors]' inverse map, score-seconds → recording-seconds, extrapolating
  /// along the end segments.
  static double audioSecForScoreSec(
      List<ScoreAudioAnchor> anchors, double scoreSec) {
    final scoreMs = scoreSec * 1000;
    final lo = _bracketBelowByScoreMs(anchors, scoreMs);
    final a = anchors[lo], b = anchors[lo + 1];
    final t = (scoreMs - a.scoreMs) / (b.scoreMs - a.scoreMs);
    return a.audioSec + t * (b.audioSec - a.audioSec);
  }

  // --- Anchor interpolation ------------------------------------------------

  /// Piecewise-linear interpolation across every anchor — unlike a single
  /// global line through just the first/last point, this can represent real
  /// local tempo variation between measures. Positions outside the anchor
  /// range extrapolate along the nearest segment.
  double _scoreSecForAudioSec(double audioSec) {
    final lo = _bracketBelow(audioSec);
    final a = _anchors[lo], b = _anchors[lo + 1];
    final t = (audioSec - a.audioSec) / (b.audioSec - a.audioSec);
    return (a.scoreMs + t * (b.scoreMs - a.scoreMs)) / 1000.0;
  }

  double _audioSecForScoreSec(double scoreSec) =>
      audioSecForScoreSec(_anchors, scoreSec);

  /// Index `i` such that segment `[i, i+1]` brackets [audioSec] (clamped to
  /// the nearest end segment when out of range) — `i+1` is always valid.
  int _bracketBelow(double audioSec) {
    if (audioSec <= _anchors.first.audioSec) return 0;
    if (audioSec >= _anchors[_anchors.length - 2].audioSec) {
      return _anchors.length - 2;
    }
    var lo = 0, hi = _anchors.length - 1;
    while (hi - lo > 1) {
      final mid = (lo + hi) >> 1;
      if (_anchors[mid].audioSec <= audioSec) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  static int _bracketBelowByScoreMs(
      List<ScoreAudioAnchor> anchors, double scoreMs) {
    if (scoreMs <= anchors.first.scoreMs) return 0;
    if (scoreMs >= anchors[anchors.length - 2].scoreMs) {
      return anchors.length - 2;
    }
    var lo = 0, hi = anchors.length - 1;
    while (hi - lo > 1) {
      final mid = (lo + hi) >> 1;
      if (anchors[mid].scoreMs <= scoreMs) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  @override
  bool get supportsCountIn => isAligned;

  /// The order playback lays out: the loaded recording's plan, whose
  /// timeline its anchors are on, or the practice order when practice
  /// reuses its passes (then mapped onto that timeline by [_seams]).
  @override
  PlayingPlan? get playingPlan => _practicePlan ?? _media?.playingPlan;

  /// Whether practice is reusing the recording's passes: the cursor walks
  /// more than the recording holds, and the player seeks back at each seam.
  bool get reusesPasses => _seams != null;

  void _setReuse(ParsedPiece piece, PlayingPlan? plan) {
    _loadedPiece = piece;
    _practicePlan = null;
    _practiceMap = null;
    _seamsCache = null;
    _seamsBuiltFor = null;
    _seg = 0;
    if (plan == null || !plan.reusesPasses) return;
    // The alignment screen offers reuse only where it maps, so only a plan
    // made against another version of the score lands here: it plays as
    // recorded.
    final map = ParsedPiece.practiceMap(piece.measures, plan);
    if (map == null) return;
    _practicePlan = ParsedPiece.practicePlanOf(piece.measures, plan);
    _practiceMap = map;
  }

  /// The practice timeline as stretches of the recorded one, for the
  /// timeline loaded now; null with no reuse (every conversion below is
  /// then the identity, and playback is exactly as before).
  PracticeSeams? get _seams {
    final map = _practiceMap, d = timeline, piece = _loadedPiece;
    if (map == null || d == null || piece == null || !isAligned) return null;
    if (!identical(d, _seamsBuiltFor)) {
      _seamsBuiltFor = d;
      _seamsCache = PracticeSeams.build(
          d,
          generator.generate(piece, currentBpm,
              plan: _media?.playingPlan?.recorded),
          map);
    }
    return _seamsCache;
  }

  /// Practice second [t] on the recorded timeline (the anchors'), in the
  /// segment it falls in.
  double _toRecorded(double t) {
    final s = _seams;
    return s == null ? t : s.toRecorded(t, s.indexAt(t));
  }

  /// Practice score-seconds for the recording position [audioSec], heard in
  /// the segment being played. Held at the segment's start until a seam's
  /// seek lands, and never before it (the heard position trails the
  /// player's by the output delay just after the seek).
  double _practiceSecForAudioSec(double audioSec) {
    final recorded = _scoreSecForAudioSec(audioSec);
    final s = _seams;
    if (s == null) return recorded;
    final seg = _seg.clamp(0, s.segments.length - 1);
    final start = s.segments[seg].practiceStart;
    if (_seamSeekPending) return start;
    final t = s.toPractice(recorded, seg);
    return seg > 0 && t < start ? start : t;
  }

  /// Where the player should stop for the segment being heard: the
  /// play-through's end ([endScore], practice seconds; null for the file's
  /// end) when it falls in this segment, else the segment's seam. Sets
  /// [_clipAtSeam].
  double? _clipEndFor(double? endScore) {
    final s = _seams;
    _clipAtSeam = false;
    // The whole piece runs to the trim's end, or the file's (null).
    final trimEnd = _media?.contentEndSeconds;
    if (s == null) {
      return endScore == null ? trimEnd : _audioSecForScoreSec(endScore);
    }
    final seg = _seg.clamp(0, s.segments.length - 1);
    final inThis =
        endScore != null && endScore <= s.segments[seg].practiceEnd + 1e-6;
    if (!inThis && !s.isLast(seg)) {
      _clipAtSeam = true;
      return _audioSecForScoreSec(s.recordedEnd(seg));
    }
    return endScore == null
        ? trimEnd
        : _audioSecForScoreSec(s.toRecorded(endScore, seg));
  }

  /// At a seam: on to the next segment, by a seek back in the recording.
  /// The seam a looping selection has: [_seekClipped] seeks a fresh item
  /// where the player has stopped at its end (CLAUDE.md, audio traps 3 and
  /// 5), and moves the clip on to the next seam or the play-through's end.
  void _crossSeam(int generation) {
    final s = _seams;
    if (s == null || s.isLast(_seg)) {
      endReached();
      return;
    }
    _seg++;
    _seamSeekPending = true;
    // Any count-in is long over: what is heard now is the anchor curve's.
    _leadIn = null;
    final seek =
        _seekClipped(_audioSecForScoreSec(s.segments[_seg].recordedStart));
    unawaited(seek.done.then((_) {
      if (generation != _playGeneration ||
          playbackState != PlaybackState.playing) {
        return;
      }
      _seamSeekPending = false;
      unawaited(_player.play());
    }));
  }

  static double _wallNow() => DateTime.now().microsecondsSinceEpoch / 1e6;

  /// The recording position playback is at, counting a silent lead-in as the
  /// stretch of "recording" before [LeadInPlan.seekAudioSec] — so the count
  /// runs on one clock whether it is heard over the intro, over silence, or
  /// over both in turn.
  double _virtualAudioSec(LeadInPlan lead) {
    // All three branches are shifted by the same output delay, so the
    // hand-overs between them stay seamless.
    final double v;
    final endsAt = _leadInEndsAt;
    final now = _wallNow();
    final delayAudioSec = _heardDelay() * playbackSpeed.value;
    if (endsAt != null && now < endsAt) {
      v = lead.seekAudioSec -
          (endsAt - now) * playbackSpeed.value -
          delayAudioSec;
    } else if (_seekPending) {
      v = lead.seekAudioSec - delayAudioSec;
    } else {
      v = _heardAudioSec();
    }
    if (v > _lastVirtualAudioSec) _lastVirtualAudioSec = v;
    return _lastVirtualAudioSec;
  }

  /// Before the entry, during a count-in, score time is a straight line back
  /// from the entry at the local tempo — so the count's last beat falls on the
  /// first note however the anchor curve's first segment happens to lie.
  /// After it, and with no count, the anchor curve as always.
  @override
  double? currentPlaybackSeconds() {
    if (!isAligned) return null;
    final lead = _leadIn;
    if (lead != null) {
      final v = _virtualAudioSec(lead);
      if (v < lead.entryAudioSec) {
        return countInLandingSeconds -
            (lead.entryAudioSec - v) * lead.scorePerAudio;
      }
    }
    return _practiceSecForAudioSec(_heardAudioSec());
  }

  @override
  void prepareStart(double startOffsetSeconds) {
    _leadInTimer?.cancel();
    _leadInTimer = null;
    _leadInEndsAt = null;
    _lastVirtualAudioSec = double.negativeInfinity;
    _seamSeekPending = false;
    _seg = _seams?.indexAt(startOffsetSeconds) ?? 0;
    _leadIn = activeCountIn == null
        ? null
        // Counted back from the first note HEARD — the one the alignment
        // actually knows — so a pickup's hidden lead rest is part of the count.
        : recordingLeadIn(
            anchors: _anchors,
            startScoreSec: _toRecorded(countInLandingSeconds),
            countScoreSec:
                countInSeconds + countInLandingSeconds - startOffsetSeconds,
            fromBeginning: _fromTheTop(startOffsetSeconds),
            preroll: leadInMode == RecordingLeadInMode.preroll,
            speed: playbackSpeed.value,
            fileStart: _trimStart,
          );
  }

  @override
  double get scoreSecondsPerRealSecond {
    final lead = _leadIn;
    return lead == null ? 1.0 : lead.scorePerAudio * playbackSpeed.value;
  }

  /// The intro's start in score-seconds, when the file starts playing before
  /// the count does (a from-the-top start into a recording with an intro).
  @override
  double? get introStartSeconds {
    final lead = _leadIn;
    if (lead == null || lead.seekAudioSec >= lead.countStartAudioSec) {
      return null;
    }
    return countInLandingSeconds -
        (lead.entryAudioSec - lead.seekAudioSec) * lead.scorePerAudio;
  }

  /// Looks ahead by [highlightLeadSeconds] on the real audio clock, THEN
  /// maps that future position through the anchor curve — not the other way
  /// around. [_scoreSecForAudioSec] is piecewise-linear with a different
  /// local slope between each pair of anchors (real recorded tempo isn't the
  /// generated score's tempo, and drifts bar to bar), so padding its output
  /// in score-seconds would give a different amount of real-world
  /// anticipation depending where in the piece playback currently is —
  /// pronounced across a segment with a near-1:1 slope, next to invisible
  /// across a compressed one. Padding the input keeps the lead pinned to
  /// real seconds, which is what a listener actually perceives.
  @override
  double? highlightAdvanceSeconds() {
    if (!isAligned) return null;
    final aheadAudioSec = _heardAudioSec() + highlightLeadSeconds;
    return _practiceSecForAudioSec(aheadAudioSec);
  }

  /// The real-audio position to start playback from for a [play] that began
  /// at [startOffsetSeconds]. A play of the whole piece from its true
  /// beginning ([_fromTheTop]) seeks to the recording's real `0` instead of
  /// [_audioSecForScoreSec]'s answer (the first anchor — see
  /// docs/audio-sync-dtw-open-boundaries.md) so any unmatched intro the
  /// recording has still plays. A selection, even one starting on bar 1, and
  /// a start mid-piece have no intro to play, and seek straight to the mapped
  /// position.
  double _seekTargetAudioSec(double startOffsetSeconds,
          {bool? fromTheTop}) =>
      seekTargetAudioSec(
        anchors: _anchors,
        isAligned: isAligned,
        // Under reuse, in the recording's pass this practice second is heard in.
        startOffsetSeconds: _toRecorded(startOffsetSeconds),
        fromTheTop: fromTheTop ?? _fromTheTop(startOffsetSeconds),
        playsIntro: playsIntroWithoutCount,
        fileStart: _trimStart,
      );

  /// [_seekTargetAudioSec], pure, for tests. An intro plays from
  /// [fileStart], where the user trimmed the file to, never before it.
  @visibleForTesting
  static double seekTargetAudioSec({
    required List<ScoreAudioAnchor> anchors,
    required bool isAligned,
    required double startOffsetSeconds,
    required bool fromTheTop,
    required bool playsIntro,
    double fileStart = 0,
  }) {
    if (!isAligned) return fileStart;
    final target = audioSecForScoreSec(anchors, startOffsetSeconds);
    return fromTheTop && playsIntro ? math.min(fileStart, target) : target;
  }

  /// The trim's start ([PieceMedia.contentStartSeconds]): a play from the
  /// top starts here, not at the file's own start.
  double get _trimStart => _media?.contentStartSeconds ?? 0;

  /// Whether this play-through is the whole piece from its first note: it
  /// starts at score 0 and runs to the piece's end ([selectionEndSeconds] is
  /// null). Only then does the recording's intro belong to it. A selection of
  /// the opening bars, and every pass of its loop, starts on bar 1 itself.
  bool _fromTheTop(double startOffsetSeconds) =>
      startOffsetSeconds <= 0 && selectionEndSeconds == null;

  /// Whether a from-the-top play with no count-in still plays whatever comes
  /// before the first anchor. True for a recording, whose intro is part of
  /// the performance; false for a rendered score, whose intro is only the
  /// woodblock count — with the count off, it starts on the first bar.
  @protected
  bool get playsIntroWithoutCount => true;

  /// Where in the recording a play from [scoreSeconds] would begin — the
  /// same choice [play] makes — for showing a paused video at that spot.
  /// [fromTheTop] says whether that play would be the whole piece (no
  /// selection); by default, any start at score 0.
  Duration audioPositionForScoreSeconds(double scoreSeconds,
          {bool? fromTheTop}) =>
      Duration(
          microseconds: (_seekTargetAudioSec(scoreSeconds,
                      fromTheTop: fromTheTop ?? scoreSeconds <= 0) *
                  1e6)
              .round());

  /// Nothing to highlight yet while real playback is still inside an
  /// unmatched intro (see [_seekTargetAudioSec]) — [_scoreSecForAudioSec]
  /// would otherwise extrapolate backward past the first anchor into a
  /// meaningless negative score position that [PlaybackServiceBase] would
  /// clamp onto note 0, lighting it up well before it actually plays.
  @override
  double? initialHighlightSeconds() {
    if (!isAligned) return null;
    // Counting in with nothing of the recording before the count: sit on the
    // note being counted towards, as the synthesized score does.
    final lead = _leadIn;
    if (lead != null) {
      return introStartSeconds == null
          ? startOffsetSeconds + highlightLeadSeconds
          : null;
    }
    final audioSec = _seekTargetAudioSec(startOffsetSeconds);
    if (audioSec < _anchors.first.audioSec) return null;
    return _practiceSecForAudioSec(audioSec + highlightLeadSeconds);
  }

  /// Always seeks first — the one player is reused for every play-through,
  /// so without an explicit seek it resumes wherever the previous one left
  /// it rather than actually starting over.
  ///
  /// With a count-in, the seek and any silent wait come from the play-through's
  /// [LeadInPlan] (see [prepareStart]), and the audio starts only once the
  /// seek has landed — so the virtual clock never reads a stale position.
  ///
  /// The player is also told where this play-through ends ([_clipEndAudioSec]),
  /// so it stops on that sample itself rather than being stopped late.
  // Diagnostic: each play-through of a recording is traced like a
  // calibration (AudioCalibrationPlugin.swift, "Trace") — route changes,
  // interruptions, engine resets and the native player's state — and
  // appended to Documents/sync_cal_trace.txt at Stop, for
  // `scripts/pull_sync_trace.sh`. Hunting the mid-play switch to AirPlay
  // going silent (Hazel iPad, 2026-11-18). A no-op where there's no plugin.
  static const _trace =
      MethodChannel('violin_practice_companion/audio_calibration');
  bool _tracing = false;

  void _traceCall(String method, [Object? args]) {
    _trace.invokeMethod<Object?>(method, args).catchError((_) => null);
  }

  @override
  void onPlayStarted(MidiData data, double startOffsetSeconds) {
    if (!_tracing) {
      _tracing = true;
      _traceCall('traceStart', 'playback ${_media?.id ?? 'rendered score'}');
    }
    final generation = ++_playGeneration;
    _endTimer?.cancel();
    final lead = _leadIn;
    if (lead == null) {
      final audioSec = _seekTargetAudioSec(startOffsetSeconds);
      final seek = _seekClipped(audioSec);
      if (!seek.reclipped) {
        unawaited(_player.play());
        _measureStart(audioSec, generation);
      } else {
        unawaited(seek.done.then((_) {
          if (generation == _playGeneration &&
              playbackState == PlaybackState.playing) {
            unawaited(_player.play());
            _measureStart(audioSec, generation);
          }
        }));
      }
      return;
    }
    if (lead.waitRealSec > 0) {
      _leadInEndsAt = _wallNow() + lead.waitRealSec;
    }
    _seekPending = true;
    final seek = _seekClipped(lead.seekAudioSec).done.whenComplete(() {
      if (generation == _playGeneration) _seekPending = false;
    });
    void start() {
      if (generation != _playGeneration ||
          playbackState != PlaybackState.playing) {
        return;
      }
      unawaited(_player.play());
      _measureStart(lead.seekAudioSec, generation);
    }

    if (lead.waitRealSec > 0) {
      // Play goes in early by the speaker's start-up delay, so the sound
      // starts when the count ends rather than that long after: the count
      // runs on the phone's clock until [_leadInEndsAt], the player's clock
      // only once it has started (AudioOutput.startDelaySeconds).
      final early = AudioOutput.startDelaySeconds;
      final at = math.max(0.0, lead.waitRealSec - early);
      _leadInTimer = Timer(
          Duration(microseconds: (at * 1e6).round()), () async {
        await seek;
        start();
      });
    } else {
      unawaited(seek.then((_) => start()));
    }
  }

  /// Measures how long the player took, after Play, to start its clock from
  /// [fromAudioSec], and records it for this speaker
  /// ([AudioOutput.recordStartDelay]). Polled, since the clock's start is
  /// only seen as a position that has moved; the start is then worked back
  /// from how far it has moved.
  void _measureStart(double fromAudioSec, int generation) {
    final calledAt = _wallNow();
    var polls = 0;
    Timer.periodic(const Duration(milliseconds: 100), (t) {
      if (generation != _playGeneration ||
          playbackState != PlaybackState.playing ||
          ++polls > 40) {
        t.cancel();
        return;
      }
      final moved = _player.position.inMicroseconds / 1e6 - fromAudioSec;
      if (moved < 0.02) return;
      t.cancel();
      final speed = playbackSpeed.value;
      final startedAt = _wallNow() - moved / (speed > 0 ? speed : 1);
      AudioOutput.recordStartDelay(startedAt - calledAt);
    });
  }

  /// Seeks to [audioSec], first moving the player's end to this play-through's
  /// ([selectionEndSeconds], through the anchors) if it has changed. `reclipped`
  /// says the source was re-set, which the caller must wait for before
  /// playing; a loop pass, or Play again on the same range, is a plain seek.
  ///
  /// The re-set is given [audioSec] as its initial position, so the position
  /// the clock reads jumps straight there, as a seek's does, rather than
  /// passing through 0 while the source is swapped.
  ({Future<void> done, bool reclipped}) _seekClipped(double audioSec) {
    final target = Duration(microseconds: (audioSec * 1e6).round());
    final endScore = isAligned ? selectionEndSeconds : null;
    // Unaligned (an orchestra, a piano part): no bars to clip to, but still
    // the trim's end.
    final end =
        isAligned ? _clipEndFor(endScore) : _media?.contentEndSeconds;
    if (end == _clipEndAudioSec ||
        (_sourceAsset == null && _sourceFile == null)) {
      // Stopped at the end (a loop going round, Play after a stop at the
      // selection's end): a fresh item, not a seek of the ended one — which
      // stalled AVPlayer on AirPlay (MediaTransport.seekFresh).
      return (
        done: _player.completed ? _player.seekFresh(target) : _player.seek(target),
        reclipped: false,
      );
    }
    _clipEndAudioSec = end;
    Future<void> reclip() async {
      try {
        await _setSource(initialPosition: target);
        // just_audio 0.10.6 keeps the speed across a new source (its Dart
        // layer re-sends it to a new platform player; iOS reapplies its
        // stored rate on load and play; ExoPlayer's parameters persist), so
        // this is insurance only.
        await _player.setSpeed(playbackSpeed.value);
        await _player.seek(target);
      } catch (e) {
        debugPrint('MediaPlaybackService: re-clip failed — $e');
      }
    }

    return (done: reclip(), reclipped: true);
  }

  @override
  void onStopped() {
    _playGeneration++;
    _endTimer?.cancel();
    _leadInTimer?.cancel();
    _leadInTimer = null;
    _leadInEndsAt = null;
    _seekPending = false;
    _seamSeekPending = false;
    _player.pause();
    if (_tracing) {
      _tracing = false;
      _traceCall('traceStop');
    }
  }

  /// Played to the piece's end, a recording runs to its clip's end (the
  /// trim's, or the file's), and [_watchForCompletion] ends it there.
  @override
  bool get runsPastPieceEnd => isAligned;

  @override
  void onTick(double playbackTime, MidiData data) {
    // No-op: the recording already makes the sound; nothing to trigger.
  }

  @override
  void dispose() {
    _leadInTimer?.cancel();
    _endTimer?.cancel();
    super.dispose();
    unawaited(_playerStateSub?.cancel());
    unawaited(_player.dispose());
    videoPicture.dispose();
    isAligning.dispose();
    alignmentLooksUncertain.dispose();
    playbackSpeed.dispose();
    videoPathNotifier.dispose();
  }
}
