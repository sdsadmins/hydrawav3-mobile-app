import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:hydrawav3/core/theme/app_theme.dart';
import 'package:hydrawav3/features/ble/data/unit_names.dart';
import 'package:hydrawav3/features/ble/services/ble_connector.dart';
import 'package:hydrawav3/features/devices/presentation/widgets/unit_rename_sheet.dart';

const _shots = String.fromEnvironment('SHOTS_DIR');
const _fonts = String.fromEnvironment('FONTS_DIR');

class _Fake extends Fake implements UnitRenamer {
  bool connects = true;
  bool linked = true;
  bool synced = true;
  List<bool> confirms = [true];
  final sent = <String>[];

  @override
  Future<void> scan() async {}
  @override
  Future<bool> connect(String id) async {
    await Future<void>.delayed(const Duration(milliseconds: 300));
    return connects;
  }

  @override
  bool isConnected(String id) => linked;
  @override
  List<String> namesTaken(NearbyUnit unit, Iterable<NearbyUnit> nearby) =>
      [for (final u in nearby) if (u.id != unit.id) u.name];
  @override
  String defaultName(NearbyUnit unit, Iterable<NearbyUnit> nearby) =>
      defaultUnitName(namesTaken(unit, nearby));
  @override
  Future<RenameResult> rename(NearbyUnit unit, String name) async {
    sent.add(name);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    return (confirmed: confirms.removeAt(0), synced: synced);
  }
}

const _units = [
  NearbyUnit(id: 'a', name: 'Hydra-Locker', mac: '48:CA:43:B0:02:B1', rssi: -70),
  NearbyUnit(id: 'b', name: 'Hydra-Sideline', mac: '48:CA:43:9E:01:95', rssi: -50),
  NearbyUnit(id: 'c', name: 'Unit 1', mac: '48:CA:43:40:02:8E', rssi: -80, busy: true),
];

final _key = GlobalKey();

Future<void> _shoot(WidgetTester tester, String name) async {
  if (_shots.isEmpty) return;
  await tester.runAsync(() async {
    final b = _key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final img = await b.toImage(pixelRatio: 1);
    final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
    File('$_shots/$name.png').writeAsBytesSync(bytes!.buffer.asUint8List());
  });
}

Future<void> _open(WidgetTester tester, _Fake fake) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(ProviderScope(
    overrides: [
      nearbyUnitsProvider.overrideWith((ref) => _units),
      unitRenamerProvider.overrideWithValue(fake),
    ],
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: ThemeMode.dark,
      builder: (_, child) => RepaintBoundary(key: _key, child: child),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showUnitRenameSheet(context, 'a'),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('open'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _toList(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 3));
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _connectTo(WidgetTester tester, int row) async {
  await tester.tap(find.text('Connect').at(row));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _save(WidgetTester tester, String name) async {
  await tester.enterText(find.byType(TextField), name);
  await tester.tap(find.text('Save name'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 250));
}

void main() {
  setUpAll(() async {
    if (_fonts.isEmpty) return;
    final l = FontLoader('Roboto');
    for (final w in ['regular', 'medium', 'bold']) {
      l.addFont(Future.value(ByteData.sublistView(
          File('$_fonts/roboto-$w.ttf').readAsBytesSync())));
    }
    await l.load();
  });

  group('names', () {
    test('Hydra- is hidden, except in front of a bare number', () {
      expect(unitDisplayName('Hydra-Utah Jazz'), 'Utah Jazz');
      expect(unitDisplayName('Hydra-56'), 'Hydra-56');
      expect(unitDisplayName('Unit 1'), 'Unit 1');
    });
    test('what is written to the unit always fits', () {
      expect(unitWireName('Utah Jazz'), 'Hydra-Utah Jazz');
      expect(unitWireName('Hydra-X'), 'Hydra-X');
      expect(unitWireName('a' * 24), 'a' * 24);
      expect(unitWireName('a' * 23).length, 29);
    });
    test('rules', () {
      expect(unitNameProblem("A.b & c'd-1", const []), isNull);
      expect(unitNameProblem('Café', const []), contains('Use letters'));
      expect(unitNameProblem('a' * 25, const []), contains('24'));
      expect(unitNameProblem('LOCKER', const ['Hydra-Locker']),
          contains('Another unit'));
      expect(unitNameProblem('56', const ['Hydra-56']), contains('Another'));
    });
    test('default is the next free Unit N', () {
      expect(defaultUnitName(const ['Unit 1', 'Hydra-Unit 2']), 'Unit 3');
    });
    test('a rename outlives the old broadcast name, and only that', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      await UnitNameStore(prefs).set('a', 'Hydra-New', 'Hydra-Old');
      final s = UnitNameStore(prefs); // a fresh start of the app
      expect(s.resolve('a', 'Hydra-Old'), 'Hydra-New');
      expect(s.resolve('a', ''), 'Hydra-New');
      expect(s.resolve('a', 'Hydra-New'), 'Hydra-New');
      expect(s.resolve('a', 'Renamed elsewhere'), 'Renamed elsewhere');
      expect(s.resolve('b', 'Hydra-Old'), 'Hydra-Old');
    });
  });

  test('only the unit\'s own answer confirms a rename', () {
    bool ack(String s) => BleConnector.isRenameAck(utf8.encode(s));
    expect(ack('{"mac":"48:CA:43:B0:02:B1"}'), isTrue);
    expect(ack('{"mac":"48:CA:43:B0'), isTrue, reason: 'cut short by the MTU');
    expect(ack('{"m":"BT","rs":"stop","fw":"1.69"}'), isFalse);
    expect(ack('{"info":true,"bt":"x","mac":"48:CA:43:B0:02:B1"}'), isFalse);
    expect(
        ack('{"mac":"48:CA:43:B0:02:B1","status":"SUCCEED"}'), isFalse);
    expect(ack('ok'), isFalse);
    expect(ack(''), isFalse);
  });

  testWidgets('find, connect, rename, confirmed', (tester) async {
    final fake = _Fake();
    await _open(tester, fake);
    expect(find.text('Find units nearby'), findsOneWidget);
    await _shoot(tester, 'rn-scan');
    await _toList(tester);
    expect(find.text('Units nearby'), findsOneWidget);
    // nearest first
    expect(tester.getTopLeft(find.text('Sideline')).dy,
        lessThan(tester.getTopLeft(find.text('Locker')).dy));
    expect(find.textContaining('this unit'), findsOneWidget);
    await _shoot(tester, 'rn-list');

    await _connectTo(tester, 1);
    expect(find.text('Connected to Locker'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'Locker');
    await _shoot(tester, 'rn-connected');
    await _save(tester, 'Utah Jazz');
    expect(find.text('Saving the name on Locker'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Name changed'), findsOneWidget);
    expect(fake.sent, ['Utah Jazz']);
    await _shoot(tester, 'rn-done');
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(find.text('Name changed'), findsNothing);
  });

  testWidgets('bad names are refused, nothing is sent', (tester) async {
    final fake = _Fake();
    await _open(tester, fake);
    await _toList(tester);
    await _connectTo(tester, 1);
    await _save(tester, 'Locker');
    expect(find.text('That is already the unit name'), findsOneWidget);
    await _save(tester, 'sideline');
    expect(find.text('Another unit already has that name'), findsOneWidget);
    await _save(tester, 'bad/name');
    expect(find.textContaining('Use letters'), findsOneWidget);
    expect(fake.sent, isEmpty);
  });

  testWidgets('blank gives the default name', (tester) async {
    final fake = _Fake();
    await _open(tester, fake);
    await _toList(tester);
    await _connectTo(tester, 1);
    await _save(tester, '');
    await tester.pump(const Duration(seconds: 1));
    expect(fake.sent, ['Unit 2']); // Unit 1 is taken
  });

  testWidgets('no confirmation: says so, and can be tried again',
      (tester) async {
    final fake = _Fake()..confirms = [false, true];
    await _open(tester, fake);
    await _toList(tester);
    await _connectTo(tester, 1);
    await _save(tester, 'Utah Jazz');
    await tester.pump(const Duration(seconds: 1));
    expect(find.textContaining("didn't confirm"), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Name changed'), findsNothing);
    await tester.tap(find.text('Save name'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Name changed'), findsOneWidget);
  });

  testWidgets('busy, unreachable and lost units', (tester) async {
    final fake = _Fake();
    await _open(tester, fake);
    await _toList(tester);
    await _connectTo(tester, 2);
    expect(
        find.text(
            'Unit 1 is in a session. Rename it when the session ends.'),
        findsOneWidget);
    fake.connects = false;
    await _connectTo(tester, 1);
    expect(find.textContaining("Couldn't connect to Locker"), findsOneWidget);
    fake
      ..connects = true
      ..linked = false;
    await _connectTo(tester, 1);
    await _save(tester, 'Utah Jazz');
    expect(find.textContaining('was lost'), findsOneWidget);
    expect(fake.sent, isEmpty);
  });

  testWidgets('closing while saving is safe', (tester) async {
    final fake = _Fake();
    await _open(tester, fake);
    await _toList(tester);
    await _connectTo(tester, 1);
    await _save(tester, 'Utah Jazz');
    await tester.tapAt(const Offset(195, 20));
    await tester.pump(const Duration(seconds: 2));
    expect(tester.takeException(), isNull);
  });
}
