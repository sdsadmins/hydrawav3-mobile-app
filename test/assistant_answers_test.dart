import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:hydrawav3/core/network/connectivity_service.dart';
import 'package:hydrawav3/core/router/route_names.dart';
import 'package:hydrawav3/core/storage/preferences.dart';
import 'package:hydrawav3/features/assistant/data/assistant_chat_remote_source.dart';
import 'package:hydrawav3/features/assistant/data/rag_chat_history_repository.dart';
import 'package:hydrawav3/features/assistant/domain/assistant_ask.dart';
import 'package:hydrawav3/features/assistant/domain/assistant_chat_models.dart';
import 'package:hydrawav3/features/assistant/presentation/screens/assistant_screen.dart';
import 'package:hydrawav3/features/assistant/presentation/widgets/assistant_plan.dart';
import 'package:hydrawav3/features/devices/presentation/providers/session_plan_provider.dart';
import 'package:hydrawav3/features/session_coach/data/coach_plan_store.dart';
import 'package:hydrawav3/features/session_coach/domain/session_coach_models.dart';
import 'package:hydrawav3/features/auth/domain/auth_models.dart';
import 'package:hydrawav3/features/auth/presentation/providers/auth_provider.dart';
import 'package:hydrawav3/features/clients/domain/client_model.dart';
import 'package:hydrawav3/features/clients/presentation/providers/client_providers.dart';
import 'package:hydrawav3/features/devices/domain/device_model.dart';
import 'package:hydrawav3/features/devices/presentation/providers/wifi_devices_provider.dart';
import 'package:hydrawav3/features/history/data/history_repository.dart';
import 'package:hydrawav3/features/history/domain/session_history_model.dart';
import 'package:hydrawav3/features/home/presentation/widgets/hub_modules.dart';
import 'package:hydrawav3/features/protocols/presentation/providers/protocol_provider.dart';

class _FakeAuth extends StateNotifier<AuthState> implements AuthNotifier {
  _FakeAuth()
      : super(const AuthState(
          isAuthenticated: true,
          isInitialized: true,
          selectedOrgId: '1',
          user: UserProfile(id: '7', firstName: 'Marcus'),
        ));
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeChat implements AssistantChatRemoteSource {
  final asked = <String>[];
  AssistantChatReply next = const AssistantChatReply(reply: 'From the server');
  @override
  Future<AssistantChatReply> send({
    required String message,
    String? sessionId,
    String? threadId,
    Map<String, dynamic>? slots,
  }) async {
    asked.add(message);
    return next;
  }
}

class _FakeRag implements RagChatHistoryRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<String?>.value();
}

const _malik = Client(id: 'c1', clientName: 'Malik Carter');
const _jaylen = Client(id: 'c2', clientName: 'Jaylen Brooks');

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  const people = [_malik, _jaylen];
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day, 0, 5);
  final sessions = [
    SessionHistoryItem(
      id: 's1',
      clientId: 'c1',
      clientType: 'client',
      createdAt: today,
      protocols: const [
        HistoryProtocol(
            protocol: 'Deep Relaxation', macAddress: 'AA:BB:CC:DD:EE:FF'),
      ],
    ),
  ];

  group('readAsk', () {
    AskKind? kind(String s) => readAsk(s, people)?.kind;
    test('the questions it answers', () {
      expect(kind('What did I run for Malik last time?'), AskKind.lastSession);
      expect(readAsk('What did I run for Malik last time?', people)!.client,
          _malik);
      expect(kind('Who still needs a session today?'), AskKind.whoNeeds);
      expect(kind('Does Jaylen still need a session today?'), AskKind.oneNeeds);
      expect(kind('Where do I place the pads for lower back discomfort?'),
          AskKind.pads);
      expect(kind('Where do the pads go for a tight hamstring?'), AskKind.pads);
      expect(kind('Where do I place the pads for Malik’s lower back?'),
          AskKind.pads);
      expect(kind('How do I use the app?'), AskKind.tour);
    });
    test('everything else goes to the server', () {
      expect(kind('What suits a tight hamstring?'), isNull);
      expect(kind('Can I run two units at once?'), isNull);
      expect(kind('Where do I place the pads?'), isNull);
    });
    test('a placement question with a safety word goes to the server', () {
      for (final s in [
        'pads for lower back pain',
        'where do I place pads on the knee after surgery',
        'pads for lower back, I have a pacemaker',
        'pads for my numb foot',
        'pad placement for a strained calf',
      ]) {
        expect(kind(s), isNull, reason: s);
      }
    });
  });

  test('the server’s open question is read', () {
    final r = AssistantChatReply.fromJson(const {
      'reply': 'An answer.',
      'followUp': 'Any numbness or tingling?',
      'needs': 'safetyNumb',
    });
    expect(r.followUp, 'Any numbness or tingling?');
    expect(r.isAsking, isTrue);
    expect(AssistantChatReply.fromJson(const {'reply': 'x'}).isAsking, isFalse);
  });

  Future<(ProviderContainer, _FakeChat)> pump(WidgetTester tester) async {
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
    final chat = _FakeChat();
    tester.view.physicalSize = const Size(780, 1500);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        authStateProvider.overrideWith((ref) => _FakeAuth()),
        isOnlineProvider.overrideWithValue(true),
        assistantChatRemoteSourceProvider.overrideWithValue(chat),
        ragChatHistoryRepositoryProvider.overrideWithValue(_FakeRag()),
        clientListProvider.overrideWith((ref) async => people),
        allSessionsProvider.overrideWith((ref) async => sessions),
        clientHistoryProvider.overrideWith((ref, id) async =>
            [for (final s in sessions) if (s.clientId == id) s]),
        protocolListProvider.overrideWith((ref) async => []),
        hubPairedDevicesProvider.overrideWith((ref) => Stream.value([])),
        wifiDevicesByOrgProvider.overrideWith((ref) async => const [
              DeviceInfo(name: 'Bench unit', macAddress: 'AA:BB:CC:DD:EE:FF')
            ]),
      ],
      child: MaterialApp.router(
        theme: ThemeData.dark(),
        builder: (context, child) => RepaintBoundary(child: child),
        routerConfig: GoRouter(initialLocation: '/t', routes: [
          GoRoute(path: '/t', builder: (_, __) => const AssistantScreen()),
          GoRoute(
              path: RoutePaths.devices,
              builder: (_, __) => const Scaffold(body: Text('SESSION TAB'))),
        ]),
      ),
    ));
    await tester.pumpAndSettle();
    return (
      ProviderScope.containerOf(tester.element(find.byType(Scaffold).first)),
      chat
    );
  }

  Future<void> ask(WidgetTester tester, String q) async {
    await tester.enterText(find.byType(TextField), q);
    await tester.testTextInput.receiveAction(TextInputAction.send);
    for (var k = 0; k < 12; k++) {
      await tester.pump(const Duration(milliseconds: 150));
    }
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

  testWidgets('who needs a session: play opens Session with them picked',
      (tester) async {
    final (c, chat) = await pump(tester);
    await shot(tester, 'assistant');
    await ask(tester, 'Who still needs a session today?');
    await shot(tester, 'assistant_who');
    expect(chat.asked, isEmpty);
    expect(
        find.text('1 of 2 still needs a session today. Tap play to set one '
            'up.'),
        findsOneWidget);
    // the opening view and the dock are gone
    expect(find.text('Prep a client'), findsNothing);
    await tester
        .tap(find.bySemanticsLabel('Start a session for Jaylen Brooks'));
    await tester.pumpAndSettle();
    expect(find.text('SESSION TAB'), findsOneWidget);
    expect(c.read(selectedClientProvider), _jaylen);
  });

  testWidgets('last session comes back with its units and Load',
      (tester) async {
    final (c, chat) = await pump(tester);
    await ask(tester, 'What did I run for Malik last time?');
    await shot(tester, 'assistant_last');
    expect(chat.asked, isEmpty);
    expect(find.text('BENCH UNIT'), findsOneWidget);
    expect(find.text('Deep Relaxation'), findsOneWidget);
    expect(find.text('Past week'), findsNothing); // only one this week
    await tester.tap(find.text('Load this session'));
    await tester.pumpAndSettle();
    // no unit is connected here, so it only takes you there
    expect(find.text('SESSION TAB'), findsOneWidget);
    expect(find.text('Connect a unit first, then tap Load'), findsOneWidget);
    expect(c.read(selectedClientProvider), _malik);
  });

  testWidgets('someone with no session yet; then a name to pick',
      (tester) async {
    await pump(tester);
    await ask(tester, 'What did I run for Jaylen last time?');
    expect(find.text('Jaylen has not had a session yet.'), findsOneWidget);
    expect(find.text('Set up a session for Jaylen'), findsOneWidget);
    await ask(tester, 'What did I run for this client last time?');
    expect(find.text('Which client?'), findsOneWidget);
  });

  testWidgets('a safety question from the server is shown, and its answer '
      'goes back to the server', (tester) async {
    final (_, chat) = await pump(tester);
    chat.next = AssistantChatReply.fromJson(const {
      'reply': 'An answer.',
      'followUp': 'Any numbness or tingling?',
      'needs': 'safetyNumb',
    });
    await ask(tester, 'my back is tight');
    expect(find.text('An answer.'), findsOneWidget);
    expect(find.text('Any numbness or tingling?'), findsOneWidget);
    await ask(tester, 'no, place it on my back');
    expect(chat.asked, ['my back is tight', 'no, place it on my back']);
  });

  group('several people', () {
    List<String> lines(String s, [Map<String, List<String>> pos = const {}]) => [
          for (final l in planLines(planParts(s), people, pos))
            '${l.client.id} ${l.area.hasMatch('hamstring') ? 'ham' : 'calf'}',
        ];
    test('one line per person and body area', () {
      expect(lines('Malik hamstring, Jaylen calf'), ['c1 ham', 'c2 calf']);
      expect(lines('Malik hamstring and Malik calf'), ['c1 ham', 'c1 calf']);
      expect(lines('Malik hamstring, Malik hamstring'), isEmpty);
      expect(lines('Malik hamstring'), isEmpty);
      expect(
          lines('Malik hamstring, my linebacker calf', {
            'c2': ['Linebackers']
          }),
          ['c1 ham', 'c2 calf']);
    });
    test('a safety word goes to the server', () {
      expect(planParts('Malik hamstring pain, Jaylen calf'), isEmpty);
    });
  });

  testWidgets('a plan sets one unit per line, only when tapped',
      (tester) async {
    late ProviderContainer c;
    tester.view.physicalSize = const Size(780, 1500);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    AssistantPlanLine line(Client who, String area) => AssistantPlanLine(
          client: who,
          areaId: area,
          areaName: area,
          goal: kSupportRecovery,
          set: CoachSet(id: 's-$area', name: 'Set 1', muscles: const []),
          protocol: CoachProtocolRef(id: 'p-$area', name: 'Protocol $area'),
        );
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(ProviderScope(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      child: MaterialApp.router(
        routerConfig: GoRouter(initialLocation: '/t', routes: [
          GoRoute(
            path: '/t',
            builder: (_, __) => Scaffold(
              body: Consumer(builder: (context, ref, _) {
                c = ProviderScope.containerOf(context);
                return AssistantPlanAnswer(
                  lines: [line(_malik, 'Hamstring'), line(_jaylen, 'Calf')],
                  units: const [(id: 'u1', name: 'Unit 1')],
                  missing: const ['Sam'],
                );
              }),
            ),
          ),
          GoRoute(
              path: RoutePaths.devices,
              builder: (_, __) => const Scaffold(body: Text('SESSION TAB'))),
        ]),
      ),
    ));
    expect(find.text('One plan, 1 unit'), findsOneWidget);
    expect(find.text('1 more needs a free unit.'), findsOneWidget);
    expect(find.text('No pad placement yet for Sam.'), findsOneWidget);
    expect(c.read(assistantPlanRequestProvider), isNull);
    await tester.tap(find.text('Set these up'));
    await tester.pumpAndSettle();
    expect(find.text('SESSION TAB'), findsOneWidget);
    final plan = c.read(assistantPlanRequestProvider)!;
    expect(plan.single.sets.single.unitId, 'u1');
    expect(plan.single.bodyPartName, 'Hamstring');
    expect(c.read(unitClientProvider)['u1']!.client, _malik);
  });
}
