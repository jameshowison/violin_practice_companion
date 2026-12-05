import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:pdf/pdf.dart';
import 'package:violin_practice_companion/services/original_pages_pdf.dart';

void main() {
  Uint8List jpeg(int w, int h) =>
      img.encodeJpg(img.Image(width: w, height: h)..clear(img.ColorRgb8(255, 255, 255)));
  Uint8List png(int w, int h) => img.encodePng(img.Image(width: w, height: h));

  /// The /MediaBox of each page, in page order, as [width, height].
  List<List<double>> boxes(Uint8List pdf) {
    final text = String.fromCharCodes(pdf);
    return [
      for (final m in RegExp(r'/MediaBox\s*\[\s*0\s+0\s+([\d.]+)\s+([\d.]+)\s*\]').allMatches(text))
        [double.parse(m.group(1)!), double.parse(m.group(2)!)],
    ];
  }

  test('one sheet a page, landscape for a wide picture', () async {
    final pdf = await originalPagesPdf(
        [jpeg(60, 80), png(80, 60)], format: PdfPageFormat.a4);
    expect(String.fromCharCodes(pdf.sublist(0, 5)), '%PDF-');
    final b = boxes(pdf);
    expect(b, hasLength(2));
    expect(b[0][0], lessThan(b[0][1])); // portrait
    expect(b[1][0], greaterThan(b[1][1])); // landscape
  });

  test('a page that cannot be read is left out; none at all throws', () async {
    final junk = Uint8List.fromList([1, 2, 3, 4, 5]);
    final pdf = await originalPagesPdf([junk, jpeg(60, 80)], format: PdfPageFormat.letter);
    expect(boxes(pdf), hasLength(1));
    await expectLater(originalPagesPdf([junk], format: PdfPageFormat.letter), throwsStateError);
  });
}
