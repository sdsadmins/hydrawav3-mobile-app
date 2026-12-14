import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:hydrawav3/core/storage/preferences.dart';
import 'package:hydrawav3/features/session_coach/data/coach_plan_store.dart';
import 'package:hydrawav3/features/session_coach/domain/session_coach_models.dart';
import 'package:hydrawav3/features/clients/domain/client_model.dart';
import 'package:hydrawav3/features/clients/presentation/providers/client_providers.dart';
import 'package:hydrawav3/features/devices/presentation/widgets/continue_last_protocol.dart';
import 'package:hydrawav3/features/history/data/history_repository.dart';
import 'package:hydrawav3/features/history/domain/session_history_model.dart';
import 'package:hydrawav3/features/protocols/domain/protocol_model.dart';
import 'package:hydrawav3/features/protocols/presentation/providers/protocol_provider.dart';

/// Session Plan: "Continue with (last protocol)" puts the selected client's
/// last protocol on every switched-on unit.
void main() {
  const malik = Client(id: 'c1', clientName: 'Malik Carter');
  final yesterday = DateTime.now().subtract(const Duration(days: 1));

  Future<List<(String, String)>> pump(WidgetTester tester,
      {ClientMode mode = ClientMode.client,
      Map<String, String> current = const {},
      CoachPlanRecord? savedCoachPlan,
      List<SessionHistoryItem> guestSessions = const [],
      List<String> unitIds = const ['u1', 'u2'],
      Map<String, String> unitMacs = const {},
      Map<String, String> unitNames = const {},
      List<String>? settingsFor}) async {
    final fonts = Platform.environment['ROBOTO_DIR'];
    if (fonts != null) {
      final l = FontLoader('Roboto');
      for (final f in ['regular', 'medium', 'bold', 'black']) {
        l.addFont(Future.value(ByteData.view(
            File('$fonts/roboto-$f.ttf').readAsBytesSync().buffer)));
      }
      await l.load();
    }
    tester.view.physicalSize = const Size(390, 600) * 2;
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final applied = <(String, String)>[];
    await tester.pumpWidget(ProviderScope(
      overrides: [
        selectedClientProvider.overrideWith((ref) => malik),
        sessionClientModeProvider.overrideWith((ref) => mode),
        sharedPreferencesProvider.overrideWithValue(prefs),
        guestHistoryProvider.overrideWith((ref) async => guestSessions),
        clientHistoryProvider.overrideWith((ref, id) async => [
              SessionHistoryItem(
                id: 's1',
                clientId: 'c1',
                createdAt: yesterday,
                protocols: const [
                  HistoryProtocol(
                      protocol: 'Deep-Tension Recovery', duration: 600),
                ],
              ),
            ]),
        protocolSelectionOptionsProvider.overrideWith((ref, g) async => const [
              ProtocolSelectionOption(
                  id: 'p-deep', templateName: 'Deep-Tension Recovery'),
              ProtocolSelectionOption(id: 'p-en', templateName: 'Energizing 3'),
              ProtocolSelectionOption(
                  id: 'p-act', templateName: 'Performance Activation'),
            ]),
      ],
      child: MaterialApp(
        builder: (c, child) => RepaintBoundary(child: child),
        home: Scaffold(
          body: Align(
            alignment: Alignment.topCenter,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: ContinueLastProtocol(
                unitIds: unitIds,
                unitMacs: unitMacs,
                unitNames: unitNames,
                onSettings: (id, _) => settingsFor?.add(id),
                protocolIdByUnit: current,
                savedCoachPlan: savedCoachPlan,
                onApply: (u, p) async {
                  applied.add((u, p));
                  return true;
                },
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    return applied;
  }

  testWidgets('offers the last protocol and applies it to every unit',
      (tester) async {
    final applied = await pump(tester);
    expect(find.text("Malik's last session"), findsOneWidget);
    expect(
        find.text('Yesterday · ${DateFormat('h:mm a').format(yesterday)}'
            ' · 1 unit · Recovery'),
        findsOneWidget);
    expect(find.text('Body area not chosen'), findsOneWidget);

    final dir = Platform.environment['SHOTS'];
    if (dir != null) {
      final ro = tester.renderObject<RenderRepaintBoundary>(
          find.byType(RepaintBoundary).first);
      await tester.runAsync(() async {
        final img = await ro.toImage(pixelRatio: 1);
        final d = await img.toByteData(format: ui.ImageByteFormat.png);
        File('$dir/continue_last.png')
            .writeAsBytesSync(d!.buffer.asUint8List());
      });
    }

    await tester.tap(find.text('Load'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(applied, [('u1', 'p-deep'), ('u2', 'p-deep')]);
    expect(find.text('Set Deep-Tension Recovery on 2 units'), findsOneWidget);
    expect(find.text("Loaded Malik's session"), findsOneWidget);
  });

  testWidgets('hidden for a guest with no sessions', (tester) async {
    await pump(tester, mode: ClientMode.guest);
    expect(find.textContaining('last session'), findsNothing);
    expect(find.text('Last guest session'), findsNothing);
  });

  testWidgets('Last guest session: each unit, its area and protocol; Load '
      'puts each unit back', (tester) async {
    final settingsFor = <String>[];
    final applied = await pump(
      tester,
      mode: ClientMode.guest,
      unitMacs: const {'u1': 'AA:01', 'u2': 'AA:02'},
      unitNames: const {
        'AA:01': 'Unit 1',
        'AA:02': 'Unit 2',
        'AA:03': 'Unit 3',
      },
      settingsFor: settingsFor,
      guestSessions: [
        SessionHistoryItem(
          id: 'g1',
          clientType: 'guest',
          createdAt: yesterday,
          protocols: const [
            HistoryProtocol(
                protocol: 'Performance Activation',
                protocolId: 'p-act',
                macAddress: 'aa:01',
                advancedSettings: {'lights': false}),
            HistoryProtocol(
                protocol: 'Energizing 3',
                protocolId: 'p-en',
                macAddress: 'AA:02'),
            HistoryProtocol(
                protocol: 'Performance Activation',
                protocolId: 'p-act',
                macAddress: 'AA:03'),
          ],
        ),
      ],
    );
    expect(find.text('Last guest session'), findsOneWidget);
    expect(find.text('UNIT 3'), findsOneWidget);
    expect(find.text('Body area not chosen'), findsNWidgets(3));
    expect(find.text('Performance Activation'), findsNWidgets(2));

    await tester.tap(find.text('Load'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(applied, [('u1', 'p-act'), ('u2', 'p-en')]);
    expect(settingsFor, ['u1']);
    expect(
        find.text('Loaded the guest session from yesterday · 2 units. '
            'Unit 3 is not connected'),
        findsOneWidget);
  });

  testWidgets('guest session on the default protocol reads "Activation"',
      (tester) async {
    await pump(tester, mode: ClientMode.guest, guestSessions: [
      SessionHistoryItem(
        id: 'g1',
        clientType: 'guest',
        createdAt: yesterday,
        protocols: const [
          HistoryProtocol(
              protocol: 'Performance Activation',
              protocolId: 'p-act',
              macAddress: 'AA:01'),
        ],
      ),
    ], current: const {'u1': 'p-act', 'u2': 'p-act'});
    expect(
        find.text('Yesterday · ${DateFormat('h:mm a').format(yesterday)}'
            ' · 1 unit · Activation'),
        findsOneWidget);
  });

  testWidgets('local Session Coach plan is passed to the Session Coach card',
      (tester) async {
    final plan = CoachPlanRecord.fromRun(
      const SessionCoachRun(
        sessionCoachId: 'coach-1',
        bodyPartId: 'body-1',
        bodyPartName: 'Knee',
        supportType: 'Support recovery',
        sets: [
          SessionCoachRunSet(
            index: 0,
            setId: 'set-1',
            name: 'Calf',
            protocolId: 'p-recovery',
            protocolName: 'Recovery',
            macAddress: 'DD:EE:FF',
            startDelay: 12,
          ),
        ],
      ),
      advancedSettingsByMac: const {
        'DD:EE:FF': {'lights': false, 'vibrationMode': 'Off'},
      },
    )!;
    final applied = await pump(tester, savedCoachPlan: plan);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ContinueLastProtocol)),
    );

    expect(find.text("Malik's last session"), findsOneWidget);
    expect(find.text('Knee · Option 1'), findsOneWidget);
    await tester.tap(find.text('Load'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(applied, isEmpty);
    expect(container.read(coachHistoryRestoreRequestProvider), plan);
  });
}
