import 'package:flutter/material.dart';

/// The piece screen's settings, as sections (plan.md §11). On a phone each
/// section is a row of the ⋮ menu; on a tablet, an icon-only app-bar button.
/// Either way it opens a panel of its items up front, with Advanced folded
/// below them.
///
/// This file is the whole arrangement. Moving an item between up front and
/// Advanced, or to another section, is moving its id here; what each id draws
/// and when it shows is in `menu_items.dart` ([pieceMenuItems]).
/// `test/piece_menu_layout_test.dart` fails on an id that is missing, listed
/// twice, or has no widget.

/// How a section is drawn in the bar and the menu.
enum MenuSectionIcon {
  /// The playing player's avatar (a plain person with one unnamed player).
  player,

  /// The open-string stringling, as Playful draws it on the staff.
  stringling,

  /// [MenuSection.icon].
  material,
}

class MenuSection {
  const MenuSection({
    required this.id,
    required this.name,
    required this.front,
    this.advanced = const [],
    this.iconKind = MenuSectionIcon.material,
    this.icon,
  });

  final String id;

  /// The row's label on a phone; the tooltip on a tablet.
  final String name;

  /// Up front, in order.
  final List<String> front;

  /// Folded under Advanced, in order.
  final List<String> advanced;

  final MenuSectionIcon iconKind;
  final IconData? icon;
}

/// When an item is up front whatever list it sits in here; otherwise it is
/// under Advanced. An item listed in Advanced joins the end of the up-front
/// list when its rule holds.
enum UpFrontWhen {
  /// [InstrumentFeatures.chords]: the mandolin, the fiddle, a future ukulele.
  chordInstrument,

  /// The open piece is an exercise.
  exercise,
}

const pieceMenuLayout = <MenuSection>[
  MenuSection(
    id: 'player',
    name: 'Player',
    iconKind: MenuSectionIcon.player,
    front: ['player_switch', 'player_instrument'],
    advanced: [
      'player_name',
      'player_colour',
      'transcription',
      'copy_all',
      'player_manage',
    ],
  ),
  MenuSection(
    id: 'layout',
    name: 'Layout',
    icon: Icons.zoom_in,
    front: [
      'original_page',
      'view_mode',
      'size_mode',
      'size_custom',
      'lyric_verse',
    ],
    advanced: ['chords', 'layout_sections', 'staff_spacing', 'chops'],
  ),
  MenuSection(
    id: 'fingerings',
    name: 'Fingerings',
    iconKind: MenuSectionIcon.stringling,
    front: [
      'fing_detail',
      'string_colour',
      'note_names',
      'prefer_string',
      'fret_style',
    ],
    advanced: ['fing_policy', 'colour_by_string'],
  ),
  MenuSection(
    id: 'play',
    name: 'Play & practice',
    icon: Icons.play_circle,
    front: ['practice_mode', 'count_in'],
    advanced: [
      'tempo_presets',
      'perf_tempo',
      'lead_in',
      'highlight_lead',
      'practice_fade',
      'practice_refade',
      'highlight_every',
    ],
  ),
  MenuSection(
    id: 'edit',
    name: 'Edit',
    icon: Icons.edit,
    front: ['exercise', 'transpose', 'lyrics_edit', 'rename'],
    advanced: [
      'suggest_chords',
      'sections',
      'keywords',
      'export_abc',
      'hide',
      'delete',
    ],
  ),
  MenuSection(
    id: 'share',
    name: 'Share',
    icon: Icons.ios_share,
    front: ['share_piece', 'print'],
    advanced: ['ask_chat'],
  ),
];

/// The per-item rules that bring an item up front ([UpFrontWhen]).
const pieceMenuUpFrontWhen = <String, UpFrontWhen>{
  'chords': UpFrontWhen.chordInstrument,
  'suggest_chords': UpFrontWhen.chordInstrument,
  'exercise': UpFrontWhen.exercise,
};

/// [section]'s ids split as they show: [upFront] says whether a rule from
/// [pieceMenuUpFrontWhen] holds now. Visibility is the caller's.
({List<String> front, List<String> advanced}) arrangeSection(
    MenuSection section, bool Function(UpFrontWhen rule) upFront) {
  bool promoted(String id) {
    final rule = pieceMenuUpFrontWhen[id];
    return rule != null && upFront(rule);
  }

  bool demoted(String id) {
    final rule = pieceMenuUpFrontWhen[id];
    return rule != null && !upFront(rule);
  }
  return (
    front: [
      for (final id in section.front)
        if (!demoted(id)) id,
      for (final id in section.advanced)
        if (promoted(id)) id,
    ],
    advanced: [
      for (final id in section.front)
        if (demoted(id)) id,
      for (final id in section.advanced)
        if (!promoted(id)) id,
    ],
  );
}
