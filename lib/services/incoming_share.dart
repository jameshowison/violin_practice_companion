import 'dart:async';

import 'package:flutter/services.dart';

/// Files the system has opened in the app — from AirDrop, Files, Messages,
/// Mail, Drive, Photos or Quick Share — as local paths, in batches: a shared
/// piece (`.stringlings`), MusicXML, or pages to scan (PDFs and images, which
/// the native side has made JPEG or PNG). See [IncomingFileKind].
///
/// The native halves (`ios/Runner/IncomingSharePlugin.swift`,
/// `android/.../IncomingSharePlugin.kt`) QUEUE paths rather than pushing
/// them, because the file that launches the app arrives before Dart is
/// listening. [start] drains that queue once, then again on every `pending`
/// nudge. Where there is no native half (web, macOS) the channel throws
/// [MissingPluginException] and this simply never emits.
class IncomingShareChannel {
  IncomingShareChannel._();
  static final instance = IncomingShareChannel._();

  static const _channel = MethodChannel('stringlings/incoming_share');
  final _batches = StreamController<List<String>>.broadcast();
  bool _started = false;

  /// What each drain of the native queue found. Several photos shared at
  /// once arrive together, so they can be scanned as one piece.
  Stream<List<String>> get batches => _batches.stream;

  /// Hands [paths] to the app as if the system had opened them: the debug
  /// extension `openFiles` (`lib/debug/open_files.dart`), so a simulator
  /// can test the import without `simctl openurl`, which gives the file to
  /// whichever installed flavor iOS picks.
  void debugOpen(List<String> paths) {
    if (paths.isNotEmpty) _batches.add(paths);
  }

  void start() {
    if (_started) return;
    _started = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'pending') await _drain();
    });
    _drain();
  }

  Future<void> _drain() async {
    try {
      final list = await _channel.invokeListMethod<String>('takePending');
      if (list != null && list.isNotEmpty) _batches.add(list);
    } on MissingPluginException {
      // No native half on this platform.
    } on PlatformException {
      // Nothing to take.
    }
  }
}

/// What an incoming file is, by its extension (the native halves name every
/// copy with one).
enum IncomingFileKind {
  /// A shared piece, or anything not recognised (the share import refuses
  /// what isn't one, with a message).
  share,
  musicXml,

  /// An image or PDF of printed music, to scan.
  scan,

  /// An agent's alignment of a recording (`.stringlings-align.json`,
  /// docs/plan.md §10.3).
  alignment;

  static IncomingFileKind of(String path) {
    final name = path.split('/').last.toLowerCase();
    final ext = name.contains('.') ? name.split('.').last : '';
    return switch (ext) {
      'musicxml' || 'mxl' || 'xml' => musicXml,
      'pdf' || 'jpg' || 'jpeg' || 'png' => scan,
      'json' => alignment,
      _ => share,
    };
  }
}
