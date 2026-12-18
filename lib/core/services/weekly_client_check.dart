import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../features/clients/presentation/providers/client_providers.dart';
import '../../features/history/data/history_repository.dart';
import 'chime_service.dart';
import 'local_notification_service.dart';

/// F-47 "Weekly client check" (prototype LH-alerts `weeklyWatch`): once a
/// week, a phone alert naming the clients who have had a session before but
/// none in the last 14 days. Off with More > Sounds & alerts > Weekly client
/// check (or Phone alerts). Runs at most once per app start.
class WeeklyClientCheck {
  WeeklyClientCheck._();

  static bool _ranThisRun = false;
  static const _kLastWeek = 'hw_weekly_check_week';

  static Future<void> runOnce(BuildContext context) async {
    if (_ranThisRun || !ChimeService.enabled) return;
    _ranThisRun = true;
    final container = ProviderScope.containerOf(context, listen: false);
    try {
      final prefs = await ChimeService.instance.load();
      if (!prefs.weeklyCheck || !prefs.phoneAlerts) return;

      final now = DateTime.now();
      // Week starts on Sunday, like the prototype.
      final start = DateTime(now.year, now.month, now.day)
          .subtract(Duration(days: now.weekday % 7));
      final week = '${start.year}-${start.month}-${start.day}';
      final sp = await SharedPreferences.getInstance();
      if (sp.getString(_kLastWeek) == week) return;

      // Hold both lists alive while they load (they are autoDispose).
      final sSub = container.listen(allSessionsProvider.future, (_, __) {});
      final cSub = container.listen(clientListProvider.future, (_, __) {});
      final sessions = await sSub.read();
      final clients = await cSub.read();
      sSub.close();
      cSub.close();

      final last = <String, DateTime>{};
      for (final s in sessions) {
        final id = s.clientId;
        final at = s.createdAt;
        if (id == null || id.isEmpty || at == null) continue;
        final seen = last[id];
        if (seen == null || at.isAfter(seen)) last[id] = at;
      }
      final quiet = clients.where((c) {
        final at = last[c.id];
        return at != null && now.difference(at).inDays >= 14;
      }).toList();

      await sp.setString(_kLastWeek, week);
      if (quiet.isEmpty) return;

      final n = quiet.length;
      final names = quiet.take(3).map((c) => c.displayName).join(', ');
      final more = n > 3 ? ' and ${n - 3} more' : '';
      await LocalNotificationService.instance.notifyWeeklyCheck(
        n == 1
            ? '1 client has not had a session in 14 days'
            : '$n clients have not had a session in 14 days',
        '$names$more',
      );
    } catch (_) {
      // Offline or signed out — it tries again on the next app start.
    }
  }
}
