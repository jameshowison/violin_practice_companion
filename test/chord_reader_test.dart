import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:violin_practice_companion/services/chord_reader.dart';

/// A white page with a five-line staff at rows 100–140, barlines at the
/// given xs, and a stem at x 300 that runs from above the staff into it.
img.Image _page(List<int> barlines, {int lean = 0}) {
  final page = img.Image(width: 800, height: 300)..clear(img.ColorRgb8(255, 255, 255));
  final black = img.ColorRgb8(0, 0, 0);
  for (var k = 0; k < 5; k++) {
    img.drawLine(page, x1: 40, y1: 100 + 10 * k, x2: 760, y2: 100 + 10 * k, color: black);
  }
  for (final x in barlines) {
    img.drawLine(page, x1: x, y1: 100, x2: x + lean, y2: 140, color: black, thickness: 2);
  }
  img.drawLine(page, x1: 300, y1: 60, x2: 300, y2: 125, color: black);
  return img.grayscale(page);
}

const _box = ui.Rect.fromLTRB(40 / 800, 100 / 300, 760 / 800, 140 / 300);

void main() {
  List<int> px(List<double> xs) => [for (final x in xs) (x * 800).round()];

  test('barlines are the columns dark across the staff; a short stem is not', () {
    expect(px(ChordReader.barlineCandidates(_page([40, 250, 500, 759]), _box)),
        [for (final x in [40, 250, 500, 759]) closeTo(x, 2)]);
  });

  test("a repeat's thick and thin lines are one; a slight lean is kept", () {
    expect(ChordReader.barlineCandidates(_page([400, 404, 408]), _box), hasLength(1));
    expect(px(ChordReader.barlineCandidates(_page([400], lean: 1), _box)),
        [closeTo(400, 2)]);
  });

  test('chord words above the staff only, placed by their characters', () {
    final line = ChordReader.lineFor(_box, 800, 300, const [], [
      (text: 'Am      G', box: const ui.Rect.fromLTRB(0.1, 0.25, 0.5, 0.3), confidence: 1.0),
      (text: 'Allegro', box: const ui.Rect.fromLTRB(0.1, 0.2, 0.3, 0.24), confidence: 1.0),
      (text: 'D', box: const ui.Rect.fromLTRB(0.6, 0.25, 0.62, 0.3), confidence: 0.4),
      (text: 'E', box: const ui.Rect.fromLTRB(0.6, 0.4, 0.62, 0.45), confidence: 1.0),
    ]);
    expect([for (final w in line.words) w.text], ['Am', 'G']);
    expect(line.words[0].left, closeTo(0.1, 1e-9));
    expect(line.words[1].left, closeTo(0.1 + 0.4 * 8 / 9, 1e-9));
    expect(line.staffHeight, closeTo((40 / 300) * 300 / 800, 1e-9));
  });
}
