import 'package:flutter_test/flutter_test.dart';
import 'package:violin_practice_companion/widgets/staff_view_verovio.dart';

/// The Handwritten look's open-string stringlings, fitted to the room their
/// neighbours leave (bar 10 of Song of the Wind: 0, 2, 0 on notes ~17 px
/// apart, where a full stringling ate the 2).
void main() {
  Map<int, double> fit(List<double> xs, List<bool> open,
          {double fullRx = 13.5, double halfDigit = 3, double gap = 1.5}) =>
      fitStringlingScales(
        xs: xs,
        halfDigits: [for (final _ in xs) halfDigit],
        open: open,
        fullRx: fullRx,
        gap: gap,
        minScale: 0.6,
      );

  test('with room to spare a stringling is full size', () {
    expect(fit([0, 60, 120], [false, true, false]), {1: 1.0});
  });

  test('beside a digit it shrinks to stop short of it, leaving the digit', () {
    // 0 at 0, the 2 at 17.5, 0 at 35: each may reach 17.5 − 3 − 3 = 11.5.
    final k = fit([0, 17.5, 35], [true, false, true]);
    expect(k.keys, [0, 2]);
    expect(k[0]! * 13.5, closeTo(11.5, 1e-9));
    expect(k[2]! * 13.5, closeTo(11.5, 1e-9));
  });

  test('two stringlings side by side split the room between them', () {
    final k = fit([0, 24], [true, true]);
    expect(k[0]! * 13.5, closeTo((24 - 1.5) / 2, 1e-9));
    expect(k[1], k[0]);
  });

  test('too little room and it gives way to its digit', () {
    expect(fit([0, 10], [true, false]), isEmpty);
  });

  test('one giving way leaves its neighbour the room a digit does not take',
      () {
    // Squeezed between a digit 9 px left and a stringling 20 px right, the
    // first gives way; the second then fits against a narrow digit.
    final k = fit([0, 9, 29], [false, true, true]);
    expect(k.containsKey(1), isFalse);
    expect(k[2]! * 13.5, closeTo(13.5, 1e-9));
  });
}
