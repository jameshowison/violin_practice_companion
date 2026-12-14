import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/display_mode.dart';
import '../services/providers.dart';
import 'package:score_view/score_view.dart';

/// Whether [mode] is one the size and layout choosers speak for: the engraved
/// staff views. Jianpu and the fingering views lay out by their own rows.
bool staffViewMenuAppliesTo(DisplayMode mode) =>
    mode == DisplayMode.staff ||
    mode == DisplayMode.staffFingering ||
    mode == DisplayMode.tab;

/// The piece menu's Layout ▸ "Fit / Like original scan / Custom"
/// ([StaffViewMode]): Fit whole piece; for a scan, Like original scan; and
/// Custom, last so it sits right above its size ([StaffSizeChooser]); its
/// layout ([StaffLayoutChooser]) is under Advanced.
///
/// The menu is non-modal, so the score re-engraves underneath as each choice
/// is made and the reader can see the result before deciding.
class StaffViewModeChooser extends ConsumerWidget {
  const StaffViewModeChooser({super.key, required this.mode});

  final DisplayMode mode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final viewMode = ref.watch(effectiveStaffViewModeProvider);
    void choose(StaffViewMode m) =>
        ref.read(staffViewModeProvider.notifier).state = m;
    // Tab has no printed-page layout.
    final originalOffered =
        mode != DisplayMode.tab && ref.watch(printedLayoutAvailableProvider);
    return RadioGroup<StaffViewMode>(
      groupValue: viewMode,
      onChanged: (m) {
        if (m != null) choose(m);
      },
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _ModeGroup(
            mode: StaffViewMode.fit,
            chosen: viewMode,
            onChoose: choose,
            caption: ref.watch(fitTooLongProvider) &&
                    viewMode == StaffViewMode.fit
                ? 'Too long for one screen: smallest readable size, '
                    'and it scrolls.'
                : 'The biggest notes that keep it all on one screen.',
          ),
          if (originalOffered)
            _ModeGroup(
              mode: StaffViewMode.original,
              chosen: viewMode,
              onChoose: choose,
              caption: "The scanned page's own lines; the widest sets "
                  'the size.',
            ),
          _ModeGroup(
            mode: StaffViewMode.custom,
            chosen: viewMode,
            onChoose: choose,
            caption: 'The size you pick below.',
          ),
        ],
      ),
    );
  }
}

/// Custom's size: Small, Medium or Large. Picking one picks Custom.
class StaffSizeChooser extends ConsumerWidget {
  const StaffSizeChooser({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final size = ref.watch(customStaffSizeProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text('Size'),
        const SizedBox(height: 6),
        SegmentedButton<StaffSize>(
          key: const ValueKey('staff_size_fixed'),
          showSelectedIcon: false,
          segments: [
            for (final s in const [
              StaffSize.small,
              StaffSize.medium,
              StaffSize.large,
            ])
              ButtonSegment(value: s, label: Text(s.label)),
          ],
          selected: {size == StaffSize.fit ? StaffSize.medium : size},
          // A size is a Custom setting: picking one picks Custom.
          onSelectionChanged: (v) {
            ref.read(customStaffSizeProvider.notifier).state = v.first;
            ref.read(staffViewModeProvider.notifier).state =
                StaffViewMode.custom;
          },
        ),
      ],
    );
  }
}

/// Custom's layout: Flowing, or each section starting a line. Picking one
/// picks Custom. Only for a piece with sections, and never in Tab, whose xml
/// is not broken by section.
class StaffLayoutChooser extends ConsumerWidget {
  const StaffLayoutChooser({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text('Layout'),
        const SizedBox(height: 6),
        SegmentedButton<bool>(
          key: const ValueKey('staff_layout'),
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(value: false, label: Text('Flowing')),
            ButtonSegment(value: true, label: Text('Sections')),
          ],
          selected: {ref.watch(sectionLayoutProvider)},
          onSelectionChanged: (v) {
            ref.read(sectionLayoutProvider.notifier).state = v.first;
            ref.read(staffViewModeProvider.notifier).state =
                StaffViewMode.custom;
          },
        ),
      ],
    );
  }
}

/// One of the three modes: a radio heading, and under it a caption. The modes
/// not chosen stay in view, dimmed, so the reader can see what they would go
/// back to; a tap anywhere on one chooses it.
class _ModeGroup extends StatelessWidget {
  const _ModeGroup({
    required this.mode,
    required this.chosen,
    required this.onChoose,
    this.caption,
  });

  final StaffViewMode mode;
  final StaffViewMode chosen;
  final ValueChanged<StaffViewMode> onChoose;
  final String? caption;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final on = mode == chosen;
    final caption = this.caption;
    return Material(
      key: ValueKey('staff_mode_${mode.name}'),
      color: on
          ? theme.colorScheme.primaryContainer.withValues(alpha: 0.35)
          : Colors.transparent,
      borderRadius: BorderRadius.circular(10),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: on ? null : () => onChoose(mode),
        child: AnimatedOpacity(
          opacity: on ? 1 : 0.55,
          duration: const Duration(milliseconds: 150),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(4, 2, 10, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Radio<StaffViewMode>(value: mode),
                    Expanded(
                      child: Text(
                        mode.label,
                        style: theme.textTheme.titleSmall,
                      ),
                    ),
                  ],
                ),
                if (caption != null)
                  Padding(
                    padding: const EdgeInsets.only(left: 12),
                    child: Text(caption, style: theme.textTheme.bodySmall),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
