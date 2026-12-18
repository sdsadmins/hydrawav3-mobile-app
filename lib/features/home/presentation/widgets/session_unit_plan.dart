part of 'hub_modules.dart';

// ===========================================================================
// v7.3 KT-unitplan: pad placement on the Session page, one unit at a time.
//
//   Which area are we working on?   [chips for the session's goal]
//   Options · Lower back                                     [Reset]
//   [ Option 1 ][ Option 2 ][ Option 3 ]   (a rail, like the Hub card)
//      3D picture (live on the option on screen), Sun / Moon pad,
//      the option's protocol, "Use this option" (THIS unit only)
//   • • •
//   [ LOCATE UNIT 1 ]
//   [ Clear this unit ]          only when the unit has a plan
//
// No bulk assign: "Use this option" writes this unit's protocol and
// placement and nothing else. The options, Mirror and protocol picks are the
// Hub's own helpers, keyed per unit (`u:<deviceId>|`).
// ===========================================================================

String _unitScope(String deviceId) => 'u:$deviceId|';

/// "SUN RIGHT · MOON LEFT" → "Sun right · Moon left".
String _sidesText(String? badge) {
  if (badge == null || badge.isEmpty) return '';
  return badge.split(' · ').map((p) {
    final l = p.toLowerCase();
    return l.isEmpty ? l : '${l[0].toUpperCase()}${l.substring(1)}';
  }).join(' · ');
}

class SessionUnitPadPlan extends ConsumerStatefulWidget {
  final String deviceId;
  final String unitName;

  /// The protocol the unit runs now.
  final String? currentProtocolId;

  /// The unit's protocol was picked by hand (not the default, not a plan):
  /// "Use this option" asks before replacing it.
  final bool handPicked;

  /// Puts a protocol on this unit (the unit picker's own path).
  final Future<bool> Function(String protocolId) onApplyProtocol;
  final VoidCallback onLocate;

  /// Reset / Clear this unit: the screen puts the default protocol back and
  /// drops the plan.
  final VoidCallback onClear;

  /// The unit's start-delay stepper, drawn under the actions.
  final Widget? delay;

  /// Page-guide targets (the Session ?): the area chips + options, and the
  /// Locate / Clear actions. Only the one open card gets them.
  final Key? tourPlanKey;
  final Key? tourActsKey;

  const SessionUnitPadPlan({
    super.key,
    required this.deviceId,
    required this.unitName,
    required this.currentProtocolId,
    required this.handPicked,
    required this.onApplyProtocol,
    required this.onLocate,
    required this.onClear,
    this.delay,
    this.tourPlanKey,
    this.tourActsKey,
  });

  @override
  ConsumerState<SessionUnitPadPlan> createState() => _SessionUnitPadPlanState();
}

class _SessionUnitPadPlanState extends ConsumerState<SessionUnitPadPlan> {
  final _rail = ScrollController();
  double _step = 292;
  int _active = 0;
  bool _seeded = false;
  LayerLink _link = LayerLink();
  String? _linkKey;
  bool _busy = false;

  String get _scope => _unitScope(widget.deviceId);

  @override
  void initState() {
    super.initState();
    _rail.addListener(_onRail);
  }

  @override
  void dispose() {
    _rail.removeListener(_onRail);
    _rail.dispose();
    super.dispose();
  }

  void _onRail() {
    if (!_rail.hasClients || _step <= 0) return;
    final i = (_rail.offset / _step).round();
    if (i != _active) setState(() => _active = i);
  }

  void _snap() {
    if (!_rail.hasClients) return;
    final target = (_active * _step).clamp(0.0, _rail.position.maxScrollExtent);
    if ((target - _rail.offset).abs() > 1) {
      _rail.animateTo(target, duration: HwMotion.t2, curve: HwMotion.ease);
    }
  }

  void _go(int i) {
    setState(() => _active = i);
    if (!_rail.hasClients) return;
    final target = (i * _step).clamp(0.0, _rail.position.maxScrollExtent);
    _rail.animateTo(target, duration: HwMotion.t3, curve: HwMotion.ease);
  }

  void _setArea(String? id) {
    final map = {...ref.read(unitPadAreaProvider)};
    if (id == null) {
      map.remove(widget.deviceId);
    } else {
      map[widget.deviceId] = id;
    }
    ref.read(unitPadAreaProvider.notifier).state = map;
    setState(() => _active = 0);
    if (_rail.hasClients) _rail.jumpTo(0);
  }

  void _toast(String text) {
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  UnitPadPlan _planFor(CoachBodyPart area, SessionCoach coach, String goal,
          _PadOption o, String protoName) =>
      UnitPadPlan(
        coachId: coach.id,
        bodyPartId: area.id,
        bodyPartName: area.name,
        goal: goal,
        option: o.index,
        setId: o.set.id,
        setName: o.set.name,
        protocolId: o.protocol!.id,
        protocolName: protoName,
        kind: o.kind,
        mirror: o.mirrored,
        sides: _sidesText(o.sideBadge),
      );

  void _savePlan(UnitPadPlan? plan) {
    final map = {...ref.read(unitPadPlansProvider)};
    if (plan == null) {
      map.remove(widget.deviceId);
    } else {
      map[widget.deviceId] = plan;
    }
    ref.read(unitPadPlansProvider.notifier).state = map;
  }

  /// KT `use(devId, i)`.
  Future<void> _use(
      CoachBodyPart area, SessionCoach coach, String goal, _PadOption o) async {
    if (_busy) return;
    final proto = o.protocol;
    if (proto == null) {
      _toast('No protocol is set up for this option yet');
      return;
    }
    final protoName = _protoName(ref, proto);
    final cur = widget.currentProtocolId;
    if (widget.handPicked && cur != null && cur != proto.id) {
      final curName =
          ref.read(protocolDetailProvider(cur)).valueOrNull?.templateName;
      final ok = await showDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
          title: const Text('Replace the protocol?'),
          content: Text(
              '${widget.unitName} is set to ${curName ?? 'a protocol you picked'}. '
              'This option uses ${protoName.isEmpty ? 'another protocol' : protoName}.'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(d, false),
                child: const Text('Keep it')),
            TextButton(
                onPressed: () => Navigator.pop(d, true),
                child: const Text('Use this option')),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    HapticFeedback.lightImpact();
    setState(() => _busy = true);
    final applied = await widget.onApplyProtocol(proto.id);
    if (!mounted) return;
    setState(() => _busy = false);
    if (!applied) return;
    final plan = _planFor(area, coach, goal, o, protoName);
    _savePlan(plan);
    _toast([
      widget.unitName,
      'Option ${o.index + 1}',
      if (plan.sides.isNotEmpty) plan.sides,
      if (protoName.isNotEmpty) protoName,
    ].join(' · '));
  }

  /// Mirror on one option. When that option is the one in use, the unit's
  /// plan follows.
  void _mirror(CoachBodyPart area, SessionCoach coach, String goal, int i) {
    HapticFeedback.selectionClick();
    final key = _padKey(area.id, goal, i, _scope);
    final set = {...ref.read(hubPadMirrorProvider)};
    set.contains(key) ? set.remove(key) : set.add(key);
    ref.read(hubPadMirrorProvider.notifier).state = set;
    final now = _padOptions(ref, area, coach, goal, scope: _scope);
    if (i >= now.length) return;
    final o = now[i];
    final plan = ref.read(unitPadPlansProvider)[widget.deviceId];
    if (plan != null &&
        plan.bodyPartId == area.id &&
        plan.goal == goal &&
        plan.option == i &&
        o.protocol != null) {
      _savePlan(_planFor(area, coach, goal, o, plan.protocolName));
    }
    final sides = _sidesText(o.sideBadge);
    _toast('${widget.unitName} · Option ${i + 1}'
        '${sides.isEmpty ? '' : ' · $sides'}');
  }

  Future<void> _pickProto(
      CoachBodyPart area, SessionCoach coach, String goal, _PadOption o) async {
    final id = await _pickOptionProtocol(context, ref, area, goal, o,
        scope: _scope, only: widget.unitName);
    if (id == null || !mounted) return;
    final plan = ref.read(unitPadPlansProvider)[widget.deviceId];
    final inUse = plan != null &&
        plan.bodyPartId == area.id &&
        plan.goal == goal &&
        plan.option == o.index;
    if (!inUse) return;
    // the option in use: the unit runs the new protocol too
    if (!await widget.onApplyProtocol(id) || !mounted) return;
    final now = _padOptions(ref, area, coach, goal, scope: _scope);
    if (o.index >= now.length) return;
    final n = now[o.index];
    _savePlan(_planFor(area, coach, goal, n, _protoName(ref, n.protocol)));
  }

  Future<void> _full(CoachBodyPart area, SessionCoach coach, String goal, int i,
      int? inUse) async {
    final r = await _openPadFull(context, area, coach, goal, i,
        scope: _scope,
        title: '${area.name} · ${widget.unitName}',
        useLabel: inUse == i ? '' : 'Use on ${widget.unitName}');
    if (r == null || !mounted) return;
    if (r.index != _active) _go(r.index);
    if (!r.use) return;
    final now = _padOptions(ref, area, coach, goal, scope: _scope);
    if (r.index >= now.length) return;
    await _use(area, coach, goal, now[r.index]);
  }

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    final goal = ref.watch(sessionGoalProvider);
    final plan = ref.watch(unitPadPlansProvider)[widget.deviceId];
    final picked = ref.watch(unitPadAreaProvider)[widget.deviceId];
    final catalog = ref.watch(hubPadCatalogProvider);
    final areas = _padAreasFor(
        catalog.valueOrNull ?? const <(CoachBodyPart, SessionCoach)>[], goal);
    final planHere = plan != null && plan.goal == goal ? plan : null;
    final areaId = picked ?? planHere?.bodyPartId;
    final open = areas.where((e) => e.$1.id == areaId).firstOrNull;

    // KT `seedFromPlan`: a planned unit opens on its own option.
    if (!_seeded && open != null && planHere?.bodyPartId == open.$1.id) {
      _seeded = true;
      _active = planHere!.option;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _rail.hasClients) {
          _rail.jumpTo((_active * _step)
              .clamp(0.0, _rail.position.maxScrollExtent)
              .toDouble());
        }
      });
    }

    // v7.2 J6 "the chips, kept rather than swapped": every area stays
    // visible, the chosen one outlined; tapping another switches area.
    Widget chipWrap() => Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final e in areas)
              _UnitAreaChip(
                label: e.$1.name,
                on: e.$1.id == areaId,
                onTap: () {
                  if (e.$1.id == areaId) return;
                  HapticFeedback.selectionClick();
                  _setArea(e.$1.id);
                },
              ),
          ],
        );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Column(
          key: widget.tourPlanKey,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (open == null) ...[
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Text(
                  'Which area are we working on?',
                  style: TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w600, color: p.ink),
                ),
              ),
              catalog.when(
                loading: () => Text('Loading body areas…',
                    style: TextStyle(fontSize: 12, color: p.ink3)),
                error: (_, __) => Row(
                  children: [
                    Expanded(
                      child: Text(
                        "Couldn't load the pad options. Check the connection.",
                        style: TextStyle(fontSize: 12, color: p.ink2),
                      ),
                    ),
                    _PillAction('Retry',
                        onTap: () => ref.invalidate(hubPadCatalogProvider)),
                  ],
                ),
                data: (_) => areas.isEmpty
                    ? Text('No pad options for this goal yet.',
                        style: TextStyle(fontSize: 12, color: p.ink2))
                    : chipWrap(),
              ),
            ] else ...[
              Row(
                children: [
                  Expanded(
                    child: Text(
                      open.$1.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: p.ink),
                    ),
                  ),
                  Semantics(
                    button: true,
                    label: 'Change the body area',
                    excludeSemantics: true,
                    child: HwPress(
                      onTap: () {
                        HapticFeedback.selectionClick();
                        // back to the chips; the plan stays until another
                        // option is used or the unit is cleared
                        final map = {...ref.read(unitPadAreaProvider)};
                        map[widget.deviceId] = '';
                        ref.read(unitPadAreaProvider.notifier).state = map;
                        setState(() => _active = 0);
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 4, vertical: 6),
                        child: Text(
                          'Change',
                          style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: p.copperInk),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              chipWrap(),
              const SizedBox(height: 12),
              ..._options(context, p, open.$1, open.$2, goal, planHere),
            ],
          ],
        ),
        const SizedBox(height: 12),
        Column(
          key: widget.tourActsKey,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _UnitLocateButton(
                label: 'Locate ${widget.unitName}', onTap: widget.onLocate),
            if (plan != null) ...[
              const SizedBox(height: 8),
              _UnitClearButton(onTap: _clear),
            ],
          ],
        ),
        if (widget.delay != null) ...[
          const SizedBox(height: 12),
          widget.delay!,
        ],
      ],
    );
  }

  void _clear() {
    HapticFeedback.selectionClick();
    final mir = {...ref.read(hubPadMirrorProvider)}
      ..removeWhere((k) => k.startsWith(_scope));
    ref.read(hubPadMirrorProvider.notifier).state = mir;
    final pro = {...ref.read(hubPadProtoProvider)}
      ..removeWhere((k, _) => k.startsWith(_scope));
    ref.read(hubPadProtoProvider.notifier).state = pro;
    _savePlan(null);
    _setArea(null);
    _seeded = false;
    widget.onClear();
  }

  List<Widget> _options(BuildContext context, RefPalette p, CoachBodyPart area,
      SessionCoach coach, String goal, UnitPadPlan? plan) {
    final options = _padOptions(ref, area, coach, goal, scope: _scope);
    if (options.isEmpty) return const [];
    final active = _active.clamp(0, options.length - 1);
    final inUse =
        plan != null && plan.bodyPartId == area.id ? plan.option : null;
    final key = '${area.id}|$goal';
    if (key != _linkKey) {
      _linkKey = key;
      _link = LayerLink();
    }
    return [
      Row(
        children: [
          Expanded(
            child: Text.rich(
              TextSpan(children: [
                TextSpan(
                  text: 'Options',
                  style: TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w800, color: p.ink),
                ),
                TextSpan(
                  text: ' · ${area.name}',
                  style: TextStyle(fontSize: 13, color: p.ink3),
                ),
              ]),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          // v7 .kt-reset: always here once an area is open, planned or not.
          Semantics(
            button: true,
            label: 'Reset ${widget.unitName}',
            excludeSemantics: true,
            child: HwPress(
              onTap: _clear,
              child: Container(
                height: 32,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(HwRadius.pill),
                  border: Border.all(color: p.lineCtl),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    HwIcon(HwIcons.replay, size: 13, color: p.ink3),
                    const SizedBox(width: 5),
                    Text('Reset',
                        style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: p.ink3)),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
      const SizedBox(height: 10),
      LayoutBuilder(builder: (context, box) {
        final w = box.maxWidth;
        final cardW = options.length > 1 ? (w - 34).clamp(200.0, 282.0) : w;
        _step = cardW + 10;
        final figSize = Size(cardW - 26, 200);
        final o = options[active];
        return ClipRect(
          child: Stack(
            children: [
              NotificationListener<ScrollEndNotification>(
                onNotification: (_) {
                  WidgetsBinding.instance.addPostFrameCallback((_) => _snap());
                  return false;
                },
                child: SingleChildScrollView(
                  controller: _rail,
                  scrollDirection: Axis.horizontal,
                  physics: const BouncingScrollPhysics(),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final opt in options) ...[
                        if (opt.index > 0) const SizedBox(width: 10),
                        SizedBox(
                          width: cardW,
                          child: _UnitOptionCard(
                            area: area,
                            option: opt,
                            unitName: widget.unitName,
                            inUse: inUse == opt.index,
                            busy: _busy,
                            picture: opt.index == active
                                ? CompositedTransformTarget(
                                    link: _link,
                                    child: SizedBox.fromSize(size: figSize),
                                  )
                                : SizedBox.fromSize(
                                    size: figSize,
                                    child: _UnitFigure(
                                      badge: opt.sideBadge,
                                      mirrored: opt.mirrored,
                                      onFull: () => _full(
                                          area, coach, goal, opt.index, inUse),
                                      viewer: Center(
                                        child: HwIcon(HwIcons.pads,
                                            size: 34,
                                            color:
                                                p.ink3.withValues(alpha: .5)),
                                      ),
                                    ),
                                  ),
                            onMirror: () =>
                                _mirror(area, coach, goal, opt.index),
                            onProto: () => _pickProto(area, coach, goal, opt),
                            onUse: () => _use(area, coach, goal, opt),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              Positioned(
                left: 0,
                top: 0,
                child: CompositedTransformFollower(
                  link: _link,
                  showWhenUnlinked: false,
                  child: SizedBox.fromSize(
                    size: figSize,
                    child: _UnitFigure(
                      badge: o.sideBadge,
                      mirrored: o.mirrored,
                      onFull: () => _full(area, coach, goal, o.index, inUse),
                      viewer: CoachBodyView(
                        markers: o.shown.markers,
                        muscleHighlights: o.shown.muscleHighlights,
                        lightStage: true,
                        showViewSwitch: false,
                        viewKey: '${area.id}|$goal|${o.index}',
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      }),
      if (options.length > 1) ...[
        const SizedBox(height: 8),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            for (final opt in options)
              Semantics(
                button: true,
                selected: opt.index == active,
                label: 'Option ${opt.index + 1}',
                excludeSemantics: true,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _go(opt.index),
                  child: SizedBox(
                    width: 22,
                    height: 22,
                    child: Center(
                      child: AnimatedContainer(
                        duration: HwMotion.t2,
                        width: opt.index == active ? 18 : 7,
                        height: 7,
                        decoration: BoxDecoration(
                          color: opt.index == active
                              ? const Color(0xFFC69E83)
                              : p.ink3.withValues(alpha: .45),
                          borderRadius: BorderRadius.circular(HwRadius.pill),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ],
    ];
  }
}

/// `.v71u-chip`: 38 tall, 1px #9A9188 border; on = 1.5px copper, copper 700.
class _UnitAreaChip extends StatelessWidget {
  final String label;
  final bool on;
  final VoidCallback onTap;
  const _UnitAreaChip(
      {required this.label, required this.on, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Semantics(
      button: true,
      selected: on,
      child: HwPress(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          height: 38,
          padding: const EdgeInsets.symmetric(horizontal: 13),
          decoration: BoxDecoration(
            color: dark ? const Color(0xFF212C33) : p.card2,
            borderRadius: BorderRadius.circular(HwRadius.pill),
            border: Border.all(
              color: on ? const Color(0xFFC69E83) : const Color(0xFF9A9188),
              width: on ? 1.5 : 1,
            ),
          ),
          child: Center(
            widthFactor: 1,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: on ? FontWeight.w700 : FontWeight.w600,
                color: on
                    ? p.copperInk
                    : (dark ? const Color(0xFFC0B7AE) : p.ink2),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// `.kt-fig`: 200 tall, the soft stage, side badge top-left, expand top-right.
class _UnitFigure extends StatelessWidget {
  final Widget viewer;
  final String? badge;
  final bool mirrored;
  final VoidCallback onFull;
  const _UnitFigure({
    required this.viewer,
    required this.badge,
    required this.mirrored,
    required this.onFull,
  });

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: dark
              ? const [Color(0xFF1C2731), Color(0xFF111A21)]
              : const [Color(0xFFFBF7F2), Color(0xFFF0E5DA)],
        ),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Stack(
        children: [
          Positioned.fill(child: viewer),
          if (badge != null)
            Positioned(
              left: 8,
              top: 8,
              child: IgnorePointer(
                child: _PadSideBadge(text: badge!, mirrored: mirrored),
              ),
            ),
          Positioned(
            right: 8,
            top: 8,
            child: Semantics(
              button: true,
              label: 'Open full screen',
              excludeSemantics: true,
              child: HwPress(
                onTap: onFull,
                child: Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: const Color.fromRGBO(20, 26, 31, .72),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                        color: const Color.fromRGBO(255, 255, 255, .14)),
                  ),
                  child: const Center(
                    child: HwIcon(HwIcons.expand,
                        size: 15, color: Color(0xFFF2ECE6)),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// `.kt-opt`: Option N + label + In use + Mirror, the picture, the pads,
/// the protocol row, Use this option / In use on Unit N.
class _UnitOptionCard extends ConsumerWidget {
  final CoachBodyPart area;
  final _PadOption option;
  final String unitName;
  final bool inUse;
  final bool busy;
  final Widget picture;
  final VoidCallback onMirror;
  final VoidCallback onProto;
  final VoidCallback onUse;

  const _UnitOptionCard({
    required this.area,
    required this.option,
    required this.unitName,
    required this.inUse,
    required this.busy,
    required this.picture,
    required this.onMirror,
    required this.onProto,
    required this.onUse,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = RefPalette.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final o = option;
    final protoName = _protoName(ref, o.protocol);
    final seconds = _protoSeconds(ref, o.protocol);
    final sun = o.shown.sunMuscles.join(', ');
    final moon = o.shown.moonMuscles.join(', ');
    final sides = _sidesText(o.sideBadge);
    final sub = dark ? const Color(0xFFC0B7AE) : p.ink2;

    Widget padLine(bool isSun, String place) => Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Container(
                  width: 9,
                  height: 9,
                  decoration: BoxDecoration(
                    color: isSun
                        ? const Color(0xFFE39B64)
                        : const Color(0xFF7FA7C9),
                    shape: BoxShape.circle,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text.rich(
                  TextSpan(children: [
                    TextSpan(
                      text: isSun ? 'Sun pad ' : 'Moon pad ',
                      style:
                          TextStyle(fontWeight: FontWeight.w800, color: p.ink),
                    ),
                    TextSpan(
                      text: place.isEmpty ? 'Not named' : place,
                      style: TextStyle(color: sub),
                    ),
                  ]),
                  style: const TextStyle(fontSize: 12.5, height: 1.35),
                ),
              ),
            ],
          ),
        );

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: dark ? const Color(0xFF212C33) : p.card2,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: inUse ? const Color.fromRGBO(198, 158, 131, .55) : p.line,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(
                'Option ${o.index + 1}',
                style: TextStyle(
                    fontSize: 15, fontWeight: FontWeight.w800, color: p.ink),
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        // an unnamed set reads "Option 2" already
                        o.label(area.name) == 'Option ${o.index + 1}'
                            ? ''
                            : o.label(area.name),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12.5, color: p.ink3),
                      ),
                    ),
                    if (inUse)
                      Flexible(
                        child: Text.rich(
                          TextSpan(children: [
                            const WidgetSpan(child: SizedBox(width: 6)),
                            WidgetSpan(
                              alignment: PlaceholderAlignment.middle,
                              child: HwIcon(HwIcons.check,
                                  size: 12, color: p.copperInk),
                            ),
                            const TextSpan(text: ' In use'),
                          ]),
                          maxLines: 1,
                          overflow: TextOverflow.clip,
                          style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w800,
                              color: p.copperInk),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              _PadMirrorButton(on: o.mirrored, onTap: onMirror),
            ],
          ),
          const SizedBox(height: 10),
          picture,
          const SizedBox(height: 4),
          padLine(true, sun),
          padLine(false, moon),
          const SizedBox(height: 10),
          _PadProtoRow(
            kind: o.kind,
            name: protoName,
            seconds: seconds,
            onTap: onProto,
          ),
          const SizedBox(height: 10),
          if (inUse)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(14),
                border:
                    Border.all(color: const Color.fromRGBO(198, 158, 131, .45)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: HwIcon(HwIcons.check, size: 14, color: p.copperInk),
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      [
                        'In use on $unitName',
                        if (sides.isNotEmpty) sides,
                        if (protoName.isNotEmpty) protoName,
                      ].join(' · '),
                      style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: p.copperInk),
                    ),
                  ),
                ],
              ),
            )
          else
            Semantics(
              button: true,
              label: 'Use option ${o.index + 1} on $unitName',
              excludeSemantics: true,
              child: HwPress(
                onTap: busy ? () {} : onUse,
                child: Container(
                  constraints: const BoxConstraints(minHeight: 52),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    gradient: p.sunGrad,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Text(
                              'Use this option',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w800,
                                color: _V6.copperText,
                              ),
                            ),
                            const SizedBox(height: 1),
                            Text(
                              o.protocol == null
                                  ? 'Choose a protocol first'
                                  : '${protoName.isEmpty ? '' : '$protoName · '}'
                                      'on $unitName only',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: Color.fromRGBO(43, 29, 18, .78),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        width: 28,
                        height: 28,
                        decoration: const BoxDecoration(
                          color: Color.fromRGBO(43, 29, 18, .12),
                          shape: BoxShape.circle,
                        ),
                        child: Center(
                          child: busy
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(
                                      strokeWidth: 2, color: _V6.copperText),
                                )
                              : const HwIcon(HwIcons.chev,
                                  size: 15, color: _V6.copperText),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// `.kt-loc`: "LOCATE UNIT 1", 44 tall, 1.5px copper .6 border.
class _UnitLocateButton extends StatelessWidget {
  final String label;
  final VoidCallback onTap;
  const _UnitLocateButton({required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final fg = dark ? const Color(0xFFE7D3C0) : const Color(0xFF845B40);
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: HwPress(
        onTap: onTap,
        child: Container(
          height: 44,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(HwRadius.pill),
            border: Border.all(
                color: const Color.fromRGBO(198, 158, 131, .6), width: 1.5),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              HwIcon(HwIcons.target, size: 16, color: fg),
              const SizedBox(width: 7),
              Flexible(
                child: Text(
                  label.toUpperCase(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1,
                    color: fg,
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

/// `.kt-clr`: "Clear this unit", 40 tall, quiet.
class _UnitClearButton extends StatelessWidget {
  final VoidCallback onTap;
  const _UnitClearButton({required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    return Semantics(
      button: true,
      label: 'Clear this unit',
      excludeSemantics: true,
      child: HwPress(
        onTap: onTap,
        child: SizedBox(
          height: 40,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              HwIcon(HwIcons.replay, size: 15, color: p.ink2),
              const SizedBox(width: 6),
              Text(
                'Clear this unit',
                style: TextStyle(
                    fontSize: 13, fontWeight: FontWeight.w700, color: p.ink2),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
