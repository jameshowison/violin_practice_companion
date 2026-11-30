import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:violin_practice_companion/ui/adaptive/adaptive.dart';

// A piece's long-press menu on a landscape phone (the Android emulator,
// 2400×1080 at 420 dpi ≈ 914×411): seven actions don't fit in a modal sheet,
// which is capped at 9/16 of the height. The last ones must still be
// reachable by scrolling, not clipped.
void main() {
  testWidgets('a long action sheet scrolls on a short landscape screen',
      (tester) async {
    tester.view.physicalSize = const Size(2400, 1080);
    tester.view.devicePixelRatio = 2.625;
    tester.view.padding = const FakeViewPadding(bottom: 63); // gesture bar
    addTearDown(tester.view.reset);
    String? picked;
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(platform: TargetPlatform.android),
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async => picked = await showAppActionSheet<String>(
            context,
            title: 'Lightly Row',
            actions: [
              for (final l in [
                'Rename…', 'Keywords…', 'Share…', 'Select',
                'Hide from list', 'Delete',
              ])
                AppSheetAction(value: l, label: l, icon: Icons.circle),
            ],
          ),
          child: const Text('open'),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.scrollUntilVisible(find.text('Delete'), 50,
        scrollable: find.descendant(
            of: find.byType(BottomSheet), matching: find.byType(Scrollable)));
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(picked, 'Delete');
  });
}
