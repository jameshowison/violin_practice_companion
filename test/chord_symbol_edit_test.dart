import 'package:flutter_test/flutter_test.dart';
import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:violin_practice_companion/services/measure_edit_session.dart';
import 'package:violin_practice_companion/widgets/chord_picker_sheet.dart';

NoteEvent _n(String pitch, {String? chord, bool stacked = false}) => NoteEvent(
      pitch: pitch,
      midiNumber: 69,
      octave: 4,
      noteValue: NoteValue.quarter,
      dotted: false,
      isRest: false,
      chordSymbol: chord,
      isChord: stacked,
    );

void main() {
  test('a chord moves to the next beat, over stacked notes', () {
    final notes = [
      _n('D4', chord: 'D'),
      _n('F#4', stacked: true),
      _n('A4'),
      _n('B4', chord: 'G'),
    ];
    expect(MeasureEditController.chordMoveTarget(notes, 0, 1), 2);
    expect(MeasureEditController.chordMoveTarget(notes, 0, -1), isNull);
    // Not onto a note with a chord of its own.
    expect(MeasureEditController.chordMoveTarget(
        [_n('D4', chord: 'D'), _n('E4', chord: 'A')], 0, 1), isNull);
    // Nothing to move.
    expect(MeasureEditController.chordMoveTarget(notes, 2, 1), isNull);
  });

  test("the picker offers the key's own chords, I IV V first", () {
    List<String> labels(int fifths, KeyMode mode) =>
        [for (final c in keyChords(fifths, mode)) c.label];
    expect(labels(1, KeyMode.major), ['G', 'C', 'D', 'D7', 'Em', 'Am', 'Bm']);
    expect(labels(2, KeyMode.mixolydian),
        ['A', 'D', 'Em', 'E7', 'G', 'F#m', 'Bm']);
    expect(labels(0, KeyMode.minor), ['Am', 'Dm', 'Em', 'E7', 'G', 'F', 'C']);
  });
}
