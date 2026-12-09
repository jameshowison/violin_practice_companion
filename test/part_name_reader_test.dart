import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:violin_practice_companion/services/part_name_reader.dart';

void main() {
  test('the brace or bracket read at a name\'s edge is cleaned off', () {
    expect(PartNameReader.clean('Violin 1-4 ['), 'Violin 1-4');
    expect(PartNameReader.clean('|Violin'), 'Violin');
    expect(PartNameReader.clean('Vln. 2)'), 'Vln. 2)');
    expect(PartNameReader.clean('[ {'), isNull);
    expect(PartNameReader.clean('12'), isNull);
    expect(PartNameReader.clean('a line of prose much longer than any name'), isNull);
  });

  test('the name is the line level with its staff', () {
    const upper = Rect.fromLTRB(0.27, 0.22, 0.9, 0.26);
    const lower = Rect.fromLTRB(0.27, 0.29, 0.9, 0.33);
    final lines = [
      (text: 'Violin 1-4', box: const Rect.fromLTRB(0.19, 0.23, 0.26, 0.25)),
      (text: 'Violin', box: const Rect.fromLTRB(0.22, 0.30, 0.26, 0.32)),
      (text: 'Round', box: const Rect.fromLTRB(0.5, 0.14, 0.56, 0.16)),
    ];
    expect(PartNameReader.nameFrom(lines, upper), 'Violin 1-4');
    expect(PartNameReader.nameFrom(lines, lower), 'Violin');
    expect(PartNameReader.nameFrom(lines.sublist(2), upper), isNull);
  });
}
