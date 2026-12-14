import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/storage/preferences.dart';
import '../../domain/pending_session_outcome_model.dart';
import '../../domain/question_answer_model.dart';

/// A client's last check-in today was a "No": the Assistant suggests planning
/// their next session differently (v7 `LG-polish` `afterNo`).
typedef CheckInNo = ({String clientId, String protocolName, DateTime at});

final checkInNoProvider =
    StateNotifierProvider<CheckInNoNotifier, CheckInNo?>(
        (ref) => CheckInNoNotifier(ref));

class CheckInNoNotifier extends StateNotifier<CheckInNo?> {
  CheckInNoNotifier(this._ref) : super(null) {
    try {
      final raw = _ref.read(sharedPreferencesProvider).getString(_key);
      if (raw == null) return;
      final j = jsonDecode(raw) as Map<String, dynamic>;
      final at = DateTime.parse(j['at'] as String);
      final now = DateTime.now();
      // only today's: an older one is no longer news
      if (at.year != now.year || at.month != now.month || at.day != now.day) {
        return;
      }
      state = (
        clientId: j['clientId'] as String,
        protocolName: j['protocolName'] as String,
        at: at,
      );
    } catch (_) {
      // unreadable: nothing to suggest
    }
  }

  final Ref _ref;
  static const _key = 'assistant_check_in_no';

  /// Remembers a "No" for this client; any other answer from them clears it.
  void record(PendingSessionOutcome entry, PostSessionOutcomes? outcomes) {
    final who = entry.clientId;
    if (who == null || who.isEmpty || outcomes == null) return;
    final answers = [
      for (final list in outcomes.answersByProtocol.values) ...list,
    ];
    if (answers.isEmpty) return;
    if (answers.any((a) => a.answer.trim().toLowerCase() == 'no')) {
      state = (
        clientId: who,
        protocolName: entry.protocolName,
        at: DateTime.now(),
      );
      _ref.read(sharedPreferencesProvider).setString(
            _key,
            jsonEncode({
              'clientId': who,
              'protocolName': entry.protocolName,
              'at': state!.at.toIso8601String(),
            }),
          );
    } else if (state?.clientId == who) {
      done();
    }
  }

  /// Planned, or no longer true.
  void done() {
    state = null;
    _ref.read(sharedPreferencesProvider).remove(_key);
  }
}
