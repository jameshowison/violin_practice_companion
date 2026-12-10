// The repeat structure screen's "played N times" steppers, on both platforms' themes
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
                content: Column(mainAxisSize: MainAxisSize.min, children: [
                  RepeatSteppers(
                    repeats: repeats,
                    plan: plan,
                    onChanged: (p) => setState(() => plan = p),
                  ),
                  PassesStepper(
                    passes: plan.passes,
                    onChanged: (v) => setState(() => plan = plan.withPasses(v)),
                  ),
                ]),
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
      // The score's own count says so, so it doesn't read as a setting.
      expect(find.text('repeat: as in the score'), findsOneWidget);

      // Round six times.
      for (var i = 0; i < 4; i++) {
        await tester.tap(find.byKey(const ValueKey('repeat_16_plus')));
        await tester.pump();
      }
      expect(times('repeat_16').data, '6×');
      expect(plan.repeatTimes, {16: 6});
      expect(find.text('repeat: the score has 2×'), findsOneWidget);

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

  test('describeRecordedPlan says what a recording holds in a line', () {
    const two = [
      RepeatSpan(measureNumber: 9, backToNumber: 2, writtenTimes: 2),
      RepeatSpan(measureNumber: 4, backToNumber: 4, writtenTimes: 2),
    ];
    expect(describeRecordedPlan(two, PlayingPlan.asWritten),
        'Bars 2–9 twice, bar 4 twice');
    expect(
        describeRecordedPlan(
            two, const PlayingPlan(repeatTimes: {9: 1, 4: 3}, passes: 2)),
        'Bars 2–9 once, bar 4 3 times, the whole tune twice');
    expect(describeRecordedPlan(const [], PlayingPlan.asWritten),
        'Once through');
    expect(describeRecordedPlan(const [], const PlayingPlan(passes: 3)),
        'The whole tune 3 times');
  });
}
