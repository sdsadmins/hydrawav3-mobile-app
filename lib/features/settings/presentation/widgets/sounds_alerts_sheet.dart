import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/services/chime_service.dart';
import '../../../../core/services/local_notification_service.dart';
import '../../../../core/theme/hw_tokens.dart';
import '../../../../core/theme/widgets/hw_primitives.dart';

/// One-line summary for the More row: "Chimes on · phone alerts on".
String soundsAlertsSummary(SoundPrefs s) =>
    'Chimes ${s.chimes ? 'on' : 'off'} · phone alerts '
    '${s.phoneAlerts ? 'on' : 'off'}';

/// More > Sounds & alerts (F-47, prototype LH-alerts `sheet()`).
Future<void> showSoundsAlertsSheet(BuildContext context) {
  return showHwSheet<void>(
    context: context,
    builder: (_) => const _SoundsAlertsSheet(),
  );
}

class _SoundsAlertsSheet extends ConsumerWidget {
  const _SoundsAlertsSheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = RefPalette.of(context);
    final s = ref.watch(soundPrefsProvider);
    final n = ref.read(soundPrefsProvider.notifier);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          'Sounds & alerts',
          style: TextStyle(
            fontSize: HwType.lg,
            fontWeight: FontWeight.w700,
            color: p.ink,
          ),
        ),
        const SizedBox(height: HwSpace.s3),
        _Toggle(
          title: 'Chimes',
          sub: 'A soft chime when a unit connects, a session finishes, or '
              'something needs you. Never during a session.',
          on: s.chimes,
          onChanged: n.setChimes,
        ),
        _Toggle(
          title: 'Phone alerts',
          sub: 'Shows finished sessions and units that lose their link on '
              'your phone while the app is in the background.',
          on: s.phoneAlerts,
          onChanged: (v) async {
            await n.setPhoneAlerts(v);
            if (v) {
              await LocalNotificationService.instance.askPermissionOnce();
            }
          },
        ),
        _Toggle(
          title: 'Weekly client check',
          sub: 'Once a week: clients who have not had a session in 14 days.',
          on: s.weeklyCheck,
          onChanged: n.setWeeklyCheck,
        ),
        const SizedBox(height: 6),
        Text(
          'Alerts with the app fully closed come with the live app.',
          style: TextStyle(fontSize: HwType.cap, color: p.ink3),
        ),
        const SizedBox(height: HwSpace.s3),
        HwButton(label: 'Done', onTap: () => Navigator.pop(context)),
      ],
    );
  }
}

class _Toggle extends StatelessWidget {
  final String title;
  final String sub;
  final bool on;
  final ValueChanged<bool> onChanged;

  const _Toggle({
    required this.title,
    required this.sub,
    required this.on,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    return MergeSemantics(
      child: InkWell(
        onTap: () => onChanged(!on),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: HwType.sm,
                        fontWeight: FontWeight.w700,
                        color: p.ink,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      sub,
                      style: TextStyle(
                          fontSize: HwType.cap, height: 1.4, color: p.ink2),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Switch.adaptive(
                value: on,
                activeTrackColor: p.copper,
                onChanged: onChanged,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
