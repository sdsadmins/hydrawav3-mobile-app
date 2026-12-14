part of 'hub_modules.dart';

// ===========================================================================
// The Assistant's pad answer (v7.3 KZ-assist `pads`): the Hub's own options
// for one body area as a list; tapping one opens the Hub's full 3D window,
// and "Use on a unit" there sets the one unit you pick.
// ===========================================================================

/// What the Assistant found for "pads for lower back".
class PadAnswer {
  final CoachBodyPart area;
  final SessionCoach coach;
  final String goal;
  const PadAnswer(this.area, this.coach, this.goal);

  int get count => math.min(3, coach.setsFor(goal).length);
}

/// The body area [matches] picks, for [preferGoal]; the other goal when the
/// area has options only there. Null when there is nothing for that area.
PadAnswer? findPadAnswer(List<(CoachBodyPart, SessionCoach)> catalog,
    bool Function(String areaName) matches, String preferGoal) {
  final other = preferGoal == kSupportActivation
      ? kSupportRecovery
      : kSupportActivation;
  for (final goal in [preferGoal, other]) {
    for (final (area, coach) in _padAreasFor(catalog, goal)) {
      if (matches(area.name.toLowerCase())) return PadAnswer(area, coach, goal);
    }
  }
  return null;
}

class AssistantPadOptions extends ConsumerWidget {
  final PadAnswer answer;
  const AssistantPadOptions(this.answer, {super.key});

  /// Its own Mirror / protocol picks, apart from the Hub card's.
  static const _scope = 'chat|';

  Future<void> _open(BuildContext context, WidgetRef ref, int i) async {
    final a = answer;
    final r = await _openPadFull(context, a.area, a.coach, a.goal, i,
        scope: _scope, useLabel: 'Use on a unit');
    if (r == null || !r.use || !context.mounted) return;
    final o = _padOptions(ref, a.area, a.coach, a.goal, scope: _scope)
        .where((x) => x.index == r.index)
        .firstOrNull;
    if (o == null) return;
    await _useOption(context, ref, a.area, a.goal, o,
        _protoName(ref, o.protocol), _freeUnitsNow(ref));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = RefPalette.of(context);
    final a = answer;
    final options = _padOptions(ref, a.area, a.coach, a.goal, scope: _scope);
    Widget pad(bool sun, String where) => Text.rich(
          TextSpan(children: [
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: Container(
                width: 7,
                height: 7,
                margin: const EdgeInsets.only(right: 5),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color:
                      sun ? const Color(0xFFE35B4A) : const Color(0xFF4A7FE3),
                ),
              ),
            ),
            TextSpan(text: where.isEmpty ? 'Not named' : where),
          ]),
          style: TextStyle(fontSize: 12, height: 1.35, color: p.ink2),
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final o in options) ...[
          if (o.index > 0) const SizedBox(height: 8),
          Semantics(
            container: true,
            button: true,
            label: 'Option ${o.index + 1}, ${o.label(a.area.name)}, '
                'see it on the body',
            excludeSemantics: true,
            onTap: () => _open(context, ref, o.index),
            child: HwPress(
              onTap: () => _open(context, ref, o.index),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
                decoration: BoxDecoration(
                  color: p.card2,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: p.line),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 24,
                      height: 24,
                      alignment: Alignment.center,
                      decoration: const BoxDecoration(
                          shape: BoxShape.circle, color: Color(0xFFC69E83)),
                      child: Text(
                        '${o.index + 1}',
                        style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                            color: Color(0xFF2B1D12)),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(o.label(a.area.name),
                              style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w800,
                                  color: p.ink)),
                          const SizedBox(height: 2),
                          pad(true, o.shown.sunMuscles.join(', ')),
                          pad(false, o.shown.moonMuscles.join(', ')),
                          if (_protoName(ref, o.protocol).isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Text(_protoName(ref, o.protocol),
                                style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: p.copperInk)),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: 10),
                    Container(
                      width: 30,
                      height: 30,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(9),
                        border: Border.all(
                            color: const Color.fromRGBO(198, 158, 131, .45)),
                      ),
                      child: HwIcon(HwIcons.expand, size: 14, color: p.copperInk),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// Connected units that are free to run, right now.
List<_Unit> _freeUnitsNow(WidgetRef ref) {
  final provisioning = ref.read(bleProvisioningIdsProvider);
  return [
    for (final d in ref.read(hubPairedDevicesProvider).valueOrNull ??
        const <PairedDevice>[])
      if (!provisioning.contains(d.id) &&
          ref.read(bleDeviceStatusProvider(d.id)) ==
              BleConnectionStatus.connected &&
          !ref.read(isDeviceBusyProvider(d.id)))
        _Unit(d, false, null),
  ];
}

/// The free units, for the Assistant's plan.
List<({String id, String name})> freeUnitsNow(WidgetRef ref) => [
      for (final u in _freeUnitsNow(ref)) (id: u.id, name: u.device.name),
    ];

/// True when at least one unit could start a session now.
bool hasFreeUnit(WidgetRef ref) => _freeUnitsNow(ref).isNotEmpty;
