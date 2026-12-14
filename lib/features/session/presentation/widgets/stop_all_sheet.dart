import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../core/theme/hw_tokens.dart';
import '../../../../core/theme/widgets/hw_primitives.dart';

/// One running unit, as the Stop all question names it.
class StopAllUnit {
  final String unit;

  /// The client, or "Guest". Null when it isn't known here (a run started on
  /// another device).
  final String? who;
  final Duration remaining;
  final bool paused;

  /// The unit's Bluetooth link to this phone is down.
  final bool lost;
  const StopAllUnit({
    required this.unit,
    required this.remaining,
    this.who,
    this.paused = false,
    this.lost = false,
  });
}

/// v7 asks before Stop all when several units are running, or when a unit has
/// lost its link. One linked unit stops straight away.
bool stopAllNeedsConfirm(List<StopAllUnit> units) =>
    units.length > 1 || units.any((u) => u.lost);

/// v7's Stop all question (`LB-records` §2): names every unit with its time
/// left. True only when the practitioner chose to stop. [read] is asked again
/// every second, so the times keep moving; the sheet closes itself if the
/// session ends while it is open.
Future<bool> showStopAllSheet(
  BuildContext context, {
  required List<StopAllUnit> Function() read,
}) async =>
    await showHwSheet<bool>(
      context: context,
      builder: (_) => StopAllSheet(read: read),
    ) ??
    false;

class StopAllSheet extends StatefulWidget {
  final List<StopAllUnit> Function() read;
  const StopAllSheet({super.key, required this.read});

  @override
  State<StopAllSheet> createState() => _StopAllSheetState();
}

class _StopAllSheetState extends State<StopAllSheet> {
  Timer? _tick;
  late List<StopAllUnit> _units = widget.read();
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || _closing) return;
      final next = widget.read();
      if (next.isEmpty) {
        _close(false);
        return;
      }
      setState(() => _units = next);
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  void _close(bool stop) {
    if (_closing) return;
    _closing = true;
    Navigator.of(context).pop(stop);
  }

  static String _clock(Duration d) {
    final s = d.isNegative ? 0 : d.inSeconds;
    return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    final n = _units.length;
    final what = n == 1 ? 'this unit' : 'all $n units';
    final lost = _units.any((u) => u.lost);
    const body = TextStyle(fontSize: 13.5, height: 1.5);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Stop $what?',
          textAlign: TextAlign.center,
          style: TextStyle(
              fontSize: 18, fontWeight: FontWeight.w700, color: p.ink),
        ),
        const SizedBox(height: 6),
        Text(
          n == 1
              ? 'It stops now and the session is logged.'
              : 'Every unit stops now and the session is logged.',
          textAlign: TextAlign.center,
          style: body.copyWith(color: p.ink2),
        ),
        const SizedBox(height: 12),
        Flexible(
          child: SingleChildScrollView(
            child: Column(
              children: [
                for (final u in _units)
                  Container(
                    padding:
                        const EdgeInsets.symmetric(vertical: 10, horizontal: 2),
                    decoration: BoxDecoration(
                      border: Border(top: BorderSide(color: p.line)),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            u.unit,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                color: p.ink),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Flexible(
                          child: Text(
                            [
                              if (u.who != null && u.who!.isNotEmpty) u.who!,
                              if (u.paused) 'Paused',
                              '${_clock(u.remaining)} left',
                            ].join(' · '),
                            textAlign: TextAlign.right,
                            style: TextStyle(fontSize: 13, color: p.ink3),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
        if (lost) ...[
          const SizedBox(height: 8),
          Text(
            'One or more units lost their link to this phone and may keep '
            'running their current cycle on their own.',
            textAlign: TextAlign.center,
            style: body.copyWith(color: p.mid),
          ),
        ],
        const SizedBox(height: 14),
        Semantics(
          button: true,
          container: true,
          child: HwPress(
            onTap: () => _close(true),
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 13),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: p.low,
                borderRadius: BorderRadius.circular(HwRadius.sm),
              ),
              child: Text(
                'Stop $what',
                style: const TextStyle(
                  fontSize: HwType.sm,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                ),
              ),
            ),
          ),
        ),
        HwSkipLink(
          label: n == 1 ? 'Keep it running' : 'Keep them running',
          onTap: () => _close(false),
        ),
      ],
    );
  }
}
