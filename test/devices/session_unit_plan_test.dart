import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:hydrawav3/core/storage/preferences.dart';
import 'package:hydrawav3/features/devices/presentation/providers/session_plan_provider.dart';
import 'package:hydrawav3/features/home/presentation/widgets/hub_modules.dart';
import 'package:hydrawav3/features/protocols/domain/protocol_model.dart';
import 'package:hydrawav3/features/protocols/presentation/providers/protocol_provider.dart';
import 'package:hydrawav3/features/session_coach/domain/session_coach_models.dart';
import 'package:hydrawav3/features/session_coach/presentation/widgets/coach_body_view.dart';

/// v7.3 KT-unitplan: pad placement planned on one unit card at a time.
void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    CoachBodyView.debugNoWebView = true;
  });

  const set1 = CoachSet(id: 's1', name: 'Set 1', muscles: []);
  const set2 = CoachSet(id: 's2', name: 'Set 2', muscles: []);
  final catalog = [
    (
      const CoachBodyPart(id: 'b1', name: 'Hamstrings'),
      const SessionCoach(
        id: 'c1',
        bodyPartName: 'Hamstrings',
        supportTypes: [kSupportActivation],
        sets: {kSupportActivation: [set1]},
        protocolsAll: CoachProtocolChoice(
            defaultProtocol: CoachProtocolRef(id: 'p-act', name: 'Activate')),
      ),
    ),
    (
      const CoachBodyPart(id: 'b2', name: 'Lower back'),
      const SessionCoach(
        id: 'c2',
        bodyPartName: 'Lower back',
        supportTypes: [kSupportRecovery],
        sets: {kSupportRecovery: [set1, set2]},
        protocolsAll: CoachProtocolChoice(
            defaultProtocol: CoachProtocolRef(id: 'p-rec', name: 'Recover')),
      ),
    ),
  ];

  Future<(ProviderContainer, List<String>, List<String>)> pump(
      WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 1600) * 2;
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final prefs = await SharedPreferences.getInstance();
    final applied = <String>[];
    final cleared = <String>[];
    await tester.pumpWidget(ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        hubPadCatalogProvider.overrideWith((ref) async => catalog),
        protocolDetailProvider.overrideWith((ref, id) async => Protocol(
            id: id, templateName: id == 'p-rec' ? 'Recover' : 'Activate')),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              SessionUnitPadPlan(
                deviceId: 'u1',
                unitName: 'Unit 1',
                currentProtocolId: null,
                handPicked: false,
                onApplyProtocol: (pid) async {
                  applied.add(pid);
                  return true;
                },
                onLocate: () {},
                onClear: () => cleared.add('u1'),
              ),
            ],
          ),
        ),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final c = ProviderScope.containerOf(
        tester.element(find.byType(SessionUnitPadPlan)));
    return (c, applied, cleared);
  }

  testWidgets('areas follow the goal; Use this option plans this unit only',
      (tester) async {
    final (c, applied, cleared) = await pump(tester);
    // the session goal defaults to Recovery
    expect(find.text('Which area are we working on?'), findsOneWidget);
    expect(find.text('Lower back'), findsOneWidget);
    expect(find.text('Hamstrings'), findsNothing);

    c.read(sessionGoalProvider.notifier).set(kSupportActivation);
    await tester.pump();
    expect(find.text('Hamstrings'), findsOneWidget);
    expect(find.text('Lower back'), findsNothing);
    c.read(sessionGoalProvider.notifier).set(kSupportRecovery);
    await tester.pump();

    await tester.tap(find.text('Lower back'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    expect(find.text('Option 1'), findsOneWidget);
    expect(find.text('Option 2'), findsOneWidget);
    expect(find.text('LOCATE UNIT 1'), findsOneWidget);
    expect(find.text('Clear this unit'), findsNothing);

    await tester.tap(find.text('Use this option').first);
    await tester.pump(const Duration(milliseconds: 300));
    expect(applied, ['p-rec']);
    final plan = c.read(unitPadPlansProvider)['u1']!;
    expect(plan.coachId, 'c2');
    expect(plan.bodyPartName, 'Lower back');
    expect(plan.option, 0);
    expect(plan.padline, 'Pads: Lower back · Option 1');
    expect(find.textContaining('In use on Unit 1'), findsOneWidget);
    expect(find.text('Clear this unit'), findsOneWidget);

    await tester.tap(find.text('Clear this unit'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(cleared, ['u1']);
    expect(find.text('Which area are we working on?'), findsOneWidget);
  });
}
