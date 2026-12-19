import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../screens/agent_reply_screen.dart';
import '../screens/piece_detail_screen.dart';
import '../screens/scan_screen.dart';
import '../services/agent_alignment_reply.dart';
import '../services/incoming_share.dart';
import '../services/piece_list_providers.dart';
import '../services/piece_share.dart';
import '../services/providers.dart';
import 'musicxml_import_flow.dart';

/// The app's one Navigator, so a share file that arrives while any screen is
/// up can show its dialogs and then open the piece.
final appNavigatorKey = GlobalKey<NavigatorState>();

/// Takes each file the system opens in the app, one job at a time: a shared
/// piece (`.stringlings`) or a MusicXML file is imported and opened, and the
/// images and PDFs that arrived together are scanned as one piece, starting
/// at the crop step. Sits in `MaterialApp.builder`, above every route, and
/// reaches the Navigator through [appNavigatorKey].
class IncomingShareHandler extends ConsumerStatefulWidget {
  const IncomingShareHandler({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<IncomingShareHandler> createState() =>
      _IncomingShareHandlerState();
}

class _IncomingShareHandlerState extends ConsumerState<IncomingShareHandler> {
  StreamSubscription<List<String>>? _sub;

  /// Each job is one file, or the pages to scan that arrived together.
  final _queue = <(IncomingFileKind, List<String>)>[];
  bool _running = false;

  @override
  void initState() {
    super.initState();
    if (!pieceShareSupported) return;
    _sub = IncomingShareChannel.instance.batches.listen((paths) {
      final pages = <String>[];
      for (final p in paths) {
        final kind = IncomingFileKind.of(p);
        if (kind == IncomingFileKind.scan) {
          pages.add(p);
        } else {
          _queue.add((kind, [p]));
        }
      }
      if (pages.isNotEmpty) _queue.add((IncomingFileKind.scan, pages));
      _pump();
    });
    IncomingShareChannel.instance.start();
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _pump() async {
    if (_running) return;
    _running = true;
    try {
      while (_queue.isNotEmpty) {
        // The first frame (and the Navigator) may not be up yet when a file
        // launches the app.
        while (appNavigatorKey.currentContext == null) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
          if (!mounted) return;
        }
        final (kind, paths) = _queue.removeAt(0);
        switch (kind) {
          case IncomingFileKind.share:
            await _import(paths.single);
          case IncomingFileKind.musicXml:
            await _importMusicXml(paths.single);
          case IncomingFileKind.scan:
            await _scan(paths);
          case IncomingFileKind.alignment:
            await _alignment(paths.single);
        }
      }
    } finally {
      _running = false;
    }
  }

  Future<void> _import(String path) async {
    final io = PieceShareIo();
    final nav = appNavigatorKey.currentState!;
    final navContext = appNavigatorKey.currentContext!;
    final messenger = ScaffoldMessenger.maybeOf(navContext);

    var progressShown = true;
    unawaited(showDialog<void>(
      context: navContext,
      barrierDismissible: false,
      builder: (_) => const PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(children: [
            CircularProgressIndicator.adaptive(),
            SizedBox(width: 20),
            Expanded(child: Text('Adding the shared piece…')),
          ]),
        ),
      ),
    ));
    void closeProgress() {
      if (progressShown) {
        progressShown = false;
        nav.pop();
      }
    }

    OpenedShare? share;
    try {
      share = await io.open(path);
      final pieces = await ref.read(piecesProvider.future);
      final result = await io.apply(
        share,
        repo: ref.read(pieceRepositoryProvider),
        pieces: pieces,
        onScoreConflict: (title) => _askOnConflict(nav.context, title),
      );
      closeProgress();
      if (result == null) return; // cancelled at the conflict question

      ref.invalidate(piecesProvider);
      ref.invalidate(pieceMediaProvider(result.pieceId));
      ref.invalidate(recordedPiecesProvider);
      ref.invalidate(scanOriginalCountProvider(result.pieceId));
      ref.invalidate(scanOriginalLabelProvider(result.pieceId));
      final piece = (await ref.read(piecesProvider.future))
          .where((p) => p.id == result.pieceId)
          .firstOrNull;
      final undo = result.undo;
      messenger?.showSnackBar(SnackBar(
        content: Text(_summary(result)),
        persist: false,
        // Puts back the music only: the recordings it brought stay.
        action: undo == null
            ? null
            : SnackBarAction(
                label: 'Undo',
                onPressed: () => unawaited(undoScoreReplacement(ref, undo)),
              ),
      ));
      if (piece == null || !mounted) return;
      nav.popUntil((r) => r.isFirst);
      ref.read(selectedPieceProvider.notifier).state = piece;
      ref.read(measureSelectionProvider.notifier).state = null;
      unawaited(nav.push(
        MaterialPageRoute<void>(builder: (_) => const PieceDetailScreen()),
      ));
    } on FormatException catch (e) {
      closeProgress();
      await _showError(nav.context, e.message);
    } catch (e) {
      closeProgress();
      await _showError(nav.context, '$e');
    } finally {
      await share?.dispose();
      await io.discardIncoming(path);
    }
  }

  /// An agent's alignment of a recording (docs/plan.md §10.3): shown, and
  /// when used, the piece opens on that recording to play it.
  Future<void> _alignment(String path) async {
    final io = PieceShareIo();
    final nav = appNavigatorKey.currentState!;
    try {
      final reply = AgentAlignmentReply.parse(
          utf8.decode(await io.readIncoming(path), allowMalformed: true));
      final matched = await matchAgentReply(ref, reply);
      if (!mounted) return;
      final used = await nav.push<bool>(MaterialPageRoute(
        builder: (_) => AgentReplyScreen(matched: matched),
      ));
      if (used != true || !mounted) return;
      nav.popUntil((r) => r.isFirst);
      ref.read(selectedPieceProvider.notifier).state = matched.piece;
      ref.read(measureSelectionProvider.notifier).state = null;
      ref.read(selectedMediaIdProvider(matched.piece.id).notifier).state =
          matched.media.id;
      unawaited(nav.push(
        MaterialPageRoute<void>(builder: (_) => const PieceDetailScreen()),
      ));
      ScaffoldMessenger.maybeOf(nav.context)?.showSnackBar(const SnackBar(
        content: Text("Using the agent's alignment. Realign brings back the "
            "app's own."),
      ));
    } on FormatException catch (e) {
      await _showError(nav.context, e.message,
          title: 'Couldn’t use the alignment');
    } catch (e) {
      await _showError(nav.context, '$e', title: 'Couldn’t use the alignment');
    } finally {
      await io.discardIncoming(path);
    }
  }

  Future<void> _importMusicXml(String path) async {
    final io = PieceShareIo();
    try {
      final bytes = await io.readIncoming(path);
      if (!mounted) return;
      await runMusicXmlImport(ref, appNavigatorKey.currentState!,
          bytes: bytes, fileName: path.split('/').last, toRoot: true);
    } catch (e) {
      final context = appNavigatorKey.currentContext;
      if (context != null && context.mounted) {
        await _showError(context, '$e', title: 'Couldn’t import the music');
      }
    } finally {
      await io.discardIncoming(path);
    }
  }

  /// Opens the scan on [paths], from the piece list; the files go once the
  /// scan screen does (it has read them by then, or was cancelled).
  Future<void> _scan(List<String> paths) async {
    final nav = appNavigatorKey.currentState!;
    final io = PieceShareIo();
    try {
      nav.popUntil((r) => r.isFirst);
      await nav.push(MaterialPageRoute<void>(
        builder: (_) => ScanScreen(sharedFiles: paths),
      ));
    } finally {
      for (final p in paths) {
        await io.discardIncoming(p);
      }
    }
  }

  static String _summary(ShareImportResult r) {
    String recs(int n) => n == 1 ? '1 recording' : '$n recordings';
    final title = '“${r.title}”';
    return switch (r.score) {
      ShareScoreAction.create => r.added == 0
          ? 'Added $title'
          : 'Added $title with ${recs(r.added)}',
      ShareScoreAction.replace => r.added == 0
          ? 'Updated the music for $title'
          : 'Updated $title and added ${recs(r.added)}',
      ShareScoreAction.keep => r.added == 0
          ? 'You already have everything in $title'
          : 'Added ${recs(r.added)} to $title',
    };
  }

  static Future<ShareConflictChoice?> _askOnConflict(
          BuildContext context, String title) =>
      showDialog<ShareConflictChoice>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('You already have this piece'),
          content: Text('The shared “$title” has different music from yours. '
              'Replace yours, or keep both as separate pieces? '
              'Either way, its recordings are added.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Cancel'),
            ),
            TextButton(
              key: const ValueKey('share_keep_both'),
              onPressed: () =>
                  Navigator.of(ctx).pop(ShareConflictChoice.keepBoth),
              child: const Text('Keep both'),
            ),
            TextButton(
              key: const ValueKey('share_replace'),
              onPressed: () =>
                  Navigator.of(ctx).pop(ShareConflictChoice.replace),
              child: const Text('Replace'),
            ),
          ],
        ),
      );

  static Future<void> _showError(BuildContext context, String message,
          {String title = 'Couldn’t add the shared piece'}) =>
      showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(title),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('OK'),
            ),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) => widget.child;
}
