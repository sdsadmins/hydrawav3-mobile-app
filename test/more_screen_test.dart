import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:hydrawav3/core/storage/preferences.dart';
import 'package:hydrawav3/core/theme/widgets/hw_primitives.dart';
import 'package:hydrawav3/features/auth/data/auth_remote_source.dart';
import 'package:hydrawav3/features/auth/domain/auth_models.dart';
import 'package:hydrawav3/features/auth/presentation/providers/auth_provider.dart';
import 'package:hydrawav3/features/auth/presentation/screens/select_organization_page.dart'
    show organizationProvider;
import 'package:hydrawav3/features/ble/domain/ble_device_model.dart';
import 'package:hydrawav3/features/ble/presentation/providers/ble_connection_provider.dart';
import 'package:hydrawav3/features/clients/presentation/providers/client_providers.dart';
import 'package:hydrawav3/features/practitioners/data/practitioner_repository.dart';
import 'package:hydrawav3/features/devices/presentation/providers/wifi_devices_provider.dart';
import 'package:hydrawav3/features/notifications/presentation/providers/notification_provider.dart';
import 'package:hydrawav3/features/payments/domain/plan_model.dart';
import 'package:hydrawav3/features/payments/presentation/providers/token_balance_provider.dart';
import 'package:hydrawav3/features/presets/presentation/providers/preset_provider.dart';
import 'package:hydrawav3/features/protocols/presentation/providers/protocol_provider.dart';
import 'package:hydrawav3/features/settings/presentation/screens/settings_screen.dart';

/// Stands in for the profile fetch the Edit-profile sheet makes on open, so
/// the test doesn't finish with a request still in flight.
class _FakeAuthSource implements AuthRemoteSource {
  @override
  Future<UserProfile> getProfile() async =>
      const UserProfile(id: '1', firstName: 'Marcus', lastName: 'Ellison');

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// Signed in to org 1 as the primary-account admin.
class _FakeAuth extends StateNotifier<AuthState> implements AuthNotifier {
  _FakeAuth()
      : super(const AuthState(
          isAuthenticated: true,
          isInitialized: true,
          selectedOrgId: '1',
          user: UserProfile(
            id: '1',
            firstName: 'Marcus',
            lastName: 'Ellison',
            roles: ['PRIMARY ACCOUNT - ADMIN'],
          ),
        ));

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// A fixed credit balance, with no polling.
class _FakeTokens extends StateNotifier<double?>
    implements TokenBalanceNotifier {
  _FakeTokens(super.v);

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// More mirrors the UI handoff's `renderMore` (app.js:1883). This pins the
/// section list and the rows inside each one, since the screen had drifted:
/// extra Library rows, legal spilled across five rows, a stray device-
/// registration group, and a missing "Add organization" button.
void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> pumpMore(WidgetTester tester,
      {List<Override> extra = const [], double width = 390, double height = 3600}) async {
    final prefs = await SharedPreferences.getInstance();
    // Tall surface so the whole screen lays out and every row is findable.
    tester.view.physicalSize = Size(width * 3, height * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          organizationProvider.overrideWith((ref) async => [
                {'id': 1, 'name': 'Miami Dolphins', 'description': 'NFL team'},
              ]),
          currentPlanProvider.overrideWith((ref) async => null),
          // Stub every network/BLE read the screen makes, so the test measures
          // structure and leaves no Dio clients or poll timers running.
          wifiDevicesByOrgProvider.overrideWith((ref) async => []),
          bleConnectionStatesProvider.overrideWith(
            (ref) => Stream.value(<String, BleConnectionStatus>{}),
          ),
          notificationsProvider.overrideWith((ref) async => []),
          protocolListProvider.overrideWith((ref) async => []),
          authRemoteSourceProvider.overrideWithValue(_FakeAuthSource()),
          ...extra,
        ],
        child: RepaintBoundary(
          key: _shotKey,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: ThemeData(brightness: Brightness.dark),
            home: const SettingsScreen(),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }

  testWidgets('renders the spec\'s sections in order', (tester) async {
    await pumpMore(tester);
    expect(tester.takeException(), isNull);

    for (final heading in [
      'More',
      'YOUR ORGANIZATION',
      'APPEARANCE',
      'PLAN',
      'LIBRARY & INTELLIGENCE',
      'UNITS',
      'SESSION DEFAULTS',
      'SETTINGS & SUPPORT',
    ]) {
      expect(find.text(heading), findsOneWidget, reason: heading);
    }
  });

  testWidgets('v7: Library has two rows, and what the tabs show is gone',
      (tester) async {
    await pumpMore(tester);

    expect(find.text('Protocol Library'), findsOneWidget);
    expect(find.text('Quick Presets'), findsOneWidget);
    for (final gone in [
      'AI Hub',
      'History',
      'LABS & INSIGHTS',
      'AI Mobility Report',
      'This Week',
      'Last Session',
      'Labs · Measure Breath',
      'Labs · Readiness Score',
      'Rental Economics',
    ]) {
      expect(find.text(gone), findsNothing, reason: gone);
    }

    // These had crept in as separate rows and belong elsewhere.
    expect(find.text('AI Reports'), findsNothing);
    expect(find.text('AI Chat'), findsNothing);
  });

  testWidgets('Settings & support carries Notifications and one legal row',
      (tester) async {
    await pumpMore(tester);

    expect(find.text('Edit profile'), findsOneWidget);
    expect(find.text('Change password'), findsOneWidget);
    expect(find.text('Notifications'), findsOneWidget);
    expect(find.text('Legal & licenses'), findsOneWidget);

    // Legal lives behind that one row, not spread across the group.
    expect(find.text('Privacy policy'), findsNothing);
    expect(find.text('Terms & conditions'), findsNothing);
    expect(find.text('Acknowledgements'), findsNothing);
    expect(find.text('Help & support'), findsNothing);
  });

  testWidgets('profile and password open as sheets, not screens',
      (tester) async {
    await pumpMore(tester);

    await tester.tap(find.text('Edit profile'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(tester.takeException(), isNull);
    // The spec opens these as sheets, not screens — that's the redirect under
    // test. (The profile fields sit behind a profile fetch, so this asserts
    // the surface, not the form.)
    expect(find.byType(HwSheet), findsOneWidget);
    expect(find.text('Edit profile'), findsWidgets);
  });

  testWidgets('organizations offer a way to add one', (tester) async {
    await pumpMore(tester);

    expect(find.text('Miami Dolphins'), findsOneWidget);
    await tester.tap(find.text('Switch'));
    await tester.pumpAndSettle();
    expect(find.text('Switch organization'), findsOneWidget);
    expect(find.text('Miami Dolphins'), findsNWidgets(2));
    expect(find.text('Add organization'), findsOneWidget);
  });

  testWidgets('Devices is a single card, registration lives inside it',
      (tester) async {
    await pumpMore(tester);

    expect(find.text('Unit Center'), findsOneWidget);
    expect(find.text('Device registration'), findsNothing);
  });

  testWidgets('Session defaults uses the spec\'s row copy', (tester) async {
    await pumpMore(tester);

    expect(find.text('Default protocol'), findsOneWidget);
    expect(find.text('Default session music'), findsOneWidget);
    expect(find.text('Session music'), findsNothing);
  });

  testWidgets('Resources & business, and Start here until opened',
      (tester) async {
    await pumpMore(tester);
    expect(find.text('RESOURCES & BUSINESS'), findsOneWidget);
    for (final row in [
      'Call Customer Support',
      'Business & Educational Resources',
      'START HERE',
      'Buy More Products',
    ]) {
      expect(find.text(row), findsOneWidget, reason: row);
    }
    // Hidden until they are ready: rentals and Coming online.
    expect(find.text('Client Rentals'), findsNothing);
    expect(find.text('COMING ONLINE'), findsNothing);
    expect(find.text('Breath Sync + Endurance Breathing'), findsNothing);
    expect(find.text('Mirror Placements'), findsNothing);
    expect(find.text('Calming Recipes'), findsNothing);
  });

  testWidgets('plan shows its price and presets their real count',
      (tester) async {
    await pumpMore(tester, extra: [
      currentPlanProvider.overrideWith((ref) async => const SubscriptionPlan(
            name: 'Sports plan',
            amount: 99,
            currency: 'usd',
            billingCycle: 'monthly',
          )),
      presetListProvider.overrideWith((ref) => Stream.value(const [])),
    ]);
    expect(find.text(r'Sports plan · $99/month'), findsOneWidget);
    expect(find.text('0 saved one-tap setups'), findsOneWidget);
    expect(find.text('3 saved one-tap setups'), findsNothing);
  });

  testWidgets('role card, Team for the admin, and the credits left',
      (tester) async {
    await pumpMore(tester, extra: [
      authStateProvider.overrideWith((ref) => _FakeAuth()),
      tokenBalanceProvider.overrideWith((ref) => _FakeTokens(27.5)),
    ]);
    expect(find.text('Main admin'), findsOneWidget);
    expect(find.text('Full control across every organization'), findsOneWidget);
    expect(find.text('27.5 credits left'), findsOneWidget);
    expect(find.text('Team'), findsOneWidget);
    // Signed in, the screen's history/stat reads start retry timers; let
    // them run out before the test ends.
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
  });

  testWidgets('lays out on a tablet', (tester) async {
    await pumpMore(tester, width: 834);
    expect(tester.takeException(), isNull);
    expect(find.text('RESOURCES & BUSINESS'), findsOneWidget);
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
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => Directory.systemTemp.path);
    Future<void> shot(String name) async {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pump(const Duration(milliseconds: 300));
      final ro = tester
          .renderObject<RenderRepaintBoundary>(find.byKey(_shotKey));
      await tester.runAsync(() async {
        final img = await ro.toImage(pixelRatio: 1);
        final d = await img.toByteData(format: ui.ImageByteFormat.png);
        File('$dir/$name.png').writeAsBytesSync(d!.buffer.asUint8List());
      });
    }

    await pumpMore(tester, height: 2500, extra: [
      authStateProvider.overrideWith((ref) => _FakeAuth()),
      tokenBalanceProvider.overrideWith((ref) => _FakeTokens(27.5)),
      presetListProvider.overrideWith((ref) => Stream.value(const [])),
      clientListProvider.overrideWith((ref) async => const []),
      practitionersByOrgProvider.overrideWith((ref, id) async => const []),
      organizationProvider.overrideWith((ref) async => [
            {'id': 1, 'name': 'Gulf Coast Tarpons', 'description': 'Pro Football'},
            {'id': 2, 'name': 'Northgate Ironworks'},
          ]),
      currentPlanProvider.overrideWith((ref) async => const SubscriptionPlan(
            name: 'Sports plan',
            amount: 99,
            currency: 'usd',
            billingCycle: 'monthly',
          )),
    ]);
    await shot('more');
    await tester.tap(find.text('Switch'));
    await tester.pumpAndSettle();
    await shot('more_switch');
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
  });
}

final _shotKey = GlobalKey();
