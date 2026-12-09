import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:homr_flutter/homr_flutter.dart';
import 'package:image/image.dart' as img;

import 'chord_reader.dart';
import 'title_recognizer.dart';

/// Reads the names printed left of the first system of joined staves
/// ("Violin 1-4", "Violin"), one per staff, top to bottom: what a scan's
/// parts are called when each is saved as a piece. Null where nothing
/// readable is printed. Never fails a scan.
class PartNameReader {
  /// How far above and below a staff its name may sit, in staff heights.
  static const reach = 0.6;

  /// Longest text taken as a name; longer is a line of prose.
  static const maxLength = 24;

  static Future<List<String?>> read(List<Uint8List> pages, List<OmrStaff> staves) async {
    final system = staves.where((s) => s.staves.length > 1).firstOrNull;
    if (system == null) return const [];
    final reader = TextReader(TitleRecognizer.ocrModels);
    try {
      final image = img.grayscale(img.decodeImage(pages[system.page])!);
      final names = <String?>[];
      for (final box in system.staves) {
        final region = ui.Rect.fromLTRB(0, (box.top - reach * box.height).clamp(0, 1),
            box.left, (box.bottom + reach * box.height).clamp(0, 1));
        final lines = region.width > 0.02
            ? await ChordReader.readStretched(reader, image, region)
            : const <OcrLine>[];
        names.add(nameFrom([for (final l in lines) (text: l.text, box: l.box)], box));
      }
      debugPrint('[parts] ${names.length} staves joined, named $names');
      return names;
    } catch (e) {
      debugPrint('[parts] reading the names failed: $e');
      return const [];
    } finally {
      await reader.dispose();
    }
  }

  /// The name among [lines] (boxes on the page, as [staff]) printed beside
  /// [staff]: the one whose middle is nearest the staff's, cleaned of the
  /// brace or bracket OCR reads at its edge.
  static String? nameFrom(List<({String text, ui.Rect box})> lines, ui.Rect staff) {
    String? best;
    var bestDistance = double.infinity;
    for (final l in lines) {
      final text = clean(l.text);
      if (text == null) continue;
      final distance = (l.box.center.dy - staff.center.dy).abs();
      if (distance > (0.5 + reach) * staff.height) continue;
      if (distance < bestDistance) {
        best = text;
        bestDistance = distance;
      }
    }
    return best;
  }

  /// [text] trimmed of anything but letters and digits at its ends, or null
  /// if no letters are left or it is too long for a name.
  static String? clean(String text) {
    final t = text
        .replaceAll(RegExp(r'^[^A-Za-z0-9]+|[^A-Za-z0-9.)]+$'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (t.isEmpty || t.length > maxLength || !t.contains(RegExp('[A-Za-z]'))) return null;
    return t;
  }
}
