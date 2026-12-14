import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:hydrawav3/core/router/app_router.dart' show rootNavigatorKey;
import 'package:hydrawav3/core/router/route_names.dart';
import 'package:hydrawav3/core/storage/preferences.dart';
import 'package:hydrawav3/features/tour/app_tour.dart';

void main() {
  testWidgets(
      'Session ? runs the Session page guide, leaves out unit steps with '
      'no unit, and ends on the page', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    var closed = 0;
    setTourAction('session.close', () async => closed++);

    final router = GoRouter(
      navigatorKey: rootNavigatorKey,
      initialLocation: RoutePaths.devices,
      routes: [
        GoRoute(path: RoutePaths.home, builder: (_, __) => const Text('HUB')),
        GoRoute(
          path: RoutePaths.devices,
          builder: (context, __) => Scaffold(
            body: ListView(
              children: [
                KeyedSubtree(
                    key: tourKey('session.who'),
                    child: const SizedBox(height: 56, child: Text('Guest'))),
                Builder(
                  builder: (ctx) => TextButton(
                    onPressed: () => startPageTour(ctx, 'session'),
                    child: const Text('?'),
                  ),
                ),
                KeyedSubtree(
                    key: tourKey('session.start'),
                    child: const SizedBox(height: 60, child: Text('PLAY'))),
              ],
            ),
          ),
        ),
      ],
    );

    await tester.pumpWidget(ProviderScope(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      child: MaterialApp.router(routerConfig: router),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.text('?'));
    await tester.pump(const Duration(milliseconds: 1500));
    // no unit connected → only "Who" and "Start" are left
    expect(find.text('SESSION · 1 OF 2'), findsOneWidget);
    expect(find.text('Who the session is for'), findsOneWidget);

    await tester.tap(find.text('Next'));
    await tester.pump(const Duration(milliseconds: 1500));
    expect(find.text('SESSION · 2 OF 2'), findsOneWidget);
    expect(find.text('Start'), findsOneWidget);

    await tester.tap(find.text('Finish'));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('Tap ? at the top to see this again'), findsOneWidget);
    expect(find.text('HUB'), findsNothing, reason: 'a page guide stays put');
    expect(closed, greaterThan(0), reason: 'what it opened is put back');
    await tester.pump(const Duration(seconds: 5));
    setTourAction('session.close', null);
  });
}
