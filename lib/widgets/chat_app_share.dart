import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:share_plus/share_plus.dart';

import '../models/piece.dart';
import '../services/agent_briefing.dart';
import '../services/piece_share.dart';
import '../services/providers.dart';

/// Sends [piece] to a chat app through the share sheet, to ask an agent
/// about it (plan.md §8, 1.3): its MusicXML, its ABC if it has one, the
/// pages it was scanned from if it was, and the [AgentBriefing] as the
/// message. The player types their question after it, in the chat.
///
/// Some apps drop the text when files come with it, so the briefing is also
/// put on the clipboard. Nothing leaves the device but through the share
/// sheet: the app itself sends nothing anywhere.
Future<void> shareWithChatApp(
  BuildContext context,
  WidgetRef ref,
  Piece piece, {
  Rect? origin,
}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  // iPad shows the share sheet as a popover, which needs an anchor: the
  // caller's, else the middle of the screen.
  final size = MediaQuery.sizeOf(context);
  final anchor = origin ??
      Rect.fromCenter(center: size.center(Offset.zero), width: 1, height: 1);
  try {
    final repo = ref.read(pieceRepositoryProvider);
    final musicXml = await repo.loadMusicXml(piece);
    final abc = await ref.read(abcSourceStoreProvider).read(piece.id);
    final scans = ref.read(scanSourceStoreProvider);
    // The PDF if the scan came from one, else the pages as photographed.
    final pdfs = await scans.documents(piece.id);
    final pages = pdfs.isEmpty ? await scans.originalPaths(piece.id) : const <String>[];

    final briefing = AgentBriefing.fill(
      await rootBundle.loadString(AgentBriefing.asset),
      title: piece.title,
      instrument: ref.read(instrumentProfileProvider).displayName,
      parsed: MusicXmlParser().parse(musicXml),
      sections: piece.sections,
      attachments: AgentBriefing.attachmentsPhrase(
          abc: abc != null && abc.trim().isNotEmpty,
          pages: pages.length,
          pdfs: pdfs.length),
    );
    final io = PieceShareIo();
    await io.sweepOldExports();
    final paths = await io.exportForAgent(
      title: piece.title,
      // The piece's id rides along, so the agent's edit can come back as
      // an update to this piece rather than a copy (PieceIdTag).
      musicXml: PieceIdTag.write(musicXml, piece.id),
      abc: abc,
      scanFiles: [...pdfs, ...pages],
    );
    await Clipboard.setData(ClipboardData(text: briefing));
    await SharePlus.instance.share(ShareParams(
      text: briefing,
      subject: piece.title,
      files: [for (final p in paths) XFile(p)],
      sharePositionOrigin: anchor,
    ));
    messenger?.showSnackBar(const SnackBar(
      content: Text('The briefing is on the clipboard too, if the chat '
          'app left it out. Ask your question after it.'),
    ));
  } catch (e) {
    messenger?.showSnackBar(SnackBar(content: Text('Could not share: $e')));
  }
}
