import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';

import '../services/original_pages_pdf.dart';
import '../services/providers.dart';

/// The page photos a scanned piece was recognised from, as acquired (before
/// the crop), so the player can check the engraving against the printed page.
/// One page per swipe; pinch to zoom. The app bar sends the original on
/// (to Files, Messages, another app) and prints it: a PDF import as the PDF
/// itself, at full quality; photos and images as they were acquired, one to
/// a sheet when printed.
class ScanPhotoScreen extends ConsumerStatefulWidget {
  final String pieceId;
  final String title;
  const ScanPhotoScreen({super.key, required this.pieceId, required this.title});

  @override
  ConsumerState<ScanPhotoScreen> createState() => _ScanPhotoScreenState();
}

class _ScanPhotoScreenState extends ConsumerState<ScanPhotoScreen> {
  late final Future<List<Uint8List>> _pages =
      ref.read(scanSourceStoreProvider).originals(widget.pieceId);
  late final Future<List<String>> _pdfs =
      ref.read(scanSourceStoreProvider).documents(widget.pieceId);
  final _shareKey = GlobalKey();
  int _page = 0;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    // Read beside the pages, not once they show: `late` would wait for that.
    _pdfs.ignore();
  }

  /// The PDF(s) if the pages came from one, else the page images as kept.
  Future<void> _share(List<String> pdfs) async {
    final store = ref.read(scanSourceStoreProvider);
    final files = pdfs.isNotEmpty
        ? [for (final f in pdfs) XFile(f, mimeType: 'application/pdf')]
        : [for (final f in await store.originalPaths(widget.pieceId)) XFile(f)];
    if (files.isEmpty) return;
    // iPad shows the share sheet as a popover, which needs an anchor.
    final box = _shareKey.currentContext?.findRenderObject() as RenderBox?;
    await SharePlus.instance.share(ShareParams(
      files: files,
      sharePositionOrigin:
          box == null ? null : box.localToGlobal(Offset.zero) & box.size,
    ));
  }

  String get _fileName =>
      widget.title.replaceAll(RegExp(r'[/\\:]'), '-');

  /// One PDF import prints as that PDF. Several (whose pages a scan took
  /// from more than one file), or photos, print from the page images.
  Future<void> _print(List<Uint8List> pages, List<String> pdfs) async {
    setState(() => _busy = true);
    try {
      final paper = defaultPrintPaper();
      final Uint8List pdf = pdfs.length == 1
          ? (await ref.read(scanSourceStoreProvider).documentBytes(widget.pieceId)).single
          : await originalPagesPdf(pages, format: paper, title: widget.title);
      // Built before the dialog and handed over static, as the score's
      // print sheet does (dynamic layout blocks iOS's main thread).
      await Printing.layoutPdf(
        name: '$_fileName.pdf',
        format: paper,
        dynamicLayout: false,
        onLayout: (_) async => pdf,
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Could not print: $e')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<Uint8List>>(
      future: _pages,
      builder: (context, snap) {
        final pages = snap.data ?? const <Uint8List>[];
        final label =
            ref.watch(scanOriginalLabelProvider(widget.pieceId)).valueOrNull ??
                'Original page';
        return Scaffold(
          backgroundColor: Colors.black,
          appBar: AppBar(
            backgroundColor: Colors.black,
            foregroundColor: Colors.white,
            title: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(widget.title,
                    // The app theme's title colour, not the bar's foreground, wins otherwise.
                    style: const TextStyle(fontSize: 14, color: Colors.white),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis),
                Text(
                  pages.length > 1
                      ? '$label · page ${_page + 1} of ${pages.length}'
                      : label,
                  style: const TextStyle(fontSize: 11, color: Colors.white70),
                ),
              ],
            ),
            actions: [
              if (pages.isNotEmpty)
                FutureBuilder<List<String>>(
                  future: _pdfs,
                  builder: (context, snap) {
                    if (snap.connectionState != ConnectionState.done) {
                      return const SizedBox.shrink();
                    }
                    final pdfs = snap.data ?? const <String>[];
                    return Row(mainAxisSize: MainAxisSize.min, children: [
                      IconButton(
                        key: const ValueKey('scan_photo_print'),
                        tooltip: pdfs.isNotEmpty ? 'Print the PDF' : 'Print the ${_noun(pages.length)}',
                        icon: const Icon(Icons.print_outlined),
                        onPressed: _busy ? null : () => _print(pages, pdfs),
                      ),
                      IconButton(
                        key: _shareKey,
                        tooltip: pdfs.isNotEmpty ? 'Share the PDF' : 'Share the ${_noun(pages.length)}',
                        icon: Icon(Icons.adaptive.share),
                        onPressed: () => _share(pdfs),
                      ),
                    ]);
                  },
                ),
            ],
          ),
          body: switch (snap) {
            AsyncSnapshot(hasError: true) => const _Message("Couldn't read the photo."),
            AsyncSnapshot(connectionState: ConnectionState.done)
                when pages.isEmpty =>
              const _Message('No photo was kept for this piece.'),
            AsyncSnapshot(connectionState: ConnectionState.done) => PageView.builder(
                key: const ValueKey('scan_photo_pages'),
                itemCount: pages.length,
                onPageChanged: (i) => setState(() => _page = i),
                itemBuilder: (_, i) => InteractiveViewer(
                  maxScale: 6,
                  child: Center(
                    child: Image.memory(
                      pages[i],
                      fit: BoxFit.contain,
                      gaplessPlayback: true,
                      errorBuilder: (_, _, _) =>
                          const _Message("This photo's format can't be shown."),
                    ),
                  ),
                ),
              ),
            _ => const Center(child: CircularProgressIndicator.adaptive()),
          },
        );
      },
    );
  }
}

String _noun(int pages) => pages == 1 ? 'page' : 'pages';

class _Message extends StatelessWidget {
  final String text;
  const _Message(this.text);

  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(text, style: const TextStyle(color: Colors.white70)),
        ),
      );
}
