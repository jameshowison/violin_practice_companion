import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:share_plus/share_plus.dart';

import '../models/alignment_hints.dart';
import '../models/piece.dart';
import '../models/piece_media.dart';
import '../services/agent_alignment.dart';
import '../services/piece_share.dart';
import '../services/providers.dart';

/// "Ask an agent to align it" (docs/plan.md §10.3, phase B): the sound
/// questions, what will be sent, and Share. The share sheet carries the
/// score, the recording cut to its trim (sound only), the bars in playing
/// order, the app's own bar times when it has them, and the briefing as the
/// message (also put on the clipboard, as some chat apps drop it). The
/// agent's reply comes back as a file the person opens in the app.
///
/// [plan] and [hints] are the alignment screen's, as they stand, saved or
/// not; the answers given here go back through [onHintsChanged], and are
/// saved on Share.
class AgentAlignmentScreen extends ConsumerStatefulWidget {
  const AgentAlignmentScreen({
    super.key,
    required this.piece,
    required this.parsed,
    required this.media,
    required this.repeats,
    required this.plan,
    required this.hints,
    required this.onHintsChanged,
  });

  final Piece piece;
  final ParsedPiece parsed;
  final PieceMedia media;
  final List<RepeatSpan> repeats;
  final PlayingPlan plan;
  final AlignmentHints hints;
  final ValueChanged<AlignmentHints> onHintsChanged;

  @override
  ConsumerState<AgentAlignmentScreen> createState() =>
      _AgentAlignmentScreenState();
}

class _AgentAlignmentScreenState extends ConsumerState<AgentAlignmentScreen> {
  late AlignmentHints _hints = widget.hints;
  late final _wrong =
      TextEditingController(text: widget.hints.sound['wrong'] ?? '');

  /// The app's alignment, when it has one for this plan; null while it is
  /// looked up, or when there is none.
  bool? _hasAlignment;
  bool _sendAlignment = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    ref.read(mediaAlignmentStoreProvider).load(widget.media.alignmentKey).then(
      (a) {
        if (!mounted) return;
        setState(() => _hasAlignment =
            a != null && a.isForPlan(widget.media.playingPlan));
      },
    );
  }

  @override
  void dispose() {
    _wrong.dispose();
    super.dispose();
  }

  void _setHints(AlignmentHints h) {
    setState(() => _hints = h);
    widget.onHintsChanged(h);
  }

  Future<void> _share(Rect origin) async {
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      final hints = _hints.tidied;
      final media = widget.media;
      final actions = ref.read(mediaActionsProvider);
      if (media.isRemovable &&
          hints != (media.alignmentHints ?? AlignmentHints.none)) {
        await actions.setAlignmentHints(widget.piece.id, media, hints);
      }

      final repo = ref.read(pieceRepositoryProvider);
      final musicXml = await repo.loadMusicXml(widget.piece);
      final generator = ref.read(midiGeneratorProvider);
      await generator.init();
      final timeline = AgentAlignment.timelineCsv(
          generator.generate(widget.parsed, 60, plan: widget.plan.recorded));
      final alignment = _sendAlignment && _hasAlignment == true
          ? await ref
              .read(mediaAlignmentStoreProvider)
              .load(media.alignmentKey)
          : null;
      final atGeneration = alignment == null
          ? null
          : generator.generate(widget.parsed, alignment.generationBpm,
              plan: media.playingPlan?.recorded);

      await PieceShareIo().sweepOldExports();
      final fileBase = shareFileNameFor(widget.piece.title)
          .replaceFirst(RegExp('\\.$kShareFileExtension\$'), '');
      final export = await exportAlignmentForAgent(
        fileBase: fileBase,
        musicXml: musicXml,
        media: media,
        timelineCsv: timeline,
        appAlignmentCsv: atGeneration == null
            ? null
            : (offset) => AgentAlignment.appAlignmentCsv(
                atGeneration, alignment!.anchors, offset),
      );
      final briefing = AgentAlignment.fillBriefing(
        await rootBundle.loadString(AgentAlignment.asset),
        title: widget.piece.title,
        fileBase: fileBase,
        audioFile: export.audioFile,
        forId: '${widget.piece.id}/${media.id}',
        instrument: ref.read(instrumentProfileProvider).displayName,
        parsed: widget.parsed,
        hints: AgentAlignment.describeHints(
            widget.repeats, widget.plan, hints),
        durationSeconds: export.audioSeconds,
        withAppAlignment: atGeneration != null,
        trimStart: media.contentStartSeconds,
        trimEnd: media.contentEndSeconds,
      );
      await Clipboard.setData(ClipboardData(text: briefing));
      await SharePlus.instance.share(ShareParams(
        text: briefing,
        subject: 'Align: ${widget.piece.title}',
        files: [for (final p in export.paths) XFile(p)],
        sharePositionOrigin: origin,
      ));
      messenger.showSnackBar(const SnackBar(
        content: Text('The message is on the clipboard too, if the chat app '
            'left it out. Open the file the agent sends back in Stringlings.'),
      ));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Could not share: $e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final note = theme.textTheme.bodySmall
        ?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    Widget header(String s) => Padding(
          padding: const EdgeInsets.fromLTRB(4, 18, 4, 6),
          child: Text(s.toUpperCase(),
              style: note?.copyWith(letterSpacing: 0.6)),
        );
    final words = AgentAlignment.describeHints(
        widget.repeats, widget.plan, _hints.tidied);
    final trimmed = widget.media.contentStartSeconds != null ||
        widget.media.contentEndSeconds != null;
    return Scaffold(
      appBar: AppBar(title: const Text('Ask an agent'), centerTitle: true),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: SingleChildScrollView(
              key: const Key('agent_scroll'),
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    'A chat agent that can run code (Claude, ChatGPT…) works '
                    'out where each bar falls in the recording and sends back '
                    'a file. Open that file in Stringlings to use it.',
                  ),
                  header('About the sound'),
                  for (final q in SoundQuestion.all) _question(q, theme),
                  header('What is sent'),
                  Card(
                    margin: EdgeInsets.zero,
                    child: Column(children: [
                      _sent('The score', '${widget.piece.title} as MusicXML'),
                      _sent(
                          'The recording, sound only',
                          trimmed
                              ? 'Cut to the tune you trimmed'
                              : 'The whole recording'),
                      _sent('Bars in playing order', 'timeline.csv'),
                      if (_hasAlignment == true)
                        CheckboxListTile(
                          key: const Key('agent_send_alignment'),
                          value: _sendAlignment,
                          onChanged: (v) =>
                              setState(() => _sendAlignment = v ?? true),
                          title: const Text("The app's bar times"),
                          subtitle: const Text('To correct, not start over'),
                        ),
                    ]),
                  ),
                  header('Your words, sent with it'),
                  Card(
                    margin: EdgeInsets.zero,
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Text(words, key: const Key('agent_words')),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    'The app sends nothing itself: this opens the share '
                    'sheet. The message is also put on the clipboard, in case '
                    'the chat app drops it.',
                    style: note,
                  ),
                  const SizedBox(height: 14),
                  Builder(builder: (context) {
                    return FilledButton.icon(
                      key: const Key('agent_share'),
                      onPressed: _busy
                          ? null
                          : () {
                              final box =
                                  context.findRenderObject() as RenderBox?;
                              final origin = box == null
                                  ? Rect.fromCenter(
                                      center: MediaQuery.sizeOf(context)
                                          .center(Offset.zero),
                                      width: 1,
                                      height: 1)
                                  : box.localToGlobal(Offset.zero) & box.size;
                              _share(origin);
                            },
                      icon: _busy
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator.adaptive(
                                  strokeWidth: 2))
                          : const Icon(Icons.ios_share),
                      label: Text(_busy ? 'Preparing the recording…' : 'Share…'),
                    );
                  }),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _sent(String title, String detail) => ListTile(
        leading: const Icon(Icons.check),
        title: Text(title),
        subtitle: Text(detail),
        dense: true,
      );

  Widget _question(SoundQuestion q, ThemeData theme) {
    final answer = _hints.sound[q.id];
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(q.question, style: theme.textTheme.titleSmall),
          const SizedBox(height: 6),
          if (q.freeText)
            TextField(
              key: Key('sound_${q.id}'),
              controller: _wrong,
              decoration: InputDecoration(
                hintText: q.hint,
                border: const OutlineInputBorder(),
                isDense: true,
              ),
              onChanged: (v) => _setHints(_hints.withSound(q.id, v)),
            )
          else
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final a in q.answers)
                  ChoiceChip(
                    key: Key('sound_${q.id}_$a'),
                    label: Text(a),
                    selected: answer == a,
                    onSelected: (on) =>
                        _setHints(_hints.withSound(q.id, on ? a : null)),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}
