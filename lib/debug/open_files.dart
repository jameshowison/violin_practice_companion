import 'package:marionette_flutter/marionette_flutter.dart';

import '../services/incoming_share.dart';

/// Debug-only Marionette extension `openFiles`: opens host files in the app
/// as Open in, AirDrop or a share would (`IncomingShareHandler`): a
/// `.stringlings`, MusicXML (an agent's reply), pages to scan, or an
/// alignment. `simctl openurl` does the same, but iOS gives the file to
/// whichever installed flavor claims the type, often not the one under
/// `flutter run`. Host files are never deleted: the handler deletes only
/// copies in the app's own inbox and caches.
///
/// `paths`: comma-separated host paths; a simulator reads the Mac's disk.
void registerOpenFiles() {
  registerMarionetteExtension(
    name: 'openFiles',
    description: 'Open host files in the app as Open in does (param paths: '
        'comma-separated; .stringlings, .musicxml/.mxl, PDF or images, '
        'alignment .json).',
    callback: (params) async {
      final paths = (params['paths'] ?? '')
          .split(',')
          .map((p) => p.trim())
          .where((p) => p.isNotEmpty)
          .toList();
      if (paths.isEmpty) return const MarionetteExtensionResult.error(0, 'no paths');
      IncomingShareChannel.instance.debugOpen(paths);
      return MarionetteExtensionResult.success({'opened': paths.length});
    },
  );
}
