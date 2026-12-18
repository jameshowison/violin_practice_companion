import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musicxml_tools/musicxml_tools.dart'
    show ParsedPiece, PlayingPlan, RepeatSpan;

import '../models/alignment_hints.dart';
import '../models/piece.dart';
import '../models/piece_media.dart';
import '../services/media_paths.dart';
import '../services/media_transport.dart';
import '../services/providers.dart';
import '../services/recording_loudness.dart';
import '../services/stem_timing.dart' show suggestedPasses;
import '../services/trim_window.dart';
import '../ui/adaptive/adaptive.dart';
import '../widgets/loudness_strip.dart';
import '../widgets/playing_plan_controls.dart';
import 'agent_alignment_screen.dart';
import 'repeat_structure_screen.dart';

/// What Realign on the [RecordingAlignmentScreen] did; null is Cancel.
enum AlignmentOutcome {
  /// The window or the plan changed and was saved, which threw the old
  /// alignment away: playing the medium realigns it.
  saved,

  /// Nothing changed: the caller asks for a realign as it stands.
  realignAsIs,
}

/// One screen for aligning a recording to the score (docs/plan.md §10.1):
/// where the tune is in the file, what the recording plays of the score's
/// repeats, how practice plays a repeat the recording shortens, and
/// Realign.
///
/// The window is set by dragging the two edges of a bracket over the whole
/// recording, as the Photos and Voice Memos trimmers do (option 2 without
/// the magnifier). Nothing the parent needs to see sits under the finger:
/// the grab tabs hang below the strip, the time of the edge being dragged is
/// shown large above it, and a video's picture above that. Dragging an edge
/// seeks there and plays a moment of it; letting go plays the kept part from
/// its start (the start edge), or its last few seconds (the end edge).
///
/// Below it, the repeats, folded (docs/plan.md §10.3): one line saying what
/// the recording plays ("Plays the repeats as the score does"), and "Custom
/// repeat structure…", which opens [RepeatStructureScreen] to say what is
/// different. Where the recording plays a repeat fewer times than the
/// score, practice can still play it as the score does, hearing the
/// recording's pass again (`PlayingPlan.practiceTimes`); that is
/// preselected, and offered only where the recording holds every bar it
/// needs ([practiceChoices]).
///
/// A medium with no stored row to keep a window or plan on (a bundled
/// track) gets just the explanation and Realign.
class RecordingAlignmentScreen extends ConsumerStatefulWidget {
  const RecordingAlignmentScreen({
    super.key,
    required this.pieceId,
    required this.media,
    this.piece,
    this.entry,
    this.loadEnvelope,
    this.openTransport,
  });

  final String pieceId;
  final PieceMedia media;

  /// The score, for its repeats; null shows no repeat controls.
  final ParsedPiece? piece;

  /// The piece in the library, for "Ask an agent" (its MusicXML and title);
  /// null offers no agent.
  final Piece? entry;

  /// For tests; [RecordingLoudness.envelopeFor] otherwise.
  final Future<LoudnessEnvelope?> Function(PieceMedia media)? loadEnvelope;

  /// For tests; the recording's own native player otherwise.
  final Future<MediaTransport?> Function(PieceMedia media)? openTransport;

  @override
  ConsumerState<RecordingAlignmentScreen> createState() =>
      _RecordingAlignmentScreenState();
}

/// For [plan] (what a recording holds): the score's [repeats] it plays fewer
/// times than written, and of those the ones practice can replay from it,
/// each on its own. A repeat with endings recorded once holds only the last
/// ending, so it is not [reusable] (nor, by the same rule, a stretch a
/// D.C. or D.S. needs that the recording doesn't hold).
({List<RepeatSpan> shortened, List<RepeatSpan> reusable}) practiceChoices(
    ParsedPiece piece, List<RepeatSpan> repeats, PlayingPlan plan) {
  final recorded = plan.recorded;
  final shortened = [
    for (final r in repeats)
      if ((recorded.repeatTimes[r.measureNumber] ?? r.writtenTimes) <
          r.writtenTimes)
        r,
  ];
  final reusable = [
    for (final r in shortened)
      if (ParsedPiece.practiceMap(piece.measures,
              recorded.withPracticeTimes(r.measureNumber, r.writtenTimes)) !=
          null)
        r,
  ];
  return (shortened: shortened, reusable: reusable);
}

/// [plan]'s recorded counts with practice playing each of [reusable] as the
/// score does, or with no practice counts (as recorded) when not [reuse].
PlayingPlan planWithPractice(
    PlayingPlan plan, List<RepeatSpan> reusable, bool reuse) {
  var out = plan.recorded;
  if (!reuse) return out;
  for (final r in reusable) {
    out = out.withPracticeTimes(r.measureNumber, r.writtenTimes);
  }
  return out;
}

class _RecordingAlignmentScreenState
    extends ConsumerState<RecordingAlignmentScreen> {
  bool get _editable => widget.media.isRemovable;

  late final List<RepeatSpan> _repeats = widget.piece == null || !_editable
      ? const []
      : ParsedPiece.repeatsOf(widget.piece!.measures);

  /// What the recording holds; the practice counts are [_reuse].
  late PlayingPlan _plan =
      (widget.media.playingPlan ?? PlayingPlan.asWritten).recorded;

  /// Practice plays a shortened repeat as the score does. Preselected,
  /// unless the stored plan already shortens one and chose "as recorded".
  late bool _reuse = !_storedShortens || widget.media.playingPlan!.reusesPasses;

  /// The recording of the same session this one takes its timing from
  /// ([PieceMedia.timingFrom]): a backing track beside its melody track.
  late String? _timingFrom = widget.media.timingFrom;

  /// What else they have said about the recording.
  late AlignmentHints _hints =
      widget.media.alignmentHints ?? AlignmentHints.none;

  /// The repeats and the agent, folded under "Advanced alignment tweaks…"
  /// so the trim is all a first look shows. Open from the start once the
  /// recording has been said to differ from the score.
  late bool _advanced = !_plan.isAsWritten || !_hints.isEmpty;

  bool get _storedShortens {
    final piece = widget.piece, stored = widget.media.playingPlan;
    if (piece == null || stored == null) return false;
    return practiceChoices(piece, _repeats, stored).shortened.isNotEmpty;
  }

  static const _dragGrain = 0.4, _nudgeGrain = 1.5, _endPreview = 3.0;

  /// A snap reaches this many pixels either side of the finger...
  static const _snapPixels = 8.0;

  /// ...but never less or more than these, in seconds.
  static const _snapMin = 0.05, _snapMax = 0.5;

  LoudnessEnvelope? _envelope;
  MediaTransport? _transport;
  TrimWindow? _window;
  late bool _loading = _editable;

  TrimEdge? _dragging;
  double _raw = 0;
  double? _snappedTo;

  late final ThrottledSeeker _seeker = ThrottledSeeker(
    (d) => _transport?.seek(d) ?? Future.value(),
    onLanded: _seekLanded,
  );
  bool _wantPlay = false;
  double _stopAt = 0;
  DateTime _stopDeadline = DateTime.now();
  double? _playhead;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _open();
  }

  Future<void> _open() async {
    final media = widget.media;
    // Nothing to trim or count: no need to read the file.
    if (!_editable) return;
    final results = await Future.wait<Object?>([
      (widget.loadEnvelope ?? RecordingLoudness().envelopeFor)(media),
      (widget.openTransport ?? _openNative)(media),
    ]);
    final envelope = results[0] as LoudnessEnvelope?;
    final transport = results[1] as MediaTransport?;
    if (!mounted) {
      await transport?.dispose();
      return;
    }
    final duration = envelope?.durationSeconds ??
        (transport?.duration?.inMicroseconds ?? 0) / 1e6;
    setState(() {
      _envelope = envelope;
      _transport = transport;
      _loading = false;
      if (duration > 0) {
        _window = TrimWindow.initial(
            start: media.contentStartSeconds,
            end: media.contentEndSeconds,
            duration: duration);
        _playhead = _window!.start;
      }
    });
    if (_window != null) unawaited(_seeker.request(_at(_window!.start)));
  }

  /// The recording's own player: AVPlayer / ExoPlayer for a file, with its
  /// picture when the video is the same file; just_audio for an asset, or
  /// where there is no native player.
  static Future<MediaTransport?> _openNative(PieceMedia media) async {
    final audio = media.audio;
    if (audio == null) return null;
    try {
      if (audio.isAsset) {
        final t = JustAudioTransport();
        await t.setSource(asset: audio.path);
        return t;
      }
      final path = (await absolutePathOf(audio))!;
      final native =
          await NativeTransport.open(path, picture: media.video == audio);
      if (native != null) return native;
      final t = JustAudioTransport();
      await t.setSource(file: path);
      return t;
    } catch (e) {
      debugPrint('[trim] could not open ${audio.path} — $e');
      return null;
    }
  }

  @override
  void dispose() {
    _tick?.cancel();
    final t = _transport;
    _transport = null;
    if (t != null) unawaited(t.pause().whenComplete(t.dispose));
    super.dispose();
  }

  static Duration _at(double seconds) =>
      Duration(microseconds: (math.max(0.0, seconds) * 1e6).round());

  // ── Playing ──────────────────────────────────────────────────────────────

  /// Plays [from]…[to] of the file, through the seeker so a drag's many
  /// requests collapse to the latest.
  void _playRange(double from, double to) {
    final w = _window;
    if (w == null || _transport == null) return;
    from = from.clamp(0.0, w.duration).toDouble();
    to = to.clamp(from, w.duration).toDouble();
    _stopAt = to;
    // A guard for a position that stops being reported (the native player
    // drops its events while a seek is in flight): stop on the wall clock too.
    _stopDeadline = DateTime.now().add(
        Duration(milliseconds: ((to - from) * 1000).round() + 600));
    _wantPlay = true;
    _tick ??= Timer.periodic(const Duration(milliseconds: 30), (_) => _onTick());
    unawaited(_seeker.request(_at(from)));
    setState(() => _playhead = from);
  }

  void _seekLanded(Duration position, Duration took) {
    debugPrint('[trim] seek ${(position.inMilliseconds / 1000).toStringAsFixed(2)}s '
        'took ${took.inMilliseconds}ms');
    final t = _transport;
    if (t == null || !_wantPlay || _seeker.hasPending) return;
    unawaited(t.play());
  }

  void _onTick() {
    final t = _transport;
    if (t == null || !mounted) return;
    final pos = t.position.inMicroseconds / 1e6;
    if (_wantPlay &&
        !_seeker.busy &&
        (pos >= _stopAt - 0.01 || DateTime.now().isAfter(_stopDeadline))) {
      _pause();
      return;
    }
    if (!_wantPlay) {
      _tick?.cancel();
      _tick = null;
    }
    if (_dragging == null && pos != _playhead) setState(() => _playhead = pos);
  }

  void _pause() {
    _wantPlay = false;
    _tick?.cancel();
    _tick = null;
    unawaited(_transport?.pause());
    if (mounted) setState(() {});
  }

  void _togglePlay() {
    final w = _window;
    if (w == null) return;
    if (_wantPlay) {
      _pause();
      return;
    }
    final at = _playhead ?? w.start;
    final from = at >= w.start && at < w.end - 0.1 ? at : w.start;
    _playRange(from, w.end);
  }

  void _playFromStart() {
    final w = _window;
    if (w != null) _playRange(w.start, w.end);
  }

  /// A moment at [edge]: after a start, before an end — the side of it that
  /// is kept.
  void _audition(TrimEdge edge, double grain) {
    final w = _window!;
    final t = w.edge(edge);
    edge == TrimEdge.start
        ? _playRange(t, math.min(w.end, t + grain))
        : _playRange(math.max(w.start, t - grain), t);
  }

  // ── Editing ──────────────────────────────────────────────────────────────

  void _onDragStart(TrimEdge edge) {
    setState(() {
      _dragging = edge;
      _raw = _window!.edge(edge);
      _snappedTo = null;
    });
  }

  void _onDragUpdate(TrimEdge edge, double delta, double secondsPerPixel) {
    final w = _window!;
    _raw = (_raw + delta).clamp(0.0, w.duration).toDouble();
    var target = _raw;
    final tolerance =
        (secondsPerPixel * _snapPixels).clamp(_snapMin, _snapMax).toDouble();
    final snap = snapTarget(_raw, _envelope?.snapPoints ?? const [], tolerance);
    final next = w.withEdge(edge, snap ?? target);
    final snapped = snap != null && next.edge(edge) == snap ? snap : null;
    if (snapped != null && snapped != _snappedTo) appSelectionHaptic();
    if (next == w && snapped == _snappedTo) return;
    setState(() {
      _window = next;
      _snappedTo = snapped;
      _playhead = next.edge(edge);
    });
    _audition(edge, _dragGrain);
  }

  void _onDragEnd(TrimEdge edge) {
    setState(() {
      _dragging = null;
      _snappedTo = null;
    });
    final w = _window!;
    edge == TrimEdge.start
        ? _playRange(w.start, w.end)
        : _playRange(math.max(w.start, w.end - _endPreview), w.end);
  }

  void _nudge(TrimEdge edge, double by) {
    final w = _window!;
    final next = w.withEdge(edge, w.edge(edge) + by);
    if (next == w) return;
    setState(() => _window = next);
    _audition(edge, _nudgeGrain);
  }

  void _reset() {
    final w = _window;
    if (w == null) return;
    setState(() => _window = w.whole);
  }

  /// The plan Realign stores: the steppers' counts, and practice's choice
  /// for the repeats they shorten.
  PlayingPlan get _planToSave {
    final piece = widget.piece;
    if (piece == null) return _plan;
    return planWithPractice(
        _plan, practiceChoices(piece, _repeats, _plan).reusable, _reuse);
  }

  /// Saves what changed, plan first, then the window (each throws the old
  /// alignment away), and says so; with nothing changed, asks for a realign
  /// as it stands.
  Future<void> _realign() async {
    final media = widget.media;
    if (!_editable) {
      Navigator.of(context).pop(AlignmentOutcome.realignAsIs);
      return;
    }
    final plan = _planToSave;
    final planChanged =
        plan != (media.playingPlan ?? PlayingPlan.asWritten);
    final stored = _window?.stored;
    final windowChanged = stored != null &&
        (stored.start != media.contentStartSeconds ||
            stored.end != media.contentEndSeconds);
    final timingChanged = _timingFrom != media.timingFrom;
    final hints = _hints.tidied;
    final actions = ref.read(mediaActionsProvider);
    var current = media;
    // Hints don't change what the aligner does: kept, but no realign.
    if (hints != (media.alignmentHints ?? AlignmentHints.none)) {
      await actions.setAlignmentHints(widget.pieceId, current, hints);
      current = current.withAlignmentHints(hints);
    }
    if (!mounted) return;
    if (!planChanged && !windowChanged && !timingChanged) {
      Navigator.of(context).pop(AlignmentOutcome.realignAsIs);
      return;
    }
    _pause();
    if (timingChanged) {
      await actions.setTimingFrom(widget.pieceId, current, _timingFrom);
      current = current.withTimingFrom(_timingFrom);
    }
    if (planChanged) {
      await actions.setPlayingPlan(widget.pieceId, current, plan);
      current = current.withPlayingPlan(plan);
    }
    if (windowChanged) {
      await actions.setContentWindow(
        widget.pieceId,
        current,
        startSeconds: stored.start,
        endSeconds: stored.end,
      );
    }
    if (mounted) Navigator.of(context).pop(AlignmentOutcome.saved);
  }

  // ── Layout ───────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final cupertino = isCupertino(context);
    return Scaffold(
      appBar: AppBar(
        leadingWidth: cupertino ? 88 : null,
        leading: cupertino
            ? TextButton(
                key: const Key('align_cancel'),
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Cancel'),
              )
            : IconButton(
                key: const Key('align_cancel'),
                icon: const Icon(Icons.close),
                tooltip: 'Cancel',
                onPressed: () => Navigator.of(context).pop(),
              ),
        title: const Text('Align recording'),
        centerTitle: true,
        actions: [
          TextButton(
            key: const Key('align_realign'),
            onPressed: _loading ? null : _realign,
            child: const Text('Realign',
                style: TextStyle(fontWeight: FontWeight.w600)),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: SafeArea(child: _body(context)),
    );
  }

  Widget _body(BuildContext context) {
    if (_loading) {
      return const Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          CircularProgressIndicator.adaptive(),
          SizedBox(height: 12),
          Text('Reading the recording…'),
        ]),
      );
    }
    final theme = Theme.of(context);
    final note = theme.textTheme.bodySmall
        ?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    const realignNote = Text(
        'Realign re-runs the sync between this recording and the score, '
        'replacing the current one: worth doing if the score has been edited '
        'or the highlight drifts from the music.');
    if (!_editable) {
      return const Padding(padding: EdgeInsets.all(24), child: realignNote);
    }
    final w = _window;
    return LayoutBuilder(builder: (context, constraints) {
      final children = <Widget>[
        if (w == null)
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text("This recording couldn't be opened for trimming.",
                textAlign: TextAlign.center),
          )
        else
          ..._trimmer(w, constraints.maxHeight),
        const Divider(height: 24),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (w != null) ...[
                Text(
                  'Drag the ends to where the tune starts and stops, so '
                  'talking, tuning or a false start isn\'t matched against '
                  'the score.',
                  style: note,
                ),
                const SizedBox(height: 16),
              ],
              ..._timingSection(theme, note),
              if (widget.piece != null) ...[
                _advancedToggle(theme),
                const SizedBox(height: 8),
              ],
              if (widget.piece != null && _advanced) ...[
                ..._repeatsSection(theme, note),
                const SizedBox(height: 16),
                if (widget.entry != null) ...[
                  ..._agentSection(theme, note),
                  const SizedBox(height: 16),
                ],
              ],
              DefaultTextStyle.merge(style: note, child: realignNote),
              const SizedBox(height: 16),
            ],
          ),
        ),
      ];
      return Center(
        child: ConstrainedBox(
          // An iPad's width would make a second of the strip a long drag
          // and push the nudges far apart; a phone's is the design.
          constraints: const BoxConstraints(maxWidth: 720),
          child: SingleChildScrollView(
            key: const Key('align_scroll'),
            padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
            child: Column(children: children),
          ),
        ),
      );
    });
  }

  /// The bracket and its controls, at the top of the screen. A video's
  /// picture sits above them, kept small enough on a phone that the strip
  /// and its tabs stay in view.
  List<Widget> _trimmer(TrimWindow w, double height) {
    final picture = _transport?.picture;
    final video = picture == null
        ? null
        : ValueListenableBuilder<VideoPicture?>(
            valueListenable: picture,
            // No room is kept until there is a picture to show.
            builder: (_, p, _) => p == null
                ? const SizedBox.shrink()
                : SizedBox(
                    height: (height * 0.25).clamp(100.0, 240.0),
                    child: Center(
                      child: AspectRatio(
                        aspectRatio: p.aspectRatio,
                        child: RotatedBox(
                          quarterTurns: (p.rotation ~/ 90) % 4,
                          child: Texture(textureId: p.textureId),
                        ),
                      ),
                    ),
                  ),
          );
    return [
      ?video,
      _Readout(
        window: w,
        dragging: _dragging,
        snapped: _snappedTo != null,
      ),
      const SizedBox(height: 4),
      TrimStrip(
        key: const Key('trim_strip'),
        envelope: _envelope,
        window: w,
        playheadSeconds: _playhead,
        activeEdge: _dragging,
        onEdgeDragStart: _onDragStart,
        onEdgeDragUpdate: _onDragUpdate,
        onEdgeDragEnd: _onDragEnd,
        onTap: (s) => _playRange(s, s < w.end ? w.end : w.duration),
      ),
      const SizedBox(height: 8),
      _NudgeRow(
          edge: TrimEdge.start,
          seconds: w.start,
          onNudge: (by) => _nudge(TrimEdge.start, by)),
      _NudgeRow(
          edge: TrimEdge.end,
          seconds: w.end,
          onNudge: (by) => _nudge(TrimEdge.end, by)),
      const SizedBox(height: 4),
      // One line on a phone; wraps only where the words can't fit.
      Wrap(
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          IconButton.filled(
            key: const Key('trim_play'),
            iconSize: 36,
            tooltip: _wantPlay ? 'Pause' : 'Play',
            icon: Icon(_wantPlay ? Icons.pause : Icons.play_arrow),
            onPressed: _transport == null ? null : _togglePlay,
          ),
          const SizedBox(width: 8),
          TextButton.icon(
            key: const Key('trim_play_from_start'),
            icon: const Icon(Icons.skip_previous),
            label: const Text('Play from start'),
            onPressed: _transport == null ? null : _playFromStart,
          ),
          TextButton.icon(
            key: const Key('trim_reset'),
            icon: const Icon(Icons.restore),
            label: const Text('Reset'),
            onPressed: w == w.whole ? null : _reset,
          ),
        ],
      ),
    ];
  }

  /// The other recordings of this piece a backing track can take its timing
  /// from: any with audio that is aligned on its own.
  List<PieceMedia> _timingSources() {
    final all =
        ref.watch(pieceMediaProvider(widget.pieceId)).valueOrNull ?? const [];
    return [
      for (final m in all)
        if (m.id != widget.media.id &&
            m.kind != MediaKind.synthesized &&
            m.audio != null &&
            m.timingFrom == null)
          m,
    ];
  }

  /// [_timingFrom] chosen as [id], and the times through suggested from the
  /// two files' lengths when the plan doesn't already say.
  Future<void> _chooseTimingFrom(String? id, List<PieceMedia> sources) async {
    setState(() => _timingFrom = id);
    final source = sources.where((m) => m.id == id).firstOrNull;
    final here = _window?.duration;
    if (source == null || here == null || _plan.passes != 1) return;
    final there = await (widget.loadEnvelope ?? RecordingLoudness().envelopeFor)(
        source);
    if (!mounted || there == null || _timingFrom != id) return;
    final passes = suggestedPasses(here, there.durationSeconds);
    if (passes != _plan.passes) {
      setState(() => _plan = _plan.withPasses(passes));
    }
  }

  /// "Same session as": a play-along backing track timed from its melody
  /// track (docs/plan.md §0), and how many times it plays the tune.
  List<Widget> _timingSection(ThemeData theme, TextStyle? note) {
    final sources = _timingSources();
    if (sources.isEmpty) return const [];
    final chosen = sources.any((m) => m.id == _timingFrom) ? _timingFrom : null;
    final passes = _plan.passes;
    return [
      Padding(
        padding: const EdgeInsets.only(left: 4, bottom: 6),
        child: Text('TIMING', style: note?.copyWith(letterSpacing: 0.6)),
      ),
      Card(
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        child: Column(children: [
          ListTile(
            title: const Text('Same session as'),
            trailing: DropdownButton<String?>(
              key: const Key('align_timing_from'),
              value: chosen,
              underline: const SizedBox.shrink(),
              items: [
                const DropdownMenuItem(value: null, child: Text('None')),
                for (final m in sources)
                  DropdownMenuItem(
                    value: m.id,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 160),
                      child: Text(m.label, overflow: TextOverflow.ellipsis),
                    ),
                  ),
              ],
              onChanged: (id) => _chooseTimingFrom(id, sources),
            ),
          ),
          if (chosen != null) ...[
            const Divider(height: 1, indent: 16),
            ListTile(
              title: Text('Plays the tune ${timesWord(passes)}',
                  key: const Key('align_timing_passes')),
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                IconButton(
                  key: const Key('align_timing_fewer'),
                  icon: const Icon(Icons.remove_circle_outline),
                  tooltip: 'Fewer times',
                  onPressed: passes > 1
                      ? () => setState(() => _plan = _plan.withPasses(passes - 1))
                      : null,
                ),
                IconButton(
                  key: const Key('align_timing_more'),
                  icon: const Icon(Icons.add_circle_outline),
                  tooltip: 'More times',
                  onPressed: passes < PlayingPlan.maxCount
                      ? () => setState(() => _plan = _plan.withPasses(passes + 1))
                      : null,
                ),
              ]),
            ),
          ],
        ]),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 6, 4, 16),
        child: Text(
          chosen != null
              ? 'Follows that recording\'s sync, once per time through: for a '
                  'backing track made in the same session as its melody track.'
              : 'For a play-along backing track with no melody: pick the '
                  'melody track it was recorded with, and it follows that '
                  'one\'s sync.',
          style: note,
        ),
      ),
    ];
  }

  /// The fold over the repeats and the agent.
  Widget _advancedToggle(ThemeData theme) {
    final scheme = theme.colorScheme;
    return InkWell(
      key: const Key('align_advanced'),
      borderRadius: BorderRadius.circular(8),
      onTap: () => setState(() => _advanced = !_advanced),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
        child: Row(children: [
          Expanded(
            child: Text('Advanced alignment tweaks…',
                style: theme.textTheme.titleSmall
                    ?.copyWith(color: scheme.primary)),
          ),
          Icon(_advanced ? Icons.expand_less : Icons.expand_more,
              color: scheme.primary),
        ]),
      ),
    );
  }

  /// The repeats, folded: what the recording plays in a line, and the way
  /// into [RepeatStructureScreen] to say what is different.
  List<Widget> _repeatsSection(ThemeData theme, TextStyle? note) {
    final asScore = _plan.isAsWritten && _hints.differences.isEmpty;
    final title = asScore
        ? (_repeats.isEmpty
            ? 'Plays the tune as the score does'
            : 'Plays the repeats as the score does')
        : describeRecordedPlan(_repeats, _plan);
    final piece = widget.piece;
    final reused = piece != null &&
        _reuse &&
        practiceChoices(piece, _repeats, _plan).reusable.isNotEmpty;
    final extras = [
      if (asScore) describeRecordedPlan(_repeats, _plan),
      if (reused) 'practised as the score does',
      if (_hints.has(RecordingDifference.partway) &&
          (_hints.startBar != null || _hints.endBar != null))
        'bars ${_hints.startBar ?? 1}–${_hints.endBar ?? 'end'}',
      if (_hints.has(RecordingDifference.order) &&
          (_hints.order ?? '').trim().isNotEmpty)
        '“${_hints.order!.trim()}”',
      if (_hints.has(RecordingDifference.other) &&
          (_hints.notes ?? '').trim().isNotEmpty)
        '“${_hints.notes!.trim()}”',
    ];
    final scheme = theme.colorScheme;
    return [
      Padding(
        padding: const EdgeInsets.only(left: 4, bottom: 6),
        child: Text('REPEATS',
            style: note?.copyWith(letterSpacing: 0.6)),
      ),
      Card(
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        child: Column(children: [
          ListTile(
            key: const Key('repeats_summary'),
            leading: Icon(asScore ? Icons.check : Icons.repeat,
                color: asScore ? Colors.green.shade700 : scheme.primary),
            title: Text(title, key: const Key('repeats_summary_title')),
            subtitle: extras.isEmpty
                ? null
                : Text(extras.join(' · '),
                    key: const Key('repeats_summary_line'),
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis),
          ),
          const Divider(height: 1, indent: 56),
          ListTile(
            key: const Key('repeats_custom'),
            leading: Icon(Icons.repeat, color: scheme.primary),
            title: Text('Custom repeat structure…',
                style: TextStyle(color: scheme.primary)),
            trailing: const Icon(Icons.chevron_right),
            onTap: _openRepeatStructure,
          ),
        ]),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 6, 4, 0),
        child: Text(
          'Only if the recording plays the tune differently from the '
          'score: skips a repeat, plays it all twice, starts partway…',
          style: note,
        ),
      ),
    ];
  }

  /// "Still not lining up?": hand the recording to a chat agent.
  List<Widget> _agentSection(ThemeData theme, TextStyle? note) {
    final scheme = theme.colorScheme;
    return [
      Padding(
        padding: const EdgeInsets.only(left: 4, bottom: 6),
        child: Text('STILL NOT LINING UP?',
            style: note?.copyWith(letterSpacing: 0.6)),
      ),
      Card(
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        child: ListTile(
          key: const Key('align_ask_agent'),
          leading: Icon(Icons.chat_bubble_outline, color: scheme.primary),
          title: Text('Ask an agent to align it…',
              style: TextStyle(color: scheme.primary)),
          trailing: const Icon(Icons.chevron_right),
          onTap: _openAgent,
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 6, 4, 0),
        child: Text(
          "For a band, an orchestra or a piano part the app can't follow: "
          "sends the score, the recording and what you've told us to a "
          'chat app.',
          style: note,
        ),
      ),
    ];
  }

  void _openAgent() {
    _pause();
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => AgentAlignmentScreen(
        piece: widget.entry!,
        parsed: widget.piece!,
        media: widget.media,
        repeats: _repeats,
        plan: _planToSave,
        hints: _hints,
        onHintsChanged: (h) => setState(() => _hints = h),
      ),
    ));
  }

  void _openRepeatStructure() {
    _pause();
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => RepeatStructureScreen(
        piece: widget.piece,
        repeats: _repeats,
        initial: (plan: _plan, reuse: _reuse, hints: _hints),
        onChanged: (r) => setState(() {
          _plan = r.plan.recorded;
          _reuse = r.reuse;
          _hints = r.hints;
        }),
      ),
    ));
  }
}

String formatTrimTime(double seconds) {
  final tenths = (seconds * 10).round();
  final m = tenths ~/ 600;
  final s = (tenths % 600) / 10;
  return '$m:${s.toStringAsFixed(1).padLeft(4, '0')}';
}

/// Large, above the strip: the edge being dragged, or what is kept.
class _Readout extends StatelessWidget {
  const _Readout(
      {required this.window, required this.dragging, required this.snapped});

  final TrimWindow window;
  final TrimEdge? dragging;
  final bool snapped;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.labelMedium
        ?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    final big = theme.textTheme.displaySmall?.copyWith(
        fontWeight: FontWeight.w600,
        fontFeatures: const [FontFeature.tabularFigures()]);
    final edge = dragging;
    final caption = switch (edge) {
      TrimEdge.start => snapped ? 'START · on a note' : 'START',
      TrimEdge.end => snapped ? 'END · on a note' : 'END',
      null => 'KEEPING',
    };
    final value = edge == null
        ? formatTrimTime(window.length)
        : formatTrimTime(window.edge(edge));
    final detail = edge == null
        ? '${formatTrimTime(window.start)} – ${formatTrimTime(window.end)}'
            ' of ${formatTrimTime(window.duration)}'
        : ' ';
    return SizedBox(
      height: 84,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          Text(caption, key: const Key('trim_readout_caption'), style: muted),
          Text(value, key: const Key('trim_readout'), style: big),
          Text(detail, style: muted),
        ],
      ),
    );
  }
}

/// One edge's time and its fine-adjustment buttons.
class _NudgeRow extends StatelessWidget {
  const _NudgeRow(
      {required this.edge, required this.seconds, required this.onNudge});

  final TrimEdge edge;
  final double seconds;
  final ValueChanged<double> onNudge;

  static const _steps = [-1.0, -0.1, 0.1, 1.0];

  @override
  Widget build(BuildContext context) {
    final name = edge == TrimEdge.start ? 'Start' : 'End';
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      child: Row(children: [
        SizedBox(
          width: 72,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(name, style: theme.textTheme.labelMedium),
              Text(formatTrimTime(seconds),
                  key: Key('trim_${edge.name}_value'),
                  style: theme.textTheme.titleMedium?.copyWith(
                      fontFeatures: const [FontFeature.tabularFigures()])),
            ],
          ),
        ),
        for (final step in _steps)
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 3),
              child: OutlinedButton(
                key: Key('trim_nudge_${edge.name}_$step'),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(44, 44),
                  padding: EdgeInsets.zero,
                ),
                onPressed: () => onNudge(step),
                child: Semantics(
                  label: '$name ${step < 0 ? 'earlier' : 'later'} by '
                      '${step.abs()} seconds',
                  excludeSemantics: true,
                  child: Text(_label(step)),
                ),
              ),
            ),
          ),
      ]),
    );
  }

  static String _label(double step) {
    final sign = step < 0 ? '−' : '+';
    final mag = step.abs();
    return mag >= 1 ? '$sign${mag.toStringAsFixed(0)} s' : '$sign$mag';
  }
}
