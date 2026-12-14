import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hydrawav3/core/storage/preferences.dart';
import 'package:hydrawav3/features/protocols/domain/protocol_model.dart';
import 'package:hydrawav3/features/session/domain/pending_session_outcome_model.dart';
import 'package:hydrawav3/features/session/presentation/providers/pending_outcomes_provider.dart';
import 'package:hydrawav3/features/session/presentation/screens/session_after_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The end screen in v7's look: badge, headline, time run, questions, Done.
void main() {
  Future<void> go(WidgetTester t, bool stopped, Brightness b) async {
    final fonts = Platform.environment['ROBOTO_DIR'];
    if (fonts != null) {
      final l = FontLoader('Roboto');
      for (final f in ['regular', 'medium', 'bold', 'black']) {
        l.addFont(Future.value(ByteData.view(
            File('$fonts/roboto-$f.ttf').readAsBytesSync().buffer)));
      }
      final m = FontLoader('MaterialIcons')
        ..addFont(Future.value(ByteData.view(
            File('$fonts/MaterialIcons-Regular.otf')
                .readAsBytesSync()
                .buffer)));
      await l.load();
      await m.load();
    }
    t.view.physicalSize = const Size(390 * 2, 900 * 2);
    t.view.devicePixelRatio = 2;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final c = ProviderContainer(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)]);
    addTearDown(c.dispose);
    await c.read(pendingOutcomesProvider.notifier).enqueue(
          PendingSessionOutcome(
            sessionId: 's',
            protocolId: 'p',
            protocolName: 'Forearm - Activation',
            deviceIds: const ['d'],
            protocolNamesByDeviceId: const {
              'd': ['Forearm - Activation'],
            },
            questionsByProtocolName: const {
              'Forearm - Activation': [
                ProtocolQuestion(
                  text: 'Feeling better than before the session?',
                  answers: [
                    ProtocolAnswerOption(answer: 'No', rank: 1),
                    ProtocolAnswerOption(answer: 'Yes', rank: 5),
                  ],
                ),
              ],
            },
            totalDurationSeconds: 540,
            elapsedSeconds: stopped ? 125 : 540,
            createdAt: DateTime(2026, 12, 1),
            stoppedEarly: stopped,
          ),
        );
    await t.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: MaterialApp(
        theme: ThemeData(brightness: b),
        builder: (_, w) => RepaintBoundary(child: w),
        home: const SessionAfterScreen(sessionId: 's'),
      ),
    ));
    await t.pumpAndSettle();
    expect(find.text('${stopped ? '2m 5s' : '9m 0s'} of recovery logged.'),
        findsOneWidget);
    expect(find.text('Stopped early.'),
        stopped ? findsOneWidget : findsNothing);
    expect(find.text('DONE'), findsOneWidget);
    expect(t.takeException(), isNull);
    final dir = Platform.environment['SHOTS'];
    if (dir != null) {
      if (!stopped) {
        await t.tap(find.text('Yes'));
        await t.pump();
      }
      final ro = t.renderObject<RenderRepaintBoundary>(
          find.byType(RepaintBoundary).first);
      await t.runAsync(() async {
        final img = await ro.toImage(pixelRatio: 1);
        final d = await img.toByteData(format: ui.ImageByteFormat.png);
        File('$dir/recap_${stopped ? 'stop' : 'ok'}.png')
            .writeAsBytesSync(d!.buffer.asUint8List());
      });
    }
    await t.pumpWidget(const MaterialApp(home: SizedBox()));
    await t.pumpAndSettle();
  }

  testWidgets('finished', (t) => go(t, false, Brightness.dark));
  testWidgets('stopped early', (t) => go(t, true, Brightness.light));
}
