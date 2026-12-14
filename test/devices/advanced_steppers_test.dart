import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hydrawav3/features/devices/presentation/widgets/session_plan_widgets.dart';

void main() {
  test('tenths land on the ends and never jam', () {
    var v = 0.0;
    for (var i = 0; i < 10; i++) {
      v = planTenthStep(v, 0, 230, 1);
    }
    expect(v, 230);
    for (var i = 0; i < 10; i++) {
      v = planTenthStep(v, 0, 230, -1);
    }
    expect(v, 0);
    expect(planTenthStep(229, 0, 230, -1), 207);
    expect(planTenthStep(100, 0, 230, 1), 115);
  });

  testWidgets('hot pad: + and - move 1 and stop at 10', (t) async {
    var v = 9.0;
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 280,
            child: StatefulBuilder(
              builder: (_, set) => Column(children: [
                PlanAdjustSlider(
                  label: 'Hot pad intensity',
                  value: v,
                  tint: Colors.red,
                  onChanged: (n) => set(() => v = n),
                ),
                PlanLevelSlider(
                  label: 'Vibration max',
                  value: 230,
                  min: 1,
                  max: 230,
                  rangeMin: 0,
                  rangeMax: 230,
                  divisions: 229,
                  onChanged: (_) {},
                ),
              ]),
            ),
          ),
        ),
      ),
    ));
    expect(find.text('100%'), findsOneWidget);
    await t.tap(find.text('+').first);
    await t.pump();
    await t.tap(find.text('+').first);
    await t.pump();
    expect(v, 10);
    await t.tap(find.text('−').first);
    await t.pump();
    expect(v, 9);
    expect(t.takeException(), isNull);
  });
}
