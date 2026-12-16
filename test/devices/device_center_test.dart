import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:hydrawav3/core/storage/local_db.dart';
import 'package:hydrawav3/features/auth/domain/auth_models.dart';
import 'package:hydrawav3/features/auth/presentation/providers/auth_provider.dart';
import 'package:hydrawav3/features/ble/domain/ble_device_model.dart';
import 'package:hydrawav3/features/ble/presentation/providers/ble_connection_provider.dart';
import 'package:hydrawav3/features/ble/presentation/providers/ble_scan_provider.dart';
import 'package:hydrawav3/features/ble/services/ble_scanner.dart';
import 'package:hydrawav3/features/devices/domain/device_model.dart';
import 'package:hydrawav3/features/devices/presentation/providers/wifi_devices_provider.dart';
import 'package:hydrawav3/features/devices/presentation/screens/device_list_screen.dart'
    show pairedDevicesProvider;
import 'package:hydrawav3/features/devices/presentation/screens/device_register_screen.dart';
import 'package:hydrawav3/features/devices/presentation/widgets/device_center_widgets.dart';
import 'package:hydrawav3/features/clients/presentation/providers/client_providers.dart';
import 'package:hydrawav3/features/history/data/history_repository.dart';
import 'package:hydrawav3/features/history/domain/session_history_model.dart';
import 'package:hydrawav3/features/session/domain/active_session_model.dart';
import 'package:hydrawav3/features/session/presentation/providers/live_sessions_provider.dart';

class _FakeAuth extends StateNotifier<AuthState> implements AuthNotifier {
  _FakeAuth()
      : super(const AuthState(
          isAuthenticated: true,
          isInitialized: true,
          selectedOrgId: '1',
          selectedOrgName: 'Gulf Coast Tarpons',
          user: UserProfile(id: '7', firstName: 'Marcus'),
        ));
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// No Bluetooth on the test machine: the screen's scan-on-open is a no-op.
class _FakeScanner implements BleScanner {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeLive extends StateNotifier<List<ActiveSession>>
    implements LiveSessionsNotifier {
  _FakeLive() : super(const []);
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

const _units = [
  DeviceInfo(
      id: 'd1', name: 'Hydra-Unit 1', macAddress: '48:CA:43:B0:02:B1',
      firmware: '1.50'),
  DeviceInfo(id: 'd2', name: 'Hydra-Unit 2', macAddress: '48:CA:43:B0:02:C4'),
];

/// Two on Unit 1 (one under its ±1 address), one on another unit.
final _sessions = [
  for (final (id, mac, at) in [
    ('a', '48:CA:43:B0:02:B2', DateTime.now()),
    ('b', '48:ca:43:b0:02:b1', DateTime(2026, 1, 5, 14, 35)),
    ('c', '48:CA:43:00:00:00', DateTime.now()),
  ])
    SessionHistoryItem(
      id: id,
      clientType: 'guest',
      createdAt: at,
      protocols: [
        HistoryProtocol(
            protocol: 'Deep Session', macAddress: mac, duration: 540)
      ],
    ),
];

/// Device Center in the v6 layout on phone and tablet: the connected unit
/// reads Ready with its signal and firmware, the other Not connected, and a
/// tap opens the detail page with every existing action on it.
void main() {
  Future<void> pump(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size * 2;
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        authStateProvider.overrideWith((ref) => _FakeAuth()),
        liveSessionsProvider.overrideWith((ref) => _FakeLive()),
        wifiDevicesByOrgProvider.overrideWith((ref) async => _units),
        pairedDevicesProvider.overrideWith((ref) => Stream.value([
              PairedDevice(
                id: 'ble-1',
                macAddress: '48:CA:43:B0:02:B1',
                name: 'Hydra-Unit 1',
                autoReconnect: true,
                createdAt: DateTime(2026),
              ),
            ])),
        bleConnectionStatesProvider.overrideWith((ref) =>
            Stream.value({'ble-1': BleConnectionStatus.connected})),
        allSessionsProvider.overrideWith((ref) async => _sessions),
        clientListProvider.overrideWith((ref) async => const []),
        unitRssiProvider.overrideWith((ref, id) => Stream.value(-52)),
        bleScannerProvider.overrideWithValue(_FakeScanner()),
        startScanProvider.overrideWithValue(() async {}),
      ],
      child: RepaintBoundary(
        key: _shotKey,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData(brightness: Brightness.dark),
          home: const DeviceRegisterScreen(),
        ),
      ),
    ));
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 150));
    }
  }

  for (final size in [const Size(320, 800), const Size(834, 1112)]) {
    final tag = size.width > 600 ? 'tablet' : 'phone';

    testWidgets('list shows status, signal and firmware ($tag)',
        (tester) async {
      await pump(tester, size);
      expect(find.text('Unit Center'), findsOneWidget);
      expect(find.text('1 of 2 connected · Gulf Coast Tarpons'), findsOneWidget);
      expect(find.text('Scan for units'), findsWidgets);
      expect(find.text('Auto scan (BLE)'), findsNothing);
      expect(find.text('Ready'), findsOneWidget);
      expect(find.text('Not connected'), findsNWidgets(2)); // line + pill
      expect(find.text('fw 1.50'), findsOneWidget);
      expect(find.byType(SignalBars), findsOneWidget);
      await tester.drag(find.byType(ListView), const Offset(0, -600));
      await tester.pump();
      expect(find.text('Tap a unit to rename it or see its status.'),
          findsOneWidget);
      // The old per-card action row is gone from the list.
      expect(find.text('EDIT WIFI'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a unit opens its detail page with every action ($tag)',
        (tester) async {
      await pump(tester, size);
      await tester.tap(find.text('Unit 1'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      for (final t in [
        'Unit name',
        'Connect and rename',
        'Connection',
        'Strong signal (-52 dBm)',
        '1.50',
        '48:CA:43:B0:02:B1',
        '1 Sun ☀ + 1 Moon ☾',
        'Your sessions on this unit',
        '2 in all · 1 today',
        'Locate',
        'Unit report',
        'Unit lease',
        'Send home with a client',
        'Unregister unit',
      ]) {
        await tester.ensureVisible(find.text(t).first);
        expect(find.text(t), findsWidgets, reason: t);
      }
      // v7: no Wi-Fi setting, and the link is never named
      expect(find.textContaining('WiFi'), findsNothing);
      expect(find.textContaining('Bluetooth'), findsNothing);
      expect(tester.takeException(), isNull);

      await tester.ensureVisible(find.byIcon(Icons.chevron_left_rounded).last);
      await tester.pump();
      await tester.tap(find.byIcon(Icons.chevron_left_rounded).last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Unit Center'), findsOneWidget);
    });
  }

  testWidgets('an unconnected unit hides signal and missing firmware',
      (tester) async {
    await pump(tester, const Size(390, 900));
    await tester.tap(find.text('Unit 2'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Signal'), findsNothing);
    expect(find.text('Firmware'), findsNothing);
    expect(find.text('MAC ID'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('screenshots', (tester) async {
    final dir = Platform.environment['SHOTS'];
    final fonts = Platform.environment['ROBOTO_DIR'];
    if (dir == null || fonts == null) return;
    final l = FontLoader('Roboto');
    for (final f in ['regular', 'medium', 'bold', 'black']) {
      l.addFont(Future.value(ByteData.view(
          File('$fonts/roboto-$f.ttf').readAsBytesSync().buffer)));
    }
    await l.load();
    await (FontLoader('MaterialIcons')
          ..addFont(Future.value(ByteData.view(
              File('$fonts/materialicons-regular.otf')
                  .readAsBytesSync()
                  .buffer))))
        .load();
    Future<void> shot(String name) async {
      final ro = tester
          .renderObject<RenderRepaintBoundary>(find.byKey(_shotKey));
      await tester.runAsync(() async {
        final img = await ro.toImage(pixelRatio: 1);
        final d = await img.toByteData(format: ui.ImageByteFormat.png);
        File('$dir/$name.png').writeAsBytesSync(d!.buffer.asUint8List());
      });
    }

    await pump(tester, const Size(390, 1250));
    await shot('units');
    await tester.tap(find.text('Unit 1'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await shot('unit');
  });
}

final _shotKey = GlobalKey();
