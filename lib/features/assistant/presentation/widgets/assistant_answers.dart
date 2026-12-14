import 'package:flutter/material.dart';

import '../../../../core/theme/hw_tokens.dart';
import '../../../../core/theme/widgets/hw_icon.dart';
import '../../../../core/theme/widgets/hw_primitives.dart';
import '../../../clients/domain/client_model.dart';
import '../../../history/domain/session_history_model.dart';

// The Assistant's answers you can tap (v7.3 KZ-assist).

String initialsOf(String name) {
  final w = name.trim().split(RegExp(r'\s+')).where((x) => x.isNotEmpty);
  if (w.isEmpty) return '?';
  return w.take(2).map((x) => x.characters.first.toUpperCase()).join();
}

/// Round initials: copper, or the quiet ring used in lists.
class AnswerAvatar extends StatelessWidget {
  final String name;
  final double size;
  final bool copper;
  const AnswerAvatar(this.name, {super.key, this.size = 36, this.copper = true});

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: copper ? p.sunGrad : null,
        color: copper ? null : p.card2,
        border: copper ? null : Border.all(color: p.line, width: 1.5),
      ),
      child: Text(
        initialsOf(name),
        style: TextStyle(
          fontSize: size < 30 ? 9.5 : 12,
          fontWeight: FontWeight.w800,
          color: copper ? const Color(0xFF2B1D12) : p.ink2,
        ),
      ),
    );
  }
}

/// `.kz-card`.
class AnswerCard extends StatelessWidget {
  final Widget child;
  const AnswerCard({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    return Container(
      margin: const EdgeInsets.only(top: 2, bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: p.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: p.line),
      ),
      child: child,
    );
  }
}

/// `.kz-btn`: the copper pill with a play mark.
class AnswerButton extends StatelessWidget {
  final String label;
  final VoidCallback onTap;
  const AnswerButton({super.key, required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    return Semantics(
      container: true,
      button: true,
      label: label,
      excludeSemantics: true,
      onTap: onTap,
      child: HwPress(
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          decoration: BoxDecoration(
            gradient: p.sunGrad,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const HwIcon(HwIcons.play, size: 14, color: Color(0xFF2B1D12)),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF2B1D12),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// `.kz-link`: "Past week ›".
class AnswerLink extends StatelessWidget {
  final String label;
  final VoidCallback onTap;
  const AnswerLink({super.key, required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    return HwPress(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(label,
                style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: p.ink2)),
            const SizedBox(width: 4),
            HwIcon(HwIcons.chev, size: 14, color: p.ink2),
          ],
        ),
      ),
    );
  }
}

/// One person's last session: what every unit ran, and Load.
class LastSessionAnswer extends StatelessWidget {
  final Client client;
  final SessionHistoryItem session;

  /// A protocol's unit name ("Unit 1").
  final String Function(HistoryProtocol) unitName;
  final VoidCallback onLoad;

  /// Null when there is only this one in the past week.
  final VoidCallback? onWeek;
  const LastSessionAnswer({
    super.key,
    required this.client,
    required this.session,
    required this.unitName,
    required this.onLoad,
    this.onWeek,
  });

  /// "Lower back · Option 1" from the session's Session Coach, when it ran one.
  String? _where(HistoryProtocol pr) {
    final run = session.sessionCoach;
    final mac = (pr.macAddress ?? '').trim().toUpperCase();
    if (run == null || mac.isEmpty) return null;
    for (final s in run.sets) {
      if (s.macAddress.trim().toUpperCase() == mac) {
        return '${run.bodyPartName} · Option ${s.index + 1}';
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    final at = session.createdAt;
    final support = (session.sessionCoach?.supportType ?? '').trim();
    return AnswerCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              AnswerAvatar(client.displayName),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(client.displayName,
                        style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                            color: p.ink)),
                    const SizedBox(height: 1),
                    Text(
                      [
                        if (at != null) '${dayLabel(at)} · ${clockLabel(at)}',
                        if (support.isNotEmpty) support,
                      ].join(' · '),
                      style: TextStyle(fontSize: 12, color: p.ink3),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          for (final pr in session.protocols)
            Padding(
              padding: const EdgeInsets.fromLTRB(2, 0, 2, 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 64,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 1),
                      child: Text(
                        unitName(pr).toUpperCase(),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                          letterSpacing: .5,
                          color: p.copperInk,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          (pr.protocol ?? '').trim().isEmpty
                              ? 'Session'
                              : pr.protocol!.trim(),
                          style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: p.ink),
                        ),
                        Text(_where(pr) ?? 'Body area not chosen',
                            style:
                                TextStyle(fontSize: 11.5, color: p.ink3)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 4),
          Row(
            children: [
              Expanded(
                child:
                    AnswerButton(label: 'Load this session', onTap: onLoad),
              ),
              if (onWeek != null) ...[
                const SizedBox(width: 12),
                AnswerLink(label: 'Past week', onTap: onWeek!),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

/// The people who still need a session, each with a play button.
class NeedsSessionAnswer extends StatelessWidget {
  final List<(Client, SessionHistoryItem?)> people;

  /// Everyone who needs one, when it is more than [people] shows.
  final int total;
  final void Function(Client) onStart;
  final VoidCallback onAll;
  const NeedsSessionAnswer({
    super.key,
    required this.people,
    required this.total,
    required this.onStart,
    required this.onAll,
  });

  static String _line(SessionHistoryItem? s) {
    final at = s?.createdAt;
    if (s == null || at == null) return 'No sessions yet';
    final name = (s.protocols.firstOrNull?.protocol ?? '').trim();
    return ['Last', if (name.isNotEmpty) name, dayLabel(at)].join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    return AnswerCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, (c, s)) in people.indexed) ...[
            if (i > 0) Divider(height: 1, color: p.line2),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
              child: Row(
                children: [
                  AnswerAvatar(c.displayName, copper: false),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(c.displayName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                color: p.ink)),
                        Text(_line(s),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 12, color: p.ink3)),
                      ],
                    ),
                  ),
                  Semantics(
                    container: true,
                    button: true,
                    label: 'Start a session for ${c.displayName}',
                    excludeSemantics: true,
                    onTap: () => onStart(c),
                    child: HwPress(
                      onTap: () => onStart(c),
                      child: SizedBox(
                        width: 44,
                        height: 44,
                        child: Center(
                          child: Container(
                            width: 36,
                            height: 36,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              border: Border.all(
                                  color:
                                      const Color.fromRGBO(198, 158, 131, .55),
                                  width: 1.5),
                            ),
                            child: HwIcon(HwIcons.play,
                                size: 14, color: p.copperInk),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (total > people.length)
            Align(
              alignment: Alignment.centerRight,
              child: AnswerLink(label: 'All $total on Clients', onTap: onAll),
            ),
        ],
      ),
    );
  }
}
