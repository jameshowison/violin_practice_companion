import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:violin_practice_companion/screens/scan_screen.dart';

void main() {
  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    group(platform.name, () {
      Future<Future<bool>> ask(WidgetTester tester, int parts) async {
        late Future<bool> answer;
        await tester.pumpWidget(MaterialApp(
          theme: ThemeData(platform: platform),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => answer = askKeepOtherParts(context, parts),
              child: const Text('scan'),
            ),
          ),
        ));
        await tester.tap(find.text('scan'));
        await tester.pumpAndSettle();
        return answer;
      }

      testWidgets('two parts: keep the top one, or save both', (tester) async {
        final answer = await ask(tester, 2);
        expect(find.text('This music has two parts, on joined staves.'), findsOneWidget);
        expect(find.text('Keep the top part only'), findsOneWidget);
        await tester.tap(find.text('Save both, as two pieces'));
        await tester.pumpAndSettle();
        expect(await answer, isTrue);
      });

      testWidgets('keeping the top part', (tester) async {
        final answer = await ask(tester, 2);
        await tester.tap(find.byKey(const ValueKey('scan_parts_top_only')));
        await tester.pumpAndSettle();
        expect(await answer, isFalse);
      });

      testWidgets('dismissed: the top part only', (tester) async {
        final answer = await ask(tester, 3);
        expect(find.text('Save all 3, as separate pieces'), findsOneWidget);
        await tester.tapAt(const Offset(5, 5)); // the barrier
        await tester.pumpAndSettle();
        expect(await answer, isFalse);
      });
    });
  }
}
