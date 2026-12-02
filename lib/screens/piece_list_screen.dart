import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musicxml_tools/musicxml_tools.dart' show ExerciseRecipe;
import '../build_info.dart';
import '../models/app_edition.dart';
import '../models/piece.dart';
import '../models/piece_filter.dart';
import '../models/piece_library.dart';
import '../models/piece_library_view.dart';
import '../models/piece_layout.dart';
import '../services/musicxml_import.dart';
import '../services/piece_list_providers.dart';
import '../services/providers.dart';
import 'package:score_view/score_view.dart';
import '../theme/skin_style.dart';
import '../ui/adaptive/adaptive.dart';
import '../ui/adaptive/swipe_actions.dart';
import '../widgets/musicxml_import_flow.dart';
import '../widgets/piece_actions.dart';
import '../widgets/piece_filter_panel.dart';
import '../widgets/piece_row.dart';
import '../widgets/search_token_field.dart';
import '../widgets/share_piece_sheet.dart';
import 'abc_import_screen.dart';
import 'exercise_builder_screen.dart';
import '../services/exercises.dart' show upgradeExercises;
import '../models/piece_meta.dart';
import 'piece_detail_screen.dart';
import 'scan_screen.dart';
import 'settings_screen.dart';
import 'chromatic_tuner_screen.dart';
import 'tuner_screen.dart';
import '../services/instrument_setting.dart' show instrumentFeaturesProvider;
import '../services/launch_timing.dart';
import '../ui/stringlings/stringling_tuner_icon.dart';
import '../ui/stringlings/stringlings_tile.dart';
import '../debug/screenshot_mode.dart';
import '../widgets/player_badge.dart';

/// The everyday list — what the child opens the app to.
///
/// One screen, two layouts. A phone keeps the filters (books, keywords, key,
/// recording) in a drawer that slides in over most of the screen; a tablet
/// keeps the same panel out as a sidebar. Either way the active filters show
/// as tokens in the search field, and the list is Recents or All.
///
/// A tap opens a piece. Editing is on the piece itself, never one tap away:
/// press and hold for a menu (rename, keywords, share, select, hide or
/// delete), swipe a Classic row on iOS, or Select several. Delete always asks
/// first and then offers Undo, so the surface a kid taps to pick a piece
/// can't lose one by accident. The gear opens the app-wide [SettingsScreen].
class PieceListScreen extends ConsumerWidget {
  const PieceListScreen({super.key});

  Future<void> _addPiece(BuildContext context, WidgetRef ref) async {
    final choice = await showAppActionSheet<String>(
      context,
      title: 'Add a piece',
      actions: const [
        AppSheetAction(
          key: ValueKey('scan_page_fab'),
          value: 'scan',
          label: 'Scan a page',
          icon: Icons.document_scanner,
        ),
        AppSheetAction(
          key: ValueKey('import_abc_fab'),
          value: 'abc',
          label: 'Import from ABC',
          icon: Icons.library_music,
        ),
        AppSheetAction(
          key: ValueKey('import_musicxml_fab'),
          value: 'musicxml',
          label: 'Import a MusicXML file',
          icon: Icons.file_open,
        ),
        AppSheetAction(
          key: ValueKey('new_exercise_fab'),
          value: 'exercise',
          label: 'Make an exercise',
          icon: Icons.fitness_center,
        ),
      ],
    );
    if (!context.mounted || choice == null) return;
    if (choice == 'exercise') {
      await showExerciseBuilder(context);
      return;
    }
    if (choice == 'musicxml') {
      final file = await pickMusicXmlFile();
      if (file == null || !context.mounted) return;
      await runMusicXmlImport(ref, Navigator.of(context),
          bytes: file.bytes, fileName: file.name);
      return;
    }
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) =>
          choice == 'scan' ? const ScanScreen() : const AbcImportScreen(),
    ));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final width = MediaQuery.sizeOf(context).width;
    final wide = isWideLayout(width);
    final skin = SkinStyle.of(context);
    final activeCount =
        ref.watch(pieceFilterProvider.select((f) => f.activeCount));
    final book = ref.watch(pieceListProvider).valueOrNull?.book;

    final grouped = Theme.of(context).colorScheme.surfaceContainerLow;
    return Scaffold(
      // The grouped background the white rows and panel groups sit on. Set
      // here, not app-wide, so the piece screen keeps a plain page.
      backgroundColor: grouped,
      drawer: wide
          ? null
          : Drawer(
              key: const ValueKey('piece_filter_drawer'),
              width: width * 0.86,
              shape: const RoundedRectangleBorder(),
              child: const PieceFilterPanel(dismissible: true),
            ),
      appBar: AppBar(
        backgroundColor: grouped,
        scrolledUnderElevation: 0,
        automaticallyImplyLeading: false,
        // Top left, the app's icon: on a tablet with its name, the width of
        // the sidebar beneath (the panel is already out, so no Filters button);
        // on a phone beside Filters, or alone where Playful has put Filters in
        // the search field.
        leadingWidth: wide
            ? sidebarWidth(width)
            : skin.filtersInSearch
                ? 56
                // Home button (12 padding + 32) and Filters button (48)
                // come to 92; 100 leaves a little slack.
                : 100,
        leading: wide
            ? const _AppBadge()
            : Row(
                children: [
                  const Padding(
                    padding: EdgeInsets.only(left: 12),
                    child: _HomeButton(size: 32),
                  ),
                  if (!skin.filtersInSearch)
                    Builder(
                      builder: (ctx) => IconButton(
                        key: const ValueKey('filters_button'),
                        tooltip: 'Filters',
                        onPressed: () => Scaffold.of(ctx).openDrawer(),
                        icon: Badge(
                          isLabelVisible: activeCount > 0,
                          label: Text('$activeCount'),
                          child: const Icon(Icons.filter_list),
                        ),
                      ),
                    ),
                ],
              ),
        // The build stamp rides on the FIRST screen, not just the piece detail
        // one, so "is my change actually running?" can be answered before
        // navigating anywhere. See CLAUDE.md "Verify the build is live".
        title: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Shrinks rather than truncates: "What shall we play?" beside
            // the Filters button and two icons is a tight fit at 375pt.
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(book?.name ?? skin.listTitle, maxLines: 1),
            ),
            if (kShowDevChrome)
              Text(kBuildRef,
                  style: TextStyle(
                      fontSize: 9,
                      color: Theme.of(context)
                          .colorScheme
                          .onSurface
                          .withValues(alpha: 0.45))),
          ],
        ),
        centerTitle: true,
        actions: [
          // Who is playing, when there is more than one player.
          const PlayerBadge(),
          IconButton(
            key: const ValueKey('add_piece_button'),
            icon: const Icon(Icons.add),
            tooltip: 'Add a piece',
            onPressed: () => _addPiece(context, ref),
          ),
          IconButton(
            key: const ValueKey('tuner_button'),
            icon: const StringlingTunerIcon(),
            tooltip: 'Tuner',
            // Open strings to tune, or (a wind) any note, chromatically.
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                  builder: (_) =>
                      ref.read(instrumentFeaturesProvider).stringTuner
                          ? const TunerScreen()
                          : const ChromaticTunerScreen()),
            ),
          ),
          IconButton(
            key: const ValueKey('app_settings_button'),
            icon: const Icon(Icons.settings),
            tooltip: 'Settings',
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const SettingsScreen()),
            ),
          ),
        ],
      ),
      body: wide
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  key: const ValueKey('piece_filter_sidebar'),
                  width: sidebarWidth(width),
                  child: const PieceFilterPanel(dismissible: false),
                ),
                const VerticalDivider(width: 1),
                const Expanded(child: _PieceListBody(wide: true)),
              ],
            )
          : const _PieceListBody(wide: false),
    );
  }
}

/// The app icon in the AppBar's corner. Tapping it puts the list back where
/// it starts at launch: no search, no filters, the launch tab, scrolled to
/// the top.
class _HomeButton extends ConsumerWidget {
  const _HomeButton({required this.size});

  final double size;

  void _reset(BuildContext context, WidgetRef ref) {
    appSelectionHaptic();
    FocusManager.instance.primaryFocus?.unfocus(); // the search field's cursor
    ref.read(pieceSearchProvider.notifier).state = '';
    // Re-runs the provider's own initialiser, so "the launch tab" stays
    // defined in one place.
    ref.invalidate(pieceFilterProvider);
    final scroll = PrimaryScrollController.maybeOf(context);
    if (scroll != null && scroll.positions.length == 1) {
      scroll.animateTo(0,
          duration: const Duration(milliseconds: 300), curve: Curves.easeOut);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Tooltip(
      message: 'Start over',
      child: InkResponse(
        key: const ValueKey('app_home_button'),
        onTap: () => _reset(context, ref),
        radius: size * 0.75,
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: StringlingsTile(size: size),
        ),
      ),
    );
  }
}

/// The icon and the app's name, top left of the tablet piece list.
class _AppBadge extends ConsumerWidget {
  const _AppBadge();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(left: 12),
      child: Row(
        children: [
          const _HomeButton(size: 36),
          const SizedBox(width: 10),
          Flexible(
            child: Text(
              ref.watch(appEditionProvider).appName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.w800),
            ),
          ),
        ],
      ),
    );
  }
}

/// The Playful card grid, for pieces and books alike: as many columns as fit
/// at 220pt or narrower (two on a phone, three beside the sidebar on a portrait
/// iPad, four in landscape), each card only as tall as its content needs, so
/// wider than it is tall.
///
/// Not a fixed count and aspect ratio: four columns beside the sidebar on a
/// portrait iPad made 114×88pt cards, too short for the badge row, a two-line
/// title and the subtitle, and every card overflowed.
SliverGridDelegate _cardGrid(BuildContext context) {
  // 12 + 12 padding, the 30pt badge (or 28pt book icon) row and a 6pt gap,
  // then room for the two-line title, the gap and the subtitle, which scale
  // with the text.
  final textScale = MediaQuery.textScalerOf(context);
  return SliverGridDelegateWithMaxCrossAxisExtent(
    maxCrossAxisExtent: 220,
    mainAxisSpacing: 12,
    crossAxisSpacing: 12,
    mainAxisExtent: 60 + textScale.scale(56),
  );
}

/// What press and hold on a piece offers.
enum _PieceMenu { changeExercise, rename, keywords, share, select, hide, delete }

class _PieceListBody extends ConsumerStatefulWidget {
  const _PieceListBody({required this.wide});

  final bool wide;

  @override
  ConsumerState<_PieceListBody> createState() => _PieceListBodyState();
}

class _PieceListBodyState extends ConsumerState<_PieceListBody> {
  /// Exercises made by an older generator are rebuilt once their recipes
  /// are read ([upgradeExercises]); once a session, since a rebuilt one is
  /// current.
  static bool _upgrading = false;

  @override
  void initState() {
    super.initState();
    ref.listenManual<AsyncValue<Map<String, PieceMeta>>>(allPieceMetaProvider,
        (_, next) async {
      // Not while reloading: a reload still carries the old recipes, and
      // would rebuild what was just rebuilt.
      if (next.isLoading) return;
      final meta = next.valueOrNull;
      final pieces = ref.read(piecesProvider).valueOrNull;
      if (meta == null || pieces == null || _upgrading) return;
      if (!meta.values.any((m) => m.exercise?.outdated ?? false)) return;
      _upgrading = true;
      try {
        final n = await upgradeExercises(
            ref.read(pieceRepositoryProvider), pieces, meta);
        if (n > 0 && mounted) ref.invalidate(piecesProvider);
      } finally {
        _upgrading = false;
      }
    }, fireImmediately: true);
  }

  /// Rearranging the selected book.
  bool _editing = false;

  /// The order just dragged to, shown until the library catches up — the same
  /// optimism as any drag-to-reorder list.
  List<String>? _pendingOrder;

  /// Select mode: the ticked pieces, or null when not selecting.
  Set<String>? _selection;

  double get _gutter => widget.wide ? 24 : 16;

  PieceActions get _actions => PieceActions(context, ref);

  void _tapPiece(Piece piece) {
    final sel = _selection;
    if (sel == null) {
      _open(piece);
      return;
    }
    appSelectionHaptic();
    setState(() => sel.contains(piece.id) ? sel.remove(piece.id) : sel.add(piece.id));
  }

  /// [piece]'s exercise recipe, null for a tune or while the list's
  /// metadata loads.
  ExerciseRecipe? _exerciseOf(Piece piece) =>
      ref.read(allPieceMetaProvider).valueOrNull?[piece.id]?.exercise;

  List<AppSheetAction<_PieceMenu>> _menuFor(Piece piece) => [
        // First for an exercise: what a press on one is most likely for.
        if (_exerciseOf(piece) != null)
          const AppSheetAction(
              key: ValueKey('piece_menu_change_exercise'),
              value: _PieceMenu.changeExercise,
              label: 'Change exercise…',
              icon: Icons.fitness_center),
        const AppSheetAction(
            key: ValueKey('piece_menu_rename'),
            value: _PieceMenu.rename,
            label: 'Rename…',
            icon: Icons.edit_outlined),
        const AppSheetAction(
            key: ValueKey('piece_menu_keywords'),
            value: _PieceMenu.keywords,
            label: 'Keywords…',
            icon: Icons.sell_outlined),
        if (sharePieceAvailable)
          const AppSheetAction(
              key: ValueKey('piece_menu_share'),
              value: _PieceMenu.share,
              label: 'Share…',
              icon: Icons.ios_share),
        const AppSheetAction(
            key: ValueKey('piece_menu_select'),
            value: _PieceMenu.select,
            label: 'Select',
            icon: Icons.check_circle_outline),
        // Destructive last, in red. Built-in pieces ship with the app, so
        // they can only be hidden.
        if (_actions.isBundled(piece))
          const AppSheetAction(
              key: ValueKey('piece_menu_hide'),
              value: _PieceMenu.hide,
              label: 'Hide from list',
              icon: Icons.visibility_off_outlined,
              destructive: true)
        else
          const AppSheetAction(
              key: ValueKey('piece_menu_delete'),
              value: _PieceMenu.delete,
              label: 'Delete',
              icon: Icons.delete_outline,
              destructive: true),
      ];

  void _onMenu(Piece piece, _PieceMenu choice) {
    final a = _actions;
    switch (choice) {
      case _PieceMenu.changeExercise:
        final recipe = _exerciseOf(piece);
        if (recipe != null) {
          showExerciseBuilder(context, piece: piece, recipe: recipe);
        }
      case _PieceMenu.rename:
        a.rename(piece);
      case _PieceMenu.keywords:
        a.editKeywords([piece]);
      case _PieceMenu.share:
        showSharePieceSheet(context, piece);
      case _PieceMenu.select:
        setState(() => _selection = {piece.id});
      case _PieceMenu.hide:
        a.hide([piece]);
      case _PieceMenu.delete:
        a.delete([piece]);
    }
  }

  /// Press and hold, off while selecting (a press then just ticks).
  Widget _withMenu(Piece piece, Widget child,
          {Widget Function(BuildContext, Widget)? preview}) =>
      AppContextMenu<_PieceMenu>(
        key: ValueKey('piece_menu_${piece.id}'),
        enabled: _selection == null,
        title: piece.title,
        actions: () => _menuFor(piece),
        onSelected: (c) => _onMenu(piece, c),
        preview: preview,
        child: child,
      );

  /// A Classic row lifted out of its group: white, with the group's corners.
  static Widget _rowPreview(BuildContext context, Widget child) => Material(
        color: Theme.of(context).colorScheme.surface,
        borderRadius:
            BorderRadius.circular(SkinStyle.of(context).groupRadius),
        clipBehavior: Clip.antiAlias,
        child: child,
      );

  /// Classic rows on iOS: swipe right for Keywords, left for Delete (Hide for
  /// a built-in piece). Each only reveals its button.
  Widget _withSwipe(Piece piece, Widget child) {
    final scheme = Theme.of(context).colorScheme;
    return AppSwipeActions(
      enabled: _selection == null,
      leading: SwipeAction(
        key: ValueKey('swipe_keywords_${piece.id}'),
        label: 'Keywords',
        icon: Icons.sell_outlined,
        color: scheme.primary,
        onPressed: () => _actions.editKeywords([piece]),
      ),
      trailing: _actions.isBundled(piece)
          ? SwipeAction(
              key: ValueKey('swipe_hide_${piece.id}'),
              label: 'Hide',
              icon: Icons.visibility_off_outlined,
              color: const Color(0xFFFF9500), // iOS system orange
              onPressed: () => _actions.hide([piece]),
            )
          : SwipeAction(
              key: ValueKey('swipe_delete_${piece.id}'),
              label: 'Delete',
              icon: Icons.delete_outline,
              color: scheme.error,
              onPressed: () => _actions.delete([piece]),
            ),
      child: child,
    );
  }

  Widget _selectButton() => TextButton(
        key: const ValueKey('piece_select_button'),
        style: TextButton.styleFrom(
          visualDensity: VisualDensity.compact,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          padding: const EdgeInsets.symmetric(horizontal: 8),
        ),
        onPressed: () => setState(
            () => _selection = _selection == null ? <String>{} : null),
        child: Text(_selection == null ? 'Select' : 'Done'),
      );

  static Widget _toolbarButton({
    required String key,
    required IconData icon,
    required String label,
    required VoidCallback? onPressed,
    Color? color,
  }) =>
      Expanded(
        child: TextButton(
          key: ValueKey(key),
          style: TextButton.styleFrom(foregroundColor: color),
          onPressed: onPressed,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon),
            Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
          ]),
        ),
      );

  /// Select mode's actions on the ticked pieces that are still on screen.
  Widget _selectToolbar(PieceListResult result) {
    final ids = _selection!;
    final chosen = [
      for (final r in result.rows)
        if (ids.contains(r.piece.id)) r.piece
    ];
    final none = chosen.isEmpty;
    final anyBundled = chosen.any(_actions.isBundled);
    void done() {
      if (mounted) setState(() => _selection = null);
    }

    final theme = Theme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        border: Border(top: BorderSide(color: theme.colorScheme.outlineVariant)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
          // Icon over label, as on an iOS toolbar: three side-by-side
          // icon-and-label buttons overflow an SE.
          child: Row(
            children: [
              _toolbarButton(
                key: 'select_keywords_button',
                icon: Icons.sell_outlined,
                label: 'Keywords',
                onPressed: none
                    ? null
                    : () async {
                        await _actions.editKeywords(chosen);
                        done();
                      },
              ),
              _toolbarButton(
                key: 'select_hide_button',
                icon: Icons.visibility_off_outlined,
                label: 'Hide',
                onPressed: none
                    ? null
                    : () {
                        _actions.hide(chosen);
                        done();
                      },
              ),
              // Built-in pieces can only be hidden, so a selection holding
              // one can't be deleted.
              _toolbarButton(
                key: 'select_delete_button',
                icon: Icons.delete_outline,
                label: 'Delete',
                color: theme.colorScheme.error,
                onPressed: none || anyBundled
                    ? null
                    : () async {
                        if (await _actions.delete(chosen)) done();
                      },
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _update(PieceFilter Function(PieceFilter) f) {
    appSelectionHaptic();
    final n = ref.read(pieceFilterProvider.notifier);
    n.state = f(n.state);
  }

  /// The query the Recents-to-All fallback last looked at (see [build]).
  late String _searched = ref.read(pieceSearchProvider);

  Future<void> _open(Piece piece) async {
    VerovioEngraver.openClock..reset()..start();
    // Seed the rows the detail screen would otherwise push after its first
    // frame: that push reloads the layout, and the reload blanks the body and
    // throws away the staff's first engrave. The detail screen is full width
    // even beside the sidebar, so measure the whole window.
    ref.read(measuresPerRowProvider.notifier).state = measuresPerRowForWidth(
        MediaQuery.sizeOf(context).width -
            MediaQuery.paddingOf(context).horizontal);
    ref.read(selectedPieceProvider.notifier).state = piece;
    ref.read(measureSelectionProvider.notifier).state = null;
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const PieceDetailScreen()),
    );
    // Media is added and removed inside a piece; refresh the recording marks.
    if (mounted) ref.invalidate(recordedPiecesProvider);
  }

  @override
  Widget build(BuildContext context) {
    // A search on Recents that finds nothing there carries on in All Pieces
    // with the same words, rather than showing "No pieces match" for a piece
    // that's in the library but not played lately. Only when the words
    // change, so going back to Recents by hand stays put. Listens to the
    // result, not the query: a query listener still reads the old result.
    ref.listen<AsyncValue<PieceListResult>>(pieceListProvider, (_, next) {
      final query = ref.read(pieceSearchProvider);
      if (query == _searched) return;
      _searched = query;
      final result = next.valueOrNull;
      if (result != null &&
          result.rows.isEmpty &&
          query.trim().isNotEmpty &&
          ref.read(pieceFilterProvider).tab == PieceTab.recent) {
        _update((f) => f.copyWith(tab: PieceTab.all));
      }
    });
    final async = ref.watch(pieceListProvider);
    return async.when(
      data: (result) {
        LaunchTiming.markOnce('piece list built with data');
        if (LaunchTiming.enabled) {
          WidgetsBinding.instance.addPostFrameCallback(
              (_) => LaunchTiming.markOnce('list painted'));
        }
        return _content(result);
      },
      loading: () {
        LaunchTiming.markOnce('spinner shown');
        return Center(child: CircularProgressIndicator.adaptive());
      },
      error: (e, st) => Center(child: Text('Error loading pieces: $e')),
    );
  }

  Widget _content(PieceListResult result) {
    final filter = ref.watch(pieceFilterProvider);
    final skin = SkinStyle.of(context);
    final book = result.book;
    final editing = _editing && book != null;
    if (book == null && _editing) _editing = false;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(_gutter, 8, _gutter, 0),
          child: SearchTokenField(
              showFilters: !widget.wide && skin.filtersInSearch),
        ),
        if (!widget.wide)
          Padding(
            padding: EdgeInsets.fromLTRB(_gutter, 12, _gutter, 0),
            child: SegmentedButton<PieceTab>(
              key: const ValueKey('piece_tab_switch'),
              showSelectedIcon: false,
              // Four segments are ~86pt each on an SE: tight padding, and a
              // label that shrinks to one line rather than wrapping a word.
              style: const ButtonStyle(
                  padding: WidgetStatePropertyAll(
                      EdgeInsets.symmetric(horizontal: 4))),
              segments: [
                ButtonSegment(
                    value: PieceTab.recent,
                    label: _OneLine(skin.recentsTab, key: const ValueKey('piece_tab_recent'))),
                ButtonSegment(
                    value: PieceTab.books,
                    label: _OneLine(skin.booksTab, key: const ValueKey('piece_tab_books'))),
                ButtonSegment(
                    value: PieceTab.all,
                    label: _OneLine(skin.allTab, key: const ValueKey('piece_tab_all'))),
                ButtonSegment(
                    value: PieceTab.exercises,
                    label: _OneLine(skin.exercisesTab, key: const ValueKey('piece_tab_exercises'))),
              ],
              selected: {filter.tab},
              onSelectionChanged: (s) {
                setState(() {
                  _editing = false;
                  _selection = null;
                });
                _update((f) => f.copyWith(tab: s.single));
              },
            ),
          ),
        if (book != null) _bookStrip(result, filter, book, editing),
        if (filter.tab == PieceTab.exercises && result.rows.isNotEmpty)
          Padding(
            padding: EdgeInsets.fromLTRB(_gutter, 8, _gutter, 0),
            child: Row(
              children: [
                FilledButton.tonalIcon(
                  key: const ValueKey('new_exercise_button'),
                  onPressed: () => showExerciseBuilder(context),
                  icon: const Icon(Icons.add),
                  label: const Text('New exercise'),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'Press and hold one to change it.',
                    key: const ValueKey('change_exercise_hint'),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant),
                  ),
                ),
              ],
            ),
          ),
        Expanded(
            child: editing
                ? _editList(book)
                : filter.onShelf
                    ? _shelf(result)
                    : _list(result, filter)),
        if (_selection != null && !editing && !filter.onShelf)
          _selectToolbar(result),
      ],
    );
  }

  Widget _bookStrip(
      PieceListResult result, PieceFilter filter, Collection book, bool editing) {
    final theme = Theme.of(context);
    final line = filter.tab == PieceTab.recent
        ? 'Recently played from ${book.name}'
        : _orderLine(result, filter);
    // One line even on a 375pt phone, so the two orderings are icons, each a
    // toggle that shows when it is on: A–Z (versus book order) and reverse.
    // Separate on purpose — one up/down arrow that meant "switch to A–Z"
    // read as "reverse" and confused.
    return Padding(
      padding: EdgeInsets.fromLTRB(_gutter, 6, _gutter - 8, 0),
      child: Row(
        children: [
          if (filter.tab == PieceTab.books && !editing)
            IconButton(
              key: const ValueKey('book_shelf_button'),
              icon: const Icon(Icons.chevron_left),
              tooltip: 'All books',
              onPressed: () => _update((f) => f.copyWith(clearBook: true)),
            ),
          Expanded(
            child: Text(editing ? 'Drag to change the book order' : line,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium
                    ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          ),
          if (filter.tab != PieceTab.recent && !editing)
            IconButton(
              key: const ValueKey('book_sort_button'),
              isSelected: filter.bookSort == BookSort.az,
              icon: const Icon(Icons.sort_by_alpha),
              tooltip: filter.bookSort == BookSort.az
                  ? 'Back to book order'
                  : 'Sort A–Z',
              onPressed: () => _update((f) => f.copyWith(
                  bookSort: f.bookSort == BookSort.book
                      ? BookSort.az
                      : BookSort.book)),
            ),
          if (!editing)
            IconButton(
              key: const ValueKey('book_reverse_button'),
              isSelected: filter.reversed,
              icon: const Icon(Icons.swap_vert),
              tooltip: filter.reversed ? 'Undo reverse' : 'Reverse order',
              onPressed: () =>
                  _update((f) => f.copyWith(reversed: !f.reversed)),
            ),
          TextButton(
            key: const ValueKey('book_edit_order_button'),
            onPressed: () {
              setState(() {
                _editing = !_editing;
                _pendingOrder = null;
              });
              if (_editing && filter.tab == PieceTab.recent) {
                _update((f) => f.copyWith(tab: PieceTab.books));
              }
            },
            child: Text(editing ? 'Done' : 'Edit order'),
          ),
        ],
      ),
    );
  }

  /// Books with no book picked: every book as a row (or a card, in Playful)
  /// with its size and first few titles. Narrowing by search or a filter
  /// leaves out the books with nothing left in them.
  Widget _shelf(PieceListResult result) {
    final skin = SkinStyle.of(context);
    final theme = Theme.of(context);
    final library = ref.watch(libraryProvider).valueOrNull ?? PieceLibrary.empty;
    final pieces = ref.watch(piecesProvider).valueOrNull ?? const <Piece>[];
    final filter = ref.watch(pieceFilterProvider);
    final narrowed =
        ref.watch(pieceSearchProvider).trim().isNotEmpty || filter.activeCount > 0;
    final titles = {for (final p in applyLibrary(library, pieces)) p.id: p.title};
    final books = [
      for (final c in library.collections)
        if (c.ordered && (!narrowed || (result.bookCounts[c.id] ?? 0) > 0)) c
    ];

    if (books.isEmpty) {
      return narrowed
          ? _EmptyState(
              message: 'No books match.',
              action: (
                key: 'empty_state_clear_button',
                label: 'Clear filters',
                onPressed: () {
                  ref.read(pieceSearchProvider.notifier).state = '';
                  _update((f) => f.cleared());
                },
              ),
            )
          : const _EmptyState(
              message: 'No books yet. In Filters, press and hold a keyword '
                  'and choose "Make it a book" to shelve it here.',
            );
    }

    String countOf(Collection b) {
      final n = result.bookCounts[b.id] ?? 0;
      return '$n ${n == 1 ? 'piece' : 'pieces'}';
    }

    String firstTitles(Collection b) => [
          for (final id in b.pieceIds)
            if (titles[id] case final t?) t
        ].take(3).join(', ');

    void open(Collection b) => _update((f) => f.toggleBook(b.id));

    if (skin.rowStyle == PieceRowStyle.cards) {
      return GridView.builder(
        padding: EdgeInsets.fromLTRB(_gutter, 14, _gutter, 24),
        gridDelegate: _cardGrid(context),
        itemCount: books.length,
        itemBuilder: (_, i) => _BookCard(
          key: ValueKey('shelf_book_${books[i].id}'),
          name: books[i].name,
          detail: countOf(books[i]),
          color: skin.cardColors[i % skin.cardColors.length],
          onTap: () => open(books[i]),
        ),
      );
    }

    return ListView(
      padding: EdgeInsets.fromLTRB(_gutter, 4, _gutter, 24),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 6),
          child: Text(
              '${books.length} ${books.length == 1 ? 'BOOK' : 'BOOKS'}',
              style: theme.textTheme.labelMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                  letterSpacing: 0.6)),
        ),
        Material(
          color: theme.colorScheme.surface,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(skin.groupRadius)),
          child: Column(children: [
            for (var i = 0; i < books.length; i++) ...[
              if (i > 0) const Divider(height: 1, indent: 58),
              ListTile(
                key: ValueKey('shelf_book_${books[i].id}'),
                leading: Icon(Icons.menu_book_outlined,
                    color: theme.colorScheme.primary),
                title: Text(books[i].name),
                subtitle: Text(
                  [countOf(books[i]), firstTitles(books[i])]
                      .where((s) => s.isNotEmpty)
                      .join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => open(books[i]),
              ),
            ],
          ]),
        ),
      ],
    );
  }

  /// Short enough for the ~116pt the strip's buttons leave on an SE. Book
  /// order goes unsaid (the numbers show it); only a departure from it does.
  static String _orderLine(PieceListResult result, PieceFilter filter) {
    final n = result.rows.length;
    final count = n == result.bookLength
        ? '$n ${n == 1 ? 'piece' : 'pieces'}'
        : '$n of ${result.bookLength}';
    final how = [
      if (!result.inBookOrder) 'A–Z',
      if (filter.reversed) result.inBookOrder ? 'Reversed' : 'reversed',
    ].join(', ');
    return how.isEmpty ? count : '$how · $count';
  }

  Widget _editList(Collection book) {
    final library = ref.watch(libraryProvider).valueOrNull ?? PieceLibrary.empty;
    final pieces = ref.watch(piecesProvider).valueOrNull ?? const <Piece>[];
    var members =
        applyLibrary(library, pieces, collectionId: book.id, showHidden: true);
    final pending = _pendingOrder;
    if (pending != null && pending.length == members.length) {
      final byId = {for (final p in members) p.id: p};
      if (pending.every(byId.containsKey)) {
        members = [for (final id in pending) byId[id]!];
      }
    }
    final ids = [for (final p in members) p.id];
    final theme = Theme.of(context);
    return ReorderableListView.builder(
      key: const ValueKey('book_order_list'),
      buildDefaultDragHandles: false,
      padding: EdgeInsets.fromLTRB(_gutter, 12, _gutter, 24),
      itemCount: members.length,
      itemBuilder: (context, i) => Material(
        key: ValueKey('book_order_row_${members[i].id}'),
        color: theme.colorScheme.surface,
        child: ListTile(
          leading: BookNumberBadge(number: i + 1),
          title: Text(members[i].title),
          trailing: ReorderableDragStartListener(
            index: i,
            child: const Icon(Icons.drag_handle),
          ),
        ),
      ),
      onReorderItem: (oldIndex, newIndex) {
        setState(() => _pendingOrder = reorderedIds(ids, oldIndex, newIndex));
        ref
            .read(libraryProvider.notifier)
            .reorderInCollection(book.id, ids, oldIndex, newIndex);
      },
    );
  }

  Widget _list(PieceListResult result, PieceFilter filter) {
    final skin = SkinStyle.of(context);
    final query = ref.watch(pieceSearchProvider);
    final library = ref.watch(libraryProvider).valueOrNull ?? PieceLibrary.empty;
    final pieces = ref.watch(piecesProvider).valueOrNull ?? const <Piece>[];
    final hidden = hiddenCount(library, pieces, collectionId: result.book?.id);
    final narrowed = query.trim().isNotEmpty || filter.activeCount > 0;
    final recents = filter.tab == PieceTab.recent;

    if (result.rows.isEmpty) {
      if (narrowed) {
        return _EmptyState(
          message: 'No pieces match.',
          action: (
            key: 'empty_state_clear_button',
            label: 'Clear filters',
            onPressed: () {
              ref.read(pieceSearchProvider.notifier).state = '';
              _update((f) => f.cleared());
            },
          ),
        );
      }
      if (filter.tab == PieceTab.exercises) {
        return _EmptyState(
          icon: Icons.fitness_center,
          message: 'Scales, arpeggios and rhythms, made for the '
              '${ref.watch(instrumentProfileProvider).displayName.toLowerCase()}.',
          action: (
            key: 'starter_exercises_button',
            label: 'Add a few to start',
            onPressed: () => makeStarterExercises(ref),
          ),
          secondAction: (
            key: 'empty_new_exercise_button',
            label: 'Make your own',
            onPressed: () => showExerciseBuilder(context),
          ),
        );
      }
      if (recents) {
        return _EmptyState(
          message: 'Pieces you open will show up here.',
          action: (
            key: 'empty_state_all_button',
            label: 'See all pieces',
            onPressed: () => _update((f) => f.copyWith(tab: PieceTab.all)),
          ),
        );
      }
      final message = libraryEmptyMessage(
        hasAnyPieces: pieces.isNotEmpty,
        hiddenCount: hidden,
      );
      return Column(children: [
        Expanded(child: _EmptyState(message: message)),
        if (hidden > 0) _HiddenFooter(count: hidden),
      ]);
    }

    final now = DateTime.now();
    String subtitleOf(PieceListRow r) =>
        pieceRowSubtitle(r, recents: recents, wide: widget.wide);

    final footer = [
      if (hidden > 0 && !narrowed) _HiddenFooter(count: hidden),
    ];

    if (skin.rowStyle == PieceRowStyle.cards) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: EdgeInsets.fromLTRB(_gutter + 4, 8, _gutter - 4, 0),
          child: Row(children: [
            Expanded(
              child: Text(
                  _selection == null
                      ? ''
                      : '${_selection!.length} selected'.toUpperCase(),
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                      letterSpacing: 0.6)),
            ),
            _selectButton(),
          ]),
        ),
        Expanded(child: GridView.builder(
        padding: EdgeInsets.fromLTRB(_gutter, 6, _gutter, 24),
        gridDelegate: _cardGrid(context),
        itemCount: result.rows.length + footer.length,
        itemBuilder: (_, i) {
          if (i >= result.rows.length) return footer[i - result.rows.length];
          final r = result.rows[i];
          return _withMenu(r.piece, PieceCard(
            key: ValueKey('piece_row_${r.piece.id}'),
            row: r,
            subtitle: recents
                ? [
                    lastPlayedLabel(r.activity!.openedAt, now),
                    ?r.activity?.lastSection,
                  ].join(' · ')
                : (r.meta?.composer ?? ''),
            color: skin.cardColors[i % skin.cardColors.length],
            selected: _selection?.contains(r.piece.id),
            onTap: () => _tapPiece(r.piece),
          ));
        },
      )),
      ]);
    }

    // Classic: inset groups. Recents (with no book) by day; otherwise one group.
    final groups = <(String, List<PieceListRow>)>[];
    if (recents && result.book == null) {
      for (final label in const ['Today', 'Yesterday', 'Earlier']) {
        final rows = [
          for (final r in result.rows)
            if (recentBucket(r.activity!.openedAt, now) == label) r
        ];
        if (rows.isNotEmpty) groups.add((label, rows));
      }
    } else if (result.book != null && !recents) {
      // The book strip above already says the order and the count.
      groups.add(('', result.rows));
    } else {
      final n = result.rows.length;
      final order = result.inBookOrder
          ? 'book order'
          : recents
              ? 'most recent first'
              : 'A–Z';
      final rev = filter.reversed ? ', reversed' : '';
      groups.add(('$n ${n == 1 ? 'piece' : 'pieces'} · $order$rev', result.rows));
    }

    final theme = Theme.of(context);
    final labelStyle = theme.textTheme.labelMedium?.copyWith(
        color: theme.colorScheme.onSurfaceVariant, letterSpacing: 0.6);
    return AppSwipeGroup(child: ListView(
      padding: EdgeInsets.fromLTRB(_gutter, 4, _gutter, 24),
      children: [
        for (final (gi, (label, rows)) in groups.indexed) ...[
          // The first header carries Select at its right.
          if (gi == 0)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 4, 2),
              child: Row(children: [
                Expanded(
                  child: Text(
                      (_selection != null
                              ? '${_selection!.length} selected'
                              : label)
                          .toUpperCase(),
                      style: labelStyle),
                ),
                _selectButton(),
              ]),
            )
          else if (label.isEmpty)
            const SizedBox(height: 14)
          else
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 18, 16, 6),
            child: Text(label.toUpperCase(), style: labelStyle),
          ),
          Material(
            color: theme.colorScheme.surface,
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(skin.groupRadius)),
            child: Column(children: [
              for (var i = 0; i < rows.length; i++) ...[
                if (i > 0)
                  Divider(
                      height: 1,
                      indent: rows[i].bookNumber == null ? 16 : 58),
                _withSwipe(
                  rows[i].piece,
                  _withMenu(
                    rows[i].piece,
                    PieceListTile(
                      key: ValueKey('piece_row_${rows[i].piece.id}'),
                      row: rows[i],
                      subtitle: subtitleOf(rows[i]),
                      wide: widget.wide,
                      lastPlayed: rows[i].activity == null
                          ? null
                          : lastPlayedLabel(rows[i].activity!.openedAt, now),
                      selected: _selection?.contains(rows[i].piece.id),
                      onTap: () => _tapPiece(rows[i].piece),
                    ),
                    preview: _rowPreview,
                  ),
                ),
              ],
            ]),
          ),
        ],
        ...footer,
      ],
    ));
  }
}

/// The hidden-piece affordance: a footnote saying how many pieces are hidden,
/// opening a sheet that lists them with a Show button each.
///
/// A sheet, NOT a toggle. It used to flip a session-sticky "show hidden"
/// flag, and that was a trap — left on (easily, since the only indication was
/// this footer at the bottom of a long list) hiding silently stopped applying on
/// the child's screen, which is the whole point of hiding. The list itself
/// never has a show-hidden mode.
class _HiddenFooter extends StatelessWidget {
  const _HiddenFooter({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListTile(
      key: const ValueKey('show_hidden_footer'),
      dense: true,
      leading:
          Icon(Icons.visibility_off_outlined, size: 20, color: theme.hintColor),
      title: Text(
        '$count hidden ${count == 1 ? 'piece' : 'pieces'} · Show…',
        style: theme.textTheme.bodySmall?.copyWith(color: theme.hintColor),
      ),
      onTap: () => showHiddenPiecesSheet(context),
    );
  }
}

/// Every hidden piece, each with a Show button that puts it back in the list.
Future<void> showHiddenPiecesSheet(BuildContext context) =>
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => Consumer(builder: (ctx, ref, _) {
        final theme = Theme.of(ctx);
        final lib = ref.watch(libraryProvider).valueOrNull ?? PieceLibrary.empty;
        final pieces = ref.watch(piecesProvider).valueOrNull ?? const <Piece>[];
        final hidden = [
          for (final p in applyLibrary(lib, pieces, showHidden: true))
            if (lib.hiddenIds.contains(p.id)) p
        ];
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(ctx).height * 0.7),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 0, 24, 4),
                  child: Text('Hidden from the list',
                      style: theme.textTheme.titleMedium),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
                  child: Text(
                      'Hidden pieces stay on this device. Show one to put it '
                      'back in the list.',
                      style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant)),
                ),
                Flexible(
                  child: hidden.isEmpty
                      ? const Padding(
                          padding: EdgeInsets.all(24),
                          child: Text('Nothing is hidden.'),
                        )
                      : ListView(
                          shrinkWrap: true,
                          children: [
                            for (final p in hidden)
                              ListTile(
                                key: ValueKey('hidden_row_${p.id}'),
                                contentPadding:
                                    const EdgeInsets.symmetric(horizontal: 24),
                                title: Text(p.title),
                                trailing: TextButton(
                                  key: ValueKey('hidden_show_${p.id}'),
                                  onPressed: () => ref
                                      .read(libraryProvider.notifier)
                                      .setHidden(p.id, false),
                                  child: const Text('Show'),
                                ),
                              ),
                          ],
                        ),
                ),
                const SizedBox(height: 8),
              ],
            ),
          ),
        );
      }),
    );

/// A book on the Playful shelf: a coloured card like the piece cards.
class _BookCard extends StatelessWidget {
  const _BookCard({
    super.key,
    required this.name,
    required this.detail,
    required this.color,
    required this.onTap,
  });

  final String name;
  final String detail;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ink = SkinStyle.of(context).cardInk;
    return Material(
      color: color,
      borderRadius: BorderRadius.circular(22),
      child: InkWell(
        borderRadius: BorderRadius.circular(22),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.menu_book, color: ink, size: 28),
              const Spacer(),
              Text(name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium?.copyWith(
                      color: ink, fontWeight: FontWeight.w900, height: 1.15)),
              const SizedBox(height: 4),
              Text(detail,
                  style: theme.textTheme.bodySmall?.copyWith(color: ink)),
            ],
          ),
        ),
      ),
    );
  }
}

/// A segment's label on one line, scaled down where it doesn't fit.
class _OneLine extends StatelessWidget {
  const _OneLine(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => FittedBox(
      fit: BoxFit.scaleDown, child: Text(text, maxLines: 1, softWrap: false));
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({
    required this.message,
    this.action,
    this.secondAction,
    this.icon = Icons.music_note,
  });

  final String message;
  final IconData icon;
  final ({String key, String label, VoidCallback onPressed})? action;
  final ({String key, String label, VoidCallback onPressed})? secondAction;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 48, color: theme.hintColor),
            const SizedBox(height: 12),
            Text(
              message,
              textAlign: TextAlign.center,
              style:
                  theme.textTheme.bodyMedium?.copyWith(color: theme.hintColor),
            ),
            if (action case final a?) ...[
              const SizedBox(height: 16),
              FilledButton.tonal(
                key: ValueKey(a.key),
                onPressed: a.onPressed,
                child: Text(a.label),
              ),
            ],
            if (secondAction case final a?) ...[
              const SizedBox(height: 8),
              TextButton(
                key: ValueKey(a.key),
                onPressed: a.onPressed,
                child: Text(a.label),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
