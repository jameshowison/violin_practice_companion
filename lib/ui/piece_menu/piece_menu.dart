import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../services/players.dart';
import '../../widgets/player_badge.dart';
import '../stringlings/stringling_peek_icon.dart';
import 'menu_items.dart';
import 'menu_layout.dart';

/// The piece screen's settings (plan.md §11), in the two shapes the app bar
/// takes: [PieceMenuButton], one ⋮ on a phone, whose rows are the sections;
/// and [PieceSectionBar], an icon-only button per section on a tablet. Both
/// open the same [_SectionPanel]: the section's items up front, Advanced
/// folded below. What goes where is `menu_layout.dart`; what each item draws
/// and when, `menu_items.dart`.
///
/// The panel is non-modal: no barrier, and taps inside it don't close it, so
/// the score re-engraves underneath as each choice is made and can be seen
/// before the next. A tap anywhere outside closes it (and still reaches what
/// was tapped), as do the button again and Back. Taps on a popup or dialog
/// opened from inside it (a tempo's percent, the BPM entry) don't.

/// Gap kept between a panel and the screen's edge.
const double _edgeMargin = 8;

/// The phone's first level, the section rows.
const double _rowsWidth = 250;

/// A section's panel: fits inside an SE's 375pt with [_edgeMargin] either
/// side.
const double _panelWidth = 340;

/// The sections that have something to show now, as [m] sees the piece.
List<MenuSection> _visibleSections(WidgetRef ref, PieceMenuContext m) => [
      for (final s in pieceMenuLayout)
        if ([...s.front, ...s.advanced]
            .any((id) => pieceMenuItems[id]!.visible(ref, m)))
          s,
    ];

/// One ⋮ in a phone's title bar, so the title keeps the width. Its rows are
/// the sections; a row turns the menu into that section's panel, with a back
/// arrow to the rows.
class PieceMenuButton extends ConsumerStatefulWidget {
  const PieceMenuButton({super.key, required this.host, required this.hostRef});

  /// The piece screen's own context and ref, for what an item opens.
  final BuildContext host;
  final WidgetRef hostRef;

  @override
  ConsumerState<PieceMenuButton> createState() => _PieceMenuButtonState();
}

class _PieceMenuButtonState extends ConsumerState<PieceMenuButton> {
  String? _section;

  @override
  Widget build(BuildContext context) {
    return _PanelAnchor(
      width: _section == null ? _rowsWidth : _panelWidth,
      onOpen: () => setState(() => _section = null),
      button: (context, anchor) => IconButton(
        key: const ValueKey('piece_bar_menu'),
        tooltip: 'Player, layout and settings',
        isSelected: anchor.isOpen,
        icon: const Icon(Icons.more_vert),
        onPressed: anchor.toggle,
      ),
      panel: (context, anchor) => Consumer(builder: (context, ref, _) {
        final m = PieceMenuContext.watch(ref,
            host: widget.host, hostRef: widget.hostRef, close: anchor.close);
        final sections = _visibleSections(ref, m);
        final open = sections.where((s) => s.id == _section).firstOrNull;
        if (open != null) {
          return _SectionPanel(
            key: ValueKey('piece_menu_panel_${open.id}'),
            section: open,
            m: m,
            onBack: () => setState(() => _section = null),
          );
        }
        return SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final s in sections)
                ListTile(
                  key: ValueKey(_rowKey(s.id)),
                  dense: true,
                  leading: SizedBox.square(
                      dimension: 28, child: Center(child: _SectionIcon(s))),
                  title: Text(s.name),
                  subtitle: s.iconKind == MenuSectionIcon.player
                      ? switch (ref.watch(currentPlayerProvider)) {
                          final p? => Text(p.name),
                          null => null,
                        }
                      : null,
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => setState(() => _section = s.id),
                ),
            ],
          ),
        );
      }),
    );
  }

  /// The rows that were the old ⋮ menu's keep their keys.
  static String _rowKey(String id) => switch (id) {
        'player' => 'bar_menu_player',
        'layout' => 'bar_menu_size',
        _ => 'piece_menu_$id',
      };
}

/// A tablet's title bar: an icon-only button per section, its name as the
/// tooltip, each opening its section's panel below it.
class PieceSectionBar extends ConsumerWidget {
  const PieceSectionBar({super.key, required this.host, required this.hostRef});

  final BuildContext host;
  final WidgetRef hostRef;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Built with a no-op close: only visibility is read here.
    final m = PieceMenuContext.watch(ref,
        host: host, hostRef: hostRef, close: () {});
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final s in _visibleSections(ref, m))
          _PanelAnchor(
            width: _panelWidth,
            button: (context, anchor) => IconButton(
              key: ValueKey(_buttonKey(s.id)),
              tooltip: s.name,
              isSelected: anchor.isOpen,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 40, minHeight: 44),
              icon: _SectionIcon(s),
              onPressed: anchor.toggle,
            ),
            panel: (context, anchor) => Consumer(
              builder: (context, ref, _) => _SectionPanel(
                key: ValueKey('piece_menu_panel_${s.id}'),
                section: s,
                m: PieceMenuContext.watch(ref,
                    host: host, hostRef: hostRef, close: anchor.close),
              ),
            ),
          ),
      ],
    );
  }

  /// The buttons that were the tablet's own keep their keys.
  static String _buttonKey(String id) => switch (id) {
        'player' => 'player_badge',
        'layout' => 'staff_view_menu_button',
        _ => 'piece_section_$id',
      };
}

class _SectionIcon extends ConsumerWidget {
  const _SectionIcon(this.section);

  final MenuSection section;

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      switch (section.iconKind) {
        MenuSectionIcon.player => switch (ref.watch(currentPlayerProvider)) {
            final p? => PlayerAvatar(p, size: 26),
            null => const Icon(Icons.person_outline),
          },
        MenuSectionIcon.stringling => const StringlingPeekIcon(size: 26),
        MenuSectionIcon.material => Icon(section.icon),
      };
}

/// A section's items up front, then Advanced, folded until asked for.
class _SectionPanel extends ConsumerStatefulWidget {
  const _SectionPanel(
      {super.key, required this.section, required this.m, this.onBack});

  final MenuSection section;
  final PieceMenuContext m;

  /// Back to the section rows (the phone's menu); null on a tablet.
  final VoidCallback? onBack;

  @override
  ConsumerState<_SectionPanel> createState() => _SectionPanelState();
}

class _SectionPanelState extends ConsumerState<_SectionPanel> {
  bool _advanced = false;
  final _advancedKey = GlobalKey();

  /// Unfolds Advanced and scrolls it up into view: on an SE it opens below
  /// the panel's fold, where nothing would show it had opened.
  void _toggleAdvanced() {
    setState(() => _advanced = !_advanced);
    if (!_advanced) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = _advancedKey.currentContext;
      if (target == null || !target.mounted) return;
      Scrollable.ensureVisible(target,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut);
    });
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.m;
    final arranged = arrangeSection(widget.section, m.upFront);
    List<String> shown(List<String> ids) => [
          for (final id in ids)
            if (pieceMenuItems[id]!.visible(ref, m)) id,
        ];
    final front = shown(arranged.front);
    final advanced = shown(arranged.advanced);
    final theme = Theme.of(context);
    Widget item(String id) => Padding(
          key: ValueKey('piece_menu_item_$id'),
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: pieceMenuItems[id]!.build(context, ref, m),
        );

    // The drawer's compact look: a settings panel, not a control hit while
    // playing, so the sliders give up the touch slop.
    return Theme(
      data: theme.copyWith(
        visualDensity: VisualDensity.compact,
        sliderTheme: SliderTheme.of(context).copyWith(
          trackHeight: 2,
          thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
          overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
        ),
      ),
      // The heading stays put (Back within reach); the items scroll.
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
            child: Row(children: [
              if (widget.onBack != null)
                IconButton(
                  key: const ValueKey('piece_menu_back'),
                  tooltip: 'Back',
                  icon: const Icon(Icons.arrow_back),
                  onPressed: widget.onBack,
                )
              else
                const SizedBox(height: 40),
              Expanded(
                child: Text(widget.section.name,
                    style: theme.textTheme.titleSmall),
              ),
            ]),
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final id in front) item(id),
                  if (advanced.isNotEmpty) ...[
                    const Divider(height: 12),
                    InkWell(
                      key: const ValueKey('piece_menu_advanced'),
                      borderRadius: BorderRadius.circular(8),
                      onTap: _toggleAdvanced,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Row(children: [
                          Expanded(
                            child: Text('Advanced',
                                style: theme.textTheme.labelLarge?.copyWith(
                                    color: theme.colorScheme.primary)),
                          ),
                          Icon(_advanced ? Icons.expand_less : Icons.expand_more,
                              color: theme.colorScheme.primary),
                        ]),
                      ),
                    ),
                    if (_advanced)
                      Column(
                        key: _advancedKey,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [for (final id in advanced) item(id)],
                      ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// What [_PanelAnchor]'s builders get: the panel's state and its controls.
abstract interface class _Anchor {
  bool get isOpen;
  void toggle();
  void close();
}

/// A button with a panel that opens below it, over the screen, without a
/// barrier: see the file's comment for how it closes.
///
/// Not a `MenuAnchor`: that closes on any tap outside its own regions,
/// including taps on a popup or dialog opened from inside it.
class _PanelAnchor extends StatefulWidget {
  const _PanelAnchor({
    required this.width,
    required this.button,
    required this.panel,
    this.onOpen,
  });

  final double width;
  final Widget Function(BuildContext context, _Anchor anchor) button;
  final Widget Function(BuildContext context, _Anchor anchor) panel;
  final VoidCallback? onOpen;

  @override
  State<_PanelAnchor> createState() => _PanelAnchorState();
}

class _PanelAnchorState extends State<_PanelAnchor> implements _Anchor {
  final _portal = OverlayPortalController();
  Rect _button = Rect.zero;
  Size? _screen;
  ModalRoute<Object?>? _route;

  @override
  bool get isOpen => _portal.isShowing;

  @override
  void toggle() => isOpen ? close() : _open();

  void _open() {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    widget.onOpen?.call();
    setState(() {
      _button = box.localToGlobal(Offset.zero) & box.size;
      _screen = MediaQuery.sizeOf(context);
      _portal.show();
    });
  }

  @override
  void close() {
    if (!mounted || !isOpen) return;
    setState(_portal.hide);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
    // A rotation moves the button out from under its panel.
    if (isOpen && MediaQuery.sizeOf(context) != _screen) {
      WidgetsBinding.instance.addPostFrameCallback((_) => close());
    }
  }

  void _tappedOutside(PointerDownEvent _) {
    // A popup or dialog opened from the panel sits over the piece's route;
    // a tap on it is not a tap on the screen.
    if (_route?.isCurrent ?? true) close();
  }

  Widget _overlay(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final padding = MediaQuery.paddingOf(context);
    final width = math.min(widget.width, size.width - 2 * _edgeMargin);
    // Right-aligned under its button, kept off the screen's edges.
    final left = (_button.right - width).clamp(
        _edgeMargin, math.max(_edgeMargin, size.width - width - _edgeMargin)).toDouble();
    final top = _button.bottom + 4;
    final maxHeight =
        math.max(120.0, size.height - top - padding.bottom - _edgeMargin);
    return Positioned(
      left: left,
      top: top,
      width: width,
      child: TapRegion(
        groupId: this,
        onTapOutside: _tappedOutside,
        child: Material(
          elevation: 8,
          borderRadius: BorderRadius.circular(12),
          clipBehavior: Clip.antiAlias,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxHeight),
            child: widget.panel(context, this),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      // Back closes the panel first.
      canPop: !isOpen,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) close();
      },
      child: TapRegion(
        groupId: this,
        child: OverlayPortal(
          controller: _portal,
          overlayChildBuilder: _overlay,
          child: widget.button(context, this),
        ),
      ),
    );
  }
}
