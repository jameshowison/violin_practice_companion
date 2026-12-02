import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart' hide Interval;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:score_view/score_view.dart' show ScoreFonts;
import 'package:url_launcher/url_launcher.dart';

import '../models/app_edition.dart';
import '../services/instrument_setting.dart';
import '../services/players.dart';
import '../services/practice_mode.dart';
import '../widgets/library_dialogs.dart';
import '../widgets/player_badge.dart';
import '../theme/app_skin.dart';
import '../theme/skins.dart';
import 'thanks_screen.dart';
import '../models/key_shift.dart' show Interval, fifthDown, unison;

/// The privacy policy, docs/privacy.md, on GitHub. The App Store listing links
/// the stringlings.app copy instead, built from the same file (build_site.py).
const privacyPolicyUrl =
    'https://github.com/jameshowison/violin_practice_companion/blob/main/docs/privacy.md';
const issueTrackerUrl =
    'https://github.com/jameshowison/violin_practice_companion/issues';

/// App-wide settings, from the gear on the piece list. Per-piece choices (view,
/// spacing, fingering detail) stay in the piece's own drawer; this is for facts
/// about who uses the app.
class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final set = ref.watch(instrumentSetProvider);
    final offered = ref.watch(instrumentsOfferedProvider);
    final players = ref.watch(playersProvider);
    final current = ref.watch(currentPlayerProvider);
    final skin = ref.watch(appSkinProvider);
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        children: [
          _PrivacyNote(
              key: const ValueKey('privacy_note'),
              appName: ref.watch(appEditionProvider).appName),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Text('Appearance', style: theme.textTheme.titleSmall),
          ),
          Padding(
            key: const ValueKey('skin_setting'),
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                for (final (s, label) in const [
                  (AppSkin.classic, 'Classic'),
                  (AppSkin.playful, 'Playful'),
                  (AppSkin.handwritten, 'Handwritten'),
                ]) ...[
                  if (s != AppSkin.classic) const SizedBox(width: 12),
                  Expanded(
                    child: _SkinTile(
                      key: ValueKey('skin_setting_${s.name}'),
                      skin: s,
                      label: label,
                      selected: skin == s,
                      onTap: () =>
                          ref.read(appSkinProvider.notifier).state = s,
                    ),
                  ),
                ],
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Text(
              'Changes the look; the screens and controls stay the same. '
              'Handwritten is Playful with the music written by hand, and a '
              'stringling on every open string.',
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ),
          // Players beside the instrument (docs/family/layers.md): with one
          // player this is the instrument as before, plus a way to add one.
          if (players.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
              child: Text("Who's playing", style: theme.textTheme.titleSmall),
            ),
            for (final p in players)
              ListTile(
                key: ValueKey('settings_player_${p.id}'),
                leading: PlayerAvatar(p),
                title: Text(p.name),
                subtitle: Text(instrumentNameOf(ref, p, players)),
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  if (p.id == current?.id)
                    Text('Playing',
                        style: TextStyle(color: theme.colorScheme.primary)),
                  IconButton(
                    key: ValueKey('rename_player_${p.id}'),
                    tooltip: 'Rename ${p.name}',
                    icon: const Icon(Icons.edit_outlined),
                    onPressed: () => _renamePlayer(context, ref, p),
                  ),
                  if (p.id != players.first.id)
                    IconButton(
                      key: ValueKey('remove_player_${p.id}'),
                      tooltip: 'Remove ${p.name}',
                      icon: const Icon(Icons.person_remove_outlined),
                      onPressed: () => _removePlayer(context, ref, p),
                    ),
                ]),
                selected: p.id == current?.id,
                onTap: () => ref.read(currentPlayerIdProvider.notifier).state =
                    p.id == players.first.id ? null : p.id,
              ),
          ],
          ListTile(
            key: const ValueKey('add_player'),
            leading: const Icon(Icons.person_add_alt),
            title: Text(players.isEmpty ? 'Add a second player' : 'Add a player'),
            subtitle: players.isEmpty
                ? Text(offered.length > 1
                    ? 'Each gets their own instrument, settings and notes'
                    : 'Each gets their own settings and notes')
                : null,
            onTap: () => showAddPlayerSheet(context),
          ),
          // The edition's choices (instrumentsOfferedProvider): none to make
          // in the mandolin app, which is the mandolin alone.
          if (offered.length > 1) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
              child: Text(
                  current == null ? 'Instrument' : "${current.name}'s instrument",
                  style: theme.textTheme.titleSmall),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: InstrumentPicker(
                key: const ValueKey('instrument_setting'),
                offered: offered,
                selected: set,
                keyPrefix: 'instrument_setting_',
                onChanged: (v) =>
                    ref.read(instrumentSetProvider.notifier).state = v,
              ),
            ),
          ],
          if (otherClefShiftProviderOf(set) case final transcription?) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(32, 4, 16, 0),
              child: Text('Music written for violin',
                  style: theme.textTheme.labelLarge),
            ),
            RadioGroup<Interval>(
              groupValue: ref.watch(transcription),
              onChanged: (v) {
                if (v != null) ref.read(transcription.notifier).state = v;
              },
              child: Padding(
                padding: const EdgeInsets.only(left: 16),
                child: Column(
                  // The viola's keys predate the cello's; both kept.
                  key: ValueKey('${set.name}_transcription'),
                  children: [
                    RadioListTile<Interval>(
                      key: ValueKey('${set.name}_transcription_none'),
                      value: unison,
                      dense: true,
                      title: Text(set == InstrumentSet.cello
                          ? 'Same key, in bass clef'
                          : 'Same key, in alto clef'),
                      subtitle: Text(set == InstrumentSet.cello
                          ? 'An octave or two lower, to suit the cello; '
                              'recordings of the violin part still match'
                          : 'An octave lower when that suits the '
                              'viola; recordings of the violin part still match'),
                    ),
                    RadioListTile<Interval>(
                      key: ValueKey('${set.name}_transcription_fifth'),
                      value: fifthDown,
                      dense: true,
                      title: const Text('A fifth lower'),
                      subtitle: Text(set == InstrumentSet.cello
                          ? 'In the keys cello books use, a string lower; '
                              'a different key from violin recordings'
                          : 'The violin\'s finger patterns, a string lower; '
                              'a different key from violin recordings'),
                    ),
                  ],
                ),
              ),
            ),
          ],
          const SizedBox(height: 8),
          const Divider(height: 1),
          // Practice mode's own settings (it is switched on per piece, from
          // the piece's drawer). Per player, like the rest of this screen.
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
            child: Text('Practice mode', style: theme.textTheme.titleSmall),
          ),
          SwitchListTile.adaptive(
            key: const ValueKey('practice_auto_fade'),
            title: const Text('Fade on each loop pass'),
            subtitle: const Text(
                'Each time a looped passage comes round, one more support goes'),
            value: ref.watch(practiceAutoFadeProvider),
            onChanged: (v) =>
                ref.read(practiceAutoFadeProvider.notifier).state = v,
          ),
          SwitchListTile.adaptive(
            key: const ValueKey('practice_refade'),
            title: const Text('Keep fading after a peek'),
            subtitle: const Text('Off: tapping the score to bring a support '
                'back stops the fading until you press Fade'),
            value: ref.watch(practiceRefadeAfterPeekProvider),
            onChanged: ref.watch(practiceAutoFadeProvider)
                ? (v) => ref
                    .read(practiceRefadeAfterPeekProvider.notifier)
                    .state = v
                : null,
          ),
          const SizedBox(height: 8),
          const Divider(height: 1),
          ListTile(
            key: const ValueKey('thanks_entry'),
            leading: const Icon(Icons.favorite_outline),
            title: const Text('Thanks and how to contribute'),
            subtitle: const Text(
                'Free and open source on GitHub: credits and licences'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const ThanksScreen()),
            ),
          ),
        ],
      ),
    );
  }

}

/// What the app collects (nothing), with links to the full policy and to
/// support.
class _PrivacyNote extends StatefulWidget {
  const _PrivacyNote({super.key, required this.appName});

  /// What the app calls itself ([AppEdition.appName]).
  final String appName;

  @override
  State<_PrivacyNote> createState() => _PrivacyNoteState();
}

class _PrivacyNoteState extends State<_PrivacyNote> {
  final _taps = <TapGestureRecognizer>[];

  TapGestureRecognizer _tapFor(String url) {
    final r = TapGestureRecognizer()..onTap = () => _open(url);
    _taps.add(r);
    return r;
  }

  Future<void> _open(String url) async {
    final ok = await launchUrl(Uri.parse(url),
        mode: LaunchMode.externalApplication);
    if (!ok && mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Could not open $url')));
    }
  }

  @override
  void dispose() {
    for (final r in _taps) {
      r.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    for (final r in _taps) {
      r.dispose();
    }
    _taps.clear();
    final theme = Theme.of(context);
    final base = theme.textTheme.bodyMedium;
    final linkColor = theme.colorScheme.primary;
    InlineSpan link(String text, String url) => TextSpan(
          text: text,
          recognizer: _tapFor(url),
          style: TextStyle(color: linkColor),
          children: [
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: GestureDetector(
                onTap: () => _open(url),
                child: Padding(
                  padding: const EdgeInsets.only(left: 2),
                  child: Icon(Icons.open_in_new,
                      size: (base?.fontSize ?? 14) * 0.95, color: linkColor),
                ),
              ),
            ),
          ],
        );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Text.rich(
        TextSpan(children: [
          TextSpan(
              text: '${widget.appName} collects no data, has no accounts or '
                  'sign-ups, and its features work entirely on your device. '
                  'See the '),
          link('privacy policy', privacyPolicyUrl),
          const TextSpan(text: '.\n\nQuestions go to '),
          link('support@stringlings.app', 'mailto:support@stringlings.app'),
          const TextSpan(text: ' or the '),
          link("project's issue tracker", issueTrackerUrl),
          TextSpan(
              text: '. ${widget.appName} is a one-person, spare-time project, so '
                  "please be patient with replies — there's violin and "
                  'mandolin practice to fit in too ;)'),
        ]),
        style: base,
      ),
    );
  }
}

/// A small preview of a skin, drawn in that skin's own colours and type.
class _SkinTile extends StatelessWidget {
  const _SkinTile({
    super.key,
    required this.skin,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final AppSkin skin;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final own = themeFor(skin);
    final scheme = own.colorScheme;
    final current = Theme.of(context).colorScheme;
    final playful = skin != AppSkin.classic;
    final handwritten = skin == AppSkin.handwritten;
    final radius = playful ? 10.0 : 4.0;
    final second = playful ? const Color(0xFF8BD3C7) : scheme.primary;
    final first = playful ? const Color(0xFFFFD166) : scheme.surface;
    return Semantics(
      button: true,
      selected: selected,
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected ? current.primary : current.outlineVariant,
              width: 2.5,
            ),
          ),
          child: Column(
            children: [
              Container(
                height: 72,
                padding: const EdgeInsets.all(9),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(10),
                  // Cream-on-cream otherwise, in the Playful skin itself.
                  border: Border.all(color: current.outlineVariant),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    FractionallySizedBox(
                      widthFactor: 0.6,
                      child: Container(
                        height: 8,
                        decoration: BoxDecoration(
                          color: scheme.onSurface,
                          borderRadius: BorderRadius.circular(4),
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Expanded(
                      child: Row(children: [
                        Expanded(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: first,
                              borderRadius: BorderRadius.circular(radius),
                            ),
                          ),
                        ),
                        const SizedBox(width: 5),
                        Expanded(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: second,
                              borderRadius: BorderRadius.circular(radius),
                            ),
                          ),
                        ),
                      ]),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              // Three tiles share an SE's width, so a long name shrinks.
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(label,
                    maxLines: 1,
                    style: handwritten
                        // In the score's own handwriting.
                        ? TextStyle(
                            fontFamily: ScoreFonts.handwritten.text,
                            fontSize: 16,
                            color: current.onSurface)
                        : own.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                            color: current.onSurface)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Asks for [player]'s new name. A blank or unchanged name changes nothing.
Future<void> _renamePlayer(
    BuildContext context, WidgetRef ref, Player player) async {
  final name = await showTextEntryDialog(
    context,
    title: 'Rename player',
    label: 'Name',
    initial: player.name,
  );
  final trimmed = name?.trim() ?? '';
  if (trimmed.isEmpty || trimmed == player.name) return;
  ref.read(playersProvider.notifier).rename(player.id, trimmed);
}

/// Asks, then removes [player]: their settings and recents go; recordings
/// limited to them become shared, so no take is lost.
Future<void> _removePlayer(
    BuildContext context, WidgetRef ref, Player player) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text('Remove ${player.name}?'),
      content: Text("${player.name}'s settings and recents are removed. "
          'Recordings kept for ${player.name} are shared with everyone.'),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel')),
        TextButton(
            key: const ValueKey('remove_player_confirm'),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Remove')),
      ],
    ),
  );
  if (ok != true) return;
  await shareRecordingsOf(player.id);
  ref.read(playersProvider.notifier).remove(player.id);
  ref.invalidate(currentPlayerIdProvider);
}
