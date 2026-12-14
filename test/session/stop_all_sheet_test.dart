import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hydrawav3/features/session/presentation/widgets/stop_all_sheet.dart';

void main() {
  const a = StopAllUnit(
      unit: 'Unit 1',
      who: 'Guest',
      remaining: Duration(minutes: 7, seconds: 2));
  const b = StopAllUnit(
      unit: 'Unit 2', remaining: Duration(seconds: 65), paused: true);

  test('asks for several units or a lost link, not for one linked unit', () {
    expect(stopAllNeedsConfirm(const []), isFalse);
    expect(stopAllNeedsConfirm(const [a]), isFalse);
    expect(stopAllNeedsConfirm(const [a, b]), isTrue);
    expect(
        stopAllNeedsConfirm(const [
          StopAllUnit(unit: 'x', remaining: Duration.zero, lost: true)
        ]),
        isTrue);
  });

  late List<StopAllUnit> units;
  bool? result;
  Future<void> open(WidgetTester t, {int extra = 0}) async {
    t.view.physicalSize = const Size(320, 640);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    result = null;
    await t.pumpWidget(MaterialApp(
      home: Builder(
        builder: (c) => TextButton(
          onPressed: () async =>
              result = await showStopAllSheet(c, read: () => units),
          child: const Text('go'),
        ),
      ),
    ));
    await t.tap(find.text('go'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 600));
  }

  testWidgets('names every unit, updates, and Stop answers true', (t) async {
    units = const [a, b];
    await open(t);
    expect(find.text('Stop all 2 units?'), findsOneWidget);
    expect(find.text('Guest · 7:02 left'), findsOneWidget);
    expect(find.text('Paused · 1:05 left'), findsOneWidget);
    units = const [
      StopAllUnit(unit: 'Unit 1', remaining: Duration(seconds: 59)),
      b
    ];
    await t.pump(const Duration(seconds: 1));
    expect(find.text('0:59 left'), findsOneWidget);
    await t.tap(find.text('Stop all 2 units'));
    await t.pumpAndSettle();
    expect(result, isTrue);
  });

  testWidgets('Keep them running and a tap outside stop nothing', (t) async {
    units = const [a, b];
    await open(t);
    await t.tap(find.text('Keep them running'));
    await t.pumpAndSettle();
    expect(result, isFalse);
    await open(t);
    await t.tapAt(const Offset(20, 20));
    await t.pumpAndSettle();
    expect(result, isFalse);
  });

  testWidgets('closes itself when the session ends', (t) async {
    units = const [a, b];
    await open(t);
    units = const [];
    await t.pump(const Duration(seconds: 1));
    await t.pumpAndSettle();
    expect(find.byType(StopAllSheet), findsNothing);
    expect(result, isFalse);
  });

  testWidgets('many units scroll instead of overflowing', (t) async {
    units = [
      for (var i = 0; i < 20; i++)
        StopAllUnit(
            unit: 'A very long unit name $i',
            who: 'A very long client name',
            remaining: const Duration(minutes: 9),
            lost: i == 0)
    ];
    await open(t);
    expect(t.takeException(), isNull);
    expect(find.textContaining('lost their link'), findsOneWidget);
    expect(find.text('Keep them running').hitTestable(), findsOneWidget);
  });
}
