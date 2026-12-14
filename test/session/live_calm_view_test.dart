import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hydrawav3/features/session/presentation/widgets/live_calm_view.dart';

/// Live screen "Simple" view (v6 `30-calm`): ring + time + stage + treatment
/// per unit, and one page per person, and "Tap for controls" leaves it.
void main() {
  const one = LiveCalmUnit(
    unit: 'Hydra-Mobile',
    remaining: Duration(minutes: 7, seconds: 42),
    progress: .38,
    stage: 'Energizing 3',
    treatment: 'BM4a. Forearm - Activation',
  );
  const two = LiveCalmUnit(
    unit: 'Unit 2',
    remaining: Duration(minutes: 3, seconds: 5),
    progress: .7,
    stage: 'Resting between protocols',
    treatment: 'Deep-Tension Recovery',
  );

  Future<void> pump(WidgetTester tester, List<LiveCalmUnit> units,
      {VoidCallback? onExit,
      Size size = const Size(390, 844),
      String? who}) async {
    final fonts = Platform.environment['ROBOTO_DIR'];
    if (fonts != null) {
      final l = FontLoader('Roboto');
      for (final f in ['regular', 'medium', 'bold', 'black']) {
        l.addFont(Future.value(ByteData.view(
            File('$fonts/roboto-$f.ttf').readAsBytesSync().buffer)));
      }
      await l.load();
    }
    tester.view.physicalSize = size * 2;
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      builder: (c, child) => RepaintBoundary(child: child),
      home: Scaffold(
        body: LiveCalmView(
            read: () => [
                  for (final u in units)
                    u.who == null ? u.withPerson(who, who) : u
                ],
            onExit: onExit ?? () {}),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 300));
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

  testWidgets('one unit: big ring, time, stage, treatment', (tester) async {
    await pump(tester, const [one], who: 'Malik Carter');
    expect(find.text('HYDRAWAV3'), findsOneWidget);
    expect(find.text('Malik Carter'), findsOneWidget);
    expect(find.text('Session in progress'), findsOneWidget);
    expect(find.text('07:42'), findsOneWidget);
    expect(find.text('Energizing 3'), findsOneWidget);
    expect(find.text('BM4a. Forearm - Activation'), findsOneWidget);
    expect(find.text('HYDRA-MOBILE'), findsOneWidget); // every ring names its unit
    await shot(tester, 'calm_one');
    expect(tester.takeException(), isNull);
  });

  testWidgets('two units: names, both rings', (tester) async {
    await pump(tester, const [one, two], who: 'Guest');
    expect(find.text('Guest'), findsOneWidget);
    expect(find.text('2 sessions in progress'), findsOneWidget);
    expect(find.text('HYDRA-MOBILE'), findsOneWidget);
    expect(find.text('Resting between protocols'), findsOneWidget);
    await shot(tester, 'calm_two');
    expect(tester.takeException(), isNull);
  });

  testWidgets('one page per client; guests share one', (tester) async {
    await pump(tester, [
      one.withPerson('Malik Carter', 'c1'),
      two.withPerson('Guest', null),
      one.withPerson('Guest', null),
    ]);
    expect(find.text('2 clients · 3 sessions'), findsOneWidget);
    expect(find.text('Malik Carter'), findsOneWidget);
    expect(find.text('Guest'), findsNothing);
    await shot(tester, 'calm_pages');
    await tester.drag(find.byType(PageView), const Offset(-380, 0));
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Guest'), findsOneWidget);
    expect(find.text('Malik Carter'), findsNothing);
    expect(find.text('UNIT 2'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a tap returns to the controls', (tester) async {
    var exits = 0;
    await pump(tester, const [one], onExit: () => exits++);
    await tester.tap(find.text('Tap for controls'));
    await tester.pump();
    expect(exits, 1);
  });
}
