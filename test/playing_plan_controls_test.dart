// The realign dialog's "played N times" steppers, on both platforms' themes
// and at the iPhone SE's width.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:violin_practice_companion/widgets/playing_plan_controls.dart';

void main() {
  const repeats = [
    RepeatSpan(measureNumber: 16, backToNumber: 1, writtenTimes: 2),
  ];

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    testWidgets('steps a repeat count and the whole-piece passes '
        '(${platform.name})', (tester) async {
      tester.view.physicalSize = const Size(375, 667);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      var plan = PlayingPlan.asWritten;
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(platform: platform),
        home: StatefulBuilder(
          builder: (context, setState) => Scaffold(
            body: Builder(
              builder: (context) => AlertDialog(
                scrollable: true,
                content: PlayingPlanControls(
                  repeats: repeats,
                  plan: plan,
                  onChanged: (p) => setState(() => plan = p),
                ),
              ),
            ),
          ),
        ),
      ));

      expect(find.text('Bars 1–16'), findsOneWidget);
      Text times(String id) =>
          tester.widget<Text>(find.byKey(ValueKey('${id}_times')));
      expect(times('repeat_16').data, '2×');
      expect(times('passes').data, '1×');

      // Round six times.
      for (var i = 0; i < 4; i++) {
        await tester.tap(find.byKey(const ValueKey('repeat_16_plus')));
        await tester.pump();
      }
      expect(times('repeat_16').data, '6×');
      expect(plan.repeatTimes, {16: 6});

      // Back down to the written two is as written, not a stored 2.
      for (var i = 0; i < 4; i++) {
        await tester.tap(find.byKey(const ValueKey('repeat_16_minus')));
        await tester.pump();
      }
      expect(plan.isAsWritten, isTrue);

      // Once: the repeat skipped; and no lower.
      await tester.tap(find.byKey(const ValueKey('repeat_16_minus')));
      await tester.pump();
      expect(plan.repeatTimes, {16: 1});
      final minus = tester.widget<IconButton>(
          find.byKey(const ValueKey('repeat_16_minus')));
      expect(minus.onPressed, isNull);

      await tester.tap(find.byKey(const ValueKey('passes_plus')));
      await tester.pump();
      expect(plan.passes, 2);
      expect(times('passes').data, '2×');

      // Big enough to hit.
      final size =
          tester.getSize(find.byKey(const ValueKey('repeat_16_plus')));
      expect(size.width, greaterThanOrEqualTo(48));
      expect(size.height, greaterThanOrEqualTo(48));
      expect(tester.takeException(), isNull);
    });
  }
}
