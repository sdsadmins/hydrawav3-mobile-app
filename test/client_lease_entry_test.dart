import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:hydrawav3/core/storage/preferences.dart';
import 'package:hydrawav3/features/ai_report/data/ai_report_repository.dart';
import 'package:hydrawav3/features/clients/data/client_repository.dart';
import 'package:hydrawav3/features/clients/domain/client_model.dart';
import 'package:hydrawav3/features/clients/presentation/providers/client_providers.dart';
import 'package:hydrawav3/features/clients/presentation/screens/client_detail_screen.dart';
import 'package:hydrawav3/features/history/data/history_repository.dart';

class _FakeClientRepo implements ClientRepository {
  final Client client;
  _FakeClientRepo(this.client);

  @override
  Future<Client> getById(String clientId) async => client;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeReportRepo implements AiReportRepository {
  @override
  Future<List<Map<String, dynamic>>> list({
    String? userId,
    int? organizationId,
    int page = 1,
    int limit = 10,
  }) async =>
      [];

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// The detail screen's device lease: only a client without a lease is
/// offered "Hand off a unit"; one with a lease sees it — active or pending —
/// and manages it.
void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> pump(WidgetTester tester, Client client) async {
    final prefs = await SharedPreferences.getInstance();
    tester.view.physicalSize = const Size(390 * 3, 2400 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        clientListProvider.overrideWith((ref) async => [client]),
        clientHistoryProvider('c1').overrideWith((ref) async => const []),
        clientRepositoryProvider.overrideWithValue(_FakeClientRepo(client)),
        aiReportRepositoryProvider.overrideWithValue(_FakeReportRepo()),
      ],
      child: const MaterialApp(
        home: ClientDetailScreen(clientId: 'c1', title: 'Tyreek Hall'),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
  }

  // Rentals are hidden until the rental APIs are ready (QA 1.0.11 item 6):
  // the client page offers no hand-off and shows no rental, whatever the
  // client's lease state.
  final cases = <String, Client>{
    'no lease': const Client(id: 'c1', clientName: 'Tyreek Hall'),
    'active lease': Client(
      id: 'c1',
      clientName: 'Tyreek Hall',
      leaseId: 'L1',
      leaseActive: true,
      macAddress: '74:4D:BD:A0:A3:ED',
      leaseDate: DateTime(2026, 10, 20),
    ),
    'pending lease': const Client(
      id: 'c1',
      clientName: 'Tyreek Hall',
      leaseId: 'L1',
      macAddress: '74:4D:BD:A0:A3:ED',
    ),
  };
  for (final e in cases.entries) {
    testWidgets('${e.key}: no rental entry on the client page',
        (tester) async {
      await pump(tester, e.value);
      expect(tester.takeException(), isNull);
      for (final t in [
        'Hand off a unit',
        'Device lease',
        'Unit rental',
        'Manage rental',
        'Finish hand-off',
      ]) {
        expect(find.text(t), findsNothing, reason: t);
      }
      expect(find.text('Session & outcome history'), findsOneWidget);
    });
  }
}
