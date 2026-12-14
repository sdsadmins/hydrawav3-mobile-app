import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hydrawav3/features/ai_report/domain/pain_guard.dart';
import 'package:hydrawav3/features/ai_report/presentation/screens/ai_report_screen.dart';
import 'package:hydrawav3/core/theme/widgets/hw_primitives.dart';

Map<String, dynamic> _report(Object? pain) => {
      'personal_snapshot': {'primary_concern': 'Knee'},
      'intakeData': {
        'discomfort_areas': [
          {'body_area': 'Hip', 'pain_level': 2},
          {'body_area': 'Knee', 'pain_level': pain},
        ],
      },
    };

void main() {
  test('highest area decides, 6 is allowed, no score is allowed', () {
    expect(painGuardOn(reportDiscomfort(_report(7))), isTrue);
    expect(painGuardOn(reportDiscomfort(_report('7'))), isTrue);
    expect(painGuardOn(reportDiscomfort(_report(6))), isFalse);
    expect(painGuardOn(reportDiscomfort({})), isFalse);
    expect(painGuardOn(reportDiscomfort(null)), isFalse);
    expect(painGuardOn(reportDiscomfort({kReportedDiscomfortKey: 8})), isTrue);
  });

  for (final (pain, on) in [(7, true), (6, false)]) {
    testWidgets('discomfort $pain: Start ${on ? 'off with reason' : 'on'}',
        (t) async {
      t.view.physicalSize = const Size(1080, 12000);
      t.view.devicePixelRatio = 2;
      addTearDown(t.view.reset);
      await t.pumpWidget(
          MaterialApp(home: AiReportScreen(report: {
            'personal_snapshot': {'primary_concern': 'Knee'},
            kReportedDiscomfortKey: pain,
          })));
      await t.pump(const Duration(seconds: 1));
      final b = t.widget<HwButton>(
          find.widgetWithText(HwButton, 'Start session'));
      expect(b.onTap == null, on);
      final m = on ? findsOneWidget : findsNothing;
      expect(find.text(kPainGuardTitle), m);
      expect(find.text(kPainGuardReason), m);
    });
  }
}
