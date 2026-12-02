import 'package:flutter_test/flutter_test.dart';
import 'package:score_view/score_view.dart';

void main() {
  const staff = '<path d="M0 640 L5096 640" stroke-width="13" />';
  const stem = '<path d="M3519 778 L3519 1437" stroke-width="18" />';
  const hairpin = '<path d="M100 200 L900 260" stroke-width="18" />';

  test('staff and ledger lines become thicker, gently wavy curves', () {
    final out = VerovioEngraver.roughenLines(staff);
    expect(out, contains('Q'));
    expect(out, contains('fill="none"'));
    expect(out, contains('stroke-width="23.4"'));
    expect(out, contains('stroke-linecap="round"'));
    // The ends stay on the line, so one bar's staff meets the next.
    expect(out, startsWith('<path d="M0.0 640.0'));
    expect(RegExp(r' 5096\.0 640\.0"').hasMatch(out), isTrue);
    // And the wave stays within a few percent of a staff space (180).
    for (final m in RegExp(r'(-?[\d.]+) (-?[\d.]+)').allMatches(out)) {
      final y = double.parse(m[2]!);
      if (y > 100) expect((y - 640).abs(), lessThan(20));
    }
  });

  test('stems and barlines are heavier; other lines are left alone', () {
    expect(VerovioEngraver.roughenLines(stem),
        '<path d="M3519.0 778.0 L3519.0 1437.0" stroke-width="30.6" '
        'stroke-linecap="round" />');
    expect(VerovioEngraver.roughenLines(hairpin), hairpin);
  });

  test('the same engrave roughens the same way every time', () {
    expect(VerovioEngraver.roughenLines(staff),
        VerovioEngraver.roughenLines(staff));
  });

  test('only the Handwritten fonts are rough, and they key apart', () {
    expect(ScoreFonts.handwritten.rough, isTrue);
    expect(ScoreFonts.standard.rough, isFalse);
    expect(ScoreFonts.handwritten.keyTerm, contains(':r'));
    expect(ScoreFonts.handwritten.handwrittenMusic, isTrue);
  });
}
