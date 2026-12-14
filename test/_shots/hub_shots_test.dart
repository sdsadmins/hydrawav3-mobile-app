// Renders the Hub at phone size (390x844) to PNGs for a side-by-side check
// against the v7 prototype. Not part of the normal suite:
//   flutter test test/_shots/hub_shots_test.dart --dart-define=SHOTS_DIR=<dir>
@Tags(['shots'])
library;

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:hydrawav3/features/history/domain/session_history_model.dart';
import 'package:hydrawav3/features/clients/domain/client_model.dart';
import 'package:hydrawav3/features/devices/presentation/providers/players_provider.dart';
import 'package:hydrawav3/features/devices/domain/device_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hydrawav3/core/router/route_names.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:hydrawav3/core/network/connectivity_service.dart';
import 'package:hydrawav3/core/storage/preferences.dart';
import 'package:hydrawav3/core/storage/local_db.dart';
import 'package:hydrawav3/features/ble/domain/ble_device_model.dart';
import 'package:hydrawav3/features/ble/presentation/providers/ble_connection_provider.dart';
import 'package:hydrawav3/features/session/presentation/providers/busy_devices_provider.dart';
import 'package:hydrawav3/core/theme/app_theme.dart';
import 'package:hydrawav3/features/auth/data/auth_repository.dart';
import 'package:hydrawav3/features/auth/domain/auth_models.dart';
import 'package:hydrawav3/features/auth/presentation/providers/auth_provider.dart';
import 'package:hydrawav3/features/clients/presentation/providers/client_providers.dart';
import 'package:hydrawav3/features/devices/presentation/providers/wifi_devices_provider.dart';
import 'package:hydrawav3/features/history/data/history_repository.dart';
import 'package:hydrawav3/features/home/presentation/screens/hub_screen.dart';
import 'package:hydrawav3/features/home/presentation/widgets/hub_modules.dart';
import 'package:hydrawav3/features/home/presentation/providers/hub_prefs_provider.dart';
import 'package:hydrawav3/features/notifications/presentation/providers/notification_provider.dart';
import 'package:hydrawav3/features/performance_protocols/presentation/providers/performance_catalog_providers.dart';
import 'package:hydrawav3/features/protocols/domain/protocol_model.dart';
import 'package:hydrawav3/features/performance_protocols/domain/performance_models.dart';
import 'package:hydrawav3/features/protocols/presentation/providers/protocol_provider.dart';
import 'package:hydrawav3/features/session_coach/domain/session_coach_models.dart';
import 'package:hydrawav3/features/session_coach/presentation/widgets/coach_body_view.dart';

const _shotsDir = String.fromEnvironment('SHOTS_DIR', defaultValue: 'build/shots');

Future<void> _loadFonts() async {
  const fonts = String.fromEnvironment('FONTS_DIR');
  final dir = Directory(fonts);
  final roboto = FontLoader('Roboto');
  for (final w in ['regular', 'medium', 'bold', 'black', 'light']) {
    final f = File('${dir.path}/roboto-$w.ttf');
    if (f.existsSync()) {
      roboto.addFont(Future.value(ByteData.sublistView(f.readAsBytesSync())));
    }
  }
  await roboto.load();
}

class _DemoAuth extends AuthNotifier {
  _DemoAuth(Ref ref) : super(ref.read(authRepositoryProvider), ref) {
    // ignore: invalid_use_of_protected_member
    state = const AuthState(
      isAuthenticated: true,
      isInitialized: true,
      user: UserProfile(firstName: 'Marcus', lastName: 'Ellis'),
      selectedOrgName: 'Gulf Coast Tarpons',
    );
  }
}

const _tags = [
  GoalTagOption(id: 'g1', name: 'Performance & Readiness'),
  GoalTagOption(id: 'g2', name: 'Recovery & Restoration'),
  GoalTagOption(id: 'g3', name: 'Comfort & Mobility'),
  GoalTagOption(id: 'g4', name: 'Calm & Balance'),
];

ProtocolCycle _cy(String l, String r) => ProtocolCycle(
    leftFunction: l, rightFunction: r, durationSeconds: 9, hotPwm: 90, coldPwm: 250);

/// v7 demo `perfActivation`: Hot Pack 9 · Swirling Motion 3 · Energizing 3.
final _phaseProtos = [
  Protocol(
      id: 's1',
      templateName: 'Hot Pack',
      description: 'Comforting warmth that helps awaken tissues and '
          'encourage circulation. Ideal before movement.',
      cycles: [_cy('leftHotRed', 'rightHotRed')],
      apiTotalDurationSeconds: 240),
  Protocol(
      id: 's2',
      templateName: 'Swirling Motion',
      description: 'A unique mixing sensation designed to support fluid '
          'movement and a sense of ease.',
      cycles: [_cy('leftColdBlue', 'rightHotRed'), _cy('leftHotRed', 'rightColdBlue')],
      apiTotalDurationSeconds: 180),
  Protocol(
      id: 's3',
      templateName: 'Energizing',
      description: 'Designed to awaken muscles and promote alertness.',
      cycles: [_cy('leftColdBlue', 'rightHotRed'), _cy('leftHotRed', 'rightColdBlue')],
      apiTotalDurationSeconds: 180),
];

final _protocols = [
  ..._phaseProtos,
  for (var i = 0; i < 12; i++)
    Protocol(
        id: 'p$i',
        isProtocolPlus: i == 0,
        protocolPlusIds: i == 0 ? const ['s1', 's2', 's3'] : const [],
        templateName: [
          'Performance Activation',
          'Morning Prime',
          'Deep Reset',
          'Post-Game Flush',
          'Hip Mobility',
          'Calm Down',
        ][i % 6],
        description: i == 0
            ? 'The pre-game anchor: comforting warmth opens the tissue, a '
                'swirling mix supports fluid movement through the chain, and '
                'an energizing finish leaves the body feeling awake and ready.'
            : 'Demo protocol $i',
        apiTotalDurationSeconds: i == 0 ? 600 : 540),
];

/// v7 demo roster: ten athletes, four done today.
const _names = ['Grant Owens', 'Luke Park', 'Nico Ferrara', 'Xavier Diaz',
  'Efe Adeyemi', 'Sam Ito', 'Jalen Moore', 'Theo Brandt', 'Ravi Shah', 'Owen Cole'];
final _roster = [
  for (var i = 0; i < 10; i++)
    Client(id: 'c$i', clientName: _names[i], memberType: 'Player', sport: 'Football'),
];
/// v7 demo usage: 12 sessions, 3 h, 12 checks over the week (92%),
/// Performance Activation most used (4).
HistoryProtocol _hp(int n, {bool ok = true}) => HistoryProtocol(
      protocol: n < 4 ? 'Performance Activation' : 'Demo protocol $n',
      duration: 900,
      questionAnswers: [
        HistoryQuestionAnswer(
            question: 'How do you feel?', answer: ok ? 'Better' : 'Same',
            rank: ok ? 5 : 2),
      ],
    );
DateTime _ago(int days, [int hours = 1]) =>
    DateTime.now().subtract(Duration(days: days, hours: hours));
final _rosterSessions = [
  for (var i = 3; i < 10; i++)
    SessionHistoryItem(
      id: 'h$i',
      clientId: 'c$i',
      createdAt: i >= 6
          ? DateTime.now().subtract(const Duration(hours: 1))
          : DateTime.now().subtract(Duration(days: i == 3 ? 3 : 2)),
      protocols: [_hp(i, ok: i != 9)],
    ),
  for (final (n, d) in [(0, 4), (1, 4), (2, 3), (10, 2), (11, 2)])
    SessionHistoryItem(
      id: 'g$n',
      clientType: 'guest',
      createdAt: _ago(d),
      protocols: [_hp(n)],
    ),
];

final _goals = {
  for (var i = 0; i < 12; i++) 'p$i': [_tags[i % 4].name],
};

CoachSet _set(String id, String sunSide, String moonSide, String region) =>
    CoachSet(id: id, name: 'Set 1', muscles: [
      CoachMuscle(
          muscleId: 'm$id',
          muscleName: region,
          sun: {'type': 'sun', 'side': sunSide, 'region': region},
          moon: {'type': 'moon', 'side': moonSide, 'region': region}),
    ]);

final _catalog = [
  for (final (id, name) in [
    ('b1', 'Biceps & triceps'),
    ('b2', 'Forearm / elbow'),
    ('b3', 'Lower back'),
    ('b4', 'Hip'),
    ('b5', 'Hamstring'),
    ('b6', 'Knee / quad'),
    ('b7', 'Calf / ankle'),
  ])
    (
      CoachBodyPart(id: id, name: name),
      SessionCoach(
        id: 'c$id',
        bodyPartName: name,
        protocolsAll: const CoachProtocolChoice(
          defaultProtocol:
              CoachProtocolRef(id: 'p0', name: 'Performance Activation'),
          secondaryProtocols: [CoachProtocolRef(id: 'p3', name: 'Post-Game Flush')],
        ),
        supportTypes: const [kSupportActivation, kSupportRecovery],
        sets: {
          kSupportActivation: [
            _set('a1', 'right', 'left', 'low back'),
            _set('a2', 'right', 'right', 'low back'),
            _set('a3', 'left', 'left', 'low back'),
          ],
          kSupportRecovery: [_set('r1', 'left', 'right', 'low back')],
        },
      ),
    ),
];

/// Moves the Hub so [finder]'s top sits [top] px from the screen top.
Future<void> _scrollTo(WidgetTester tester, Finder finder, double top) async {
  final pos = tester
      .state<ScrollableState>(find.byType(Scrollable).first)
      .position;
  final dy = tester.getTopLeft(finder).dy - top;
  pos.jumpTo((pos.pixels + dy).clamp(0, pos.maxScrollExtent).toDouble());
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _settle(WidgetTester tester, [int n = 12]) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<GlobalKey> _pumpHub(WidgetTester tester, {bool dark = true}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({
    'app_tour_seen_v1': 'skipped',
    'hub_default_protocol_id': 'p0',
    'recent_protocol_ids': <String>['p0', 'p2', 's2'],
  });
  final prefs = await SharedPreferences.getInstance();
  final key = GlobalKey();
  await tester.pumpWidget(ProviderScope(
    overrides: _overrides(prefs),
    child: RepaintBoundary(
      key: key,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.lightTheme,
        darkTheme: AppTheme.darkTheme,
        themeMode: dark ? ThemeMode.dark : ThemeMode.light,
        home: const HubScreen(),
      ),
    ),
  ));
  await _settle(tester, 30);
  return key;
}


/// Every text on screen with its box and style, for a numeric comparison
/// against the prototype's computed styles.
void _dumpTexts(WidgetTester tester, String name) {
  final out = <Map<String, Object?>>[];
  for (final e in find.byType(RichText, skipOffstage: false).evaluate()) {
    final ro = e.renderObject;
    if (ro is! RenderParagraph || !ro.attached || !ro.hasSize) continue;
    final txt = ro.text.toPlainText().trim();
    if (txt.isEmpty) continue;
    final r = ro.localToGlobal(Offset.zero) & ro.size;
    if (r.left > 390 || r.right < 0) continue;
    TextStyle? st = ro.text.style;
    final span = ro.text;
    if (span is TextSpan && span.children != null && span.children!.isNotEmpty) {
      final c = span.children!.first;
      if (c is TextSpan && c.style != null) st = (st ?? const TextStyle()).merge(c.style);
    }
    final c = st?.color;
    out.add({
      'txt': txt.replaceAll(RegExp(r'\s+'), ' '),
      'x': r.left.round(), 'y': r.top.round(), 'w': r.width.round(), 'h': r.height.round(),
      'fs': st?.fontSize, 'fw': st?.fontWeight?.value, 'ls': st?.letterSpacing,
      'col': c == null ? null : 'rgba(${(c.r * 255).round()}, ${(c.g * 255).round()}, ${(c.b * 255).round()}, ${c.a.toStringAsFixed(2)})',
    });
  }
  String? rgba(Color? c) => c == null
      ? null
      : 'rgba(${(c.r * 255).round()}, ${(c.g * 255).round()}, ${(c.b * 255).round()}, ${c.a.toStringAsFixed(2)})';
  for (final e in find.byType(DecoratedBox, skipOffstage: false).evaluate()) {
    final ro = e.renderObject;
    if (ro is! RenderDecoratedBox || !ro.attached || !ro.hasSize) continue;
    final d = ro.decoration;
    if (d is! BoxDecoration) continue;
    if (d.color == null && d.gradient == null && d.border == null) continue;
    final r = ro.localToGlobal(Offset.zero) & ro.size;
    if (r.left > 390 || r.right < 0) continue;
    final b = d.border;
    out.add({
      'box': true,
      'x': r.left.round(), 'y': r.top.round(), 'w': r.width.round(), 'h': r.height.round(),
      'bg': rgba(d.color),
      'grad': d.gradient?.colors.map(rgba).join(' '),
      'bd': b is Border ? '${b.top.width} ${rgba(b.top.color)}' : null,
      'rad': d.borderRadius?.toString(),
    });
  }
  File('$_shotsDir/t-$name.json').writeAsStringSync(jsonEncode(out));
}

Future<void> _shoot(WidgetTester tester, GlobalKey key, String name) async {
  // Real (blurred) shadows for the capture: flutter_test paints them
  // solid. Repaint everything with the flag off, then put it back.
  debugDisableShadows = false;
  void dirty(RenderObject o) {
    o.markNeedsPaint();
    o.visitChildren(dirty);
  }
  dirty(key.currentContext!.findRenderObject()!);
  await tester.pump();
  await tester.runAsync(() async {
    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 1);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    final f = File('$_shotsDir/$name.png');
    f.parent.createSync(recursive: true);
    f.writeAsBytesSync(bytes!.buffer.asUint8List());
  });
  debugDisableShadows = true;
  _dumpTexts(tester, name);
}

List<Override> _overrides(SharedPreferences prefs) => [
          sharedPreferencesProvider.overrideWithValue(prefs),
          authStateProvider.overrideWith((ref) => _DemoAuth(ref)),
          allSessionsProvider.overrideWith((ref) async => _rosterSessions),
          clientListProvider.overrideWith((ref) async => _roster),
          protocolListProvider.overrideWith((ref) async => _protocols),
          protocolDetailProvider.overrideWith(
              (ref, id) async => _protocols.firstWhere((x) => x.id == id)),
          hubProtocolGoalsProvider.overrideWith((ref) async => _goals),
          hubPairedDevicesProvider.overrideWith((ref) => Stream.value([
                for (var i = 1; i <= 6; i++)
                  PairedDevice(
                      id: 'AA:BB:CC:00:00:0$i',
                      macAddress: 'AA:BB:CC:00:00:0$i',
                      name: 'HydraWav3 Unit $i',
                      autoReconnect: true,
                      createdAt: DateTime(2026)),
              ])),
          bleDeviceStatusProvider.overrideWith((ref, id) => id.endsWith('6')
              ? BleConnectionStatus.disconnected
              : BleConnectionStatus.connected),
          isDeviceBusyProvider.overrideWith((ref, id) => false),
          hubUnitRssiProvider.overrideWith((ref, id) => Stream.value(-55)),
          hubPadCatalogProvider.overrideWith((ref) async => _catalog),
          goalTagListProvider.overrideWith((ref) async => _tags),
          disciplinesProvider.overrideWith((ref) async => [
                for (var i = 0; i < 15; i++) Discipline(discipline: 'sport$i'),
              ]),
          rolesProvider.overrideWith((ref, d) async => [
                for (var i = 0; i < (d == 'sport0' || d == 'sport1' ? 3 : 4); i++)
                  RoleOption(role: 'r$i'),
              ]),
          unreadNotificationCountProvider.overrideWith((ref) => 0),
          // v7 demo: a 1.70 unit (Rentals chip) and a sports org (Game day).
          wifiDevicesByOrgProvider.overrideWith((ref) async => const [
                DeviceInfo(name: 'Unit 1', macAddress: 'AA', firmware: '1.70'),
              ]),
          orgSportsProvider.overrideWith((ref) async => const [
                OrgSport(
                    mappingId: 'm1',
                    sportId: 's1',
                    name: 'Football',
                    positions: [],
                    isActive: true),
              ]),
          isOnlineProvider.overrideWith((ref) => true),
          bleBatteryLevelsProvider.overrideWith((ref) => Stream.value(const {})),
];

/// [testWidgets] that restores [debugDisableShadows] at the end of the body.
void _shotTest(String name, WidgetTesterCallback body) =>
    testWidgets(name, (tester) async {
      try {
        await body(tester);
      } finally {
        debugDisableShadows = true;
      }
    });

void main() {
  setUpAll(() async {
    CoachBodyView.debugNoWebView = true;
    await _loadFonts();
  });

  for (final dark in [true, false]) {
    _shotTest('hub ${dark ? 'dark' : 'light'}', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({
        'app_tour_seen_v1': 'skipped',
        'hub_default_protocol_id': 'p0',
      });
      final prefs = await SharedPreferences.getInstance();
      final key = GlobalKey();
      await tester.pumpWidget(ProviderScope(
        overrides: _overrides(prefs),
        child: RepaintBoundary(
          key: key,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: AppTheme.lightTheme,
            darkTheme: AppTheme.darkTheme,
            themeMode: dark ? ThemeMode.dark : ThemeMode.light,
            home: const HubScreen(),
          ),
        ),
      ));
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      final tag = dark ? 'd' : 'l';
      await _shoot(tester, key, '${tag}0');
      final scroll = find.byType(Scrollable).first;
      for (final y in [700, 1400, 2100]) {
        await tester.drag(scroll, const Offset(0, -700));
        for (var i = 0; i < 15; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        await _shoot(tester, key, '$tag$y');
      }
    });
  }

  _shotTest('tour', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final key = GlobalKey();
    final router = GoRouter(initialLocation: RoutePaths.home, routes: [
      GoRoute(path: RoutePaths.home, builder: (_, __) => const HubScreen()),
    ]);
    await tester.pumpWidget(ProviderScope(
      overrides: _overrides(prefs),
      child: RepaintBoundary(
        key: key,
        child: MaterialApp.router(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.lightTheme,
          darkTheme: AppTheme.darkTheme,
          themeMode: ThemeMode.dark,
          routerConfig: router,
        ),
      ),
    ));
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await _shoot(tester, key, 'tour-welcome');
    await tester.tap(find.text('Start the tour'));
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await _shoot(tester, key, 'tour-1');
    for (final n in [2, 3, 4]) {
      await tester.tap(find.text('Next'));
      for (var i = 0; i < 15; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await _shoot(tester, key, 'tour-$n');
    }
    await tester.tap(find.text('Skip tour'));
    await tester.pump(const Duration(seconds: 3));
  });

  _shotTest('pads open', (tester) async {
    final key = await _pumpHub(tester);
    await _scrollTo(tester, find.text('Lower back'), 300);
    await tester.tap(find.text('Lower back'));
    await _settle(tester, 20);
    await _scrollTo(tester, find.text('Support activation'), 130);
    await _shoot(tester, key, 'pads-open');
    await _scrollTo(tester, find.text('Pad Placement Assistant'), 400);
    _dumpTexts(tester, 'pads');
    await _scrollTo(tester, find.text('Support activation'), 130);
    await _scrollTo(tester, find.text('How to place the pads'), 430);
    await _shoot(tester, key, 'pads-open2');
  });

  _shotTest('protocols open', (tester) async {
    final key = await _pumpHub(tester);
    await _scrollTo(tester, find.text('Performance & Readiness'), 400);
    await tester.tap(find.text('Performance & Readiness'));
    await _settle(tester, 12);
    await _scrollTo(tester, find.text('Open a goal, or browse by body part'), 194);
    await _shoot(tester, key, 'proto-grp');
    await tester.tap(find.text('Performance Activation').last);
    await _settle(tester, 12);
    await _scrollTo(tester, find.text('Performance & Readiness'), 155);
    await _shoot(tester, key, 'proto-row');
    await _scrollTo(tester, find.text('By body part'), 260);
    await tester.tap(find.text('By body part'));
    await _settle(tester, 12);
    await tester.tap(find.textContaining(RegExp(r'\d protocols?$')).first);
    await _settle(tester, 12);
    await _scrollTo(tester, find.text('Open a goal, or browse by body part'), 194);
    await _shoot(tester, key, 'proto-body');
  });

  _shotTest('protocol sheet', (tester) async {
    final key = await _pumpHub(tester);
    await tester.tap(find.text('Performance Activation').first);
    await _settle(tester, 20);
    await _shoot(tester, key, 'sheet-proto');
  });

  _shotTest('quick units', (tester) async {
    final key = await _pumpHub(tester);
    await tester.tap(find.bySemanticsLabel(RegExp('^Choose which units')));
    await _settle(tester, 12);
    await _scrollTo(tester, find.text('Quick Start').last, 377);
    await _shoot(tester, key, 'qs-units');
  });

  _shotTest('game day', (tester) async {
    final key = await _pumpHub(tester);
    await tester.tap(find.text('Game day').first);
    await _settle(tester, 20);
    await _shoot(tester, key, 'gd0');
    await _scrollTo(tester, find.text('Game Prep').last, 160);
    await _shoot(tester, key, 'gd1');
  });

  _shotTest('customize', (tester) async {
    final key = await _pumpHub(tester);
    await tester.tap(find.bySemanticsLabel('Customize Hub').first);
    await _settle(tester, 12);
    await _shoot(tester, key, 'edit');
    await _scrollTo(tester, find.text('Done'), 640);
    await _shoot(tester, key, 'edit2');
  });

  _shotTest('jump menu', (tester) async {
    final key = await _pumpHub(tester);
    await _scrollTo(tester, find.text('Performance & Readiness'), 333);
    await tester.tapAt(const Offset(150, 103));
    await _settle(tester, 8);
    await _shoot(tester, key, 'menu');
  });

  _shotTest('light opened', (tester) async {
    var key = await _pumpHub(tester, dark: false);
    await tester.tap(find.bySemanticsLabel('Customize Hub').first);
    await _settle(tester, 12);
    await _shoot(tester, key, 'L-edit');
    await tester.tap(find.bySemanticsLabel('Done customizing').first);
    await _settle(tester, 12);
    await _scrollTo(tester, find.text('Performance & Readiness'), 333);
    await tester.tapAt(const Offset(150, 103));
    await _settle(tester, 8);
    await _shoot(tester, key, 'L-menu');
    await tester.tapAt(const Offset(150, 103));
    await _settle(tester, 4);
    await _scrollTo(tester, find.text('Quick Start').last, 0);
    await tester.tap(find.bySemanticsLabel(RegExp('^Choose which units')));
    await _settle(tester, 12);
    await _scrollTo(tester, find.text('Quick Start').last, 377);
    await _shoot(tester, key, 'L-units');
    await _scrollTo(tester, find.text('Quick Start').last, 0);
    await tester.tap(find.text('Performance Activation').first);
    await _settle(tester, 20);
    await _shoot(tester, key, 'L-sheet');
  });

  for (final z in [HubSize.small, HubSize.medium]) {
    _shotTest('size ${z.name}', (tester) async {
      final key = await _pumpHub(tester);
      final c = ProviderScope.containerOf(tester.element(find.byType(HubScreen)));
      for (final m in [HubModule.quick, HubModule.pads, HubModule.protocols,
          HubModule.usage]) {
        await c.read(hubLayoutProvider.notifier).setSize(m, z);
      }
      await _settle(tester, 20);
      final n = z == HubSize.small ? 'sm' : 'md';
      await _shoot(tester, key, '$n-0');
      final pos = tester.state<ScrollableState>(find.byType(Scrollable).first).position;
      pos.jumpTo(700.0.clamp(0, pos.maxScrollExtent).toDouble());
      await _settle(tester, 20);
      await _shoot(tester, key, '$n-1');
      await _scrollTo(tester, find.text('Usage Statistics').last, 120);
      await _shoot(tester, key, '$n-u');
    });
  }

  _shotTest('pads mirror and full', (tester) async {
    final key = await _pumpHub(tester);
    await _scrollTo(tester, find.text('Lower back'), 300);
    await tester.tap(find.text('Lower back'));
    await _settle(tester, 20);
    await tester.tap(find.bySemanticsLabel('Mirror to the other side').first);
    await _settle(tester, 12);
    await _scrollTo(
        tester, find.bySemanticsLabel(RegExp('^Mirrored')).first, 150);
    await _shoot(tester, key, 'pads-mir');
    final exp = find
        .bySemanticsLabel('Open full screen')
        .evaluate()
        .map((e) => tester.getCenter(find.byWidget(e.widget)))
        .firstWhere((c) => c.dx < 390);
    await tester.tapAt(exp);
    await _settle(tester, 20);
    await _shoot(tester, key, 'pads-full');
  });

  _shotTest('pads for this option', (tester) async {
    final key = await _pumpHub(tester);
    await _scrollTo(tester, find.text('Lower back'), 300);
    await tester.tap(find.text('Lower back'));
    await _settle(tester, 20);
    final row = find
        .bySemanticsLabel(RegExp('^RECOMMENDED protocol'))
        .evaluate()
        .map((e) => tester.getCenter(find.byWidget(e.widget)))
        .firstWhere((c) => c.dx < 390);
    await _scrollTo(tester, find.bySemanticsLabel(RegExp('^RECOMMENDED')).first, 300);
    await tester.tapAt(find
        .bySemanticsLabel(RegExp('^RECOMMENDED protocol'))
        .evaluate()
        .map((e) => tester.getCenter(find.byWidget(e.widget)))
        .firstWhere((c) => c.dx < 390 && c.dy < 844, orElse: () => row));
    await _settle(tester, 20);
    await _shoot(tester, key, 'forbox');
  });
}
