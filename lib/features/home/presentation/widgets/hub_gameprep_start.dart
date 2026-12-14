part of 'hub_modules.dart';

// ===========================================================================
// Game Prep · "Start everyone not done yet" (v7.3 LE-teams `startNotYet`)
//
// Pairs the next people still to go with the free connected units, one
// person per unit, and starts each as its own client session running that
// unit's protocol (the one picked on the Session page, else the default).
// No pad placement — the sheet says so and offers "Set them up first".
// ===========================================================================

class _PrepPair {
  final _Unit unit;
  final Client client;
  final String? protocolId;
  const _PrepPair(this.unit, this.client, this.protocolId);
}

/// `.le-gpgo`: full-width sun-gradient button above the filter.
class _StartNotYetButton extends ConsumerWidget {
  final List<GamePrepRow> left;
  const _StartNotYetButton({required this.left});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final free = [
      for (final u in _watchQuick(ref).units)
        if (!u.busy) u,
    ];
    // v7 `.btn.primary.sm.le-gpgo`: as wide as its label, 11/14 padding,
    // 13/600, the primary copper shadow.
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Align(
        alignment: Alignment.centerLeft,
        child: HwPress(
          onTap: () => _startNotYet(context, ref, left, free),
          // No `alignment` here: it would stretch the button full width.
          child: Container(
            constraints: const BoxConstraints(minHeight: 44),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            decoration: BoxDecoration(
              gradient: RefPalette.of(context).sunGrad,
              borderRadius: BorderRadius.circular(13),
              boxShadow: const [
                BoxShadow(
                  color: Color.fromRGBO(168, 123, 92, .85),
                  offset: Offset(0, 8),
                  blurRadius: 20,
                  spreadRadius: -10,
                ),
              ],
            ),
            child: Text(
              'Start everyone not done yet (${left.length})',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                letterSpacing: .13,
                color: _V6.copperText,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

Future<void> _startNotYet(BuildContext context, WidgetRef ref,
    List<GamePrepRow> left, List<_Unit> free) async {
  final messenger = ScaffoldMessenger.of(context);
  void say(String m) => messenger.showSnackBar(SnackBar(content: Text(m)));

  if (left.isEmpty) return say('Everyone has had a session today');
  if (free.isEmpty) return say('Connect a unit first');

  final picked = ref.read(selectedProtocolIdByDeviceProvider);
  final fallback = ref.read(defaultProtocolIdProvider);
  final n = math.min(left.length, free.length);
  final pairs = [
    for (var i = 0; i < n; i++)
      _PrepPair(free[i], left[i].client, picked[free[i].id] ?? fallback),
  ];

  final how = await _hubSheet<String>(
    context: context,
    builder: (sheet) => Consumer(builder: (ctx, ref, _) {
      final p = RefPalette.of(ctx);
      final list = ref.watch(protocolListProvider).valueOrNull ?? const [];
      String protoName(String? id) => id == null
          ? 'No protocol chosen'
          : list.where((x) => x.id == id).firstOrNull?.templateName ??
              'Protocol';
      final noProto = pairs.where((x) => x.protocolId == null).length;
      final waiting = left.length - n;
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Start $n of ${left.length} still to go',
              style: TextStyle(
                  fontSize: 20, fontWeight: FontWeight.w700, color: p.ink)),
          const SizedBox(height: 6),
          Text(
            'This puts the next person on each free unit, and each unit runs '
            'its own protocol. To give one person several units, set them on '
            'Session.${waiting > 0 ? ' $waiting more wait for a free unit.' : ''}',
            style: TextStyle(fontSize: 13, height: 1.45, color: p.ink2),
          ),
          const SizedBox(height: 12),
          Flexible(
            child: ListView(
              shrinkWrap: true,
              padding: EdgeInsets.zero,
              children: [
                for (final x in pairs)
                  Container(
                    margin: const EdgeInsets.only(bottom: 7),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: p.card2,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: p.line),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                x.unit.device.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w700,
                                    color: p.ink),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Flexible(
                              child: Text(
                                x.client.clientName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: p.copperInk),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${protoName(x.protocolId)} · no pad placement yet',
                          style: TextStyle(fontSize: 11.5, color: p.ink3),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          Text(
            noProto > 0
                ? 'Choose a default protocol in Quick Start first.'
                : 'These start with the protocol alone. To place pads with '
                    'Session Coach, set them up first.',
            style: TextStyle(fontSize: 12, height: 1.4, color: p.ink3),
          ),
          const SizedBox(height: 12),
          HwPress(
            onTap: () {
              if (noProto == 0) Navigator.pop(sheet, 'start');
            },
            child: Opacity(
              opacity: noProto > 0 ? .45 : 1,
              child: Container(
                constraints: const BoxConstraints(minHeight: 48),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  gradient: p.sunGrad,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Text(
                  'Start $n unit${n == 1 ? '' : 's'}',
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    color: _V6.copperText,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          HwPress(
            onTap: () => Navigator.pop(sheet, 'setup'),
            child: Container(
              constraints: const BoxConstraints(minHeight: 48),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: const Color(0xFF1E2A33),
                borderRadius: BorderRadius.circular(14),
              ),
              child: const Text(
                'Set them up first',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                ),
              ),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(sheet),
            child: const Text('Cancel'),
          ),
        ],
      );
    }),
  );
  if (how == null || !context.mounted) return;

  if (how == 'setup') {
    // The Session page holds one client at a time: open it on the first
    // person (their last plan reopens), the rest follow from Game Prep.
    _prepStart(context, ref, pairs.first.client);
    say('${pairs.first.client.clientName} is on Session. Set the pads, then '
        'Start, and come back for the next person.');
    return;
  }

  // Same guards as Quick Start: skip units that turned busy, respect the
  // plan's concurrent-device limit.
  final busy = ref.read(activeSessionsProvider.notifier).getBusyDevices();
  final go = [
    for (final x in pairs)
      if (!busy.contains(x.unit.id)) x,
  ];
  if (go.isEmpty) return say('Those units are already running.');
  final limit = ref.read(planDeviceLimitProvider).valueOrNull;
  if (limit != null && limit > 0) {
    final running = ref.read(liveDeviceCountProvider);
    if (running + go.length > limit) {
      return say('Your plan allows $limit unit(s) at a time ($running '
          'already running). Stop a unit or upgrade your plan to run more.');
    }
  }

  ref.read(sessionClientModeProvider.notifier).state = ClientMode.client;
  for (final x in go) {
    if (!context.mounted) return;
    final Protocol protocol;
    try {
      protocol = await ref.read(protocolDetailProvider(x.protocolId!).future);
    } catch (_) {
      say("Couldn't load the protocol for ${x.unit.device.name}.");
      continue;
    }
    if (!context.mounted) return;
    ref.read(selectedClientProvider.notifier).state = x.client;
    // Each launch opens its live screen; they stack, so Back walks through
    // everyone who started.
    await launchSession(
      ref,
      context,
      selections: [
        SessionDeviceSelection(
          deviceId: x.unit.id,
          protocol: protocol,
          advanced: sessionDefaultsForProtocol(protocol),
        ),
      ],
      transport: 'ble',
      clientId: x.client.id,
    );
    ref.read(recentProtocolIdsProvider.notifier).recordUsed(protocol.id);
  }
}
