import 'package:flutter/widgets.dart';
import 'package:marionette_flutter/marionette_flutter.dart';

import '../widgets/incoming_share_handler.dart' show appNavigatorKey;

/// Debug-only Marionette extension `resetUi`: puts the app back on its
/// first screen, the piece list, closing every dialog, sheet and screen
/// above it. A UI check starts here, from a known position, whatever an
/// earlier one left open. System alerts are not the app's to close: the
/// UI tests' known start (`ios/RunnerUITests/KnownStart.swift`) cancels
/// those.
void registerResetUi() {
  registerMarionetteExtension(
    name: 'resetUi',
    description: 'Close every dialog, sheet and screen, back to the piece list.',
    callback: (params) async {
      final nav = appNavigatorKey.currentState;
      if (nav == null) return const MarionetteExtensionResult.error(0, 'no navigator yet');
      var closed = 0;
      nav.popUntil((route) {
        if (route.isFirst) return true;
        closed++;
        return false;
      });
      return MarionetteExtensionResult.success({'closed': closed});
    },
  );
}
