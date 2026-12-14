import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:hydrawav3/core/router/route_names.dart';
import 'package:hydrawav3/core/storage/preferences.dart';
import 'package:hydrawav3/features/auth/domain/auth_models.dart';
import 'package:hydrawav3/features/auth/presentation/providers/auth_provider.dart';
import 'package:hydrawav3/features/clients/domain/client_model.dart';
import 'package:hydrawav3/features/clients/presentation/providers/client_providers.dart';
import 'package:hydrawav3/features/clients/presentation/screens/users_screen.dart';
import 'package:hydrawav3/features/devices/domain/device_model.dart';
import 'package:hydrawav3/features/devices/presentation/providers/players_provider.dart';
import 'package:hydrawav3/features/devices/presentation/providers/wifi_devices_provider.dart';
import 'package:hydrawav3/features/history/data/history_remote_source.dart';
import 'package:hydrawav3/features/history/data/history_repository.dart';
import 'package:hydrawav3/features/history/domain/session_history_model.dart';
import 'package:hydrawav3/features/history/presentation/screens/session_detail_screen.dart';
import 'package:hydrawav3/features/notifications/presentation/providers/notification_provider.dart';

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

/// Pages of the whole organization: the first two hold nobody's of ours.
class _FakeRepo implements HistoryRepository {
  final List<List<SessionHistoryItem>> pages;
  final asked = <int>[];
  _FakeRepo(this.pages);

  @override
  Future<IntakePage> getAllSessions(String organizationId,
      {int page = 1, int perPage = 10}) async {
    asked.add(page);
    return IntakePage(
      items: pages[page - 1],
      hasNextPage: page < pages.length,
      total: 0,
      totalPages: pages.length,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

SessionHistoryItem _s(String id, DateTime at,
        {String? client, String answer = '', String by = '7'}) =>
    SessionHistoryItem(
      id: id,
      clientId: client,
      clientType: client == null ? 'guest' : 'client',
      createdAt: at,
      createdBy: by,
      protocols: [
        HistoryProtocol(
          protocol: 'Performance Activation',
          protocolId: 'p1',
          duration: 540,
          deviceName: 'AA:BB:CC:DD:EE:FF',
          questionAnswers: [
            if (answer.isNotEmpty)
              HistoryQuestionAnswer(question: 'Did it help?', answer: answer),
          ],
        ),
      ],
    );

const _clients = [
  Client(id: 'c1', clientName: 'Grant Okafor', sport: 'Football', jerseyNumber: 74),
  Client(id: 'c2', clientName: 'Jaylen Brooks', sport: 'Football', jerseyNumber: 7),
  Client(id: 'c3', clientName: 'Efe Adeyemi', sport: 'Football'),
];

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  final now = DateTime.now();
  // noon-safe: never crosses midnight
  final today = DateTime(now.year, now.month, now.day, 0, 5);
  final sessions = [
    _s('a', today, client: 'c2', answer: 'Yes'),
    _s('b', today, answer: 'No'),
    _s('c', today.subtract(const Duration(days: 2)), client: 'c3'),
    _s('d', today.subtract(const Duration(days: 30)), client: 'c3'),
  ];

  Future<ProviderContainer> pump(WidgetTester tester, Widget home,
      {HistoryRepository? repo}) async {
    final fonts = Platform.environment['ROBOTO_DIR'];
    if (fonts != null) {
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
    }
    final prefs = await SharedPreferences.getInstance();
    tester.view.physicalSize = const Size(780, 1688);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final router = GoRouter(initialLocation: '/t', routes: [
      GoRoute(path: '/t', builder: (_, __) => home),
      GoRoute(
          path: RoutePaths.devices,
          builder: (_, __) => const Scaffold(body: Text('SESSION TAB'))),
    ]);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        authStateProvider.overrideWith((ref) => _FakeAuth()),
        clientListProvider.overrideWith((ref) async => _clients),
        allSessionsProvider.overrideWith((ref) async => sessions),
        historyRepositoryProvider
            .overrideWithValue(repo ?? _FakeRepo([sessions])),
        orgSportsProvider.overrideWith((ref) async => const []),
        unreadNotificationCountProvider.overrideWith((ref) => 0),
        wifiDevicesByOrgProvider.overrideWith((ref) async => const [
              DeviceInfo(name: 'Bench unit', macAddress: 'AA:BB:CC:DD:EE:FF')
            ]),
      ],
      child: MaterialApp.router(
        theme: ThemeData.dark(),
        routerConfig: router,
        builder: (context, child) => RepaintBoundary(child: child),
      ),
    ));
    for (var k = 0; k < 5; k++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    return ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));
  }

  Future<void> shot(WidgetTester tester, String name) async {
    final dir = Platform.environment['SHOTS'];
    if (dir == null) return;
    final ro = tester.renderObject<RenderRepaintBoundary>(
        find.byType(RepaintBoundary).first);
    await tester.runAsync(() async {
      final img = await ro.toImage(pixelRatio: 1);
      final d = await img.toByteData(format: ui.ImageByteFormat.png);
      File('$dir/$name.png').writeAsBytesSync(d!.buffer.asUint8List());
    });
  }

  testWidgets('roster: numbers, groups, last session, Guest', (tester) async {
    await pump(tester, const UsersScreen());
    await shot(tester, 'clients');
    tester.takeException(); // the test font overflows the header
    expect(find.text('NOT YET TODAY'), findsOneWidget);
    expect(find.text('HAD A SESSION TODAY'), findsOneWidget);
    expect(find.text('No sessions yet'), findsOneWidget);
    expect(find.text('Last · Performance Activation · Today 12:05 am'),
        findsOneWidget);
    // 1 today, 2 not yet, 2 this week (Guest's and the month-old one are out)
    String tile(String label) => tester
        .widgetList<Text>(find.descendant(
            of: find
                .ancestor(of: find.text(label), matching: find.byType(Column))
                .first,
            matching: find.byType(Text)))
        .first
        .data!;
    expect(tile('Had a session today'), '1');
    expect(tile('Not yet today'), '2');
    expect(tile('Sessions this week'), '2');
    expect(find.text('1 session'), findsOneWidget); // Guest
  });

  testWidgets('play opens Session with that client picked', (tester) async {
    final c = await pump(tester, const UsersScreen());
    tester.takeException();
    final play = find.bySemanticsLabel('Start a session for Grant Okafor');
    expect(play, findsOneWidget);
    await tester.tap(play);
    for (var k = 0; k < 4; k++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    tester.takeException();
    expect(find.text('SESSION TAB'), findsOneWidget);
    expect(c.read(selectedClientProvider)?.id, 'c1');
    expect(c.read(sessionClientModeProvider), ClientMode.client);
  });

  testWidgets('Guest row opens History on Guest sessions', (tester) async {
    await pump(tester, const UsersScreen());
    tester.takeException();
    await tester.ensureVisible(find.text('Guest'));
    await tester.tap(find.text('Guest'));
    for (var k = 0; k < 4; k++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    tester.takeException();
    expect(find.text('1 session · newest first'), findsOneWidget);
    expect(find.text('Check-in · no'), findsOneWidget);
    expect(find.text('Check-in · yes'), findsNothing);
  });

  testWidgets('History: day headings, 12-hour time, check-in', (tester) async {
    await pump(tester, const UsersScreen());
    tester.takeException();
    await tester.tap(find.text('History'));
    for (var k = 0; k < 4; k++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    await shot(tester, 'history');
    tester.takeException();
    expect(find.text('4 sessions · newest first'), findsOneWidget);
    expect(find.text('TODAY'), findsOneWidget);
    expect(find.text('Performance Activation · 12:05 am'), findsWidgets);
    expect(find.text('Check-in · yes'), findsOneWidget);
    expect(find.text('Check-in · no'), findsOneWidget);
  });

  testWidgets('session detail: run again, unit name, not answered',
      (tester) async {
    await pump(
        tester, SessionDetailScreen(sessionId: 'c', item: sessions[2]));
    await shot(tester, 'detail');
    expect(find.text('Run again for Efe'), findsOneWidget);
    expect(find.text('Bench unit'), findsOneWidget);
    expect(find.text('AA:BB:CC:DD:EE:FF'), findsNothing);
    expect(find.text('Not answered.'), findsOneWidget);
    await tester.tap(find.text('Use for another client'));
    await tester.pumpAndSettle();
    await shot(tester, 'detail_who');
    expect(find.text('Use this setup for who?'), findsOneWidget);
    expect(find.text('Grant Okafor'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'jay');
    await tester.pumpAndSettle();
    expect(find.text('Grant Okafor'), findsNothing);
    expect(find.text('Jaylen Brooks'), findsOneWidget);
  });

  test('History keeps loading until this practitioner\'s sessions turn up',
      () async {
    final repo = _FakeRepo([
      [_s('x', now, by: '9')],
      [_s('y', now, by: '9')],
      [_s('z', now)],
    ]);
    final c = ProviderContainer(overrides: [
      authStateProvider.overrideWith((ref) => _FakeAuth()),
      historyRepositoryProvider.overrideWithValue(repo),
    ]);
    addTearDown(c.dispose);
    c.listen(historyPagingProvider, (_, __) {});
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(repo.asked, [1, 2, 3]);
    expect(c.read(historyPagingProvider).items.single.id, 'z');
    expect(c.read(historyPagingProvider).hasMore, isFalse);
  });

  test('day and clock words', () {
    final n = DateTime(2026, 12, 10, 9);
    expect(dayLabel(DateTime(2026, 12, 10), now: n), 'Today');
    expect(dayLabel(DateTime(2026, 12, 9, 23), now: n), 'Yesterday');
    expect(dayLabel(DateTime(2026, 12, 8), now: n), 'Tue 8 Dec');
    expect(dayLabel(DateTime(2025, 12, 8), now: n), 'Mon 8 Dec 2025');
    expect(clockLabel(DateTime(2026, 1, 1, 14, 5)), '2:05 pm');
    expect(clockLabel(DateTime(2026, 1, 1, 0, 5)), '12:05 am');
  });
}
