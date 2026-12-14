import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/router/route_names.dart';
import '../../../../core/theme/hw_tokens.dart';
import '../../../clients/domain/client_model.dart';
import '../../../clients/presentation/providers/client_providers.dart';
import '../../../devices/presentation/providers/session_plan_provider.dart';
import '../../../devices/presentation/screens/device_list_screen.dart'
    show selectedProtocolIdByDeviceProvider;
import '../../../session/presentation/providers/check_in_no_provider.dart';
import '../../../session_coach/data/coach_plan_store.dart';
import '../../../session_coach/domain/session_coach_models.dart';
import 'assistant_answers.dart';

/// One person, one body area, one unit: always the area's Option 1.
class AssistantPlanLine {
  final Client client;
  final String areaId;
  final String areaName;
  final String goal;
  final CoachSet set;
  final CoachProtocolRef protocol;
  const AssistantPlanLine({
    required this.client,
    required this.areaId,
    required this.areaName,
    required this.goal,
    required this.set,
    required this.protocol,
  });
}

/// v7 `.le-plan`: one unit per line, set up only when it is tapped.
class AssistantPlanAnswer extends ConsumerStatefulWidget {
  final List<AssistantPlanLine> lines;
  final List<({String id, String name})> units;

  /// People asked for whose body area has no pad placement yet.
  final List<String> missing;
  const AssistantPlanAnswer({
    super.key,
    required this.lines,
    required this.units,
    this.missing = const [],
  });

  @override
  ConsumerState<AssistantPlanAnswer> createState() =>
      _AssistantPlanAnswerState();
}

class _AssistantPlanAnswerState extends ConsumerState<AssistantPlanAnswer> {
  bool _used = false;

  int get _n => math.min(widget.lines.length, widget.units.length);

  void _setUp() {
    setState(() => _used = true);
    final lines = widget.lines.take(_n).toList();
    final units = widget.units;
    // the session's own client is the first person; each unit has its own
    ref.read(sessionClientModeProvider.notifier).state = ClientMode.client;
    ref.read(selectedClientProvider.notifier).state = lines.first.client;
    ref.read(unitClientProvider.notifier).update((m) => {
          ...m,
          for (var i = 0; i < lines.length; i++)
            units[i].id: UnitWho(lines[i].client),
        });
    ref.read(selectedProtocolIdByDeviceProvider.notifier).update((m) => {
          ...m,
          for (var i = 0; i < lines.length; i++)
            units[i].id: lines[i].protocol.id,
        });
    ref.read(assistantPlanRequestProvider.notifier).state = [
      for (var i = 0; i < lines.length; i++)
        CoachPlanRecord(
          bodyPartId: lines[i].areaId,
          bodyPartName: lines[i].areaName,
          goal: lines[i].goal,
          savedAt: DateTime.now(),
          sets: [
            CoachPlanSet(
              index: 0,
              setId: lines[i].set.id,
              name: lines[i].set.name,
              protocolId: lines[i].protocol.id,
              protocolName: lines[i].protocol.name,
              unitId: units[i].id,
            ),
          ],
        ),
    ];
    context.go(RoutePaths.devices);
  }

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    final waiting = widget.lines.length - _n;
    final warn = TextStyle(fontSize: 12.5, height: 1.4, color: p.copperInk);
    return AnswerCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            _n == 0
                ? 'Your plan'
                : 'One plan, $_n unit${_n == 1 ? '' : 's'}',
            style: TextStyle(
                fontSize: 15, fontWeight: FontWeight.w800, color: p.ink),
          ),
          const SizedBox(height: 8),
          for (var i = 0; i < widget.lines.length; i++)
            Container(
              margin: const EdgeInsets.only(bottom: 7),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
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
                          widget.lines[i].client.displayName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                              color: p.ink),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          i < _n ? widget.units[i].name : 'No free unit',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: i < _n ? p.copperInk : p.ink3),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    [
                      widget.lines[i].areaName,
                      'Option 1',
                      if (widget.lines[i].protocol.name.trim().isNotEmpty)
                        widget.lines[i].protocol.name.trim(),
                    ].join(' · '),
                    style: TextStyle(fontSize: 12.5, color: p.ink3),
                  ),
                ],
              ),
            ),
          if (widget.missing.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                  'No pad placement yet for ${widget.missing.join(', ')}.',
                  style: warn),
            ),
          if (_n == 0)
            Text('Connect a unit first.', style: warn)
          else ...[
            if (waiting > 0)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                    '$waiting more need${waiting == 1 ? 's' : ''} a free unit.',
                    style: warn),
              ),
            if (_used)
              Text('Set up on the Session page.',
                  style: TextStyle(fontSize: 12.5, color: p.ink3))
            else
              AnswerButton(label: 'Set these up', onTap: _setUp),
          ],
        ],
      ),
    );
  }
}

/// v7 `.lg-no`: after a "No" at check-in, plan that person's next session.
class CheckInNoCard extends ConsumerWidget {
  const CheckInNoCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final no = ref.watch(checkInNoProvider);
    if (no == null) return const SizedBox.shrink();
    final client = (ref.watch(clientListProvider).valueOrNull ?? const [])
        .where((c) => c.id == no.clientId)
        .firstOrNull;
    if (client == null) return const SizedBox.shrink();
    final p = RefPalette.of(context);
    final first = client.displayName.trim().split(RegExp(r'\s+')).first;
    return Padding(
      padding: const EdgeInsets.only(top: 22),
      child: AnswerCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '$first said no after '
              '${no.protocolName.isEmpty ? 'their session' : no.protocolName}',
              style: TextStyle(
                  fontSize: 15, fontWeight: FontWeight.w800, color: p.ink),
            ),
            const SizedBox(height: 4),
            Text(
              'Next time, try a different pad option or another protocol, and '
              'check in again.',
              style: TextStyle(fontSize: 12.5, height: 1.5, color: p.ink3),
            ),
            const SizedBox(height: 10),
            AnswerButton(
              label: 'Plan $first’s next session',
              onTap: () {
                final messenger = ScaffoldMessenger.of(context);
                ref.read(checkInNoProvider.notifier).done();
                ref.read(sessionClientModeProvider.notifier).state =
                    ClientMode.client;
                ref.read(selectedClientProvider.notifier).state = client;
                context.go(RoutePaths.devices);
                messenger
                  ..clearSnackBars()
                  ..showSnackBar(SnackBar(
                      content: Text('$first is picked. Choose a different '
                          'option or protocol on a unit.')));
              },
            ),
          ],
        ),
      ),
    );
  }
}
