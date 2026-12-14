import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/utils/extensions.dart' show clockMss;
import '../../../../core/theme/hw_tokens.dart';
import '../../../../core/theme/widgets/hw_primitives.dart';
import '../../../clients/presentation/providers/client_providers.dart';
import '../../../history/data/history_repository.dart';
import '../../../history/domain/session_history_model.dart';
import '../../../session/presentation/providers/busy_devices_provider.dart';

Set<String> _unitMacs(String mac) => {
      for (final v in {mac.trim(), ...macAddressVariants(mac)})
        if (v.isNotEmpty) v.toUpperCase(),
    };

/// The sessions in [all] that ran on the unit with this [mac], newest first.
/// A unit's Bluetooth MAC can be one off its registered one, so ±1 counts.
List<SessionHistoryItem> sessionsOnUnit(
    List<SessionHistoryItem> all, String mac) {
  final wanted = _unitMacs(mac);
  final out = [
    for (final s in all)
      if (s.protocols.any(
          (p) => wanted.contains((p.macAddress ?? '').trim().toUpperCase())))
        s,
  ];
  out.sort((a, b) =>
      (b.createdAt ?? DateTime(0)).compareTo(a.createdAt ?? DateTime(0)));
  return out;
}

/// v7 `KL-units` — the sessions run on one unit: how many, and the latest 6.
class UnitSessionsCard extends ConsumerWidget {
  final String mac;
  const UnitSessionsCard({super.key, required this.mac});

  static const _shown = 6;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = RefPalette.of(context);
    final micro = TextStyle(fontSize: 13, height: 1.45, color: p.ink3);
    final all = ref.watch(allSessionsProvider);
    final list = all.valueOrNull == null
        ? null
        : sessionsOnUnit(all.valueOrNull!, mac);
    final today = list
            ?.where((s) =>
                s.createdAt != null && dayLabel(s.createdAt!) == 'Today')
            .length ??
        0;
    final clients = ref.watch(clientListProvider).valueOrNull ?? const [];

    String who(SessionHistoryItem s) => s.isGuest
        ? 'Guest'
        : clients
                .where((c) => c.id == s.clientId)
                .map((c) => c.displayName)
                .firstOrNull ??
            'Client';

    String line(SessionHistoryItem s) {
      final pr = s.protocols
          .where((x) => _unitMacs(mac)
              .contains((x.macAddress ?? '').trim().toUpperCase()))
          .firstOrNull;
      final name = (pr?.protocol ?? '').trim();
      final secs = pr?.duration ?? 0;
      return [
        if (s.createdAt != null)
          '${dayLabel(s.createdAt!)} · ${clockLabel(s.createdAt!)}',
        if (name.isNotEmpty) name,
        if (secs > 0) clockMss(secs),
      ].join(' · ');
    }

    return HwCard(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                // the history this reads is the signed-in person's own
                child: Text('Your sessions on this unit',
                    style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                        color: p.ink)),
              ),
              if (list != null)
                Text(
                  '${list.length} in all${today > 0 ? ' · $today today' : ''}',
                  style: TextStyle(fontSize: 12, color: p.ink3),
                ),
            ],
          ),
          const SizedBox(height: 6),
          if (list == null)
            all.hasError
                ? Row(
                    children: [
                      Expanded(
                          child:
                              Text("Couldn't load the sessions.", style: micro)),
                      TextButton(
                        onPressed: () => ref.invalidate(allSessionsProvider),
                        child: const Text('Retry'),
                      ),
                    ],
                  )
                : Text('Loading…', style: micro)
          else if (list.isEmpty)
            Text(
              'You have not run a session on this unit yet. Each one will '
              'show here.',
              style: micro,
            )
          else ...[
            for (var i = 0; i < list.length && i < _shown; i++)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(vertical: 9),
                decoration: i == 0
                    ? null
                    : BoxDecoration(
                        border: Border(top: BorderSide(color: p.divider))),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(who(list[i]),
                        style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: p.ink)),
                    const SizedBox(height: 2),
                    Text(line(list[i]), style: micro),
                  ],
                ),
              ),
            if (list.length > _shown)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text('Showing the latest $_shown of ${list.length}.',
                    style: micro),
              ),
          ],
        ],
      ),
    );
  }
}
