import 'package:flutter/material.dart';

import '../services/players.dart';

/// "Limit to only this player?": whether a take is everyone's, or [player]'s
/// own. Asked when a take is recorded, and again from the media picker to
/// change it later.
///
/// True for "Only [player]", false for "Share with all players", null when
/// dismissed. [limited] says what the take is now, when there is a take; the
/// dialog then words itself as a change.
Future<bool?> askTakeLimit(BuildContext context, Player player,
    {bool? limited}) {
  return showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      key: const ValueKey('limit_recording_dialog'),
      title: const Text('Limit to only this player?'),
      content: Text(switch (limited) {
        null => 'Recordings are shared with every player of this piece, '
            'like a teacher\'s demo. Limit this one if it is '
            '${player.name}\'s own practice take.',
        true => 'Only ${player.name} sees this recording now. Share it to '
            'let every player of this piece use it, like a teacher\'s demo.',
        false => 'Every player of this piece sees this recording now. Limit '
            'it if it is ${player.name}\'s own practice take.',
      }),
      actions: [
        TextButton(
          key: const ValueKey('limit_recording_only'),
          onPressed: () => Navigator.of(context).pop(true),
          child: Text('Only ${player.name}'),
        ),
        FilledButton(
          key: const ValueKey('limit_recording_share'),
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Share with all players'),
        ),
      ],
    ),
  );
}
