import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/theme/hw_tokens.dart';
import '../../../../core/theme/widgets/hw_loading.dart';
import '../../../../core/theme/widgets/hw_primitives.dart';
import '../../../../core/utils/extensions.dart' show clockMss;
import '../../../home/presentation/widgets/hub_modules.dart'
    show ProtocolDetailBody;
import '../../../payments/data/payment_repository.dart';
import '../../domain/protocol_model.dart';
import '../../domain/protocol_plus_model.dart';
import '../providers/protocol_plus_detail_provider.dart';
import '../providers/protocol_provider.dart';

/// One protocol, opened from the Library or the Hub's "Read more": the Hub
/// card's detail (v7 KR) as a page, plus its settings. "Use this protocol"
/// asks which unit (F-04, F-12).
class ProtocolPage extends ConsumerWidget {
  final String protocolId;
  const ProtocolPage({super.key, required this.protocolId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = RefPalette.of(context);
    final async = ref.watch(protocolDetailProvider(protocolId));
    return Scaffold(
      backgroundColor: p.bg,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: HwBackBar(
                title: async.valueOrNull?.templateName ?? 'Protocol',
                onBack: () => Navigator.of(context).maybePop(),
              ),
            ),
            Expanded(
              child: async.when(
                loading: () => const HwLoading(),
                error: (_, __) => HwErrorWidget(
                  message: "Couldn't load this protocol. Check your connection.",
                  onRetry: () =>
                      ref.invalidate(protocolDetailProvider(protocolId)),
                ),
                data: (pr) {
                  final plus = pr.isProtocolPlus
                      ? ref.watch(protocolPlusDetailProvider(pr.id)).valueOrNull
                      : null;
                  return ListView(
                    padding: const EdgeInsets.fromLTRB(7, 0, 7, 28),
                    children: [
                      ProtocolDetailBody(
                        protocol: pr,
                        steps: plus?.protocols ?? const [],
                        extra: _Settings(protocol: pr, plus: plus),
                      ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Cycles, sessions and credits; for a stack also each protocol's own and the
/// switch delay.
class _Settings extends ConsumerWidget {
  final Protocol protocol;
  final ProtocolPlus? plus;
  const _Settings({required this.protocol, required this.plus});

  static String _n(int n, String one) => '$n $one${n == 1 ? '' : 's'}';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = RefPalette.of(context);
    final stack = protocol.isProtocolPlus;
    final detail = plus;
    final totals = detail == null ? null : protocolPlusTotals(detail);
    final perSecond = ref.watch(sessionTokenPerSecondCostProvider).valueOrNull;
    final rows = <(String, String)>[
      if (detail != null) ('Protocols', '${detail.protocolCount}'),
      ('Cycles', stack ? '${totals?.cycles ?? '…'}' : '${protocol.cycles.length}'),
      ('Sessions', stack ? '${totals?.sessions ?? '…'}' : '${protocol.sessions}'),
      if (detail != null)
        (
          'Switch delay',
          detail.delay <= 0
              ? 'No delay'
              : detail.delay < 60
                  ? '${detail.delay}s'
                  : clockMss(detail.delay)
        ),
      if (perSecond != null && perSecond > 0)
        (
          'Credits to run',
          '${(protocol.totalDurationSeconds * perSecond).ceil()}'
        ),
      for (final s in detail?.protocols ?? const <Protocol>[])
        (
          s.templateName,
          '${_n(s.cycles.length, 'cycle')} · ${_n(s.sessions, 'session')}'
        ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'SETTINGS',
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            letterSpacing: 1.32,
            color: p.ink3,
          ),
        ),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 4),
          decoration: BoxDecoration(
            color: p.card2,
            borderRadius: BorderRadius.circular(13),
            border: Border.all(color: p.line),
          ),
          child: Column(
            children: [
              for (final (i, r) in rows.indexed) ...[
                if (i > 0) Divider(height: 1, color: p.line),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(r.$1,
                            style: TextStyle(fontSize: 13, color: p.ink2)),
                      ),
                      const SizedBox(width: 10),
                      Text(
                        r.$2,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: p.ink,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}
