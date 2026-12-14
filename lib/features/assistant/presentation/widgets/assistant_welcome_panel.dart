import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/router/route_names.dart';
import '../../../../core/theme/hw_tokens.dart';
import '../../../../core/theme/widgets/hw_primitives.dart';
import '../../../../core/theme/widgets/hw_tablet.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import '../../../clients/domain/client_model.dart';
import '../../../clients/presentation/providers/client_providers.dart';
import '../../../history/data/history_repository.dart';
import '../../../history/domain/session_history_model.dart';
import '../../../home/presentation/widgets/hub_modules.dart'
    show watchHubUnitsReady;
import '../../../payments/presentation/providers/token_balance_provider.dart';
import '../../../tour/app_tour.dart' show tourKey;
import 'assistant_answers.dart';
import 'assistant_plan.dart';

/// v7.3 K5 + KZ — the Assistant's opening view on an empty conversation: the
/// greeting, "Today" (only facts worth acting on) and a few questions to try.
/// It goes away as soon as anything is said or tapped. The people and the
/// shortcuts sit in [AssistantDock], above the typing box.
class AssistantWelcomePanel extends ConsumerWidget {
  /// Asks a question, as if it was typed and sent.
  final void Function(String question) onAsk;

  const AssistantWelcomePanel({super.key, required this.onAsk});

  static String _greeting(DateTime now) {
    final h = now.hour;
    if (h < 12) return 'Good morning';
    if (h < 17) return 'Good afternoon';
    return 'Good evening';
  }

  /// v7's pool, less "Which units are ready right now?": nothing can answer
  /// that one yet, and the units are right there under Today.
  static const _pool = [
    'Where do I place the pads for lower back discomfort?',
    'Who do I contact for technical support?',
    'What suits a tight hamstring?',
    'Can I run two units at once?',
    'What did I run for this client last time?',
    'How long is a recovery session?',
    'Who still needs a session today?',
  ];

  /// Three of them, picked once per app start.
  static final List<String> _try =
      ([..._pool]..shuffle(math.Random())).take(3).toList();

  static const _howTo = 'How do I use the app?';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = RefPalette.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final user = ref.watch(authStateProvider).user;
    final first = (user?.firstName?.trim().isNotEmpty ?? false)
        ? user!.firstName!.trim()
        : (user?.displayName ?? '').trim().split(' ').first;

    // Today
    final sessions = ref.watch(allSessionsProvider).valueOrNull;
    final clients = ref.watch(clientListProvider).valueOrNull;
    final units = watchHubUnitsReady(ref);
    final credits = ref.watch(tokenBalanceProvider);
    final had = sessions == null ? null : clientsSeenToday(sessions);
    final toGo = had == null || clients == null
        ? 0
        : clients.where((c) => !had.contains(c.id)).length;
    final facts = <Widget>[
      if (toGo > 0)
        _Fact(
          value: '$toGo',
          label: toGo == 1
              ? 'client still needs a session'
              : 'clients still need a session',
          onTap: () => onAsk('Who still needs a session today?'),
        ),
      if (units.total > 0)
        _Fact(
          value: '${units.connected}/${units.total}',
          label: 'units connected',
          warn: units.connected < units.total,
          onTap: () => context.go(RoutePaths.devices),
        ),
      if (credits != null && credits <= 5)
        _Fact(
          value: credits == credits.roundToDouble()
              ? '${credits.round()}'
              : credits.toStringAsFixed(1),
          label: 'credits left on your plan',
          warn: true,
          onTap: () => context.go(RoutePaths.settings),
        ),
    ];

    // Questions: about the person picked on the Session page, when there is one.
    final picked = ref.watch(sessionClientModeProvider) == ClientMode.client
        ? ref.watch(selectedClientProvider)
        : null;
    final questions = picked == null
        ? _try
        : () {
            final f = picked.displayName.trim().split(RegExp(r'\s+')).first;
            SessionHistoryItem? last;
            for (final s in sessions ?? const <SessionHistoryItem>[]) {
              if (s.clientId == picked.id &&
                  (s.sessionCoach?.bodyPartName ?? '').isNotEmpty &&
                  (last?.createdAt == null ||
                      (s.createdAt?.isAfter(last!.createdAt!) ?? false))) {
                last = s;
              }
            }
            final area =
                (last?.sessionCoach?.bodyPartName ?? 'lower back').toLowerCase();
            return [
              'What did I run for $f last time?',
              'Does $f still need a session today?',
              'Where do I place the pads for $f’s $area?',
            ];
          }();

    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: HwTablet.of(context) ? HwTablet.read : double.infinity,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.fromLTRB(18, 16, 18, 10),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(22),
                border: Border.all(
                    color: dark
                        ? const Color.fromRGBO(222, 179, 147, .26)
                        : p.cardline),
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: dark
                      ? const [Color(0xFF243240), Color(0xFF18222A)]
                      : const [Color(0xFFF6E9DC), Color(0xFFFBF7F3)],
                ),
              ),
              child: Text(
                '${_greeting(DateTime.now())}${first.isEmpty ? '' : ', $first'}',
                style: TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -.19,
                  color: p.ink,
                ),
              ),
            ),
            AnimatedSize(
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOut,
              alignment: Alignment.topCenter,
              child: facts.isEmpty
                  ? const SizedBox(width: double.infinity)
                  : Column(
                      key: tourKey('assistant.today'),
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const SizedBox(height: 22),
                        const _Eyebrow('Today'),
                        IntrinsicHeight(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              for (var i = 0; i < facts.length; i++) ...[
                                if (i > 0) const SizedBox(width: 8),
                                Expanded(child: facts[i]),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
            ),
            const CheckInNoCard(),
            const SizedBox(height: 26),
            Column(
              key: tourKey('assistant.try'),
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _Eyebrow(picked == null
                    ? 'Try asking'
                    : 'Ask about ${picked.displayName}'),
                for (final q in [...questions, _howTo])
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: _Question(q, onTap: () => onAsk(q)),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Ids of the people with a session today.
Set<String> clientsSeenToday(List<SessionHistoryItem> sessions) {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  return {
    for (final s in sessions)
      if (!s.isGuest &&
          s.clientId != null &&
          s.createdAt != null &&
          !s.createdAt!.isBefore(today))
        s.clientId!,
  };
}

class _Eyebrow extends StatelessWidget {
  final String text;
  const _Eyebrow(this.text);

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(2, 0, 2, 8),
        child: Text(
          text.toUpperCase(),
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w800,
            letterSpacing: 1.3,
            color: RefPalette.of(context).ink3,
          ),
        ),
      );
}

/// `.kz-fact`.
class _Fact extends StatelessWidget {
  final String value;
  final String label;
  final bool warn;
  final VoidCallback onTap;
  const _Fact({
    required this.value,
    required this.label,
    required this.onTap,
    this.warn = false,
  });

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    return Semantics(
      container: true,
      button: true,
      label: '$value $label',
      excludeSemantics: true,
      onTap: onTap,
      child: HwPress(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: p.card,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: p.line),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                value,
                style: TextStyle(
                  fontSize: 20,
                  height: 1.1,
                  fontWeight: FontWeight.w800,
                  color: warn ? p.copperInk : p.ink,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(height: 3),
              Text(
                label,
                style: TextStyle(
                  fontSize: 11.5,
                  height: 1.25,
                  fontWeight: FontWeight.w600,
                  color: p.ink3,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// `.v73x-q`: one suggested question, full width so none is cut short.
class _Question extends StatelessWidget {
  final String text;
  final VoidCallback onTap;
  const _Question(this.text, {required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    return Semantics(
      container: true,
      button: true,
      child: HwPress(
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          alignment: Alignment.centerLeft,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          decoration: BoxDecoration(
            color: p.card2,
            borderRadius: BorderRadius.circular(11),
            border: Border.all(color: p.lineCtl),
          ),
          child: Text(
            text,
            style: TextStyle(
              fontSize: 14,
              height: 1.35,
              fontWeight: FontWeight.w600,
              color: p.ink,
            ),
          ),
        ),
      ),
    );
  }
}

/// The one sideways row above the typing box: the last people you worked with,
/// then what the Assistant does. Shown with the opening view only.
class AssistantDock extends ConsumerWidget {
  final bool university;
  final VoidCallback onPrepUser;
  final VoidCallback onRecovery;
  final VoidCallback onFindPads;

  const AssistantDock({
    super.key,
    required this.university,
    required this.onPrepUser,
    required this.onRecovery,
    required this.onFindPads,
  });

  /// The last three people with a session, most recent first.
  static List<Client> recent(
      List<SessionHistoryItem> sessions, List<Client> clients) {
    final byId = {for (final c in clients) c.id: c};
    final sorted = [...sessions]..sort((a, b) =>
        (b.createdAt ?? DateTime(0)).compareTo(a.createdAt ?? DateTime(0)));
    final out = <Client>[];
    for (final s in sorted) {
      final c = byId[s.clientId];
      if (s.isGuest || c == null || out.contains(c)) continue;
      out.add(c);
      if (out.length == 3) break;
    }
    return out;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = RefPalette.of(context);
    final sessions = ref.watch(allSessionsProvider).valueOrNull;
    final clients = ref.watch(clientListProvider).valueOrNull;
    final people = sessions == null || clients == null
        ? const <Client>[]
        : recent(sessions, clients);

    // The squad ones need a team roster; clinics see them dimmed.
    void teamsOnly() => ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Available on team accounts.')),
        );
    final acts = <(String, VoidCallback, bool)>[
      ('Prep a client', onPrepUser, true),
      (
        'Prep the squad',
        university ? () => context.go(RoutePaths.home) : teamsOnly,
        university
      ),
      ('Recovery', onRecovery, true),
      ('Find pad placements', onFindPads, true),
      (
        'Game Ready board',
        university ? () => context.go(RoutePaths.users) : teamsOnly,
        university
      ),
      ('Past sessions', () => context.go(RoutePaths.history), true),
    ];

    return Container(
      key: tourKey('assistant.dock'),
      decoration: BoxDecoration(
        color: p.bg,
        border: Border(top: BorderSide(color: p.line)),
      ),
      child: ShaderMask(
        // the right edge fades, so a half-cut chip reads as "more that way"
        blendMode: BlendMode.dstIn,
        shaderCallback: (r) => const LinearGradient(
          colors: [Colors.white, Colors.white, Colors.transparent],
          stops: [0, .95, 1],
        ).createShader(r),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(12, 4, 24, 4),
          child: Row(
            children: [
              for (final c in people)
                _DockChip(
                  label: c.displayName.trim().split(RegExp(r'\s+')).first,
                  semantics: 'Set up a session for ${c.displayName}',
                  avatar: c.displayName,
                  onTap: () {
                    // Session Plan with this person already selected.
                    ref.read(selectedClientProvider.notifier).state = c;
                    ref.read(sessionClientModeProvider.notifier).state =
                        ClientMode.client;
                    context.go(RoutePaths.devices);
                  },
                ),
              if (people.isNotEmpty)
                Container(
                  width: 1,
                  height: 30,
                  margin: const EdgeInsets.only(left: 2, right: 10),
                  color: p.line,
                ),
              for (final (label, onTap, on) in acts)
                _DockChip(label: label, dim: !on, onTap: onTap),
            ],
          ),
        ),
      ),
    );
  }
}

class _DockChip extends StatelessWidget {
  final String label;
  final String? avatar;
  final String? semantics;
  final bool dim;
  final VoidCallback onTap;
  const _DockChip({
    required this.label,
    required this.onTap,
    this.avatar,
    this.semantics,
    this.dim = false,
  });

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    return Semantics(
      container: true,
      button: true,
      label: semantics ?? (dim ? '$label, available on team accounts' : label),
      excludeSemantics: true,
      onTap: onTap,
      child: HwPress(
        onTap: onTap,
        // 36 px pill in a 44 px touch area
        child: Padding(
          padding: const EdgeInsets.only(top: 4, bottom: 4, right: 8),
          child: Container(
            height: 36,
            padding: EdgeInsets.only(left: avatar == null ? 12 : 6, right: 12),
            decoration: BoxDecoration(
              color: p.card2,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: p.lineCtl),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (avatar != null) ...[
                  AnswerAvatar(avatar!, size: 22),
                  const SizedBox(width: 6),
                ],
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: dim ? p.ink3 : p.ink,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
