import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musicxml_tools/musicxml_tools.dart';

import '../models/piece.dart';
import '../models/piece_media.dart';
import '../services/agent_alignment_reply.dart';
import '../services/media_alignment_store.dart';
import '../services/providers.dart';
import '../widgets/playing_plan_controls.dart';
import 'recording_alignment_screen.dart' show planWithPractice, practiceChoices;

/// An agent's reply, matched to its piece and recording, and the plan its
/// order fits; what [AgentReplyScreen] shows and [applyAgentReply] stores.
class MatchedReply {
  final AgentAlignmentReply reply;
  final Piece piece;
  final PieceMedia media;
  final ParsedPiece parsed;
  final PlayingPlan plan;

  const MatchedReply(this.reply, this.piece, this.media, this.parsed, this.plan);
}

/// Finds the piece and recording [reply] is for: by the ids the briefing
/// gave it, else by the piece's title when it has one recording of its own.
/// Throws a [FormatException] with a message to show.
Future<MatchedReply> matchAgentReply(
    WidgetRef ref, AgentAlignmentReply reply) async {
  final pieces = await ref.read(piecesProvider.future);
  var piece = pieces.where((p) => p.id == reply.pieceId).firstOrNull;
  if (piece == null && reply.piece != null) {
    final named = pieces.where((p) => p.title == reply.piece).toList();
    if (named.length == 1) piece = named.single;
  }
  if (piece == null) {
    throw FormatException('This alignment is for '
        '${reply.piece == null ? 'a piece' : '"${reply.piece}"'}, '
        "which isn't in your library.");
  }
  final all = await ref.read(pieceMediaProvider(piece.id).future);
  final own = all.where((m) => m.isRemovable).toList();
  var media = own.where((m) => m.id == reply.mediaId).firstOrNull;
  if (media == null && own.length == 1) media = own.single;
  if (media == null) {
    throw FormatException("This alignment doesn't say which of "
        '"${piece.title}"\'s recordings it is for. Ask the agent to keep '
        'the "for" line from the message.');
  }
  final xml = await ref.read(pieceRepositoryProvider).loadMusicXml(piece);
  final parsed = MusicXmlParser().parse(xml);
  final plan = AgentAlignmentReply.planFor(parsed, reply.order,
      prefer: media.playingPlan);
  if (plan == null) {
    throw const FormatException(
        'The agent says the recording plays the bars in an order the app '
        "can't follow yet (another order, or part of the piece).");
  }
  return MatchedReply(reply, piece, media, parsed, plan);
}

/// Stores [m]: the plan its order fits (practice replaying a shortened
/// repeat as the score does, as the alignment screen preselects), then its
/// bars as the recording's alignment. A reply with no times (an agent that
/// couldn't listen) sets the plan only, and the app aligns to it itself.
Future<void> applyAgentReply(WidgetRef ref, MatchedReply m) async {
  final repeats = ParsedPiece.repeatsOf(m.parsed.measures);
  final plan = planWithPractice(
      m.plan, practiceChoices(m.parsed, repeats, m.plan).reusable, true);
  final stored = m.media.withPlayingPlan(plan);
  if (stored.playingPlan != m.media.playingPlan) {
    await ref
        .read(mediaActionsProvider)
        .setPlayingPlan(m.piece.id, m.media, stored.playingPlan);
  }
  if (m.reply.bars.isEmpty) {
    await ref.read(mediaAlignmentStoreProvider).clear(m.media.alignmentKey);
    return;
  }
  final bpm = m.parsed.markedBpm?.round() ?? 100;
  final generator = ref.read(midiGeneratorProvider);
  await generator.init();
  final timeline = generator.generate(m.parsed, bpm, plan: m.plan.recorded);
  final anchors =
      m.reply.anchorsOn(timeline, m.media.contentStartSeconds ?? 0);
  await ref.read(mediaAlignmentStoreProvider).save(
        m.media.alignmentKey,
        MediaAlignment(
          anchors: anchors,
          generationBpm: bpm,
          playingPlan: stored.playingPlan?.key ?? '',
        ),
      );
}

/// "From an agent": what the agent found, its sure and guessed bars, and
/// Use it (docs/plan.md §10.3, phase C). Pops true when used.
class AgentReplyScreen extends ConsumerStatefulWidget {
  const AgentReplyScreen({super.key, required this.matched});

  final MatchedReply matched;

  @override
  ConsumerState<AgentReplyScreen> createState() => _AgentReplyScreenState();
}

class _AgentReplyScreenState extends ConsumerState<AgentReplyScreen> {
  bool _busy = false;

  Future<void> _use() async {
    setState(() => _busy = true);
    try {
      await applyAgentReply(ref, widget.matched);
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text("Couldn't use it: $e")));
    }
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.matched;
    final r = m.reply;
    final theme = Theme.of(context);
    final note = theme.textTheme.bodySmall
        ?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    final offset = m.media.contentStartSeconds ?? 0;
    String clock(double s) {
      final tenths = (s * 10).round();
      return '${tenths ~/ 600}:${((tenths % 600) / 10).toStringAsFixed(1).padLeft(4, '0')}';
    }

    final repeats = ParsedPiece.repeatsOf(m.parsed.measures);
    final facts = <(String, String)>[
      ('Plays', describeRecordedPlan(repeats, m.plan)),
      if (r.bars.isNotEmpty)
        (
          'Tune',
          '${clock(r.bars.first.startSeconds + offset)} – '
              '${r.endSeconds == null ? 'end' : clock(r.endSeconds! + offset)}'
        ),
      ('Intro', r.intro ?? 'none'),
      (
        'Key',
        r.transposeSemitones == 0
            ? 'As written'
            : '${r.transposeSemitones.abs()} semitone'
                '${r.transposeSemitones.abs() == 1 ? '' : 's'} '
                '${r.transposeSemitones > 0 ? 'higher' : 'lower'}'
      ),
    ];
    return Scaffold(
      appBar: AppBar(
        title: const Text('From an agent'),
        centerTitle: true,
        actions: [
          TextButton(
            key: const Key('agent_reply_use'),
            onPressed: _busy ? null : _use,
            child: const Text('Use it',
                style: TextStyle(fontWeight: FontWeight.w600)),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Text('${m.piece.title} · ${m.media.label}', style: note),
                const SizedBox(height: 10),
                Card(
                  margin: EdgeInsets.zero,
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('The agent found',
                            style: theme.textTheme.titleSmall),
                        const SizedBox(height: 8),
                        for (final (k, v) in facts)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 6),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                SizedBox(
                                    width: 64, child: Text(k, style: note)),
                                Expanded(
                                    child: Text(v,
                                        key: Key('agent_reply_$k'))),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                if (r.bars.isNotEmpty)
                  Card(
                    margin: EdgeInsets.zero,
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Bar by bar', style: theme.textTheme.titleSmall),
                          const SizedBox(height: 8),
                          Semantics(
                            label: '${r.bars.length - r.guessed} bars placed '
                                'with confidence, ${r.guessed} guessed',
                            child: SizedBox(
                              height: 24,
                              child: Row(children: [
                                for (final b in r.bars)
                                  Expanded(
                                    child: Container(
                                      margin: const EdgeInsets.symmetric(
                                          horizontal: 0.5),
                                      color: b.sure
                                          ? theme.colorScheme.primary
                                          : Colors.orange.shade400,
                                    ),
                                  ),
                              ]),
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            r.guessed == 0
                                ? 'Every bar placed with confidence.'
                                : '${r.guessed} of ${r.bars.length} bars '
                                    'guessed (orange): spread evenly between '
                                    'bars the agent could place.',
                            key: const Key('agent_reply_guessed'),
                            style: note,
                          ),
                        ],
                      ),
                    ),
                  )
                else
                  Text(
                    'The agent sent the order only, no times. Use it sets '
                    'what the recording plays, and the app aligns to it '
                    'itself.',
                    key: const Key('agent_reply_order_only'),
                  ),
                if (r.notes != null) ...[
                  const SizedBox(height: 12),
                  Text('“${r.notes}”'),
                ],
                const SizedBox(height: 16),
                Text(
                  'Use it saves what the recording plays and these bar times '
                  'as its alignment, then opens the piece to play it. Realign '
                  "on the alignment screen brings back the app's own.",
                  style: note,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
