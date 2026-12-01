import 'package:flutter_test/flutter_test.dart';
import 'package:score_view/score_view.dart';

// VerovioEngraver.liftDirections: tempo marks and directions that Verovio put
// inside the app's flat annotation stack are moved out of it.

/// The shape Verovio emits, after flattenForRenderer: inner units scaled by
/// 0.05 onto the viewBox, inside a 500-unit page margin.
String _svg(List<(String cls, double innerY)> texts,
        {List<double> fermatas = const [],
        double x2 = 100,
        String sign = 'fermata',
        String glyph = 'E4C0'}) =>
    '''
<svg viewBox="0 0 800 400"><g transform="scale(0.050000, 0.050000)">
<g class="page-margin" transform="translate(500, 500)">
${[
      for (final (i, (cls, y)) in texts.indexed)
        '<g id="x" class="$cls"><text x="${i == 0 ? 100 : x2}" y="$y" font-size="0px">'
            '<tspan font-size="400px">Words</tspan></text></g>',
      for (final y in fermatas)
        '<g id="f" class="$sign"><use xlink:href="#$glyph-abc" '
            'transform="translate(3000, $y) scale(0.72, 0.72)" /></g>',
    ].join('\n')}
</g></g></svg>''';

/// The fermatas' translate y, in viewBox units, and whether each is turned.
List<(double, bool)> _fermatas(String svg) => [
      for (final m in RegExp(r'translate\(3000, (-?[\d.]+)\) scale\(0.72, (-?)0.72\)')
          .allMatches(svg))
        ((double.parse(m.group(1)!) + 500) * 0.05, m.group(2) == '-'),
    ];

double _viewBoxY(String svg, int i) {
  final ys = RegExp(r'<text x="[\d.]+" y="(-?[\d.]+)"')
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
    // `pizz.` at 195 over `D.C. al Fine` at 215, both in the second stack.
    final out = VerovioEngraver.liftDirections(
        _svg([('dir', 195 / 0.05 - 500), ('dir dacapo', 215 / 0.05 - 500)]),
        stacks,
        lines);
    final pizz = _viewBoxY(out, 0), dc = _viewBoxY(out, 1);
    expect(dc - pizz, closeTo(20, 0.1));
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

  // A fermata is 1.4 spaces tall; a space here is 250 × 0.72 × 0.05 = 9.
  test('a fermata inside the stack goes above it', () {
    final out = VerovioEngraver.liftDirections(
        _svg(const [], fermatas: [215 / 0.05 - 500]), stacks, lines);
    final [(y, turned)] = _fermatas(out);
    expect(turned, isFalse);
    expect(y, closeTo(190 - 0.3 * 9, 0.1));
  });

  test('with no room above, a fermata turns under the notes', () {
    final out = VerovioEngraver.liftDirections(
        _svg(const [], fermatas: [50 / 0.05 - 500]), stacks, lines);
    final [(y, turned)] = _fermatas(out);
    expect(turned, isTrue);
    expect(y, closeTo(lines[0].bottom + 0.3 * 9, 0.1));
  });

  test('a technique word beside a jump on its baseline goes under the notes',
      () {
    // At phone width: `pizz.` and `D.C. al Fine` on one baseline, overlapping,
    // clear of the stack (no fingerings under them).
    final out = VerovioEngraver.liftDirections(
        _svg([('dir', 185 / 0.05 - 500), ('dir dacapo', 185 / 0.05 - 500)],
            x2: 600),
        stacks,
        lines);
    expect(_viewBoxY(out, 1), closeTo(185, 0.1)); // the jump stays
    expect(_viewBoxY(out, 0) - 14.4, greaterThan(lines[1].bottom));
  });

  test('words side by side, clear of each other, stay', () {
    final svg = _svg(
        [('dir', 185 / 0.05 - 500), ('dir dacapo', 185 / 0.05 - 500)],
        x2: 3000);
    expect(VerovioEngraver.liftDirections(svg, stacks, lines), svg);
  });

  test('two jumps that overlap are both left where the score has them', () {
    final svg = _svg(
        [('dir fine', 185 / 0.05 - 500), ('dir dacapo', 185 / 0.05 - 500)],
        x2: 600);
    expect(VerovioEngraver.liftDirections(svg, stacks, lines), svg);
  });

  test('a trill with no room above goes under the notes upright', () {
    final out = VerovioEngraver.liftDirections(
        _svg(const [], fermatas: [50 / 0.05 - 500], sign: 'trill', glyph: 'E566'),
        stacks,
        lines);
    final [(y, turned)] = _fermatas(out);
    expect(turned, isFalse);
    expect(y, closeTo(lines[0].bottom + 0.3 * 9 + 1.4 * 9, 0.1));
  });

  test("a bar's fermatas share the highest one's height", () {
    // A held note's fermata and the rest's, lower, both clear of the stack.
    final svg = '''
<svg viewBox="0 0 800 400"><g transform="scale(0.050000, 0.050000)">
<g class="page-margin" transform="translate(500, 500)">
<g class="measure"><g class="fermata"><use xlink:href="#E4C0-abc" transform="translate(3000, 3300) scale(0.72, 0.72)" /></g>
<g class="fermata"><use xlink:href="#E4C0-abc" transform="translate(3000, 3500) scale(0.72, 0.72)" /></g></g>
<g class="measure"><g class="fermata"><use xlink:href="#E4C0-abc" transform="translate(3000, 3400) scale(0.72, 0.72)" /></g></g>
</g></g></svg>''';
    final ys = [for (final (y, _) in _fermatas(
        VerovioEngraver.liftDirections(svg, const [null, null], lines))) y];
    expect(ys, [closeTo(190, 0.1), closeTo(190, 0.1), closeTo(195, 0.1)]);
  });
}
