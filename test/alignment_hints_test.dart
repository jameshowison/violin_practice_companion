import 'package:flutter_test/flutter_test.dart';
import 'package:violin_practice_companion/models/alignment_hints.dart';
import 'package:violin_practice_companion/models/piece_media.dart';

void main() {
  const full = AlignmentHints(
    differences: {RecordingDifference.partway, RecordingDifference.other},
    startBar: 10,
    endBar: 25,
    notes: 'The piano plays 4 bars first',
    sound: {'players': 'The tune with piano'},
  );

  test('round-trips through JSON, and on a medium', () {
    expect(AlignmentHints.fromJson(full.toJson()), full);
    const media = PieceMedia(
      id: 'm',
      label: 'Teacher',
      kind: MediaKind.imported,
      alignmentKey: 'm',
      alignmentHints: full,
    );
    expect(PieceMedia.fromJson(media.toJson()), media);
  });

  test('nothing said is no hints, and leaves the row as it was', () {
    expect(AlignmentHints.none.toJson(), isEmpty);
    expect(AlignmentHints.fromJson(const {}), isNull);
    const media = PieceMedia(
        id: 'm', label: 'L', kind: MediaKind.imported, alignmentKey: 'm');
    expect(media.withAlignmentHints(AlignmentHints.none).alignmentHints,
        isNull);
    expect(media.toJson().containsKey('alignmentHints'), isFalse);
  });

  test('a choice from a newer build is skipped, not fatal', () {
    final h = AlignmentHints.fromJson({
      'differences': ['order', 'somethingNew'],
      'order': 'A B A',
    })!;
    expect(h.differences, {RecordingDifference.order});
  });

  test('skipping and counting one part replace each other', () {
    final h = AlignmentHints.none
        .toggled(RecordingDifference.skipsRepeats, true)
        .toggled(RecordingDifference.partCount, true);
    expect(h.differences, {RecordingDifference.partCount});
    expect(h.toggled(RecordingDifference.skipsRepeats, true).differences,
        {RecordingDifference.skipsRepeats});
  });

  test('tidied drops blank words and the follow-ups of unticked choices',
      () {
    final h = const AlignmentHints(
      differences: {RecordingDifference.order},
      startBar: 3,
      order: '  A B A ',
      notes: 'left over',
    ).tidied;
    expect(h.startBar, isNull);
    expect(h.order, 'A B A');
    expect(h.notes, isNull);
    expect(
        const AlignmentHints(
                differences: {RecordingDifference.other}, notes: '   ')
            .tidied
            .notes,
        isNull);
  });

  test('a sound answer is set, and cleared by blank text', () {
    final h = AlignmentHints.none.withSound('wrong', 'bars 14–20');
    expect(h.sound, {'wrong': 'bars 14–20'});
    expect(h.withSound('wrong', ' ').sound, isEmpty);
  });
}
