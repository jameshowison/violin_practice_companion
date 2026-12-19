import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:violin_practice_companion/models/piece.dart';
import 'package:violin_practice_companion/models/piece_media.dart';
import 'package:violin_practice_companion/services/omr_service_base.dart';
import 'package:violin_practice_companion/services/providers.dart';
import 'package:violin_practice_companion/services/scan_source_store_io.dart';
import 'package:violin_practice_companion/widgets/share_piece_sheet.dart';

/// The share sheet's "Include the original page" row (plan.md §0.2).
void main() {
  late Directory docs;
  setUp(() async {
    docs = await Directory.systemTemp.createTemp('share_sheet');
    // The sheet's PieceShareIo sizes the share under the documents folder.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (call) async => docs.path);
  });
  tearDown(() => docs.delete(recursive: true));

  final jpg = Uint8List.fromList([0xff, 0xd8, 0xff, 0xe0]);
  const piece = Piece(
      id: 'tune_1', title: 'Tune', musicXmlFilePath: 'x', sections: []);

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(ProviderScope(
      overrides: [
        scanSourceStoreProvider.overrideWithValue(ScanSourceStore(root: docs)),
        pieceMediaProvider('tune_1')
            .overrideWith((ref) async => const <PieceMedia>[]),
      ],
      child: MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showSharePieceSheet(context, piece),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    // The page count and the size are read from disk, which fake-async
    // time doesn't advance.
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
    await tester.pump(const Duration(seconds: 1)); // the sheet slides up
  }

  testWidgets('no original pages: no row', (tester) async {
    await open(tester);
    expect(find.text('Share “Tune”'), findsOneWidget);
    expect(find.byKey(const ValueKey('share_original_pages')), findsNothing);
  });

  testWidgets('original pages: a row, off until ticked', (tester) async {
    await tester.runAsync(() => ScanSourceStore(root: docs).save('tune_1', [
          ScanSourcePage(original: jpg, cropped: jpg),
          ScanSourcePage(original: jpg, cropped: jpg),
        ], source: OmrImageSource.camera));
    await open(tester);
    final row = find.byKey(const ValueKey('share_original_pages'));
    expect(row, findsOneWidget);
    expect(find.text('Include the original pages (2)'), findsOneWidget);
    expect(tester.widget<CheckboxListTile>(row).value, isFalse);
    expect(find.textContaining('About'), findsNothing); // nothing to send

    await tester.tap(row);
    await tester.pump();
    expect(tester.widget<CheckboxListTile>(row).value, isTrue);
    // The pages now count in the size (each step of the read needs real
    // time, then a pump to deliver it).
    for (var i = 0; i < 20 && find.text('About 1 KB').evaluate().isEmpty; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
    expect(find.text('About 1 KB'), findsOneWidget);
  });
}
