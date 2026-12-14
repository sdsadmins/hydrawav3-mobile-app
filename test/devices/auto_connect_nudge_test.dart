import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:hydrawav3/core/storage/preferences.dart';
import 'package:hydrawav3/features/ble/presentation/providers/auto_connect_provider.dart';
import 'package:hydrawav3/features/devices/presentation/widgets/auto_connect_nudge.dart';
import 'package:hydrawav3/features/practitioners/data/practitioner_repository.dart';

void main() {
  late SharedPreferences prefs;

  Future<ProviderContainer> ask(WidgetTester tester,
      {int others = 1, Map<String, Object> saved = const {}}) async {
    debugResetAutoConnectNudge();
    SharedPreferences.setMockInitialValues(saved);
    prefs = await SharedPreferences.getInstance();
    late WidgetRef r;
    late BuildContext c;
    await tester.pumpWidget(ProviderScope(
      key: UniqueKey(),
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        otherLoginsProvider.overrideWith((ref) async => others),
        nudgeOrgNameProvider.overrideWith((ref) async => 'Gulf Coast Tarpons'),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Consumer(builder: (context, ref, _) {
            r = ref;
            c = context;
            return const SizedBox.expand();
          }),
        ),
      ),
    ));
    maybeAskAutoConnect(c, r);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    return ProviderScope.containerOf(c);
  }

  final title = find.text('Another practitioner uses the app');

  testWidgets('Turn off switches Auto-connect off and is remembered',
      (tester) async {
    final box = await ask(tester);
    expect(title, findsOneWidget);
    expect(find.textContaining('Gulf Coast Tarpons'), findsOneWidget);
    expect(box.read(autoConnectEnabledProvider), isTrue);
    await tester.tap(find.text('Turn off'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(title, findsNothing);
    expect(box.read(autoConnectEnabledProvider), isFalse);
    expect(prefs.getString(kAutoConnectNudgeKey), 'off');
  });

  testWidgets('Keep on leaves it on and is remembered', (tester) async {
    final box = await ask(tester);
    await tester.tap(find.text('Keep on'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(box.read(autoConnectEnabledProvider), isTrue);
    expect(prefs.getString(kAutoConnectNudgeKey), 'kept');
  });

  testWidgets('not asked: alone, already answered, or Auto-connect off',
      (tester) async {
    await ask(tester, others: 0);
    expect(title, findsNothing);
    await ask(tester, saved: {kAutoConnectNudgeKey: 'kept'});
    expect(title, findsNothing);
    await ask(tester, saved: {'auto_connect_enabled': false});
    expect(title, findsNothing);
  });

  test('otherLogins leaves out me and disabled logins', () {
    Practitioner p(int id, {bool? on}) =>
        Practitioner(id: id, firstName: 'A', lastName: 'B', isEnabled: on);
    expect(otherLogins([p(1), p(2)], myId: '1'), 1);
    expect(otherLogins([p(1), p(2, on: false)], myId: '1'), 0);
    expect(otherLogins([p(1)], myId: 'unknown'), 0);
    expect(otherLogins([p(1), p(2)], myId: 'unknown'), 1);
    expect(otherLogins(const [], myId: '1'), 0);
  });
}
