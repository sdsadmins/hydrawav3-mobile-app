// Renders the v7 Session Plan pieces at phone width to PNGs for a
// side-by-side check against the prototype. Not part of the normal suite:
//   flutter test test/_shots/session_shots_test.dart \
//     --dart-define=SHOTS_DIR=<dir> --dart-define=FONTS_DIR=<dir>
@Tags(['shots'])
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:hydrawav3/core/storage/preferences.dart';
import 'package:hydrawav3/core/theme/app_theme.dart';
import 'package:hydrawav3/features/clients/domain/client_model.dart';
import 'package:hydrawav3/features/clients/presentation/providers/client_providers.dart';
import 'package:hydrawav3/features/devices/presentation/providers/session_plan_provider.dart';
import 'package:hydrawav3/features/devices/presentation/screens/device_list_screen.dart';
import 'package:hydrawav3/features/devices/presentation/widgets/session_client_row.dart';
import 'package:hydrawav3/features/devices/presentation/widgets/scan_units_section.dart';
import 'package:hydrawav3/features/devices/presentation/widgets/session_plan_widgets.dart';
import 'package:hydrawav3/features/home/presentation/widgets/hub_modules.dart';
import 'package:hydrawav3/features/protocols/domain/protocol_model.dart';
import 'package:hydrawav3/features/protocols/presentation/providers/protocol_provider.dart';
import 'package:hydrawav3/features/session_coach/domain/session_coach_models.dart';
import 'package:hydrawav3/features/session_coach/presentation/widgets/coach_body_view.dart';

const _shotsDir =
    String.fromEnvironment('SHOTS_DIR', defaultValue: 'build/shots');

Future<void> _loadFonts() async {
  const fonts = String.fromEnvironment('FONTS_DIR');
  final roboto = FontLoader('Roboto');
  for (final w in ['regular', 'medium', 'bold', 'black', 'light']) {
    final f = File('$fonts/roboto-$w.ttf');
    if (f.existsSync()) {
      roboto.addFont(Future.value(ByteData.sublistView(f.readAsBytesSync())));
    }
  }
  await roboto.load();
}

Future<void> _shoot(WidgetTester tester, GlobalKey key, String name) async {
  debugDisableShadows = false;
  void dirty(RenderObject o) {
    o.markNeedsPaint();
    o.visitChildren(dirty);
  }

  dirty(key.currentContext!.findRenderObject()!);
  await tester.pump();
  await tester.runAsync(() async {
    final b = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await b.toImage(pixelRatio: 1);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    final f = File('$_shotsDir/$name.png');
    f.parent.createSync(recursive: true);
    f.writeAsBytesSync(bytes!.buffer.asUint8List());
  });
  debugDisableShadows = true;
}

void main() {
  setUpAll(() async {
    CoachBodyView.debugNoWebView = true;
    await _loadFonts();
  });

  testWidgets('session pieces', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    tester.view.physicalSize = const Size(390, 1700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const set1 = CoachSet(id: 's1', name: 'Set 1', muscles: []);
    final key = GlobalKey();
    await tester.pumpWidget(ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        clientListProvider.overrideWith((ref) async => const [
              Client(id: 'c1', clientName: 'Malik Carter', sport: 'Football'),
              Client(id: 'c2', clientName: "D'Andre Cole", sport: 'Football'),
              Client(id: 'c3', clientName: 'Ava Lin', sport: 'Volleyball'),
            ]),
        hubPadCatalogProvider.overrideWith((ref) async => [
              for (final n in ['Lower back', 'Hip', 'Hamstring'])
                (
                  CoachBodyPart(id: n, name: n),
                  SessionCoach(
                    id: 'c$n',
                    bodyPartName: n,
                    supportTypes: const [kSupportRecovery],
                    sets: const {kSupportRecovery: [set1, set1]},
                    protocolsAll: const CoachProtocolChoice(
                        defaultProtocol: CoachProtocolRef(
                            id: 'p1', name: 'Performance Activation')),
                  ),
                ),
            ]),
        protocolDetailProvider.overrideWith((ref, id) async => Protocol(
            id: id, templateName: 'Performance Activation')),
      ],
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.lightTheme,
        darkTheme: AppTheme.darkTheme,
        themeMode: ThemeMode.dark,
        builder: (context, child) => RepaintBoundary(key: key, child: child),
        home: Builder(
          builder: (context) => Scaffold(
            bottomNavigationBar: Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 14, 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  const Expanded(
                    child: PlanSummaryStrip(
                      v7: true,
                      who: 'Guest',
                      units: 5,
                      longest: Duration(minutes: 9),
                      protocols: ['Performance Activation'],
                      guest: true,
                      onTap: null,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Padding(
                    padding: const EdgeInsets.only(bottom: 7),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      PlanMusicFab(on: false, onTap: () {}),
                      const SizedBox(width: 10),
                      PlanStartFab(ready: true, starting: false, onTap: () {}),
                    ]),
                  ),
                ],
              ),
            ),
            body: ListView(
              padding: const EdgeInsets.fromLTRB(18, 10, 18, 40),
              children: [
                SessionClientRow(trailing: debugSupportSwitch()),
                const SizedBox(height: 16),
                Builder(builder: (c) => debugOtherUnitRow(c)),
                debugSessionUnitCard(name: 'Unit 1'),
                const SizedBox(height: 10),
                debugSessionUnitCard(
                  name: 'Unit 2',
                  plan: const UnitPadPlan(
                    coachId: 'c',
                    bodyPartId: 'Lower back',
                    bodyPartName: 'Lower back',
                    goal: kSupportRecovery,
                    option: 0,
                    setId: 's1',
                    setName: 'Set 1',
                    protocolId: 'p1',
                    protocolName: 'Performance Activation',
                    sides: 'Sun right · Moon left',
                  ),
                ),
                const SizedBox(height: 10),
                PlanCard(
                  padding: const EdgeInsets.all(12),
                  child: SessionUnitPadPlan(
                    deviceId: 'u3',
                    unitName: 'Unit 3',
                    currentProtocolId: 'p1',
                    handPicked: false,
                    onApplyProtocol: (_) async => true,
                    onLocate: () {},
                    onClear: () {},
                    delay: const PlanDelayStepper(seconds: 0, onChanged: null),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 500));
    await _shoot(tester, key, 'session-cards');

    await tester.tap(find.text('Lower back'));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.drag(find.byType(ListView), const Offset(0, -520));
    await tester.pump(const Duration(milliseconds: 300));
    await _shoot(tester, key, 'session-options');

    await tester.drag(find.byType(ListView).first, const Offset(0, 3000));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('No profile linked'));
    await tester.pump(const Duration(milliseconds: 500));
    await _shoot(tester, key, 'session-dd');
  });
}
