import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../services/model_manifest.dart';
import '../services/omr_model_source.dart';
import '../services/omr_service.dart';
import '../services/providers.dart';
import '../services/piece_activity_store.dart';
import '../services/scan_saver.dart';
import '../ui/adaptive/adaptive.dart';
import 'lyrics_editor_screen.dart';
import 'piece_detail_screen.dart';

class ScanScreen extends ConsumerStatefulWidget {
  const ScanScreen({super.key, this.sharedFiles = const []});

  /// Images or PDFs another app handed over (see `incoming_share_handler.dart`).
  /// When there are any, the scan starts on them at once, at the crop step,
  /// and cancelling it leaves the screen.
  final List<String> sharedFiles;

  @override
  ConsumerState<ScanScreen> createState() => _ScanScreenState();
}

class _ScanScreenState extends ConsumerState<ScanScreen> {
  OmrScanStage? _stage;
  bool _scanning = false;

  /// The scanning models' state (omr_model_source.dart). Until they are in,
  /// the screen says so in place of the buttons, and shared files wait.
  ModelStoreState _models = omrModelSource.state;
  StreamSubscription<ModelStoreState>? _modelStates;
  bool _sharedWaiting = false;

  @override
  void initState() {
    super.initState();
    _modelStates = omrModelSource.states.listen((s) {
      if (!mounted) return;
      setState(() => _models = s);
      if (s is ModelsReady && _sharedWaiting) {
        _sharedWaiting = false;
        _scan(OmrImageSource.shared);
      }
    });
    if (_models is! ModelsReady) {
      // Absent until checked, or failed earlier: look again (a no-op while a
      // download runs).
      unawaited(omrModelSource.ensure());
    }
    if (widget.sharedFiles.isNotEmpty) {
      if (_models is ModelsReady) {
        _scanning = true;
        WidgetsBinding.instance
            .addPostFrameCallback((_) => _scan(OmrImageSource.shared));
      } else {
        _sharedWaiting = true;
      }
    }
  }

  @override
  void dispose() {
    _modelStates?.cancel();
    super.dispose();
  }

  Future<void> _scan(OmrImageSource source) async {
    setState(() {
      _scanning = true;
      _stage = null;
    });

    try {
      List<ScanSourcePage>? sources;
      var pdfs = const <Uint8List>[];
      final result = await OmrService().scan(
        source: source,
        sharedFiles: widget.sharedFiles,
        onSourcePages: (pages) => sources = pages,
        onSourceDocuments: (docs) => pdfs = docs,
        onProgress: (stage) {
          if (mounted) setState(() => _stage = stage);
        },
      );

      if (!mounted) return;
      if (result == null) {
        // User cancelled at scan or crop — return to the piece list.
        Navigator.of(context).pop();
        return;
      }

      // Joined staves (a second violin under a bracket): keep the top part
      // only, or save each part as a piece, e.g. for two children playing
      // the two parts. Dismissing the question keeps the top part.
      final keepOtherParts = result.otherParts.isNotEmpty &&
          await askKeepOtherParts(context, result.otherParts.length + 1);
      if (!mounted) return;

      // The editor opens on verse 1 of any lyrics read, to tidy them (plan.md
      // §8, Phase 4.7).
      final (:piece, :musicXml, :others) = await saveScan(
        ref.read(pieceRepositoryProvider),
        ref.read(scanSourceStoreProvider),
        result,
        sources: sources,
        source: source,
        pdfs: pdfs,
        keepOtherParts: keepOtherParts,
      );
      ref.invalidate(piecesProvider);
      // The other parts go on Recents too, to be found beside the one that
      // opens (which is put there by its screen, so stays first).
      markScannedPartsOpened(ref.read(pieceActivityProvider.notifier), others);

      if (!mounted) return;
      ref.read(selectedPieceProvider.notifier).state = piece;
      ref.read(measureSelectionProvider.notifier).state = null;
      final navigator = Navigator.of(context);
      // What was left out, as an import says it ("Kept the first voice
      // only.").
      if (result.notes.isNotEmpty) {
        ScaffoldMessenger.maybeOf(context)
            ?.showSnackBar(SnackBar(content: Text(result.notes.join(' '))));
      }
      navigator.pushReplacement(
        MaterialPageRoute(builder: (_) => const PieceDetailScreen()),
      );
      if (result.lyrics.isNotEmpty) {
        navigator.push(MaterialPageRoute<void>(
          builder: (_) => LyricsEditorScreen(
              sourceXml: musicXml, initialText: result.lyrics.first),
        ));
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _scanning = false);
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Scan failed'),
          content: Text('$e'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () {
                Navigator.of(context).pop();
                _scan(source);
              },
              child: const Text('Retry'),
            ),
          ],
        ),
      );
    }
  }

  String _stageLabel(OmrScanStage? stage) => switch (stage) {
        null => 'Starting…',
        OmrScanStage.capturing => 'Capturing page…',
        OmrScanStage.cropping => 'Crop to music…',
        OmrScanStage.readingTitle => 'Reading title…',
        OmrScanStage.segmenting => 'Detecting staves…',
        OmrScanStage.detecting => 'Detecting symbols…',
        OmrScanStage.recognising => 'Recognising notes…',
        OmrScanStage.assembling => 'Assembling MusicXML…',
        OmrScanStage.readingChords => 'Reading chords…',
        OmrScanStage.readingLyrics => 'Reading lyrics…',
      };

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Scan a Page')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const _NaturalAccidentalHint(),
            const SizedBox(height: 12),
            if (!_scanning && _models is! ModelsReady) ...[
              _ModelsNotReady(
                state: _models,
                sharedWaiting: _sharedWaiting,
                onRetry: () => omrModelSource.ensure(),
              ),
            ] else if (_scanning) ...[
              const Center(child: CircularProgressIndicator()),
              const SizedBox(height: 16),
              Center(child: Text(_stageLabel(_stage))),
            ] else ...[
              ElevatedButton.icon(
                key: const ValueKey('scan_camera_button'),
                onPressed: () => _scan(OmrImageSource.camera),
                icon: const Icon(Icons.document_scanner),
                label: const Text('Scan with Camera'),
              ),
              const _OrientationHint(),
              const SizedBox(height: 12),
              ElevatedButton.icon(
                key: const ValueKey('scan_photos_button'),
                onPressed: () => _scan(OmrImageSource.photoLibrary),
                icon: const Icon(Icons.photo_library),
                label: const Text('Choose from Photos'),
              ),
              const SizedBox(height: 12),
              ElevatedButton.icon(
                key: const ValueKey('scan_file_button'),
                onPressed: () => _scan(OmrImageSource.file),
                icon: const Icon(Icons.folder_open),
                label: const Text('Choose File'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// What the Scan screen shows while the music-reading models aren't on the
/// device yet (docs/omr-model-download-plan.md, "Failure modes and copy
/// outline"). Minimal for now; the full set of states is Phase 4.
class _ModelsNotReady extends StatelessWidget {
  const _ModelsNotReady({
    required this.state,
    required this.sharedWaiting,
    required this.onRetry,
  });

  final ModelStoreState state;
  final bool sharedWaiting;
  final VoidCallback onRetry;

  static String _mb(int bytes) => (bytes / 1e6).round().toString();

  @override
  Widget build(BuildContext context) {
    final size = '${_mb(homrModelSetBytes)} MB';
    final (String text, double? progress, bool retry) = switch (state) {
      ModelsDownloading(:final bytes, :final total, :final fraction) => (
          'Getting scanning ready… ${(fraction * 100).floor()}% '
              '(${_mb(bytes)} of ${_mb(total)} MB)',
          fraction,
          false,
        ),
      ModelsWaitingForWifi() => (
          'Scanning needs a one-time $size download. It will start on Wi-Fi.',
          null,
          false,
        ),
      ModelsFailed(reason: ModelFailure.diskFull) => (
          'Not enough space: scanning needs $size free.',
          null,
          true,
        ),
      ModelsFailed(reason: ModelFailure.checksum || ModelFailure.notFound) => (
          "The download didn't check out. We'll try again later.",
          null,
          true,
        ),
      ModelsFailed() => (
          'Scanning needs a one-time download ($size). Connect to the '
              'internet and it will start by itself.',
          null,
          true,
        ),
      ModelsAbsent() || ModelsReady() => ('Getting scanning ready…', null, false),
    };
    return Column(
      key: const ValueKey('scan_models_not_ready'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(text, textAlign: TextAlign.center),
        if (!retry) ...[
          const SizedBox(height: 12),
          LinearProgressIndicator(value: progress),
        ],
        if (sharedWaiting) ...[
          const SizedBox(height: 12),
          const Text("Your pages will be read when it's done.",
              textAlign: TextAlign.center),
        ],
        if (retry) ...[
          const SizedBox(height: 12),
          Center(
            child: TextButton(
              key: const ValueKey('scan_models_retry'),
              onPressed: onRetry,
              child: const Text('Try now'),
            ),
          ),
        ],
      ],
    );
  }
}

/// The scan model was never trained to detect natural (♮) signs (they were
/// stripped from its upstream training data — see homr's `strip_naturals`).
/// A note that should show a natural will silently follow the key signature
/// instead, so that has to be said somewhere rather than read as a bad scan.
class _NaturalAccidentalHint extends StatelessWidget {
  const _NaturalAccidentalHint();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListTile(
      key: const ValueKey('natural_accidental_hint'),
      dense: true,
      leading: Icon(Icons.info_outline, size: 18, color: theme.hintColor),
      title: Text(
        "Natural signs (♮) aren't detected — an affected note will follow "
        'the key signature instead. Not a scan error; fix it in the note '
        'editor after scanning.',
        style: theme.textTheme.bodySmall?.copyWith(color: theme.hintColor),
      ),
    );
  }
}

/// Turning the device mid-scan rotates the scanner's own screen (Android's
/// can't be stopped; iOS pins it while scanning, see omr_service_io.dart),
/// so ask for one orientation throughout, and suggest the page's own.
class _OrientationHint extends StatelessWidget {
  const _OrientationHint();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListTile(
      key: const ValueKey('scan_orientation_hint'),
      dense: true,
      leading: Icon(Icons.stay_current_portrait, size: 18, color: theme.hintColor),
      title: Text(
        'Hold the device the same way for the whole scan. Upright '
        '(portrait) works best for a page of music.',
        style: theme.textTheme.bodySmall?.copyWith(color: theme.hintColor),
      ),
    );
  }
}

/// Whether to save every part of a page of [parts] joined staves as a
/// piece of its own, rather than the top one alone. Dismissed, the top one.
Future<bool> askKeepOtherParts(BuildContext context, int parts) async {
  final choice = await showAppActionSheet<bool>(
    context,
    title: parts == 2
        ? 'This music has two parts, on joined staves.'
        : 'This music has $parts parts, on joined staves.',
    actions: [
      const AppSheetAction(
        key: ValueKey('scan_parts_top_only'),
        value: false,
        label: 'Keep the top part only',
        icon: Icons.looks_one_outlined,
      ),
      AppSheetAction(
        key: const ValueKey('scan_parts_each'),
        value: true,
        label: parts == 2
            ? 'Save both, as two pieces'
            : 'Save all $parts, as separate pieces',
        icon: Icons.library_add_outlined,
      ),
    ],
  );
  return choice ?? false;
}
