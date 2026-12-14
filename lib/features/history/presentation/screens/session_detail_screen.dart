import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/utils/extensions.dart' show clockMss;
import '../../../../core/router/route_names.dart';
import '../../../../core/theme/hw_tokens.dart';
import '../../../../core/theme/widgets/hw_primitives.dart';
import '../../../clients/domain/client_model.dart';
import '../../../clients/presentation/providers/client_providers.dart';
import '../../../home/presentation/widgets/hub_modules.dart'
    show runProtocolOnUnit;
import '../../../protocols/domain/protocol_model.dart';
import '../../../session/presentation/providers/busy_devices_provider.dart' show macAddressVariants;
import '../../../protocols/presentation/providers/protocol_provider.dart';
import '../../../session_coach/data/coach_plan_store.dart';
import '../../../devices/domain/device_model.dart';
import '../../../devices/presentation/providers/wifi_devices_provider.dart';
import '../../../session_coach/domain/session_coach_models.dart';
import '../../data/history_repository.dart';
import '../../domain/session_history_model.dart';

/// One session's record — the UI spec's `openHistDetail()` (app.js:2680).
///
/// Normally the list hands over the model via `extra`; the id path is the
/// fallback for a deep link or a cold start.
class SessionDetailScreen extends ConsumerWidget {
  final String sessionId;
  final SessionHistoryItem? item;

  const SessionDetailScreen({
    super.key,
    required this.sessionId,
    this.item,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (item != null) return _Detail(session: item!);

    // Deep-link/cold-start fallback only — the list screen normally hands the
    // item over directly via `extra`. History is scroll-paginated now, so a
    // session outside the pages already loaded isn't visible yet; keep
    // pulling more pages until it turns up or the list is exhausted.
    final pageState = ref.watch(historyPagingProvider);
    for (final s in pageState.items) {
      if (s.id == sessionId) return _Detail(session: s);
    }
    if (pageState.error != null) {
      return const _Status("Couldn't load this session.");
    }
    if (pageState.hasMore && !pageState.isLoading && !pageState.isLoadingMore) {
      Future.microtask(
          () => ref.read(historyPagingProvider.notifier).loadMore());
    }
    if (!pageState.hasMore) {
      return const _Status('Session not found.');
    }
    return const _Status('Loading session…');
  }
}

class _Detail extends ConsumerWidget {
  final SessionHistoryItem session;
  const _Detail({required this.session});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = RefPalette.of(context);
    final clients = ref.watch(clientListProvider).valueOrNull ?? const [];
    final name = session.isGuest
        ? 'Guest'
        : clients
                .where((c) => c.id == session.clientId)
                .map((c) => c.displayName)
                .firstOrNull ??
            'Client';

    final first = session.protocols.isEmpty ? null : session.protocols.first;
    final at = session.createdAt?.toLocal();
    final unitNames = {
      for (final d in ref.watch(wifiDevicesByOrgProvider).valueOrNull ??
          const <DeviceInfo>[])
        if (d.name.trim().isNotEmpty)
          d.macAddress.trim().toUpperCase(): d.name.trim(),
    };

    return Scaffold(
      backgroundColor: p.bg,
      body: SafeArea(
        bottom: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(18, 0, 18, 108),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              HwBackBar(
                title: 'Session detail',
                subtitle: at == null ? null : _stamp(at),
                onBack: () => _back(context),
              ),
              const SizedBox(height: HwSpace.s2),

              // v7 LC `addRunAgain`. A Session Coach run has its own "Load in
              // Session Coach" below, which brings every set back.
              if (first != null && !session.isSessionCoach) ...[
                _RunAgain(session: session, protocol: first, clients: clients),
                const SizedBox(height: HwSpace.s3),
              ],

              // Match the handoff detail layout: key facts first, then the
              // outcome-readiness summary and notes.
              HwCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _DetailRow('Client', name),
                    const Divider(height: 1),
                    if (session.isSessionCoach) ...[
                      _DetailRow('Session type', 'Session Coach'),
                      const Divider(height: 1),
                    ],
                    _DetailRow('Session', first?.protocol ?? '--'),
                    const Divider(height: 1),
                    _DetailRow('Duration', _formatDuration(first?.duration)),
                    const Divider(height: 1),
                    _DetailRow('Device', historyUnitName(first, unitNames)),
                    const Divider(height: 1),
                    _DetailRow('Music', 'Off'),
                  ],
                ),
              ),

              if (session.sessionCoach?.isValid == true) ...[
                const SizedBox(height: HwSpace.s2),
                _SessionCoachDetails(
                  run: session.sessionCoach!,
                  protocols: session.protocols,
                  unitNames: unitNames,
                ),
                const SizedBox(height: HwSpace.s2),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: () {
                      final run = session.sessionCoach!;
                      final plan = CoachPlanRecord.fromRun(
                        run,
                        savedAt: session.createdAt,
                        advancedSettingsByMac: {
                          for (final protocol in session.protocols)
                            if (protocol.macAddress?.trim().isNotEmpty ==
                                    true &&
                                protocol.advancedSettings != null)
                              protocol.macAddress!.trim():
                                  protocol.advancedSettings!,
                        },
                      );
                      if (plan == null) return;
                      final selected = clients
                          .where((c) => c.id == session.clientId)
                          .firstOrNull;
                      if (session.isGuest) {
                        ref.read(sessionClientModeProvider.notifier).state =
                            ClientMode.guest;
                        ref.read(selectedClientProvider.notifier).state = null;
                      } else if (selected != null) {
                        ref.read(sessionClientModeProvider.notifier).state =
                            ClientMode.client;
                        ref.read(selectedClientProvider.notifier).state =
                            selected;
                      }
                      ref
                          .read(coachHistoryRestoreRequestProvider.notifier)
                          .state = plan;
                      context.go(RoutePaths.devices);
                    },
                    icon: const Icon(Icons.replay_rounded),
                    label: const Text('Load in Session Coach'),
                  ),
                ),
              ],

              const SizedBox(height: HwSpace.s2),
              const HwEyebrow('Outcome check'),
              HwCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final qa in _answers(session)) _AnswerRow(qa),
                    if (_answers(session).isEmpty)
                      Text('Not answered.',
                          style:
                              TextStyle(fontSize: HwType.sm, color: p.ink2)),
                  ],
                ),
              ),

              if (session.sessionNotes?.isNotEmpty == true) ...[
                const SizedBox(height: HwSpace.s2),
                const HwEyebrow('Notes'),
                HwCard(
                  child: Text(
                    session.sessionNotes!,
                    style: TextStyle(
                        fontSize: HwType.sm, height: 1.5, color: p.ink2),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// Every answered outcome question across the session's protocols, de-duped
  /// by question text (a Protocol Plus run logs the same question per
  /// sub-protocol).
  static List<HistoryQuestionAnswer> _answers(SessionHistoryItem s) {
    final seen = <String>{};
    final out = <HistoryQuestionAnswer>[];
    for (final p in s.protocols) {
      for (final qa in p.questionAnswers) {
        if (qa.answer.trim().isEmpty) continue;
        if (!seen.add(qa.question)) continue;
        out.add(qa);
      }
    }
    return out;
  }

  static String _formatDuration(int? seconds) {
    if (seconds == null || seconds <= 0) return '--';
    return clockMss(seconds);
  }

  static String _stamp(DateTime at) => '${dayLabel(at)} · ${clockLabel(at)}';

  static void _back(BuildContext context) {
    if (context.canPop()) {
      context.pop();
    } else {
      context.go(RoutePaths.history);
    }
  }
}

/// "Run again for Jaylen" / "Use for another client": puts this session's
/// protocol on a unit the practitioner picks, for that person.
class _RunAgain extends ConsumerWidget {
  final SessionHistoryItem session;
  final HistoryProtocol protocol;
  final List<Client> clients;
  const _RunAgain({
    required this.session,
    required this.protocol,
    required this.clients,
  });

  static String _first(String name) => name.trim().split(RegExp(r'\s+')).first;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final own = clients.where((c) => c.id == session.clientId).firstOrNull;
    return Column(
      children: [
        HwButton(
          label: own == null
              ? 'Run again'
              : 'Run again for ${_first(own.displayName)}',
          onTap: () => _run(context, ref, own),
        ),
        const SizedBox(height: 10),
        HwButton(
          label: 'Use for another client',
          filled: false,
          onTap: () async {
            final who = await showHwSheet<Client>(
              context: context,
              builder: (_) => _WhoSheet(
                protocol: protocol.protocol ?? 'This session',
                ranFor: own != null
                    ? _first(own.displayName)
                    : session.isGuest
                        ? 'Guest'
                        : 'this client',
                clients: [
                  for (final c in clients)
                    if (c.id != session.clientId) c
                ]..sort((a, b) => a.displayName
                    .toLowerCase()
                    .compareTo(b.displayName.toLowerCase())),
              ),
            );
            if (who != null && context.mounted) await _run(context, ref, who);
          },
        ),
      ],
    );
  }

  Future<void> _run(BuildContext context, WidgetRef ref, Client? who) async {
    final messenger = ScaffoldMessenger.of(context);
    List<Protocol> all;
    try {
      all = await ref.read(protocolListProvider.future);
    } catch (_) {
      messenger.showSnackBar(const SnackBar(
          content: Text('Couldn\u2019t load protocols. Try again.')));
      return;
    }
    if (!context.mounted) return;
    // By name first: a Protocol Plus run is logged with the id of the first
    // protocol inside it, so the id alone can point at the wrong one.
    final name = (protocol.protocol ?? '').trim().toLowerCase();
    final pr = all
            .where((x) =>
                name.isNotEmpty && x.templateName.trim().toLowerCase() == name)
            .firstOrNull ??
        all.where((x) => x.id == protocol.protocolId).firstOrNull;
    if (pr == null) {
      messenger.showSnackBar(const SnackBar(
          content: Text('This protocol is not in your library now')));
      return;
    }
    if (pr.active) {
      ref.read(sessionClientModeProvider.notifier).state =
          who == null ? ClientMode.guest : ClientMode.client;
      ref.read(selectedClientProvider.notifier).state = who;
    }
    await runProtocolOnUnit(context, ref, pr,
        forWho: who?.displayName ?? 'Guest');
  }
}

/// v7 LC `otherClient`: "Use this setup for who?".
class _WhoSheet extends StatefulWidget {
  final String protocol;
  final String ranFor;
  final List<Client> clients;
  const _WhoSheet({
    required this.protocol,
    required this.ranFor,
    required this.clients,
  });

  @override
  State<_WhoSheet> createState() => _WhoSheetState();
}

class _WhoSheetState extends State<_WhoSheet> {
  String _q = '';

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    final hits = [
      for (final c in widget.clients)
        if (c.displayName.toLowerCase().contains(_q)) c
    ];
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Use this setup for who?',
            style: TextStyle(
                fontSize: 18, fontWeight: FontWeight.w700, color: p.ink)),
        const SizedBox(height: 4),
        Text('${widget.protocol}, the same way it ran for ${widget.ranFor}.',
            style: TextStyle(fontSize: 12.5, color: p.ink3)),
        const SizedBox(height: 12),
        TextField(
          onChanged: (v) => setState(() => _q = v.trim().toLowerCase()),
          style: TextStyle(fontSize: 15, color: p.ink),
          decoration: const InputDecoration(hintText: 'Find a client'),
        ),
        const SizedBox(height: 6),
        if (hits.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 18),
            child: Text('No clients found',
                style: TextStyle(fontSize: HwType.sm, color: p.ink3)),
          ),
        for (final (i, c) in hits.indexed) ...[
          if (i > 0) Divider(height: 1, color: p.divider),
          HwRow(
            title: c.displayName,
            subtitle: (c.sport ?? '').isEmpty ? null : c.sport,
            onTap: () => Navigator.pop(context, c),
          ),
        ],
        HwSkipLink(label: 'Cancel', onTap: () => Navigator.pop(context)),
      ],
    );
  }
}

class _SessionCoachDetails extends StatefulWidget {
  final SessionCoachRun run;
  final List<HistoryProtocol> protocols;

  /// Registered unit names by MAC (upper case), so a set shows the unit's
  /// name instead of its raw address.
  final Map<String, String> unitNames;

  const _SessionCoachDetails({
    required this.run,
    required this.protocols,
    this.unitNames = const {},
  });

  @override
  State<_SessionCoachDetails> createState() => _SessionCoachDetailsState();
}

class _SessionCoachDetailsState extends State<_SessionCoachDetails> {
  final Set<int> _expandedSets = {};

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const HwEyebrow('Session Coach details'),
        HwCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _DetailRow('Body area', widget.run.bodyPartName),
              const Divider(height: 1),
              _DetailRow('Support type', widget.run.supportType),
            ],
          ),
        ),
        for (final (index, set) in widget.run.sets.indexed) ...[
          const SizedBox(height: HwSpace.s2),
          HwCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  setTitle(index, set.name),
                  style: const TextStyle(
                    fontSize: HwType.sm,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                _DetailRow('Protocol', set.protocolName),
                _DetailRow(
                    'Device',
                    widget.unitNames[set.macAddress.trim().toUpperCase()] ??
                        'Hydrawav3 unit'),
                if (set.startDelay != null)
                  _DetailRow('Start delay', '${set.startDelay}s'),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: ActionChip(
                    avatar: Icon(
                      _expandedSets.contains(index)
                          ? Icons.expand_less_rounded
                          : Icons.expand_more_rounded,
                      size: 18,
                    ),
                    label: const Text('Advanced settings'),
                    onPressed: () => setState(() {
                      if (!_expandedSets.add(index)) {
                        _expandedSets.remove(index);
                      }
                    }),
                  ),
                ),
                if (_expandedSets.contains(index)) ...[
                  const Divider(height: 1),
                  ..._settingsFor(set).entries.map(
                        (entry) => _DetailRow(
                          _settingLabel(entry.key),
                          _settingValue(entry.value),
                        ),
                      ),
                  if (_settingsFor(set).isEmpty)
                    const _DetailRow('Settings', 'No saved settings'),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }

  Map<String, dynamic> _settingsFor(SessionCoachRunSet set) {
    final matching = widget.protocols.where((protocol) =>
        protocol.protocolId == set.protocolId &&
        protocol.macAddress == set.macAddress);
    final protocol = matching.firstOrNull ??
        widget.protocols
            .where((protocol) => protocol.protocolId == set.protocolId)
            .firstOrNull ??
        widget.protocols
            .where((protocol) => protocol.macAddress == set.macAddress)
            .firstOrNull;
    return protocol?.advancedSettings ?? const {};
  }

  static String _settingLabel(String key) {
    final words = key.replaceAllMapped(
      RegExp(r'([a-z0-9])([A-Z])'),
      (match) => '${match[1]} ${match[2]}',
    );
    return words.isEmpty
        ? words
        : '${words[0].toUpperCase()}${words.substring(1)}';
  }

  static String _settingValue(dynamic value) {
    if (value is bool) return value ? 'On' : 'Off';
    if (value is Map || value is List) return value.toString();
    return value?.toString() ?? '--';
  }
}

class _DetailRow extends StatelessWidget {
  final String label;
  final String value;
  const _DetailRow(this.label, this.value);

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 80,
            child: Text(
              label,
              style: TextStyle(fontSize: HwType.cap, color: p.ink3),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: HwType.sm, color: p.ink),
            ),
          ),
        ],
      ),
    );
  }
}

/// One outcome-check question and the answer that was given.
class _AnswerRow extends StatelessWidget {
  final HistoryQuestionAnswer qa;
  const _AnswerRow(this.qa);

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            qa.question,
            style: TextStyle(fontSize: HwType.cap, color: p.ink3),
          ),
          const SizedBox(height: 2),
          Text(
            qa.answer,
            style: TextStyle(
              fontSize: HwType.sm,
              fontWeight: FontWeight.w700,
              color: p.ink,
            ),
          ),
        ],
      ),
    );
  }
}

class _Status extends StatelessWidget {
  final String message;
  const _Status(this.message);

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    return Scaffold(
      backgroundColor: p.bg,
      body: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              HwBackBar(
                title: 'Session detail',
                onBack: () => _Detail._back(context),
              ),
              const SizedBox(height: 60),
              Text(
                message,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: HwType.sm, color: p.ink2),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The unit's registered name; a stored name that is only a Bluetooth id
/// reads generically instead.
String historyUnitName(HistoryProtocol? pr, Map<String, String> names) {
  if (pr == null) return '--';
  final stored = (pr.deviceName ?? '').trim();
  final mac = (pr.macAddress ?? '').trim();
  for (final key in [mac, stored]) {
    if (key.isEmpty) continue;
    for (final v in {key, ...macAddressVariants(key)}) {
      final name = names[v.toUpperCase()];
      if (name != null) return name;
    }
  }
  final raw = RegExp(r'^[0-9A-Fa-f]{2}([:-]?[0-9A-Fa-f]{2}){5,}$|'
      r'^[0-9A-Fa-f]{8}-([0-9A-Fa-f]{4}-){3}[0-9A-Fa-f]{12}$');
  if (stored.isNotEmpty && !raw.hasMatch(stored)) return stored;
  return stored.isEmpty && mac.isEmpty ? '--' : 'Hydrawav3 unit';
}
