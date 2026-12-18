part of 'hub_modules.dart';

// ===========================================================================
// 2 · Pad Placements (v7 E0 `V7P` + J5 + KQ-padsets + LL-placeproto + LG)
//
// Goal → body area → up to three options. In the app the data is the admin's
// Session Coach: a body part is an area, its sets for the support type are
// the options, and the coach's default / secondary protocols are the
// Recommended / Alternative protocol. "Use this option" hands the set to the
// Session page's coach (the same hand-off a saved plan uses).
// ===========================================================================

/// Every body part with each of its Session Coaches, loaded once (the chips
/// only show areas that have options for the chosen goal, so the coaches are
/// needed up front). An admin can keep Support activation and Support
/// recovery on separate coaches for the same body part, so EVERY coach is
/// kept — one entry per (body part, coach) — and the card picks the coach
/// that has sets for the chosen goal, the same rule as the Session Coach
/// (`_coachFor`). A body part whose coaches fail to load is left out.
final hubPadCatalogProvider =
    FutureProvider<List<(CoachBodyPart, SessionCoach)>>((ref) async {
  final repo = ref.read(sessionCoachRepositoryProvider);
  final parts = await repo.bodyParts();
  final coaches = await Future.wait([
    for (final b in parts)
      repo.byBodyPart(b.id).catchError((Object _) => const <SessionCoach>[]),
  ]);
  return [
    for (var i = 0; i < parts.length; i++)
      for (final c in coaches[i]) (parts[i], c),
  ];
});

/// The areas for one goal: each body part once, with the first of its
/// coaches that has sets for that goal.
List<(CoachBodyPart, SessionCoach)> _padAreasFor(
    List<(CoachBodyPart, SessionCoach)> catalog, String goal) {
  final seen = <String>{};
  return [
    for (final e in catalog)
      if (e.$2.setsFor(goal).isNotEmpty && seen.add(e.$1.id)) e,
  ];
}

/// The Assistant's catalogue size (v7 J5 `counts()`): sports, not counting
/// the generic one, and their positions summed. Positions are each sport's
/// roles; a sport whose roles fail to load counts none.
final hubPlaybookCountsProvider =
    FutureProvider<({int sports, int positions})>((ref) async {
  final all = await ref.watch(disciplinesProvider.future);
  final sports = [
    for (final d in all)
      if (d.discipline.trim().toLowerCase() != 'generic') d,
  ];
  final roles = await Future.wait([
    for (final d in sports)
      ref
          .watch(rolesProvider(d.discipline).future)
          .then((r) => r.length)
          .catchError((Object _) => 0),
  ]);
  return (sports: sports.length, positions: roles.fold(0, (a, b) => a + b));
});

/// The card's goal (`S.v7pGoal`): Support activation by default.
final hubPadGoalProvider = StateProvider<String>((ref) => kSupportActivation);

/// The tapped body area (id). Null = the card is closed (J5): every launch
/// and every goal change shut it again.
final hubPadAreaProvider = StateProvider<String?>((ref) => null);

/// Per option (`area|goal|i`): Mirror on, and a protocol picked instead of
/// the recommended one (`v73mirror`, `v73optproto`).
final hubPadMirrorProvider = StateProvider<Set<String>>((ref) => const {});
final hubPadProtoProvider =
    StateProvider<Map<String, String>>((ref) => const {});

/// "How to place the pads" open (`S.v7pRules`).
final hubPadRulesProvider = StateProvider<bool>((ref) => false);

const List<String> _kPadRules = [
  'Two pads, one area. The Moon pad goes across the area from the Sun pad: '
      'left to right, front to back, inside to outside, or top to bottom.',
  'Flat against bare, healthy skin. No clothing, no gel, nothing between.',
  'Strap snug so it stays put, never tight enough to mark.',
  'Never on the front of the neck, near the eyes, or while asleep.',
  'Look at the skin after five minutes. Stop any time it feels wrong.',
];

/// [scope] keeps a Session unit card's Mirror / protocol picks apart from
/// the Hub card's (`'u:<deviceId>|'`); the Hub passes none.
String _padKey(String area, String goal, int i, [String scope = '']) =>
    '$scope$area|$goal|$i';

String _mmss(int seconds) {
  final s = seconds < 0 ? 0 : seconds;
  return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
}

/// One option as the card draws it.
class _PadOption {
  final int index;
  final CoachSet set;
  final bool mirrored;
  final CoachProtocolRef? protocol;

  /// 'recommended' | 'alternative' | 'pick'
  final String kind;
  const _PadOption(
      this.index, this.set, this.mirrored, this.protocol, this.kind);

  CoachSet get shown => mirrored ? set.mirrored() : set;

  String label(String area) {
    final n = set.name.trim();
    // "Set 2" / "Option 2" from the server would repeat the option number
    if (n.isEmpty ||
        RegExp(r'^(set|option)\s*\d+$', caseSensitive: false).hasMatch(n)) {
      return area;
    }
    return n;
  }

  /// "RIGHT SIDE", "LEFT SIDE", "SUN RIGHT · MOON LEFT" (KQ side badge).
  String? get sideBadge {
    String? sideOf(String type) {
      for (final m in shown.markers) {
        if (m['type'] == type) {
          final s = (m['side'] ?? '').toString().toLowerCase();
          if (s == 'left' || s == 'right') return s;
        }
      }
      return null;
    }

    final sun = sideOf('sun');
    final moon = sideOf('moon');
    if (sun != null && sun == moon) return '${sun.toUpperCase()} SIDE';
    if (sun != null && moon != null) {
      return 'SUN ${sun.toUpperCase()} · MOON ${moon.toUpperCase()}';
    }
    final one = sun ?? moon;
    return one == null ? null : '${one.toUpperCase()} SIDE';
  }
}

List<_PadOption> _padOptions(
    WidgetRef ref, CoachBodyPart area, SessionCoach coach, String goal,
    {String scope = ''}) {
  final mirror = ref.watch(hubPadMirrorProvider);
  final picks = ref.watch(hubPadProtoProvider);
  final sets = coach.setsFor(goal);
  final all = coach.protocolsFor(goal);
  final rec = coach.defaultProtocolFor(goal);
  return [
    for (var i = 0; i < sets.length && i < 3; i++)
      () {
        final key = _padKey(area.id, goal, i, scope);
        final pickId = picks[key];
        final picked = pickId == null
            ? null
            : (all.where((p) => p.id == pickId).firstOrNull ??
                CoachProtocolRef(id: pickId, name: ''));
        final proto = picked ?? rec;
        final kind = picked == null || picked.id == rec?.id
            ? 'recommended'
            : all.any((p) => p.id == picked.id)
                ? 'alternative'
                : 'pick';
        return _PadOption(i, sets[i], mirror.contains(key), proto, kind);
      }(),
  ];
}

/// The protocol's display name, falling back to the protocol list.
String _protoName(WidgetRef ref, CoachProtocolRef? p) {
  if (p == null) return '';
  if (p.name.trim().isNotEmpty) return p.name.trim();
  return ref.watch(protocolDetailProvider(p.id)).valueOrNull?.templateName ??
      '';
}

int? _protoSeconds(WidgetRef ref, CoachProtocolRef? p) {
  if (p == null) return null;
  final s =
      ref.watch(protocolDetailProvider(p.id)).valueOrNull?.totalDurationSeconds;
  return s == null || s <= 0 ? null : s;
}

class HubPadPlacements extends ConsumerStatefulWidget {
  final HubSize size;
  const HubPadPlacements(this.size, {super.key});

  @override
  ConsumerState<HubPadPlacements> createState() => _HubPadPlacementsState();
}

class _HubPadPlacementsState extends ConsumerState<HubPadPlacements> {
  final _rail = ScrollController();
  int _active = 0;

  /// The shared 3D viewer follows the active option's picture.
  LayerLink _link = LayerLink();
  String _linkKey = '';

  @override
  void initState() {
    super.initState();
    _rail.addListener(_onRail);
  }

  @override
  void dispose() {
    _rail.dispose();
    super.dispose();
  }

  double _step = 1;

  void _onRail() {
    if (!_rail.hasClients) return;
    final i = (_rail.offset / _step).round();
    if (i != _active) setState(() => _active = i);
  }

  void _snap() {
    if (!_rail.hasClients) return;
    final target = (_rail.offset / _step).round() * _step;
    final clamped = target.clamp(0.0, _rail.position.maxScrollExtent);
    if ((clamped - _rail.offset).abs() < .5) return;
    _rail.animateTo(clamped,
        duration: const Duration(milliseconds: 260), curve: HwMotion.ease);
  }

  void _go(int i) {
    if (!_rail.hasClients) return;
    HapticFeedback.selectionClick();
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final to = (i * _step).clamp(0.0, _rail.position.maxScrollExtent);
    still
        ? _rail.jumpTo(to)
        : _rail.animateTo(to,
            duration: const Duration(milliseconds: 320), curve: HwMotion.ease);
  }

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    final goal = ref.watch(hubPadGoalProvider);
    final areaId = ref.watch(hubPadAreaProvider);
    final catalog = ref.watch(hubPadCatalogProvider);

    if (widget.size == HubSize.small) {
      // v7 act `padPlacementAdvisor()`: the Pad Placement Assistant.
      return _CompactRow(
        label: 'Pad Placements',
        icon: HwIcons.pads,
        sub: 'Pick a goal and a body part to see its sets',
        // v7 `padPlacementAdvisor()` opens with a choice between performance
        // and recovery. Let the Assistant show that same first step here.
        onTap: () => context.go('${RoutePaths.assistant}?intent=pads'),
      );
    }

    final areas = _padAreasFor(
        catalog.valueOrNull ?? const <(CoachBodyPart, SessionCoach)>[], goal);
    final open = areas.where((e) => e.$1.id == areaId).firstOrNull;

    return _Section(
      title: 'Pad Placements',
      icon: HwIcons.pads,
      helper: 'Pick a goal and a body part to see its options',
      padding: const EdgeInsets.fromLTRB(15, 14, 15, 15),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const _PadAssistantButton(),
          const SizedBox(height: 16),
          _PadGoalSegment(
            goal: goal,
            onChanged: (g) {
              HapticFeedback.selectionClick();
              ref.read(hubPadGoalProvider.notifier).state = g;
              ref.read(hubPadAreaProvider.notifier).state = null;
              setState(() => _active = 0);
            },
          ),
          const SizedBox(height: 18),
          catalog.when(
            loading: () => Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Text('Loading body areas…',
                  style: TextStyle(fontSize: 12, color: p.ink3)),
            ),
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
                ? Text(
                    'No pad options for this goal yet.',
                    style: TextStyle(fontSize: 12, color: p.ink2),
                  )
                : Wrap(
                    spacing: 7,
                    runSpacing: 7,
                    children: [
                      for (final e in areas)
                        _PadAreaChip(
                          label: e.$1.name,
                          on: e.$1.id == areaId,
                          onTap: () {
                            HapticFeedback.selectionClick();
                            ref.read(hubPadAreaProvider.notifier).state =
                                e.$1.id;
                            setState(() => _active = 0);
                            if (_rail.hasClients) _rail.jumpTo(0);
                          },
                        ),
                    ],
                  ),
          ),
          const SizedBox(height: 18),
          if (open == null && areas.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: Text(
                'Tap a body area to see its pad options.',
                style: TextStyle(fontSize: 12, color: p.ink2),
              ),
            ),
          if (open != null) ..._openBody(context, p, open.$1, open.$2, goal),
        ],
      ),
    );
  }

  List<Widget> _openBody(BuildContext context, RefPalette p, CoachBodyPart area,
      SessionCoach coach, String goal) {
    final options = _padOptions(ref, area, coach, goal);
    final active = _active.clamp(0, options.length - 1);
    final key = '${area.id}|$goal';
    if (key != _linkKey) {
      _linkKey = key;
      _link = LayerLink();
    }
    final dark = Theme.of(context).brightness == Brightness.dark;
    final rulesOpen = ref.watch(hubPadRulesProvider);
    final ruleNum = dark ? const Color(0xFFC69E83) : const Color(0xFF845B40);

    // v7.3 KQ `hubFull`: the Hub's own full window, not the Session
    // Coach's. Closing it brings the card to the option shown last.
    Future<void> openFull(int i) async {
      final r = await _openPadFull(context, area, coach, goal, i);
      if (r == null || !mounted) return;
      if (r.index != i) _go(r.index);
      if (!r.use) return;
      // KQ `onUse`: the same hand-off as the card's own button.
      final now = _padOptions(ref, area, coach, goal);
      if (r.index >= now.length) return;
      final o = now[r.index];
      await _useOption(
          this.context, ref, area, goal, o, _protoName(ref, o.protocol), [
        for (final u in _watchQuick(ref).units)
          if (!u.busy) u
      ]);
    }

    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(2, 0, 2, 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Expanded(
              child: Text(
                area.name,
                style: TextStyle(
                    fontSize: 15.5, fontWeight: FontWeight.w700, color: p.ink),
              ),
            ),
            Text(
              _plural(options.length, 'option'),
              style: TextStyle(
                fontSize: 12.5,
                color: p.ink3,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
      LayoutBuilder(builder: (context, box) {
        final w = box.maxWidth;
        final cardW = options.length > 1 ? w - 68 : w;
        _step = cardW + 10;
        final figSize = Size(cardW - 24, _PadFigure.height);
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
                          child: _PadOptionCard(
                            area: area,
                            goal: goal,
                            option: opt,
                            picture: opt.index == active
                                ? CompositedTransformTarget(
                                    link: _link,
                                    child: SizedBox.fromSize(size: figSize),
                                  )
                                : SizedBox.fromSize(
                                    size: figSize,
                                    child: _PadFigure(
                                      badge: opt.sideBadge,
                                      mirrored: opt.mirrored,
                                      onFull: () => openFull(opt.index),
                                      viewer: Center(
                                        child: HwIcon(HwIcons.pads,
                                            size: 34,
                                            color:
                                                p.ink3.withValues(alpha: .5)),
                                      ),
                                    ),
                                  ),
                            onFull: () => openFull(opt.index),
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
                    child: _PadFigure(
                      badge: o.sideBadge,
                      mirrored: o.mirrored,
                      onFull: () => openFull(o.index),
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
        const SizedBox(height: 14),
        Row(
          children: [
            for (final opt in options) ...[
              if (opt.index > 0) const SizedBox(width: 6),
              Expanded(
                child: _PadPagerPill(
                  label: 'OPTION ${opt.index + 1}',
                  on: opt.index == active,
                  onTap: () => _go(opt.index),
                ),
              ),
            ],
          ],
        ),
      ],
      const SizedBox(height: 16),
      HwPress(
        scale: .99,
        onTap: () => ref.read(hubPadRulesProvider.notifier).state = !rulesOpen,
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          padding: const EdgeInsets.fromLTRB(2, 12, 2, 0),
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: p.lineCtl)),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'How to place the pads',
                  style: TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w600, color: p.ink2),
                ),
              ),
              AnimatedRotation(
                turns: rulesOpen ? 0 : -.25,
                duration: HwMotion.t2,
                child: HwIcon(HwIcons.caret, size: 15, color: p.ink3),
              ),
            ],
          ),
        ),
      ),
      AnimatedSize(
        duration: HwMotion.t3,
        curve: HwMotion.ease,
        alignment: Alignment.topCenter,
        child: !rulesOpen
            ? const SizedBox(width: double.infinity)
            : Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < _kPadRules.length; i++)
                      Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 2, vertical: 5),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SizedBox(
                              width: 16,
                              child: Text(
                                '${i + 1}',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  height: 1.55,
                                  color: ruleNum,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                _kPadRules[i],
                                style: TextStyle(
                                    fontSize: 12.5, height: 1.5, color: p.ink2),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
      ),
    ];
  }
}

/// J5/LO "Pad Placement Assistant": copper-tinted button that opens the
/// Assistant's sport-and-position flow.
class _PadAssistantButton extends ConsumerWidget {
  const _PadAssistantButton();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = RefPalette.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final counts = ref.watch(hubPlaybookCountsProvider).valueOrNull;
    final sports = counts?.sports ?? 0;
    final positions = counts?.positions ?? 0;
    // v7 LO-annie: "… 15 sports and activities, 58 positions." Counted live
    // from the catalogue, so the copy cannot drift from the data.
    final sub = StringBuffer(
        'Tell it the sport and position; it shows where the pads go.');
    if (sports > 0) {
      sub.write(' $sports sports and activities');
      sub.write(positions > 0 ? ', $positions positions.' : '.');
    }
    return Semantics(
      button: true,
      label: 'Pad Placement Assistant. ${sub.toString()}',
      excludeSemantics: true,
      child: HwPress(
        scale: .99,
        // Match v7 `padPlacementAdvisor()`: ask performance or recovery first.
        onTap: () => context.go('${RoutePaths.assistant}?intent=pads'),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: const Color.fromRGBO(198, 158, 131, .10),
            borderRadius: BorderRadius.circular(13),
            // 1.5px (Chrome snaps it to 1px at DPR 1; phones draw 1.5).
            border: Border.all(
              color: dark ? const Color(0xFFC69E83) : const Color(0xFF845B40),
              width: 1.5,
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: const Color(0xFFC69E83),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: const Center(
                  child:
                      HwIcon(HwIcons.target, size: 17, color: _V6.copperText),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Pad Placement Assistant',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -.14,
                        color: p.ink,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      sub.toString(),
                      style:
                          TextStyle(fontSize: 12, height: 1.4, color: p.ink2),
                    ),
                    // `.v7p-advsp`: six sport marks, then "+N" more.
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        for (final (i, mark) in HwIcons.sportMarks.indexed) ...[
                          if (i > 0) const SizedBox(width: 10),
                          HwIcon(mark, size: 18, color: p.ink2),
                        ],
                        if (sports > HwIcons.sportMarks.length) ...[
                          const SizedBox(width: 12),
                          Text(
                            '+${sports - HwIcons.sportMarks.length}',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w800,
                              letterSpacing: .44,
                              color: p.ink3,
                              fontFeatures: const [
                                FontFeature.tabularFigures()
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              HwIcon(HwIcons.chev,
                  size: 17,
                  color: dark ? const Color(0xFFC69E83) : p.copperInk),
            ],
          ),
        ),
      ),
    );
  }
}

/// `.seg.v7p-seg`: Support activation | Support recovery, sun-gradient pick.
class _PadGoalSegment extends StatelessWidget {
  final String goal;
  final ValueChanged<String> onChanged;
  const _PadGoalSegment({required this.goal, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    Widget seg(String id, String hint) {
      final on = goal == id;
      return Expanded(
        child: Semantics(
          button: true,
          selected: on,
          hint: hint,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => onChanged(id),
            child: AnimatedContainer(
              duration: HwMotion.t2,
              constraints: const BoxConstraints(minHeight: 44),
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 9),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                gradient: on
                    ? const LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [Color(0xFFDEB393), Color(0xFFB27D5C)],
                      )
                    : null,
                borderRadius: BorderRadius.circular(HwRadius.pill),
                boxShadow: on
                    ? const [
                        BoxShadow(
                          color: Color.fromRGBO(169, 130, 95, .8),
                          blurRadius: 8,
                          spreadRadius: -4,
                          offset: Offset(0, 2),
                        ),
                      ]
                    : null,
              ),
              child: Text(
                id,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  letterSpacing: .25,
                  color: on ? _V6.copperText : p.ink3,
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: dark ? const Color.fromRGBO(255, 255, 255, .05) : p.card2,
        borderRadius: BorderRadius.circular(HwRadius.pill),
        border: Border.all(
          color: dark ? const Color.fromRGBO(222, 179, 147, .16) : p.line,
        ),
      ),
      child: Row(
        children: [
          seg(kSupportActivation, 'Before activity, work or training'),
          const SizedBox(width: 3),
          seg(kSupportRecovery, 'After activity, or to wind down'),
        ],
      ),
    );
  }
}

/// `.v7p-chips` chip: card2 fill, control hairline; picked = copper fill.
class _PadAreaChip extends StatelessWidget {
  final String label;
  final bool on;
  final VoidCallback onTap;
  const _PadAreaChip(
      {required this.label, required this.on, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    return Semantics(
      button: true,
      selected: on,
      // v7 `.v7p-chip`: 30px tall (7/12 padding), rows 37px apart.
      child: HwPress(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          height: 30,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: on ? const Color(0xFFC69E83) : p.card2,
            borderRadius: BorderRadius.circular(HwRadius.pill),
            border: Border.all(color: p.lineCtl),
          ),
          // Natural width: `alignment` here would stretch every chip
          // across the card.
          child: Center(
            widthFactor: 1,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: on ? _V6.copperText : p.ink2,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// KQ side badge on the 3D picture.
class _PadSideBadge extends StatelessWidget {
  final String text;
  final bool mirrored;
  const _PadSideBadge({required this.text, required this.mirrored});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: const Color.fromRGBO(20, 26, 31, .78),
        borderRadius: BorderRadius.circular(HwRadius.pill),
        border: Border.all(
          color: mirrored
              ? const Color.fromRGBO(198, 158, 131, .7)
              : const Color.fromRGBO(255, 255, 255, .14),
        ),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w800,
          letterSpacing: .74,
          color: mirrored ? const Color(0xFFE7C9A9) : const Color(0xFFF2ECE6),
        ),
      ),
    );
  }
}

/// One option card (`.v7p-set`): head with Mirror, the 3D picture, Sun and
/// Moon rows, the protocol row, "See it on the body", Use this option.
class _PadOptionCard extends ConsumerWidget {
  final CoachBodyPart area;
  final String goal;
  final _PadOption option;
  final Widget picture;
  final VoidCallback onFull;

  const _PadOptionCard({
    required this.area,
    required this.goal,
    required this.option,
    required this.picture,
    required this.onFull,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = RefPalette.of(context);
    final o = option;
    final key = _padKey(area.id, goal, o.index);
    final protoName = _protoName(ref, o.protocol);
    final seconds = _protoSeconds(ref, o.protocol);
    final sun = o.shown.sunMuscles.join(', ');
    final moon = o.shown.moonMuscles.join(', ');
    final units = _watchQuick(ref).units;

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 11, 12, 12),
      decoration: BoxDecoration(
        color: p.card2,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: p.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // a · head
          Row(
            children: [
              Text(
                'OPTION ${o.index + 1}',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  letterSpacing: .77,
                  color: p.copperInk,
                ),
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  o.label(area.name),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: p.ink),
                ),
              ),
              const SizedBox(width: 7),
              _PadMirrorButton(
                on: o.mirrored,
                onTap: () {
                  final set = {...ref.read(hubPadMirrorProvider)};
                  set.contains(key) ? set.remove(key) : set.add(key);
                  ref.read(hubPadMirrorProvider.notifier).state = set;
                },
              ),
            ],
          ),
          const SizedBox(height: 9),
          // b · picture (the shared live viewer sits on the active one)
          picture,
          // c · Sun and Moon
          const SizedBox(height: 12),
          _PadRow(sun: true, value: sun.isEmpty ? 'Not named' : sun),
          const SizedBox(height: 8),
          _PadRow(sun: false, value: moon.isEmpty ? 'Not named' : moon),
          // d · protocol
          const SizedBox(height: 8),
          _PadProtoRow(
            kind: o.kind,
            name: protoName,
            seconds: seconds,
            onTap: () => _pickOptionProtocol(context, ref, area, goal, o),
          ),
          // f · link
          const SizedBox(height: 9),
          HwPress(
            onTap: onFull,
            child: ConstrainedBox(
              // v7 `.v7p-open`: wraps rather than cuts the protocol name.
              constraints: const BoxConstraints(minHeight: 30),
              child: Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Text(
                        protoName.isEmpty
                            ? 'See it on the body'
                            : 'See it on the body · $protoName',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: p.copperInk,
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(top: 1),
                      child: HwIcon(HwIcons.chev, size: 13, color: p.copperInk),
                    ),
                  ],
                ),
              ),
            ),
          ),
          // g · use
          const SizedBox(height: 12),
          _PadUseButton(
            sub: o.protocol == null
                ? 'Choose a protocol first'
                : '${protoName.isEmpty ? 'Protocol' : protoName} · pick the unit',
            onTap: () => _useOption(context, ref, area, goal, o, protoName, [
              for (final u in units)
                if (!u.busy) u
            ]),
          ),
        ],
      ),
    );
  }
}

class _PadMirrorButton extends StatelessWidget {
  final bool on;
  final VoidCallback onTap;
  const _PadMirrorButton({required this.on, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final fg = on ? const Color(0xFFC69E83) : const Color(0xFFE7D3C0);
    return Semantics(
      button: true,
      toggled: on,
      label: on ? 'Mirrored to the other side' : 'Mirror to the other side',
      excludeSemantics: true,
      child: HwPress(
        onTap: onTap,
        child: SizedBox(
          height: 30,
          child: Center(
            child: Container(
              height: 30,
              padding: const EdgeInsets.symmetric(horizontal: 11),
              decoration: BoxDecoration(
                color: on ? const Color.fromRGBO(198, 158, 131, .18) : null,
                borderRadius: BorderRadius.circular(HwRadius.pill),
                border: Border.all(
                  color: on
                      ? const Color(0xFFC69E83)
                      : const Color.fromRGBO(198, 158, 131, .6),
                  width: 1.5,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  HwIcon(HwIcons.mirror, size: 14, color: fg),
                  const SizedBox(width: 5),
                  Text(
                    on ? 'Mirrored' : 'Mirror',
                    style: TextStyle(
                        fontSize: 12, fontWeight: FontWeight.w800, color: fg),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// v7 `.v7p-fig` (J5 + KQ): 1px clear border, 12/12/20 padding, a 224px
/// tall picture on the soft stage with the expand button right beside it,
/// and the side badge over its top-left corner.
class _PadFigure extends StatelessWidget {
  static const double height = 258;
  final Widget viewer;
  final String? badge;
  final bool mirrored;
  final VoidCallback onFull;
  const _PadFigure({
    required this.viewer,
    required this.badge,
    required this.mirrored,
    required this.onFull,
  });

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Stack(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(13, 13, 13, 21),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Flexible(
                child: Container(
                  width: 160,
                  height: 224,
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
                  child: viewer,
                ),
              ),
              // v7 `.v7p-3d.kw-exp`: 30px, radius 10, opens the full window.
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Semantics(
                  button: true,
                  label: 'Open full screen',
                  excludeSemantics: true,
                  child: HwPress(
                    onTap: onFull,
                    child: Container(
                      width: 30,
                      height: 30,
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
        ),
        if (badge != null)
          Positioned(
            left: 9,
            top: 9,
            child: IgnorePointer(
              child: _PadSideBadge(text: badge!, mirrored: mirrored),
            ),
          ),
      ],
    );
  }
}

/// `.v7p-pads` row: Sun / Moon tile, "SUN PAD" eyebrow, where it goes.
class _PadRow extends StatelessWidget {
  final bool sun;
  final String value;
  const _PadRow({required this.sun, required this.value});

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final tile = sun
        ? (dark ? const Color(0xFFD98466) : const Color(0xFFC46B4A))
        : (dark ? const Color(0xFF6E9BC8) : const Color(0xFF4A7FB5));
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: p.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: p.line),
      ),
      child: Row(
        children: [
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
                color: tile, borderRadius: BorderRadius.circular(8)),
            child: Center(
              child: HwIcon(sun ? HwIcons.padSun : HwIcons.padMoon,
                  size: 14, color: Colors.white),
            ),
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  sun ? 'SUN PAD' : 'MOON PAD',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: .74,
                    color: p.ink3,
                  ),
                ),
                Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      height: 1.15,
                      color: p.ink),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// LL `.kp-row`: Recommended / Alternative / Your pick, the time, the name.
class _PadProtoRow extends StatelessWidget {
  final String kind;
  final String name;
  final int? seconds;
  final VoidCallback onTap;
  const _PadProtoRow({
    required this.kind,
    required this.name,
    required this.seconds,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final rec = kind == 'recommended';
    final label = switch (kind) {
      'recommended' => 'RECOMMENDED',
      'alternative' => 'ALTERNATIVE',
      _ => 'YOUR PICK',
    };
    return Semantics(
      button: true,
      label: '$label protocol${name.isEmpty ? '' : ', $name'}. Change',
      excludeSemantics: true,
      child: HwPress(
        scale: .98,
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 47),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: p.card,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: p.line),
          ),
          child: Row(
            children: [
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: switch (kind) {
                    'recommended' =>
                      Color.fromRGBO(198, 158, 131, dark ? .16 : .18),
                    'alternative' => dark
                        ? const Color.fromRGBO(244, 239, 234, .06)
                        : const Color.fromRGBO(26, 26, 26, .05),
                    _ => null,
                  },
                  borderRadius: BorderRadius.circular(8),
                  border: kind == 'pick' ? Border.all(color: p.lineCtl) : null,
                ),
                child: Center(
                  child: HwIcon(HwIcons.proto,
                      size: 16, color: rec ? p.copperInk : p.ink3),
                ),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      seconds == null ? label : '$label · ${_mmss(seconds!)}',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: .74,
                        color: rec ? p.copperInk : p.ink3,
                      ),
                    ),
                    Text(
                      name.isEmpty ? 'Choose a protocol' : name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: p.ink),
                    ),
                  ],
                ),
              ),
              HwIcon(HwIcons.chev, size: 16, color: p.ink3),
            ],
          ),
        ),
      ),
    );
  }
}

/// KQ `.kq-use`: the sun-gradient "Use this option" bar.
class _PadUseButton extends StatelessWidget {
  final String sub;
  final VoidCallback onTap;
  const _PadUseButton({required this.sub, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    return HwPress(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          gradient: p.sunGrad,
          borderRadius: BorderRadius.circular(16),
          boxShadow: const [
            BoxShadow(
              color: Color.fromRGBO(168, 123, 92, .85),
              blurRadius: 20,
              spreadRadius: -10,
              offset: Offset(0, 8),
            ),
          ],
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Use this option',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -.15,
                      color: _V6.copperText,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    sub,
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
              width: 30,
              height: 30,
              decoration: const BoxDecoration(
                color: Color.fromRGBO(43, 29, 18, .12),
                shape: BoxShape.circle,
              ),
              child: const Center(
                child: HwIcon(HwIcons.chev, size: 16, color: _V6.copperText),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PadPagerPill extends StatelessWidget {
  final String label;
  final bool on;
  final VoidCallback onTap;
  const _PadPagerPill(
      {required this.label, required this.on, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final onColor = dark ? const Color(0xFFC69E83) : const Color(0xFF9A7B66);
    final onText = dark ? const Color(0xFFC69E83) : const Color(0xFF845B40);
    return Semantics(
      button: true,
      selected: on,
      child: HwPress(
        onTap: onTap,
        child: AnimatedContainer(
          duration: HwMotion.t2,
          height: 32,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: on ? Colors.transparent : p.card2,
            borderRadius: BorderRadius.circular(HwRadius.pill),
            border: Border.all(
                color: on ? onColor : p.lineCtl, width: on ? 1.5 : 1),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w800,
              letterSpacing: .88,
              color: on ? onText : p.ink3,
            ),
          ),
        ),
      ),
    );
  }
}

/// LL "For this option": the v7 Select protocol sheet with the coach's
/// protocols for this option on top. Picking the recommended one clears the
/// override; only this option changes.
Future<String?> _pickOptionProtocol(BuildContext context, WidgetRef ref,
    CoachBodyPart area, String goal, _PadOption o,
    {String scope = '', String? only}) async {
  final coach = ref
      .read(hubPadCatalogProvider)
      .valueOrNull
      ?.where((e) => e.$1.id == area.id && e.$2.setsFor(goal).isNotEmpty)
      .firstOrNull
      ?.$2;
  final own = coach?.protocolsFor(goal) ?? const <CoachProtocolRef>[];
  final rec = coach?.defaultProtocolFor(goal);
  final key = _padKey(area.id, goal, o.index, scope);
  final messenger = ScaffoldMessenger.of(context);

  final picked = await showV7ProtocolSheet(
    context,
    currentId: o.protocol?.id,
    // LL: the box shows even with nothing suggested ("Pick any from the
    // list").
    own: ProtoSheetOwn(
      title: 'For this option',
      sub: 'For Option ${o.index + 1} · ${area.name}'
          '${only == null ? '' : ' on $only'}. Only this option changes.',
      items: [
        for (final pr in own)
          (pr.id, pr.id == rec?.id ? 'Recommended' : 'Alternative'),
      ],
    ),
  );
  if (picked == null) return null;
  final map = {...ref.read(hubPadProtoProvider)};
  if (picked.id == rec?.id) {
    map.remove(key);
    messenger.showSnackBar(SnackBar(
        content:
            Text('Option ${o.index + 1} is back on the recommended protocol')));
  } else {
    map[key] = picked.id;
    messenger.showSnackBar(SnackBar(
        content:
            Text('Option ${o.index + 1} will use ${picked.templateName}')));
  }
  ref.read(hubPadProtoProvider.notifier).state = map;
  return picked.id;
}

/// KQ `use(i)`: pick a connected, free unit, then the Session page's coach
/// puts this option and its protocol on it (the saved-plan hand-off).
Future<void> _useOption(BuildContext context, WidgetRef ref, CoachBodyPart area,
    String goal, _PadOption o, String protoName, List<_Unit> free) async {
  final messenger = ScaffoldMessenger.of(context);
  final proto = o.protocol;
  if (proto == null) {
    messenger.showSnackBar(const SnackBar(
        content: Text('No protocol is set up for this option yet')));
    return;
  }
  if (free.isEmpty) {
    messenger.showSnackBar(const SnackBar(
        content: Text('Connect a unit first, then use this option on it')));
    return;
  }

  final unit = free.length == 1
      ? free.first
      : await _hubSheet<_Unit>(
          context: context,
          builder: (sheet) {
            final p = RefPalette.of(sheet);
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Use Option ${o.index + 1} on which unit?',
                    style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        color: p.ink)),
                const SizedBox(height: 10),
                for (final u in free)
                  HwRow(
                    leading: HwIcon(HwIcons.target, size: 18, color: p.ink3),
                    title: u.device.name,
                    onTap: () => Navigator.pop(sheet, u),
                  ),
                const SizedBox(height: 6),
                TextButton(
                  onPressed: () => Navigator.pop(sheet),
                  child: const Text('Cancel'),
                ),
              ],
            );
          },
        );
  if (unit == null || !context.mounted) return;

  ref.read(coachHistoryRestoreRequestProvider.notifier).state = CoachPlanRecord(
    bodyPartId: area.id,
    bodyPartName: area.name,
    goal: goal,
    savedAt: DateTime.now(),
    sets: [
      CoachPlanSet(
        index: o.index,
        setId: o.set.id,
        name: o.set.name,
        protocolId: proto.id,
        protocolName: protoName,
        unitId: unit.id,
      ),
    ],
  );
  context.go(RoutePaths.devices);
  messenger.showSnackBar(SnackBar(
    content: Text('${unit.device.name} · ${area.name} · Option ${o.index + 1}'
        '${protoName.isEmpty ? '' : ' with $protoName'}. Press Start when '
        'ready.'),
  ));
}

// ---------------------------------------------------------------------------
// v7.3 KQ `.kw-full`: the Hub's own full window for an area's options.
// Always dark (#10171C), whatever the app theme. Option tabs, the side and
// Mirror, the 3D stage (Front / Back / Side / reset, zoom, Show muscles),
// the protocol line, Sun and Moon pads, Use this option + Done. Mirror and
// the protocol are the Hub card's own state, so the card follows.
// The Session Coach's full screen (`CoachBodyFullScreen`) is untouched.
// ---------------------------------------------------------------------------

/// Opens the window on option [index]; resolves to the option shown last
/// (so the Hub card can scroll to it, v7 `onShow` → `V7P.dot`) and whether
/// "Use this option" closed it.
Future<({int index, bool use})?> _openPadFull(BuildContext context,
    CoachBodyPart area, SessionCoach coach, String goal, int index,
    {String scope = '', String? title, String? useLabel}) {
  return Navigator.of(context)
      .push<({int index, bool use})>(PageRouteBuilder<({int index, bool use})>(
    opaque: true,
    transitionDuration: const Duration(milliseconds: 220),
    reverseTransitionDuration: const Duration(milliseconds: 160),
    pageBuilder: (_, __, ___) =>
        _PadFullWindow(
            area: area,
            coach: coach,
            goal: goal,
            index: index,
            scope: scope,
            title: title,
            useLabel: useLabel),
    // `@keyframes kwIn`: fade in while rising 12px, ease-out.
    transitionsBuilder: (_, a, __, child) {
      final c = CurvedAnimation(parent: a, curve: Curves.easeOut);
      return FadeTransition(
        opacity: c,
        child: AnimatedBuilder(
          animation: c,
          builder: (_, w) => Transform.translate(
              offset: Offset(0, 12 * (1 - c.value)), child: w),
          child: child,
        ),
      );
    },
  ));
}

class _PadFullWindow extends ConsumerStatefulWidget {
  final CoachBodyPart area;
  final SessionCoach coach;
  final String goal;
  final int index;
  final String scope;

  /// Session unit card: "Lower back · Unit 1" instead of "area · goal".
  final String? title;

  /// Session unit card: "Use on Unit 1"; empty hides the button (in use).
  final String? useLabel;
  const _PadFullWindow({
    required this.area,
    required this.coach,
    required this.goal,
    required this.index,
    this.scope = '',
    this.title,
    this.useLabel,
  });

  @override
  ConsumerState<_PadFullWindow> createState() => _PadFullWindowState();
}

class _PadFullWindowState extends ConsumerState<_PadFullWindow> {
  static const _bg = Color(0xFF10171C);
  static const _ink = Color(0xFFF2ECE6);
  static const _ink2 = Color(0xFFD8CFC7);
  static const _ink3 = Color(0xFFAFA8A1);
  static const _copper = Color(0xFFC69E83);
  static const _hair = Color.fromRGBO(255, 255, 255, .14);
  static const _chip = Color.fromRGBO(16, 23, 28, .7);

  late int _i = widget.index;
  /// Opens showing the muscles, the same picture as the Hub card (user call
  /// 2026-12-09; v7 opened pads-only). The button hides / shows them.
  bool _muscles = true;
  final _body = CoachBodyController();

  void _close() => Navigator.of(context).pop((index: _i, use: false));

  /// `sideView`: turn to the side the pads are on.
  String _sideView(_PadOption o) {
    for (final m in o.shown.markers) {
      final s = (m['side'] ?? '').toString().toLowerCase();
      if (s == 'left' || s == 'right') return s;
    }
    return 'right';
  }

  @override
  Widget build(BuildContext context) {
    final options = _padOptions(ref, widget.area, widget.coach, widget.goal,
        scope: widget.scope);
    if (options.isEmpty) return const Scaffold(backgroundColor: _bg);
    final i = _i.clamp(0, options.length - 1);
    final o = options[i];
    final key = _padKey(widget.area.id, widget.goal, i, widget.scope);
    final protoName = _protoName(ref, o.protocol);
    final seconds = _protoSeconds(ref, o.protocol);
    final sun = o.shown.sunMuscles.join(', ');
    final moon = o.shown.moonMuscles.join(', ');
    final pad = MediaQuery.paddingOf(context);
    final theme = Theme.of(context);
    final darkTheme = theme.copyWith(
      brightness: Brightness.dark,
      colorScheme: theme.colorScheme.copyWith(brightness: Brightness.dark),
    );

    Widget viewChip(String label, VoidCallback onTap,
            {String? icon, String? semantics}) =>
        Semantics(
          button: true,
          label: semantics ?? label,
          excludeSemantics: true,
          child: HwPress(
            onTap: onTap,
            child: Container(
              height: 32,
              constraints: const BoxConstraints(minWidth: 32),
              padding: EdgeInsets.symmetric(horizontal: icon == null ? 12 : 0),
              decoration: BoxDecoration(
                color: _chip,
                borderRadius: BorderRadius.circular(HwRadius.pill),
                border: Border.all(color: _hair),
              ),
              alignment: Alignment.center,
              child: icon != null
                  ? HwIcon(icon, size: 15, color: _ink)
                  : Text(label,
                      style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: _ink)),
            ),
          ),
        );

    Widget zoomBtn(String glyph, String label, double f) => Semantics(
          button: true,
          label: label,
          excludeSemantics: true,
          child: HwPress(
            onTap: () => _body.zoom(f),
            child: Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: _chip,
                shape: BoxShape.circle,
                border: Border.all(color: _hair),
              ),
              alignment: Alignment.center,
              child: Text(glyph,
                  style: const TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w600,
                      height: 1,
                      color: _ink)),
            ),
          ),
        );

    Widget padLine(bool isSun, String place) => Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 9,
              height: 9,
              margin: const EdgeInsets.only(top: 5),
              decoration: BoxDecoration(
                color:
                    isSun ? const Color(0xFFE35B4A) : const Color(0xFF4A7FE3),
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text.rich(
                TextSpan(children: [
                  TextSpan(
                    text: isSun ? 'Sun pad' : 'Moon pad',
                    style: const TextStyle(
                        fontWeight: FontWeight.w800, color: _ink),
                  ),
                  const WidgetSpan(child: SizedBox(width: 6)),
                  TextSpan(
                    text: place.isEmpty ? 'Not named' : place,
                    style: const TextStyle(color: _ink2),
                  ),
                ]),
                style: const TextStyle(fontSize: 13, height: 1.4),
              ),
            ),
          ],
        );

    final mirOn = o.mirrored;
    final mirFg = mirOn ? _copper : const Color(0xFFE7D3C0);

    return Theme(
      data: darkTheme,
      child: Scaffold(
        backgroundColor: _bg,
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // .kw-top
            Padding(
              padding:
                  EdgeInsets.fromLTRB(18, pad.top > 14 ? pad.top : 14, 14, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.title ?? '${widget.area.name} · ${widget.goal}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                              color: _ink),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Option ${i + 1} · ${o.label(widget.area.name)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12.5, color: _ink3),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  Semantics(
                    button: true,
                    label: 'Close',
                    excludeSemantics: true,
                    child: HwPress(
                      onTap: _close,
                      child: Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(color: _hair),
                        ),
                        alignment: Alignment.center,
                        child: const HwIcon(HwIcons.x, size: 18, color: _ink),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            // .kw-tabs
            if (options.length > 1)
              Container(
                margin: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: const Color.fromRGBO(255, 255, 255, .06),
                  borderRadius: BorderRadius.circular(HwRadius.pill),
                ),
                child: Row(
                  children: [
                    for (final t in options) ...[
                      if (t.index > 0) const SizedBox(width: 4),
                      Expanded(
                        child: Semantics(
                          button: true,
                          selected: t.index == i,
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () {
                              if (t.index == i) return;
                              HapticFeedback.selectionClick();
                              setState(() => _i = t.index);
                            },
                            child: AnimatedContainer(
                              duration: HwMotion.t2,
                              height: 36,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                gradient: t.index == i
                                    ? RefPalette.of(context).sunGrad
                                    : null,
                                borderRadius:
                                    BorderRadius.circular(HwRadius.pill),
                              ),
                              child: Text(
                                'Option ${t.index + 1}',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: t.index == i
                                      ? FontWeight.w800
                                      : FontWeight.w700,
                                  color: t.index == i ? _V6.copperText : _ink2,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            // .kw-mhost .kw-row.big: side + Mirror
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 0, 18, 10),
              child: Row(
                children: [
                  Expanded(
                    child: o.sideBadge == null
                        ? const SizedBox.shrink()
                        : Row(
                            children: [
                              Container(
                                width: 8,
                                height: 8,
                                decoration: const BoxDecoration(
                                    color: _copper, shape: BoxShape.circle),
                              ),
                              const SizedBox(width: 7),
                              Flexible(
                                child: Text(
                                  o.sideBadge!,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: .78,
                                    color: _ink,
                                  ),
                                ),
                              ),
                            ],
                          ),
                  ),
                  const SizedBox(width: 10),
                  Semantics(
                    button: true,
                    toggled: mirOn,
                    label: 'Mirror to the other side of the body',
                    excludeSemantics: true,
                    child: HwPress(
                      onTap: () {
                        HapticFeedback.selectionClick();
                        final set = {...ref.read(hubPadMirrorProvider)};
                        set.contains(key) ? set.remove(key) : set.add(key);
                        ref.read(hubPadMirrorProvider.notifier).state = set;
                      },
                      child: AnimatedContainer(
                        duration: HwMotion.t2,
                        height: 40,
                        padding: const EdgeInsets.symmetric(horizontal: 18),
                        decoration: BoxDecoration(
                          color: mirOn
                              ? const Color.fromRGBO(198, 158, 131, .18)
                              : null,
                          borderRadius: BorderRadius.circular(HwRadius.pill),
                          border: Border.all(
                            color: mirOn
                                ? _copper
                                : const Color.fromRGBO(198, 158, 131, .6),
                            width: 1.5,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            HwIcon(HwIcons.mirror, size: 16, color: mirFg),
                            const SizedBox(width: 6),
                            Text(
                              mirOn ? 'Mirrored' : 'Mirror',
                              style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w800,
                                  color: mirFg),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            // .kw-stage
            Expanded(
              child: Container(
                margin: const EdgeInsets.symmetric(horizontal: 12),
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0xFF1C2731), Color(0xFF111A21)],
                  ),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: CoachBodyView(
                        controller: _body,
                        markers: o.shown.markers,
                        muscleHighlights:
                            _muscles ? o.shown.muscleHighlights : const [],
                        lightStage: true,
                        showControls: false,
                        showViewSwitch: false,
                      ),
                    ),
                    Positioned(
                      left: 10,
                      top: 10,
                      child: Row(
                        children: [
                          viewChip('Front', () => _body.setView('front')),
                          const SizedBox(width: 6),
                          viewChip('Back', () => _body.setView('back')),
                          const SizedBox(width: 6),
                          viewChip('Side', () => _body.setView(_sideView(o)),
                              semantics: 'Turn to the side the pads are on'),
                          const SizedBox(width: 6),
                          viewChip('', () => _body.setView('front'),
                              icon: HwIcons.resetView,
                              semantics: 'Back to the starting view'),
                        ],
                      ),
                    ),
                    Positioned(
                      right: 10,
                      bottom: 10,
                      child: Column(
                        children: [
                          zoomBtn('+', 'Zoom in', .85),
                          const SizedBox(height: 6),
                          zoomBtn('−', 'Zoom out', 1 / .85),
                        ],
                      ),
                    ),
                    Positioned(
                      left: 10,
                      bottom: 10,
                      child: Semantics(
                        button: true,
                        toggled: _muscles,
                        excludeSemantics: true,
                        label: _muscles ? 'Hide muscles' : 'Show muscles',
                        child: HwPress(
                          onTap: () => setState(() => _muscles = !_muscles),
                          child: AnimatedContainer(
                            duration: HwMotion.t2,
                            height: 36,
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: const Color.fromRGBO(16, 23, 28, .78),
                              borderRadius:
                                  BorderRadius.circular(HwRadius.pill),
                              border: Border.all(
                                color: _muscles
                                    ? _copper
                                    : const Color.fromRGBO(255, 255, 255, .16),
                              ),
                            ),
                            child: Text(
                              _muscles ? 'Hide muscles' : 'Show muscles',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w800,
                                color: _muscles ? _copper : _ink,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            // .kw-proto
            if (protoName.isNotEmpty)
              Container(
                margin: const EdgeInsets.fromLTRB(18, 10, 18, 0),
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                decoration: BoxDecoration(
                  color: const Color.fromRGBO(255, 255, 255, .05),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Expanded(
                      child: Text(
                        protoName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: _ink),
                      ),
                    ),
                    if (seconds != null) ...[
                      const SizedBox(width: 10),
                      Text(
                        _mmss(seconds),
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w800,
                          color: _copper,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            // .kw-panel
            Padding(
              padding: EdgeInsets.fromLTRB(
                  18, 10, 18, pad.bottom > 16 ? pad.bottom : 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(height: 10),
                  padLine(true, sun),
                  const SizedBox(height: 6),
                  padLine(false, moon),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      if (o.protocol != null && widget.useLabel != '') ...[
                        Expanded(
                          child: HwPress(
                            onTap: () => Navigator.of(context)
                                .pop((index: i, use: true)),
                            child: Container(
                              height: 46,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                gradient: RefPalette.of(context).sunGrad,
                                borderRadius:
                                    BorderRadius.circular(HwRadius.pill),
                              ),
                              child: Text(
                                widget.useLabel ?? 'Use this option',
                                style: const TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w800,
                                    color: _V6.copperText),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                      ],
                      Expanded(
                        child: HwPress(
                          onTap: _close,
                          child: Container(
                            height: 46,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              borderRadius:
                                  BorderRadius.circular(HwRadius.pill),
                              border: Border.all(
                                  color:
                                      const Color.fromRGBO(255, 255, 255, .16)),
                            ),
                            child: const Text(
                              'Done',
                              style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w800,
                                  color: _ink),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
