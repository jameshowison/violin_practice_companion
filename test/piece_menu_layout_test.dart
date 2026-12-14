// The piece menu's table (lib/ui/piece_menu/menu_layout.dart) against its
// registry (menu_items.dart): moving an item is moving one id, so a typo, a
// copy left behind or an id nobody drew must fail here, not on a device.
import 'package:flutter_test/flutter_test.dart';
import 'package:violin_practice_companion/ui/piece_menu/menu_items.dart';
import 'package:violin_practice_companion/ui/piece_menu/menu_layout.dart';

void main() {
  final listed = [
    for (final s in pieceMenuLayout) ...[...s.front, ...s.advanced],
  ];

  test('every id in the layout has a widget', () {
    final missing = [
      for (final id in listed)
        if (!pieceMenuItems.containsKey(id)) id,
    ];
    expect(missing, isEmpty, reason: 'listed in menu_layout.dart, no widget');
  });

  test('no id is listed twice', () {
    final seen = <String>{};
    final twice = [
      for (final id in listed)
        if (!seen.add(id)) id,
    ];
    expect(twice, isEmpty);
  });

  test('every widget has a place in the layout', () {
    final unplaced = pieceMenuItems.keys.toSet().difference(listed.toSet());
    expect(unplaced, isEmpty, reason: 'in menu_items.dart, in no section');
  });

  test('the up-front rules name listed items', () {
    expect(listed.toSet().containsAll(pieceMenuUpFrontWhen.keys), isTrue);
  });

  test('section ids are unique, and six of them', () {
    final ids = [for (final s in pieceMenuLayout) s.id];
    expect(ids.toSet().length, ids.length);
    expect(ids, ['player', 'layout', 'fingerings', 'play', 'edit', 'share']);
  });

  group('arrangeSection', () {
    final layout = pieceMenuLayout.firstWhere((s) => s.id == 'layout');
    final edit = pieceMenuLayout.firstWhere((s) => s.id == 'edit');

    test('chord symbols are up front only for a chord instrument', () {
      final violin = arrangeSection(layout, (_) => false);
      expect(violin.front, isNot(contains('chords')));
      expect(violin.advanced, contains('chords'));
      final mandolin =
          arrangeSection(layout, (r) => r == UpFrontWhen.chordInstrument);
      expect(mandolin.front.last, 'chords');
      expect(mandolin.advanced, isNot(contains('chords')));
    });

    test('Change exercise… leads for an exercise', () {
      final exercise = arrangeSection(edit, (r) => r == UpFrontWhen.exercise);
      expect(exercise.front.first, 'exercise');
      final tune = arrangeSection(edit, (_) => false);
      expect(tune.front, isNot(contains('exercise')));
    });

    test('nothing is lost or doubled by the rules', () {
      for (final s in pieceMenuLayout) {
        for (final on in [true, false]) {
          final a = arrangeSection(s, (_) => on);
          expect([...a.front, ...a.advanced]..sort(),
              [...s.front, ...s.advanced]..sort());
        }
      }
    });
  });
}
