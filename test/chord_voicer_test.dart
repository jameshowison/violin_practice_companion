import 'package:flutter_test/flutter_test.dart';
import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:violin_practice_companion/services/chord_shape_library.dart';
import 'package:violin_practice_companion/services/chord_voicer.dart';
import 'package:violin_practice_companion/services/fingering_mapper.dart';

List<List<int?>> _frets(String chord, {bool allStrings = true}) => [
      for (final s in ChordVoicer.voicings(ChordSymbol.parse(chord)!,
          allStrings: allStrings, limit: 12))
        s.frets,
    ];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test("the mandolin's worked-out shapes include the library's", () {
    // The library's open-fifth A and E leave out the third on purpose, so
    // they are not shapes the voicer, which wants the whole triad, makes.
    for (final name in ['G', 'C', 'D', 'Dm', 'Am', 'Em']) {
      expect(_frets(name), contains(equals(ChordShapeLibrary.lookup(name)!.frets)),
          reason: name);
    }
  });

  test('every shape is the chord, playable, and sounds all four courses', () {
    for (final name in ['G', 'D7', 'Bm', 'F#m', 'Bb', 'E7', 'Cmaj7']) {
      final chord = ChordSymbol.parse(name)!;
      final shapes = ChordVoicer.voicings(chord);
      expect(shapes, isNotEmpty, reason: name);
      for (final s in shapes) {
        expect(s.frets, everyElement(isNotNull), reason: name);
        final pcs = {
          for (var i = 0; i < 4; i++) (ChordVoicer.gdae[i] + s.frets[i]!) % 12,
        };
        expect(chord.pitchClasses!.toSet().containsAll(pcs), isTrue, reason: '$name $s');
        final stopped = [for (final f in s.frets) if (f! > 0) f];
        if (stopped.isNotEmpty) {
          expect(stopped.reduce((a, b) => a > b ? a : b) -
              stopped.reduce((a, b) => a < b ? a : b), lessThanOrEqualTo(4));
        }
      }
    }
  });

  test("a fiddle's shapes are on neighbouring strings, labelled as notes are",
      () async {
    final mapper = FingeringMapper();
    await mapper.init();
    const strings = ['G', 'D', 'A', 'E'];
    final shapes = ChordVoicer.voicings(ChordSymbol.parse('D')!,
        allStrings: false, violinHand: true);
    expect(shapes, isNotEmpty);
    for (final s in shapes) {
      final sounded = [for (var i = 0; i < 4; i++) if (s.frets[i] != null) i];
      expect(sounded.last - sounded.first + 1, sounded.length);
    }
    String? label(int string, int fret) =>
        mapper.violinLabelOn(strings[string], ChordVoicer.gdae[string] + fret);
    // D on the D string open, F# on the A string with a high 2nd finger,
    // A on the E string with a 1st: the labels the fingering view writes.
    expect(label(1, 0), '0');
    expect(label(2, 4), '2');
    expect(label(3, 1), '1L');
    expect(label(0, 7), '4');
    expect(label(0, 6), '3H');
  });

  test("a fiddle's shapes are ones a violinist's fingers can stop", () {
    for (final name in ['E7', 'E', 'A', 'D', 'G', 'Bm', 'C']) {
      for (final s in ChordVoicer.voicings(ChordSymbol.parse(name)!,
          allStrings: false, violinHand: true, limit: 20)) {
        final byFinger = <int, List<(int, int)>>{};
        for (var i = 0; i < 4; i++) {
          final f = s.frets[i];
          if (f == null || f == 0) continue;
          (byFinger[f >= 7 ? 4 : (f + 1) ~/ 2] ??= []).add((i, f));
        }
        for (final stops in byFinger.values) {
          expect(stops.length, lessThanOrEqualTo(2), reason: '$name ${s.frets}');
          if (stops.length == 2) {
            expect(stops[0].$2, stops[1].$2, reason: '$name ${s.frets}');
            expect(stops[1].$1 - stops[0].$1, 1, reason: '$name ${s.frets}');
          }
        }
      }
    }
    // E7 with G# (1L) on the G string and B (1) on the A string needs the
    // first finger in two places at once.
    expect(
        [for (final s in ChordVoicer.voicings(ChordSymbol.parse('E7')!,
            allStrings: false, violinHand: true, limit: 50)) s.frets],
        isNot(contains(equals([1, 0, 2, 0]))));
  });
}
