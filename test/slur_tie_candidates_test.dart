import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:musicxml_tools/musicxml_tools.dart';

/// A piece whose slurs look like ties is asked about when opened ("Ties or
/// slurs?"). The bundled pieces never should be: they are written with real
/// ties, so nobody meets the question on a piece that shipped.
void main() {
  test('no bundled piece has a slur that looks like a tie', () {
    final catalog = jsonDecode(
        File('assets/library/catalog.json').readAsStringSync()) as Map;
    final paths = <String>{
      for (final p in catalog['pieces'] as List)
        if ((p as Map)['score'] is String) 'assets/library/${p['score']}',
    };
    expect(paths, isNotEmpty);
    for (final path in paths) {
      final xml = File(path).readAsStringSync();
      expect(MusicXmlNormalizer.slurTieCount(xml), 0, reason: path);
    }
  });
}
