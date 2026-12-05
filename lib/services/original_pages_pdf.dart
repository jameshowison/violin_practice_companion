import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

/// Letter where it is the norm (the US, Canada, Mexico and a few others),
/// A4 everywhere else.
PdfPageFormat defaultPrintPaper() {
  final country = ui.PlatformDispatcher.instance.locale.countryCode;
  const letter = {'US', 'CA', 'MX', 'PH', 'CL', 'CO', 'VE', 'GT', 'PR'};
  return letter.contains(country) ? PdfPageFormat.letter : PdfPageFormat.a4;
}

/// A scanned piece's original pages ([pages], as `ScanSourceStore.originals`
/// gives them), one to a sheet of [format], each as large as fits inside a
/// small margin, turned to landscape paper when the picture is wider than
/// tall. The page as photographed, not the engraving: for printing the
/// original of a piece scanned from a photo.
///
/// A JPEG or PNG goes in as it is (the pdf package reads a JPEG's EXIF
/// orientation itself). Anything else, a HEIC the store couldn't re-encode,
/// is decoded by the platform first, which can read it on iOS. A page that
/// still can't be read is left out; with none left this throws.
Future<Uint8List> originalPagesPdf(List<Uint8List> pages,
    {required PdfPageFormat format, String? title}) async {
  final doc = pw.Document(title: title);
  var added = 0;
  for (final bytes in pages) {
    final image = await _pdfImage(bytes);
    if (image == null) continue;
    final wide = (image.width ?? 1) > (image.height ?? 1);
    final paper = wide ? format.landscape : format.portrait;
    doc.addPage(pw.Page(
      pageFormat: paper.copyWith(
          marginTop: _margin,
          marginBottom: _margin,
          marginLeft: _margin,
          marginRight: _margin),
      build: (_) => pw.Center(child: pw.Image(image, fit: pw.BoxFit.contain)),
    ));
    added++;
  }
  if (added == 0) throw StateError("None of the pages could be read");
  return doc.save();
}

const _margin = 0.4 * PdfPageFormat.cm;

Future<pw.ImageProvider?> _pdfImage(Uint8List b) async {
  final jpeg = b.length >= 3 && b[0] == 0xff && b[1] == 0xd8 && b[2] == 0xff;
  final png = b.length >= 4 && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4e && b[3] == 0x47;
  if (jpeg || png) return pw.MemoryImage(b);
  try {
    final codec = await ui.instantiateImageCodec(b);
    final frame = await codec.getNextFrame();
    final data = await frame.image.toByteData(format: ui.ImageByteFormat.png);
    frame.image.dispose();
    codec.dispose();
    return data == null ? null : pw.MemoryImage(data.buffer.asUint8List());
  } catch (_) {
    return null;
  }
}
