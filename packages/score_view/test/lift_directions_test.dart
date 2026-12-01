import 'package:flutter_test/flutter_test.dart';
import 'package:score_view/score_view.dart';

// VerovioEngraver.liftDirections: tempo marks and directions that Verovio put
// inside the app's flat annotation stack are moved out of it.

/// The shape Verovio emits, after flattenForRenderer: inner units scaled by
/// 0.05 onto the viewBox, inside a 500-unit page margin.
String _svg(List<(String cls, double innerY)> texts) => '''
<svg viewBox="0 0 800 400"><g transform="scale(0.050000, 0.050000)">
<g class="page-margin" transform="translate(500, 500)">
${[
      for (final (cls, y) in texts)
        '<g id="x" class="$cls"><text x="100" y="$y" font-size="0px">'
            '<tspan font-size="400px">Words</tspan></text></g>',
    ].join('\n')}
</g></g></svg>''';

double _viewBoxY(String svg, int i) {
  final ys = RegExp(r'<text x="100" y="(-?[\d.]+)"')
      .allMatches(svg)
      .map((m) => double.parse(m.group(1)!))
      .toList();
  return (ys[i] + 500) * 0.05;
}

void main() {
  // Two systems. Text is 20 viewBox units tall (cap ~14.4).
  const lines = [(top: 30.0, bottom: 120.0), (top: 200.0, bottom: 300.0)];
  const stacks = [(top: 5.0, bottom: 60.0), (top: 190.0, bottom: 220.0)];

  test('a direction inside the stack goes above it, where there is room', () {
    // Baseline at 215: inside the second system's stack (190-220).
    final out = VerovioEngraver.liftDirections(
        _svg([('dir', 215 / 0.05 - 500)]), stacks, lines);
    final y = _viewBoxY(out, 0);
    expect(y, closeTo(190 - 4, 0.1)); // the stack's top, less a fifth of a size
    expect(y - 14.4, greaterThan(lines[0].bottom)); // clear of system 1
  });

  test('with no room above, it drops below the stack instead', () {
    // The first system's tempo mark: the stack starts at the page top.
    final out = VerovioEngraver.liftDirections(
        _svg([('tempo', 62 / 0.05 - 500)]), stacks, lines);
    final y = _viewBoxY(out, 0);
    expect(y - 14.4, greaterThanOrEqualTo(stacks[0].bottom));
  });

  test('texts Verovio stacked apart move together, and stay apart', () {
    // `pizz.` at 205 over `D.C. al Fine` at 215, both in the second stack.
    final out = VerovioEngraver.liftDirections(
        _svg([('dir', 205 / 0.05 - 500), ('dir dacapo', 215 / 0.05 - 500)]),
        stacks,
        lines);
    final pizz = _viewBoxY(out, 0), dc = _viewBoxY(out, 1);
    expect(dc - pizz, closeTo(10, 0.1));
    expect(dc, closeTo(190 - 4, 0.1));
  });

  test('text clear of the stack is left alone', () {
    final svg = _svg([
      ('dir', 100 / 0.05 - 500), // below the first stack, by the staff
      ('dir dacapo', 185 / 0.05 - 500), // above the second stack
    ]);
    expect(VerovioEngraver.liftDirections(svg, stacks, lines), svg);
  });

  test('no stacks, no change', () {
    final svg = _svg([('dir', 215 / 0.05 - 500)]);
    expect(VerovioEngraver.liftDirections(svg, const [null, null], lines),
        svg);
  });
}
