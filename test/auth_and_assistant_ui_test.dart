import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:hydrawav3/core/storage/preferences.dart';
import 'package:hydrawav3/features/assistant/presentation/widgets/assistant_welcome_panel.dart';
import 'package:hydrawav3/features/auth/domain/auth_models.dart';
import 'package:hydrawav3/features/auth/presentation/providers/auth_provider.dart';
import 'package:hydrawav3/features/auth/presentation/screens/login_screen.dart';
import 'package:hydrawav3/features/auth/presentation/screens/onboarding_screen.dart';
import 'package:hydrawav3/features/auth/presentation/screens/select_organization_page.dart';
import 'package:hydrawav3/features/clients/domain/client_model.dart';
import 'package:hydrawav3/features/clients/presentation/providers/client_providers.dart';
import 'package:hydrawav3/features/history/data/history_repository.dart';
import 'package:hydrawav3/features/history/domain/session_history_model.dart';
import 'package:hydrawav3/features/home/presentation/widgets/hub_modules.dart';
import 'package:hydrawav3/features/payments/presentation/providers/token_balance_provider.dart';
import 'package:hydrawav3/features/protocols/presentation/providers/protocol_provider.dart';
import 'package:hydrawav3/features/splash/presentation/screens/splash_screen.dart';

class _FakeAuth extends StateNotifier<AuthState> implements AuthNotifier {
  _FakeAuth({String orgType = 'CLINIC'})
      : super(AuthState(
          isAuthenticated: true,
          isInitialized: true,
          selectedOrgId: '1',
          user: UserProfile(
            id: '7',
            firstName: 'Marcus',
            lastName: 'Ellison',
            organizationType: orgType,
          ),
        ));
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeTokens extends StateNotifier<double?>
    implements TokenBalanceNotifier {
  _FakeTokens(super.v);
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// The v6 sign-in family (splash, login, organization picker, onboarding)
/// and the Assistant's opening panel lay out on phone and tablet, show the
/// prototype's structure, and keep their existing behaviour.
void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> sized(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size * 2;
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
  }

  for (final size in [const Size(320, 760), const Size(834, 1112)]) {
    final tag = size.width > 600 ? 'tablet' : 'phone';

    testWidgets('login: v6 card, same logo, no BETA, same checks ($tag)',
        (tester) async {
      await sized(tester, size);
      await tester.pumpWidget(
          const ProviderScope(child: MaterialApp(home: LoginScreen())));
      await tester.pump(const Duration(seconds: 1));
      // no BETA badge: the stores reject apps marked beta
      expect(find.text('BETA'), findsNothing);
      expect(find.text('Practitioner sign in'), findsOneWidget);
      expect(find.text('Username'), findsOneWidget);
      expect(find.text('Password'), findsOneWidget);
      expect(find.text('Create account'), findsOneWidget);
      expect(find.text('Forgot password'), findsOneWidget);
      await tester.ensureVisible(find.text('Sign in'));
      await tester.tap(find.text('Sign in'));
      await tester.pump();
      expect(find.text('Required'), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    });

    testWidgets('organization picker and create form ($tag)', (tester) async {
      await sized(tester, size);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          authStateProvider.overrideWith((ref) => _FakeAuth()),
          organizationProvider.overrideWith((ref) async => [
                {'id': 1, 'name': 'Gulf Coast Tarpons', 'address': 'Tampa, FL'},
                {'id': 2, 'name': 'Northgate Ironworks'},
              ]),
        ],
        child: const MaterialApp(home: SelectOrganizationPage()),
      ));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('SELECT ORGANIZATION'), findsOneWidget);
      expect(find.text('Gulf Coast Tarpons'), findsOneWidget);
      expect(find.text('Tampa, FL'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(ProviderScope(
        key: const ValueKey('empty'),
        overrides: [
          authStateProvider.overrideWith((ref) => _FakeAuth()),
          organizationProvider.overrideWith((ref) async => []),
        ],
        child: const MaterialApp(home: SelectOrganizationPage()),
      ));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('CREATE YOUR ORGANIZATION'), findsOneWidget);
      await tester.ensureVisible(find.text('Create organization'));
      await tester.tap(find.text('Create organization'));
      await tester.pump();
      expect(find.text('Organization name is required.'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('onboarding: heading and step line ($tag)', (tester) async {
      await sized(tester, size);
      await tester.pumpWidget(
          const ProviderScope(child: MaterialApp(home: OnboardingScreen())));
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('PRACTITIONER ONBOARDING'), findsOneWidget);
      expect(find.text('Step 1 of 4 · Practitioner'), findsOneWidget);
      expect(find.text('Continue'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('splash shows the tagline and releases after its minimum',
      (tester) async {
    late WidgetRef wref;
    await tester.pumpWidget(ProviderScope(
      child: MaterialApp(
        home: Consumer(builder: (context, ref, _) {
          wref = ref;
          return const SplashScreen();
        }),
      ),
    ));
    await tester.pump();
    expect(find.text('Performance-First. Recovery-Next.'), findsOneWidget);
    expect(wref.read(splashHoldProvider), isTrue);
    await tester.pump(const Duration(milliseconds: 1600));
    expect(wref.read(splashHoldProvider), isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  Future<List<String>> pumpPanel(WidgetTester tester,
      {required bool university, Size size = const Size(390, 1400)}) async {
    final prefs = await SharedPreferences.getInstance();
    final taps = <String>[];
    final today = DateTime.now();
    await sized(tester, size);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        authStateProvider.overrideWith((ref) =>
            _FakeAuth(orgType: university ? 'UNIVERSITY' : 'CLINIC')),
        tokenBalanceProvider.overrideWith((ref) => _FakeTokens(27.5)),
        clientListProvider.overrideWith((ref) async => const [
              Client(id: 'c1', clientName: 'Malik Carter'),
              Client(id: 'c2', clientName: 'Jaylen Brooks'),
            ]),
        allSessionsProvider.overrideWith((ref) async => [
              SessionHistoryItem(
                id: 's1',
                clientId: 'c1',
                clientType: 'client',
                createdAt: today,
                protocols: const [
                  HistoryProtocol(protocol: 'Performance Activation'),
                ],
              ),
              SessionHistoryItem(
                id: 's0',
                clientType: 'guest',
                createdAt: today,
              ),
            ]),
        protocolListProvider.overrideWith((ref) async => []),
        hubPairedDevicesProvider.overrideWith((ref) => Stream.value([])),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(children: [
              AssistantWelcomePanel(onAsk: taps.add),
              AssistantDock(
                university: university,
                onPrepUser: () => taps.add('prep'),
                onRecovery: () => taps.add('recovery'),
                onFindPads: () => taps.add('pads'),
              ),
            ]),
          ),
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 500));
    return taps;
  }

  testWidgets('assistant opening: greeting, today, questions, dock',
      (tester) async {
    final taps = await pumpPanel(tester, university: false);
    await tester.pump(const Duration(seconds: 1));
    expect(find.textContaining('Marcus'), findsOneWidget);
    // v7: the greeting stands alone, no stats line and no start button
    expect(find.text('▶  Start a session'), findsNothing);
    expect(find.text('TODAY'), findsOneWidget);
    expect(find.text('1'), findsOneWidget); // Jaylen
    expect(find.text('client still needs a session'), findsOneWidget);
    // plenty of credits left, so they are not a fact worth acting on
    expect(find.textContaining('credits'), findsNothing);
    expect(find.text('TRY ASKING'), findsOneWidget);
    await tester.tap(find.text('client still needs a session'));
    await tester.tap(find.text('How do I use the app?'));
    expect(taps, ['Who still needs a session today?', 'How do I use the app?']);
    taps.clear();

    // the dock: the last person, then what the Assistant does
    expect(find.text('Malik'), findsOneWidget);
    expect(find.text('Jaylen'), findsNothing);
    await tester.tap(find.text('Prep a client'));
    await tester.ensureVisible(find.text('Prep the squad'));
    await tester.pump();
    await tester.tap(find.text('Prep the squad'));
    await tester.pump();
    expect(find.text('Available on team accounts.'), findsOneWidget);
    await tester.tap(find.text('Recovery'));
    await tester.ensureVisible(find.text('Find pad placements'));
    await tester.pump();
    await tester.tap(find.text('Find pad placements'));
    expect(taps, ['prep', 'recovery', 'pads']);
    expect(find.text('Past sessions'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('assistant opening on a tablet stays in the reading column',
      (tester) async {
    await pumpPanel(tester, university: true, size: const Size(834, 1400));
    final q = tester.getSize(find
        .ancestor(
            of: find.text('How do I use the app?'),
            matching: find.byType(Container))
        .first);
    expect(q.width, lessThanOrEqualTo(680));
    expect(tester.takeException(), isNull);
  });
}
