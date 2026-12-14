import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hydrawav3/core/router/route_names.dart';
import 'package:hydrawav3/core/storage/local_db.dart' show PairedDevice;
import 'package:hydrawav3/core/utils/extensions.dart';
import 'package:hydrawav3/features/ble/domain/ble_device_model.dart';
import 'package:hydrawav3/features/ble/presentation/providers/ble_connection_provider.dart';
import 'package:hydrawav3/features/devices/presentation/screens/device_list_screen.dart'
    show selectedProtocolIdByDeviceProvider;
import 'package:hydrawav3/features/home/presentation/widgets/hub_modules.dart';
import 'package:hydrawav3/features/payments/data/payment_repository.dart';
import 'package:hydrawav3/features/performance_protocols/domain/performance_models.dart';
import 'package:hydrawav3/features/performance_protocols/presentation/screens/go_to_session.dart';
import 'package:hydrawav3/features/protocols/domain/protocol_model.dart';
import 'package:hydrawav3/features/protocols/domain/protocol_plus_model.dart';
import 'package:hydrawav3/features/protocols/presentation/providers/protocol_plus_detail_provider.dart';
import 'package:hydrawav3/features/protocols/presentation/providers/protocol_provider.dart';
import 'package:hydrawav3/features/protocols/presentation/screens/protocol_page.dart';
import 'package:hydrawav3/features/session/presentation/providers/busy_devices_provider.dart';

Protocol proto(String id, String name, int secs, {bool plus = false}) =>
    Protocol.fromJson({
      '_id': id,
      'template_name': name,
      'totalDuration': secs,
      'protocolPlus': plus,
      'description': 'About $name',
    });

final _stack = proto('s', 'Performance Activation', 1035, plus: true);

void main() {
  late ProviderContainer box;

  Future<void> pump(WidgetTester t,
      {int units = 2, bool fail = false}) async {
    t.view.physicalSize = const Size(1170, 5400);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    box = ProviderContainer(overrides: [
      protocolListProvider.overrideWith((ref) async => [_stack]),
      protocolDetailProvider.overrideWith((ref, id) async =>
          fail ? throw Exception('DioException secret') : _stack),
      protocolPlusDetailProvider.overrideWith((ref, id) async => ProtocolPlus(
            id: id,
            templateName: _stack.templateName,
            delay: 30,
            protocols: [proto('a', 'Warm', 540), proto('b', 'Cool', 495)],
          )),
      sessionTokenPerSecondCostProvider.overrideWith((ref) async => 1.0),
      hubPairedDevicesProvider.overrideWith((ref) => Stream.value([
            for (var i = 1; i <= units; i++)
              PairedDevice(
                  id: 'AA:BB:CC:DD:EE:0$i',
                  macAddress: 'AA:BB:CC:DD:EE:0$i',
                  name: 'Unit $i',
                  autoReconnect: true,
                  createdAt: DateTime(2026)),
          ])),
      bleDeviceStatusProvider
          .overrideWith((ref, id) => BleConnectionStatus.connected),
      isDeviceBusyProvider.overrideWith((ref, id) => false),
    ]);
    addTearDown(box.dispose);
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => const ProtocolPage(protocolId: 's')),
      GoRoute(
          path: '/place',
          builder: (_, __) => Scaffold(
                body: Consumer(builder: (c, ref, _) {
                  ref.watch(hubPairedDevicesProvider);
                  return TextButton(
                    onPressed: () => goToSessionFromPlacement(c, ref,
                        payload: const PadSetPayload(), clientName: 'Sam'),
                    child: const Text('Go to Session'),
                  );
                }),
              )),
      GoRoute(
          path: RoutePaths.devices,
          name: RouteNames.devices,
          builder: (_, __) => const Scaffold(body: Text('SESSION TAB'))),
    ]);
    await t.pumpWidget(UncontrolledProviderScope(
        container: box, child: MaterialApp.router(routerConfig: router)));
    await t.pumpAndSettle();
  }

  test('a protocol time is always m:ss', () {
    expect(clockMss(540), '9:00');
    expect(clockMss(1035), '17:15');
  });

  testWidgets('the page keeps every setting', (t) async {
    await pump(t);
    for (final s in [
      'Cycles', 'Sessions', 'Switch delay', '30s', 'Credits to run', '1035',
      'Use this protocol',
    ]) {
      expect(find.text(s), findsOneWidget, reason: s);
    }
    expect(find.text('Warm'), findsWidgets);
    expect(find.text('Read more'), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets('Use this protocol changes only the unit picked', (t) async {
    await pump(t);
    await t.tap(find.text('Use this protocol'));
    await t.pumpAndSettle();
    expect(find.text('Use Performance Activation on which unit?'),
        findsOneWidget);
    await t.tap(find.text('Unit 2'));
    await t.pumpAndSettle();
    expect(box.read(selectedProtocolIdByDeviceProvider),
        {'AA:BB:CC:DD:EE:02': 's'});
    expect(find.text('SESSION TAB'), findsOneWidget);
  });

  testWidgets('Go to Session asks which unit, for that person', (t) async {
    await pump(t);
    GoRouter.of(t.element(find.byType(ProtocolPage))).go('/place');
    await t.pumpAndSettle();
    await t.tap(find.text('Go to Session'));
    await t.pumpAndSettle();
    expect(find.text('Put Performance Activation on which unit?'),
        findsOneWidget);
    expect(find.textContaining('for Sam'), findsOneWidget);
    expect(box.read(selectedProtocolIdByDeviceProvider), isEmpty);
    await t.tap(find.text('Unit 1'));
    await t.pumpAndSettle();
    expect(box.read(selectedProtocolIdByDeviceProvider),
        {'AA:BB:CC:DD:EE:01': 's'});
  });

  testWidgets('no unit: Connect a unit first', (t) async {
    await pump(t, units: 0);
    await t.tap(find.text('Use this protocol'));
    await t.pumpAndSettle();
    expect(find.text('SESSION TAB'), findsOneWidget);
    expect(find.text('Connect a unit first'), findsOneWidget);
  });

  testWidgets('a failed load never shows the raw error', (t) async {
    await pump(t, fail: true);
    expect(find.textContaining('secret'), findsNothing);
    expect(find.textContaining("Couldn't load"), findsOneWidget);
  });
}
