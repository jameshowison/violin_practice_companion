import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:score_sync/score_sync.dart';
import 'package:score_view/score_view.dart';

import '../../models/display_mode.dart';
import '../../models/fingering_density.dart';
import '../../models/note_number_mode.dart';
import '../../models/piece.dart';
import '../../models/piece_media.dart';
import '../../models/violin_string_palette.dart';
import '../../screens/exercise_builder_screen.dart';
import '../../screens/lyrics_editor_screen.dart';
import '../../screens/scan_photo_screen.dart';
import '../../screens/settings_screen.dart';
import '../../services/abc_converter.dart';
import '../../services/instrument_setting.dart';
import '../../services/media_catalog.dart';
import '../../services/media_playback_service.dart' show RecordingLeadInMode;
import '../../services/piece_list_providers.dart' show allPieceMetaProvider;
import '../../services/players.dart';
import '../../services/practice_mode.dart';
import '../../services/providers.dart';
import '../../widgets/chat_app_share.dart';
import '../../widgets/chord_suggestion_sheet.dart';
import '../../widgets/notation_switcher.dart';
import '../../widgets/piece_actions.dart';
import '../../widgets/player_badge.dart';
import '../../widgets/print_sheet.dart';
import '../../widgets/share_piece_sheet.dart';
import '../../widgets/staff_view_menu.dart';
import '../../widgets/transpose_sheet.dart';
import 'menu_layout.dart';

/// What every item of the piece menu may need: the piece screen's own
/// context and ref ([host], [hostRef]), which outlive the menu, for the
/// dialogs, sheets and screens an item opens; and what the open piece is
/// showing now. Built by the panel on each build, from its own `ref.watch`es,
/// so an item appears or goes as the view or the medium changes.
class PieceMenuContext {
  PieceMenuContext({
    required this.host,
    required this.hostRef,
    required this.close,
    required this.piece,
    required this.mode,
    required this.features,
    required this.selectedMedia,
    required this.exercise,
  });

  /// Reads what the menu depends on through [ref] (the panel's).
  factory PieceMenuContext.watch(WidgetRef ref,
      {required BuildContext host,
      required WidgetRef hostRef,
      required VoidCallback close}) {
    final piece = ref.watch(selectedPieceProvider)!;
    final mediaList = ref.watch(pieceMediaProvider(piece.id)).valueOrNull ??
        const [PieceMedia.synthesized];
    return PieceMenuContext(
      host: host,
      hostRef: hostRef,
      close: close,
      piece: piece,
      mode: ref.watch(displayModeProvider),
      features: ref.watch(instrumentFeaturesProvider),
      selectedMedia: MediaCatalog.resolve(
          mediaList, ref.watch(selectedMediaIdProvider(piece.id))),
      exercise: ref
          .watch(allPieceMetaProvider)
          .valueOrNull?[piece.id]
          ?.exercise,
    );
  }

  final BuildContext host;
  final WidgetRef hostRef;

  /// Closes the menu (or the tablet's panel).
  final VoidCallback close;

  final Piece piece;
  final DisplayMode mode;
  final InstrumentFeatures features;
  final PieceMedia selectedMedia;

  /// The piece's exercise recipe; null for a tune.
  final ExerciseRecipe? exercise;

  /// Closes the menu, then runs [action] — anything that opens a dialog, a
  /// sheet or a screen, which must not sit under a menu left open.
  void act(VoidCallback action) {
    close();
    action();
  }

  /// The engraved staff views, where the drawer's layout block applied.
  bool get staffViews =>
      mode == DisplayMode.staff ||
      mode == DisplayMode.staffFingering ||
      mode == DisplayMode.tab;

  /// The staff views but tab: those with sections, lyrics, string colour.
  bool get staffNotTab =>
      mode == DisplayMode.staff || mode == DisplayMode.staffFingering;

  /// Whether [rule] brings its item up front now.
  bool upFront(UpFrontWhen rule) => switch (rule) {
        UpFrontWhen.chordInstrument => features.chords,
        UpFrontWhen.exercise => exercise != null,
      };
}

typedef MenuItemVisible = bool Function(WidgetRef ref, PieceMenuContext m);
typedef MenuItemBuilder = Widget Function(
    BuildContext context, WidgetRef ref, PieceMenuContext m);

/// What one menu item draws, and when it shows.
class MenuItemSpec {
  const MenuItemSpec(this.build, {this.visible = _always});

  final MenuItemBuilder build;
  final MenuItemVisible visible;

  static bool _always(WidgetRef _, PieceMenuContext _) => true;
}

/// A compact tile for an item that opens something.
Widget _actionTile(String key, IconData icon, String label, VoidCallback onTap,
        {Widget? subtitle}) =>
    ListTile(
      key: ValueKey(key),
      contentPadding: EdgeInsets.zero,
      dense: true,
      leading: Icon(icon),
      title: Text(label),
      subtitle: subtitle,
      onTap: onTap,
    );

Widget _labelled(BuildContext context, String label, Widget child) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label),
        const SizedBox(height: 6),
        child,
      ],
    );

Widget _pieceEdit(PieceEdit edit, PieceMenuContext m) => PieceEditTile(
    edit: edit,
    host: m.host,
    hostRef: m.hostRef,
    piece: m.piece,
    onBeforeAct: m.close);

bool _bundled(PieceMenuContext m) =>
    PieceActions(m.host, m.hostRef).isBundled(m.piece);

/// Every item the piece menu can hold, by the id `menu_layout.dart` places
/// it with. The visibility rules came over unchanged from the ⚙ drawer, the
/// ⋮ bar menu and the Settings screen they replace.
final Map<String, MenuItemSpec> pieceMenuItems = {
  // ── Player ──────────────────────────────────────────────────────────────
  'player_switch': MenuItemSpec(
    visible: (ref, _) => ref.watch(multiplePlayersProvider),
    (context, ref, m) {
      final player = ref.watch(currentPlayerProvider)!;
      return ListTile(
        key: const ValueKey('player_switch_tile'),
        contentPadding: EdgeInsets.zero,
        dense: true,
        leading: PlayerAvatar(player, size: 28),
        title: const Text("Who's playing"),
        subtitle: Text(player.name),
        trailing: const Icon(Icons.swap_horiz),
        onTap: () => m.act(() => showPlayerSwitcher(m.host,
            onManage: () => Navigator.of(m.host).push(MaterialPageRoute<void>(
                builder: (_) => const SettingsScreen())))),
      );
    },
  ),
  'player_instrument': MenuItemSpec(
    visible: (ref, _) => ref.watch(instrumentsOfferedProvider).length > 1,
    (context, ref, m) {
      final player = ref.watch(currentPlayerProvider);
      return _labelled(
        context,
        player == null ? 'Instrument' : "${player.name}'s instrument",
        InstrumentPicker(
          key: const ValueKey('menu_instrument'),
          offered: ref.watch(instrumentsOfferedProvider),
          selected: ref.watch(instrumentSetProvider),
          keyPrefix: 'menu_instrument_',
          onChanged: (v) => ref.read(instrumentSetProvider.notifier).state = v,
        ),
      );
    },
  ),
  'player_name': MenuItemSpec(
    visible: (ref, _) => ref.watch(currentPlayerProvider) != null,
    (context, ref, m) {
      final player = ref.watch(currentPlayerProvider)!;
      return _actionTile('player_name_tile', Icons.badge_outlined, 'Name',
          () => m.act(() => renamePlayer(m.host, m.hostRef, player)),
          subtitle: Text(player.name));
    },
  ),
  'player_colour': MenuItemSpec(
    visible: (ref, _) => ref.watch(currentPlayerProvider) != null,
    (context, ref, m) {
      final player = ref.watch(currentPlayerProvider)!;
      return _labelled(
        context,
        'Colour',
        PlayerColourPicker(
          key: const ValueKey('player_colour_picker'),
          selected: player.colour,
          taken: {
            for (final p in ref.watch(playersProvider))
              if (p.id != player.id) p.colour,
          },
          onChanged: (c) =>
              ref.read(playersProvider.notifier).recolour(player.id, c),
        ),
      );
    },
  ),
  'transcription': MenuItemSpec(
    visible: (ref, _) =>
        otherClefShiftProviderOf(ref.watch(instrumentSetProvider)) != null,
    (context, ref, m) => _labelled(
        context, 'Music written for violin', const TranscriptionChoice()),
  ),
  'copy_all': MenuItemSpec(
    visible: (ref, _) => ref.watch(multiplePlayersProvider),
    (context, ref, m) => _pieceEdit(PieceEdit.copyToAll, m),
  ),
  'player_manage': MenuItemSpec(
    (context, ref, m) => _actionTile(
        'manage_players_tile',
        Icons.manage_accounts_outlined,
        'Add, rename or remove players',
        () => m.act(() => Navigator.of(m.host).push(MaterialPageRoute<void>(
            builder: (_) => const SettingsScreen())))),
  ),

  // ── Layout ──────────────────────────────────────────────────────────────
  // A scanned piece can be checked against the page it was read from; absent
  // for one never scanned.
  'original_page': MenuItemSpec(
    visible: (ref, m) =>
        (ref.watch(scanOriginalCountProvider(m.piece.id)).valueOrNull ?? 0) >
        0,
    (context, ref, m) => _actionTile(
        'scan_photo_tile',
        Icons.photo_outlined,
        ref.watch(scanOriginalLabelProvider(m.piece.id)).valueOrNull ??
            'Original page',
        () => m.act(() => Navigator.of(m.host).push(MaterialPageRoute(
              builder: (_) =>
                  ScanPhotoScreen(pieceId: m.piece.id, title: m.piece.title),
            )))),
  ),
  // The view decides which of the rest even apply.
  'view_mode': MenuItemSpec(
    (context, ref, m) => _labelled(
      context,
      'View',
      NotationSwitcher(
        key: const ValueKey('view_mode_picker'),
        current: m.mode,
        showTab: m.features.tabView,
        showStringViews: m.features.stringFingering,
        onChanged: (mode) =>
            ref.read(displayModePrefProvider.notifier).state = mode,
      ),
    ),
  ),
  'size_mode': MenuItemSpec(
    visible: (_, m) => staffViewMenuAppliesTo(m.mode),
    (context, ref, m) => StaffViewModeChooser(mode: m.mode),
  ),
  'size_custom': MenuItemSpec(
    visible: (_, m) => staffViewMenuAppliesTo(m.mode),
    (context, ref, m) => const StaffSizeChooser(),
  ),
  'lyric_verse': MenuItemSpec(
    visible: (ref, m) =>
        m.staffNotTab && ref.watch(pieceVerseCountProvider) > 0,
    (context, ref, m) => const LyricVersePicker(),
  ),
  'chords': MenuItemSpec(
    visible: (_, m) => m.staffViews && m.features.chords,
    (context, ref, m) => const ChordSymbolSwitch(),
  ),
  'layout_sections': MenuItemSpec(
    // Tab's xml is never broken by section.
    visible: (ref, m) =>
        m.staffNotTab && ref.watch(sectionLayoutAvailableProvider),
    (context, ref, m) => const StaffLayoutChooser(),
  ),
  'staff_spacing': MenuItemSpec(
    (context, ref, m) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text('Staff spacing'),
            Text(ref.watch(staffSpacingProvider).toStringAsFixed(1),
                style: Theme.of(context).textTheme.bodySmall),
          ],
        ),
        Slider(
          key: const ValueKey('staff_spacing_slider'),
          value: ref.watch(staffSpacingProvider),
          min: staffSpacingMin,
          max: staffSpacingMax,
          divisions: ((staffSpacingMax - staffSpacingMin) / 0.05).round(),
          onChanged: (v) => ref.read(staffSpacingProvider.notifier).state = v,
        ),
      ],
    ),
  ),
  'chops': MenuItemSpec(
    visible: (_, m) =>
        m.staffViews && m.features.chords && m.features.twoStringChops,
    (context, ref, m) => const TwoStringChopsSwitch(),
  ),

  // ── Fingerings ──────────────────────────────────────────────────────────
  // Fingering detail, string colour and note names show only in the
  // Annotated view; the first two need strings.
  'fing_detail': MenuItemSpec(
    visible: (_, m) =>
        m.mode == DisplayMode.staffFingering && m.features.stringFingering,
    (context, ref, m) => const FingeringDensitySlider(),
  ),
  'string_colour': MenuItemSpec(
    visible: (_, m) =>
        m.mode == DisplayMode.staffFingering && m.features.stringFingering,
    (context, ref, m) => const StringColourPicker(),
  ),
  'note_names': MenuItemSpec(
    visible: (_, m) => m.mode == DisplayMode.staffFingering,
    (context, ref, m) => SwitchListTile(
      key: const ValueKey('note_names_tile'),
      contentPadding: EdgeInsets.zero,
      dense: true,
      title: const Text('Note names'),
      value: ref.watch(showNoteNamesProvider),
      onChanged: (v) {
        ref.read(showNoteNamesProvider.notifier).state = v;
        final spacing = ref.read(staffSpacingProvider.notifier);
        if (v && spacing.state < staffSpacingWithNoteNames) {
          spacing.state = staffSpacingWithNoteNames;
        }
      },
    ),
  ),
  // Which instrument the numbers are for decides between these two; shown
  // in every view. A wind has no strings to choose between.
  'prefer_string': MenuItemSpec(
    visible: (ref, m) =>
        m.features.stringFingering &&
        ref.watch(noteNumberModeProvider) != NoteNumberMode.mandolinFret,
    (context, ref, m) => const ViolinStringPicker(),
  ),
  'fret_style': MenuItemSpec(
    visible: (ref, m) =>
        m.features.stringFingering &&
        ref.watch(noteNumberModeProvider) == NoteNumberMode.mandolinFret,
    (context, ref, m) => const FretStylePicker(),
  ),
  'fing_policy': MenuItemSpec(
    visible: (ref, m) =>
        m.mode == DisplayMode.staffFingering &&
        m.features.stringFingering &&
        ref.watch(fingeringDensityProvider) != FingeringDensity.all,
    (context, ref, m) => const FingeringDensityPolicyPicker(),
  ),
  'colour_by_string': MenuItemSpec(
    visible: (_, m) => m.staffNotTab && m.features.stringFingering,
    (context, ref, m) => SwitchListTile(
      key: const ValueKey('colour_by_string_tile'),
      contentPadding: EdgeInsets.zero,
      dense: true,
      title: const Text('Colour notes by string'),
      value: ref.watch(colourNoteheadsByStringProvider),
      onChanged: (v) =>
          ref.read(colourNoteheadsByStringProvider.notifier).state = v,
    ),
  ),

  // ── Play & practice ─────────────────────────────────────────────────────
  // Practice mode: the supports fade a step at a time. The engraved staff
  // views only.
  'practice_mode': MenuItemSpec(
    visible: (_, m) => practiceModeAppliesTo(m.mode),
    (context, ref, m) => SwitchListTile.adaptive(
      key: const ValueKey('practice_mode_switch'),
      contentPadding: EdgeInsets.zero,
      dense: true,
      secondary: const Icon(Icons.blur_on),
      title: const Text('Practice mode'),
      subtitle: const Text('Fade the help on the score a step at a time; '
          'tap the score to bring a step back'),
      value: ref.watch(practiceModeProvider).active,
      onChanged: (on) {
        if (on) {
          PracticeMode.enter(ref);
          m.close(); // to see the score it fades
        } else {
          PracticeMode.exit(ref);
        }
      },
    ),
  ),
  'count_in': MenuItemSpec((context, ref, m) => const CountInSlider()),
  // Tempo presets and the default performance tempo are set from the
  // playing bar's tempo menu ("Change Slow and Medium…"), the one place
  // tempo is chosen.
  'lead_in': MenuItemSpec(
    visible: (ref, _) => ref.watch(resolvedCountInProvider) != null,
    (context, ref, m) => const RecordingLeadInPicker(),
  ),
  // About following a real recording, so shown precisely when one is
  // selected.
  'highlight_lead': MenuItemSpec(
    visible: (_, m) => !m.selectedMedia.isSynthesized,
    (context, ref, m) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text('Highlight lead'),
            Text('${ref.watch(highlightLeadMsProvider).round()} ms',
                style: Theme.of(context).textTheme.bodySmall),
          ],
        ),
        Slider(
          value: ref.watch(highlightLeadMsProvider),
          min: 0,
          max: 300,
          divisions: 15,
          onChanged: (v) =>
              ref.read(highlightLeadMsProvider.notifier).state = v,
        ),
      ],
    ),
  ),
  // Practice mode's own settings, per player (from the Settings screen).
  'practice_fade': MenuItemSpec(
    visible: (_, m) => practiceModeAppliesTo(m.mode),
    (context, ref, m) => SwitchListTile.adaptive(
      key: const ValueKey('practice_auto_fade'),
      contentPadding: EdgeInsets.zero,
      dense: true,
      title: const Text('Fade on each loop pass'),
      subtitle: const Text(
          'Each time a looped passage comes round, one more support goes'),
      value: ref.watch(practiceAutoFadeProvider),
      onChanged: (v) => ref.read(practiceAutoFadeProvider.notifier).state = v,
    ),
  ),
  'practice_refade': MenuItemSpec(
    visible: (_, m) => practiceModeAppliesTo(m.mode),
    (context, ref, m) => SwitchListTile.adaptive(
      key: const ValueKey('practice_refade'),
      contentPadding: EdgeInsets.zero,
      dense: true,
      title: const Text('Keep fading after a peek'),
      subtitle: const Text('Off: tapping the score to bring a support '
          'back stops the fading until you press Fade'),
      value: ref.watch(practiceRefadeAfterPeekProvider),
      onChanged: ref.watch(practiceAutoFadeProvider)
          ? (v) =>
              ref.read(practiceRefadeAfterPeekProvider.notifier).state = v
          : null,
    ),
  ),
  // Every note, or each bar's first.
  'highlight_every': MenuItemSpec(
    (context, ref, m) => SwitchListTile(
      key: const ValueKey('highlight_every_note_tile'),
      contentPadding: EdgeInsets.zero,
      dense: true,
      title: const Text('Highlight every note'),
      subtitle: const Text('Off: first note of each bar'),
      value: ref.watch(highlightEveryNoteProvider),
      onChanged: (v) =>
          ref.read(highlightEveryNoteProvider.notifier).state = v,
    ),
  ),

  // ── Edit ────────────────────────────────────────────────────────────────
  'exercise': MenuItemSpec(
    visible: (_, m) => m.staffViews && m.exercise != null,
    (context, ref, m) => _actionTile(
        'change_exercise_drawer_tile',
        Icons.fitness_center,
        'Change exercise…',
        () => m.act(() => showExerciseBuilder(m.host,
            piece: m.hostRef.read(selectedPieceProvider),
            recipe: m.exercise))),
  ),
  'transpose': MenuItemSpec(
    (context, ref, m) => _actionTile(
        'transpose_drawer_tile',
        Icons.swap_vert,
        'Transpose…',
        () => m.act(() => showTranspose(m.host, m.hostRef)),
        subtitle: switch (transposeSummary(
            ref.watch(instrumentViewProvider).valueOrNull)) {
          final t? => Text(t),
          null => null,
        }),
  ),
  'lyrics_edit': MenuItemSpec(
    visible: (_, m) => m.staffNotTab,
    (context, ref, m) => _actionTile(
        'lyrics_drawer_tile',
        Icons.lyrics_outlined,
        ref.watch(pieceVerseCountProvider) > 0
            ? 'Edit lyrics…'
            : 'Add lyrics…',
        () => m.act(() => showLyricsEditor(m.host, m.hostRef))),
  ),
  'rename': MenuItemSpec((context, ref, m) => _pieceEdit(PieceEdit.rename, m)),
  'suggest_chords': MenuItemSpec(
    visible: (_, m) => m.staffViews && m.features.chords,
    (context, ref, m) => _actionTile(
        'suggest_chords_drawer_tile',
        Icons.auto_awesome_outlined,
        'Suggest chords…',
        () => m.act(() => showChordSuggestions(m.host, m.hostRef))),
  ),
  'sections': MenuItemSpec(
    visible: (_, m) => m.staffNotTab,
    (context, ref, m) => SectionsRow(m: m),
  ),
  'keywords': MenuItemSpec(
      (context, ref, m) => _pieceEdit(PieceEdit.keywords, m)),
  'export_abc': MenuItemSpec(
      (context, ref, m) => _pieceEdit(PieceEdit.exportAbc, m)),
  'hide': MenuItemSpec(
    visible: (_, m) => _bundled(m),
    (context, ref, m) => _pieceEdit(PieceEdit.hide, m),
  ),
  'delete': MenuItemSpec(
    visible: (_, m) => !_bundled(m),
    (context, ref, m) => _pieceEdit(PieceEdit.delete, m),
  ),

  // ── Share ───────────────────────────────────────────────────────────────
  'share_piece': MenuItemSpec(
    visible: (_, _) => sharePieceAvailable,
    (context, ref, m) => _actionTile(
        'share_piece_drawer_tile',
        Icons.ios_share,
        'Share piece and recordings…',
        () => m.act(() => showSharePieceSheet(m.host, m.piece))),
  ),
  'print': MenuItemSpec(
    visible: (ref, m) => printAvailableFor(ref, m.mode),
    (context, ref, m) => _actionTile(
        'print_drawer_tile',
        Icons.print_outlined,
        'Print or share PDF…',
        () => m.act(() => showPrintSheet(m.host, m.mode))),
  ),
  // The music, its scan and a briefing on how the app reads MusicXML, for a
  // question to an agent (plan.md §8, 1.3).
  'ask_chat': MenuItemSpec(
    (context, ref, m) => _actionTile(
        'ask_chat_drawer_tile',
        Icons.forum_outlined,
        'Ask a chat app about it…',
        () => m.act(() => shareWithChatApp(m.host, m.hostRef, m.piece))),
  ),
};

// ── The items' own widgets, moved here from the ⚙ drawer ───────────────────

/// Chord symbols on the staff, per piece. Only repaints the chord bars.
class ChordSymbolSwitch extends ConsumerWidget {
  const ChordSymbolSwitch({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => SwitchListTile(
        key: const ValueKey('chord_symbols_tile'),
        contentPadding: EdgeInsets.zero,
        dense: true,
        title: const Text('Chord symbols'),
        value: ref.watch(showChordsProvider),
        onChanged: (v) => ref.read(showChordsPrefProvider.notifier).state = v,
      );
}

/// Two-string chops, on an instrument that offers it (the mandolin): greyed
/// out (keeping its saved choice) while chord symbols are off. Only repaints
/// the chord bars.
class TwoStringChopsSwitch extends ConsumerWidget {
  const TwoStringChopsSwitch({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final chords = ref.watch(showChordsProvider);
    return SwitchListTile(
      key: const ValueKey('two_string_chops_tile'),
      contentPadding: EdgeInsets.zero,
      dense: true,
      title: const Text('Two-string chops'),
      subtitle: chords ? null : const Text('With chord symbols on'),
      value: ref.watch(twoStringChopsPrefProvider),
      onChanged: chords
          ? (v) => ref.read(twoStringChopsPrefProvider.notifier).state = v
          : null,
    );
  }
}

/// How long the count-off before playback is: Off, or a minimum of
/// [countInMinBeats]…[countInMaxBeats] beats.
///
/// The setting is a MINIMUM because the count always spans whole bars less the
/// pickup (see `countInPlan`) — so the readout shows what that came to for this
/// score, which is the number the player will actually see counted. Stops below
/// [countInMinBeats] aren't reachable: a one- or two-beat count doesn't establish
/// a pulse.
class CountInSlider extends ConsumerWidget {
  const CountInSlider({super.key});

  /// 0 is "Off"; the rest are minimum beat counts. `final`, not `const`, because
  /// a `for` element can't appear in a const collection.
  static final _stops = <int>[
    0,
    for (var b = countInMinBeats; b <= countInMaxBeats; b++) b,
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final minBeats = ref.watch(countInProvider);
    // What Play will actually count: whole bars less any pickup at the start
    // measure, so the readout never promises a four that comes out a three.
    final plan = ref.watch(resolvedCountInProvider);
    final counted = plan?.labels.length ?? 0;
    final position = _stops.indexOf(minBeats);
    // An exercise counts one bar whatever the setting (resolvedCountInProvider).
    final exercise = ref.watch(selectedExerciseProvider) != null;
    final readout = plan == null
        ? 'Off'
        : exercise
            ? '$counted beats (one bar)'
            : (counted == minBeats
                ? '$counted beats'
                : '$counted beats (min $minBeats)');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text('Count-in'),
            Text(readout, style: Theme.of(context).textTheme.bodySmall),
          ],
        ),
        Slider(
          // A stale saved value outside the stops parks at the top rather than
          // throwing.
          value: (position < 0 ? _stops.length - 1 : position).toDouble(),
          min: 0,
          max: (_stops.length - 1).toDouble(),
          divisions: _stops.length - 1,
          label: readout,
          onChanged: (v) =>
              ref.read(countInProvider.notifier).preview(_stops[v.round()]),
          onChangeEnd: (v) =>
              ref.read(countInProvider.notifier).commit(_stops[v.round()]),
        ),
      ],
    );
  }
}

/// What fills the count-in before a recording that has no intro of its own,
/// or when starting mid-piece: silence, or the bars before. Shown while the
/// count-in is on.
class RecordingLeadInPicker extends ConsumerWidget {
  const RecordingLeadInPicker({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Count-in with a recording',
            style: Theme.of(context).textTheme.bodySmall),
        const SizedBox(height: 4),
        SegmentedButton<RecordingLeadInMode>(
          key: const ValueKey('recording_lead_in_picker'),
          segments: const [
            ButtonSegment(
                value: RecordingLeadInMode.silent, label: Text('Silent')),
            ButtonSegment(
                value: RecordingLeadInMode.preroll,
                label: Text('Play bars before')),
          ],
          selected: {ref.watch(recordingLeadInProvider)},
          onSelectionChanged: (s) =>
              ref.read(recordingLeadInProvider.notifier).set(s.first),
          style: const ButtonStyle(
            visualDensity: VisualDensity.compact,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
        ),
      ],
    );
  }
}

/// How the fingering channel shows the string ([StringColourStyle]): filled
/// chips, a coloured rule under near-black numbers, the letter on every
/// label, or the numbers alone. Saved per piece and per player.
///
/// Two colour styles side by side because which reads best at practice
/// distance is a question about eyes, not logic. Chips rather than a
/// segmented button: four labels don't fit an SE's panel in one row.
class StringColourPicker extends ConsumerWidget {
  const StringColourPicker({super.key});

  static const _labels = {
    StringColourStyle.chips: 'Chips',
    StringColourStyle.underline: 'Underline',
    StringColourStyle.letters: 'Letters',
    StringColourStyle.numbersOnly: 'Numbers only',
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final style = ref.watch(stringColourStyleProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('String colour'),
        Text(
            style.coloured
                ? 'G green · D blue · A red · E yellow'
                : style == StringColourStyle.letters
                    ? 'No colour: the string\'s letter on every number'
                    : 'No colour, no letters: the finger numbers alone',
            style: Theme.of(context).textTheme.bodySmall),
        const SizedBox(height: 8),
        Wrap(
          key: const ValueKey('string_colour_picker'),
          spacing: 6,
          runSpacing: 4,
          children: [
            for (final e in _labels.entries)
              ChoiceChip(
                key: ValueKey('string_colour_${e.key.name}'),
                label: Text(e.value),
                selected: style == e.key,
                showCheckmark: false,
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                onSelected: (_) =>
                    ref.read(stringColourStyleProvider.notifier).state = e.key,
              ),
          ],
        ),
      ],
    );
  }
}

/// How much fingering the annotation view shows, as a three-stop slider.
///
/// A slider rather than a segmented button because the three levels are ordered
/// and nested — each shows a subset of the one before it — and "more/less" is the
/// thing being chosen. Purely a display filter, so unlike
/// [the old measures-per-line slider] there's no preview/commit split: nothing is persisted
/// and nothing re-engraves.
class FingeringDensitySlider extends ConsumerWidget {
  const FingeringDensitySlider({super.key});

  static const _labels = ['All', 'Fewer', 'Least'];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final density = ref.watch(fingeringDensityProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text('Fingering detail'),
            Text(_labels[density.index],
                style: Theme.of(context).textTheme.bodySmall),
          ],
        ),
        Slider(
          value: density.index.toDouble(),
          min: 0,
          max: (FingeringDensity.values.length - 1).toDouble(),
          divisions: FingeringDensity.values.length - 1,
          label: _labels[density.index],
          onChanged: (v) => ref.read(fingeringDensityProvider.notifier).state =
              FingeringDensity.values[v.round()],
        ),
      ],
    );
  }
}

/// Which rule decides what survives at "Fewer" and "Least".
///
/// Exposed in the UI, and only once the slider has left "All", because "crucial
/// fingering" is a pedagogical judgement that needs playing feedback to settle —
/// this control is how the two candidate definitions get compared on real music.
/// The weights behind `Difficulty` live in `fingering_density.dart`.
class FingeringDensityPolicyPicker extends ConsumerWidget {
  const FingeringDensityPolicyPicker({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final policy = ref.watch(fingeringDensityPolicyProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Which fingerings matter'),
        const SizedBox(height: 8),
        SegmentedButton<FingeringDensityPolicy>(
          segments: const [
            ButtonSegment(
                value: FingeringDensityPolicy.difficulty,
                label: Text('Difficulty')),
            ButtonSegment(
                value: FingeringDensityPolicy.changesAndLandmarks,
                label: Text('Changes')),
          ],
          selected: {policy},
          onSelectionChanged: (s) => ref
              .read(fingeringDensityPolicyProvider.notifier)
              .state = s.first,
          style: const ButtonStyle(
            visualDensity: VisualDensity.compact,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
        ),
      ],
    );
  }
}

/// Runs section detection again over the open piece (see
/// [PieceRepository.redetectSections]) and, once confirmed, replaces its
/// sections. The only way an existing piece gets a newer detector: import is
/// the only other place detection runs, and nothing records whether the
/// sections it would replace were detected or placed by hand.
///
/// [host] is the piece screen's context: the menu is closed first, so the
/// confirmation sheet has the score to itself.
Future<void> redetectSections(BuildContext host) async {
  final container = ProviderScope.containerOf(host, listen: false);
  final piece = container.read(selectedPieceProvider);
  if (piece == null) return;
  final messenger = ScaffoldMessenger.of(host);
  void say(String text) =>
      messenger.showSnackBar(SnackBar(content: Text(text)));

  final List<Section> found;
  try {
    String? sourceXml;
    final abc = await container.read(abcSourceStoreProvider).read(piece.id);
    if (abc != null) {
      final converter = AbcConverter();
      try {
        sourceXml = (await converter.convert(abc)).musicXml;
      } catch (_) {
        // Detect from the piece alone.
      } finally {
        converter.dispose();
      }
    }
    found = await container
        .read(pieceRepositoryProvider)
        .redetectSections(piece, sourceXml: sourceXml);
  } catch (e) {
    say('Could not detect sections: $e');
    return;
  }
  if (listEquals(found, piece.sections)) {
    say('Sections already match what detection finds.');
    return;
  }
  if (found.isEmpty) {
    say('No sections found; left as they are.');
    return;
  }
  if (piece.sections.isNotEmpty) {
    if (!host.mounted) return;
    final confirmed = await _confirmSectionsSheet(
      host,
      title: 'Replace sections?',
      lists: [('Now', piece.sections), ('Detected', found)],
      confirmKey: 'redetect_sections_replace',
      confirmLabel: 'Replace',
    );
    if (confirmed != true) return;
  }
  await container.read(pieceRepositoryProvider).saveSections(piece.id, found);
  container.read(selectedPieceProvider.notifier).state =
      piece.copyWith(sections: found);
  container.invalidate(piecesProvider);
  container.invalidate(parsedPieceProvider);
  say('Sections re-detected.');
}

/// Removes every section from the open piece, once confirmed — a clean slate
/// for marking sections by hand when detection's guess is further off than
/// it is worth correcting. Saved as an empty override, so a bundled piece's
/// own sections don't come back either. [host] as for [redetectSections].
Future<void> clearSections(BuildContext host) async {
  final container = ProviderScope.containerOf(host, listen: false);
  final piece = container.read(selectedPieceProvider);
  if (piece == null || piece.sections.isEmpty) return;
  final messenger = ScaffoldMessenger.of(host);
  final confirmed = await _confirmSectionsSheet(
    host,
    title: 'Delete all sections?',
    message: 'This removes all ${piece.sections.length} sections from '
        '"${piece.title}". Re-detect can find them again.',
    lists: [('Now', piece.sections)],
    confirmKey: 'clear_sections_confirm',
    confirmLabel: 'Delete',
    destructive: true,
  );
  if (confirmed != true) return;
  await container.read(pieceRepositoryProvider).saveSections(piece.id, []);
  container.read(selectedPieceProvider.notifier).state =
      piece.copyWith(sections: const []);
  container.invalidate(piecesProvider);
  container.invalidate(parsedPieceProvider);
  messenger.showSnackBar(const SnackBar(content: Text('Sections deleted.')));
}

/// A section's place, as the confirmation lists it.
String _sectionPlace(Section s) => s.startNote > 0
    ? 'bar ${s.startMeasure}, note ${s.startNote + 1}'
    : 'bar ${s.startMeasure}';

/// A bottom sheet asking to go ahead with a change to the sections: under
/// [title] and [message], each of [lists] as a column of label and place
/// (side by side when there are two: Now and Detected), then Cancel and
/// [confirmLabel]. A sheet rather than a dialog: it leaves the top of the
/// score in view. True when confirmed.
Future<bool?> _confirmSectionsSheet(
  BuildContext context, {
  required String title,
  String? message,
  required List<(String, List<Section>)> lists,
  required String confirmKey,
  required String confirmLabel,
  bool destructive = false,
}) {
  return showModalBottomSheet<bool>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (ctx) {
      final theme = Theme.of(ctx);
      final muted = theme.colorScheme.onSurfaceVariant;
      Widget column(String heading, List<Section> sections) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(heading,
                  style: theme.textTheme.labelLarge?.copyWith(color: muted)),
              const SizedBox(height: 4),
              if (sections.isEmpty) const Text('None'),
              for (final s in sections)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Text.rich(TextSpan(children: [
                    TextSpan(
                        text: s.label,
                        style: const TextStyle(fontWeight: FontWeight.w600)),
                    TextSpan(
                        text: '  ${_sectionPlace(s)}',
                        style: TextStyle(color: muted)),
                  ])),
                ),
            ],
          );
      return SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(ctx).height * 0.6),
          child: Padding(
            key: const ValueKey('sections_confirm_sheet'),
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(title, style: theme.textTheme.titleMedium),
                if (message != null) ...[
                  const SizedBox(height: 6),
                  Text(message),
                ],
                const SizedBox(height: 12),
                Flexible(
                  child: SingleChildScrollView(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (final (i, (heading, sections)) in lists.indexed) ...[
                          if (i > 0) const SizedBox(width: 16),
                          Expanded(child: column(heading, sections)),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Row(children: [
                  Expanded(
                    child: OutlinedButton(
                      key: const ValueKey('sections_confirm_cancel'),
                      onPressed: () => Navigator.pop(ctx, false),
                      child: const Text('Cancel'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton(
                      key: ValueKey(confirmKey),
                      style: destructive
                          ? FilledButton.styleFrom(
                              backgroundColor: theme.colorScheme.error,
                              foregroundColor: theme.colorScheme.onError)
                          : null,
                      onPressed: () => Navigator.pop(ctx, true),
                      child: Text(confirmLabel),
                    ),
                  ),
                ]),
              ],
            ),
          ),
        ),
      );
    },
  );
}

/// Compact, so "Sections:" and both its buttons share one row.
final _sectionButtonStyle = TextButton.styleFrom(
  padding: const EdgeInsets.symmetric(horizontal: 6),
  visualDensity: VisualDensity.compact,
);

/// Edit ▸ Advanced's "Sections:" row: Re-detect and Delete all. Each closes
/// the menu, then asks in a bottom sheet ([redetectSections],
/// [clearSections]).
class SectionsRow extends ConsumerWidget {
  const SectionsRow({super.key, required this.m});

  final PieceMenuContext m;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hasSections =
        ref.watch(selectedPieceProvider)?.sections.isNotEmpty ?? false;
    return Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
      const Text('Sections:'),
      TextButton.icon(
        key: const ValueKey('redetect_sections'),
        style: _sectionButtonStyle,
        icon: const Icon(Icons.auto_fix_high, size: 18),
        label: const Text('Re-detect'),
        onPressed: () => m.act(() => redetectSections(m.host)),
      ),
      TextButton.icon(
        key: const ValueKey('clear_sections'),
        style: _sectionButtonStyle,
        icon: const Icon(Icons.delete_sweep_outlined, size: 18),
        label: const Text('Delete all'),
        onPressed:
            hasSections ? () => m.act(() => clearSections(m.host)) : null,
      ),
    ]);
  }
}

/// Which lyric verse the staff and annotated views engrave, or none. Only
/// shown for a piece that has lyrics. Experimental: a change re-engraves, so
/// the page can reflow — see [lyricVerseProvider]. Chips, not a dropdown: a
/// dropdown's list is a route of its own over the menu.
class LyricVersePicker extends ConsumerWidget {
  const LyricVersePicker({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final count = ref.watch(pieceVerseCountProvider);
    final stored = ref.watch(lyricVerseProvider);
    final verse = stored != null && stored > count ? null : stored;
    Widget chip(int? v) => ChoiceChip(
          key: ValueKey('lyric_verse_${v ?? 'off'}'),
          label: Text(v == null ? 'Off' : count == 1 ? 'On' : 'Verse $v'),
          selected: verse == v,
          showCheckmark: false,
          visualDensity: VisualDensity.compact,
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          onSelected: (_) => ref.read(lyricVerseProvider.notifier).state = v,
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Lyrics'),
        const SizedBox(height: 6),
        Wrap(spacing: 6, runSpacing: 4, children: [
          chip(null),
          for (var v = 1; v <= count; v++) chip(v),
        ]),
      ],
    );
  }
}

/// Open string or 4th finger, for the notes that could be either; Auto picks
/// the 4th finger for neighbour notes (see [ViolinStringPreference]). Only shown
/// for the violin; the mandolin's counterpart is [FretStylePicker].
class ViolinStringPicker extends ConsumerWidget {
  const ViolinStringPicker({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pref = ref.watch(violinStringPreferenceProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Prefer'),
        const SizedBox(height: 8),
        SegmentedButton<ViolinStringPreference>(
          key: const ValueKey('violin_string_picker'),
          segments: const [
            ButtonSegment(
                value: ViolinStringPreference.openStrings,
                label: Text('Open')),
            ButtonSegment(
                value: ViolinStringPreference.auto, label: Text('Auto')),
            ButtonSegment(
                value: ViolinStringPreference.fourthFinger,
                label: Text('4th finger')),
          ],
          selected: {pref},
          onSelectionChanged: (s) =>
              ref.read(violinStringPreferenceProvider.notifier).state = s.first,
          style: const ButtonStyle(
            visualDensity: VisualDensity.compact,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
        ),
      ],
    );
  }
}

/// Which string a fret sits on. Only shown in fret mode, since it has nothing to
/// say about fingerings.
///
/// In the fingering channel this also moves the chip COLOURS, because the colour
/// follows the string: "Match fingering" leaves every chip where it was and only
/// changes the digits, while "Open strings" can send a note to a different string
/// (and so a different colour) to keep its fret low.
class FretStylePicker extends ConsumerWidget {
  const FretStylePicker({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final style = ref.watch(fretStyleProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Fret positions'),
        const SizedBox(height: 8),
        SegmentedButton<FretStyle>(
          segments: const [
            ButtonSegment(
                value: FretStyle.openStrings, label: Text('Open strings')),
            ButtonSegment(
                value: FretStyle.matchFingering, label: Text('Match fingering')),
          ],
          selected: {style},
          onSelectionChanged: (s) =>
              ref.read(fretStyleProvider.notifier).state = s.first,
          style: const ButtonStyle(
            visualDensity: VisualDensity.compact,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
        ),
      ],
    );
  }
}

