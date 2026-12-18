part of 'hub_modules.dart';

// ===========================================================================
// 3 · Protocols (v7 E0 `protoLarge` + KR-protodetail)
//
// By goal (the library grouped by goal tag) or by body part (each Session
// Coach body part with the protocols the admin linked to it). One group open
// at a time; a row opens its detail inline. No search here — that lives in
// the Select protocol sheet.
// ===========================================================================

const String _kPadAcrossNote =
    'The Moon pad goes across the area from the Sun pad: left to right, front '
    'to back, inside to outside, or top to bottom. Pad Placements on the Hub '
    'shows the options for an area.';

class _ProtoGroup {
  final String key;
  final String title;
  final String sub;
  final List<Protocol> items;
  const _ProtoGroup(this.key, this.title, this.sub, this.items);
}

String _protoCount(int n) => _plural(n, 'protocol');

/// protocol id → its goal names, in the server's goal order. Built from the
/// same per-goal lists the Session page's goal chips load
/// (`protocolSelectionOptionsProvider(goalId)`), because the library list
/// itself does not carry the goal name — that is why everything used to land
/// in "Other". A protocol linked to two goals shows under both.
final hubProtocolGoalsProvider =
    FutureProvider<Map<String, List<String>>>((ref) async {
  final tags = await ref.watch(goalTagListProvider.future);
  final active = [
    for (final t in tags)
      if (t.isActive) t
  ];
  final lists = await Future.wait([
    for (final t in active)
      ref
          .watch(protocolSelectionOptionsProvider(t.id).future)
          .catchError((_) => const <ProtocolSelectionOption>[]),
  ]);
  final out = <String, List<String>>{};
  for (var i = 0; i < active.length; i++) {
    final name = active[i].name.trim();
    if (name.isEmpty) continue;
    for (final o in lists[i]) {
      final names = out.putIfAbsent(o.id, () => []);
      if (!names.contains(name)) names.add(name);
    }
  }
  return out;
});

/// The library with each protocol's goal name filled in from
/// [hubProtocolGoalsProvider] (first goal) when the list left it empty.
final hubProtocolListProvider = FutureProvider<List<Protocol>>((ref) async {
  final all = await ref.watch(protocolListProvider.future);
  // Never waits on the goal lists: the library shows at once and the goal
  // names fill in when they arrive (this provider re-runs then).
  final goals = ref.watch(hubProtocolGoalsProvider).valueOrNull ?? const {};
  return [
    for (final pr in all)
      (pr.goalTagName ?? '').trim().isEmpty &&
              (goals[pr.id]?.isNotEmpty ?? false)
          ? pr.copyWith(goalTagName: goals[pr.id]!.first)
          : pr,
  ];
});

/// Goal mode: the library grouped by goal tag, in the server's goal order;
/// protocols linked to no goal last under "Other".
List<_ProtoGroup> _goalGroups(List<Protocol> all, List<GoalTagOption> tags,
    [Map<String, List<String>> goals = const {}]) {
  final byGoal = <String, List<Protocol>>{};
  for (final pr in all) {
    final names = goals[pr.id] ??
        [if ((pr.goalTagName ?? '').trim().isNotEmpty) pr.goalTagName!.trim()];
    if (names.isEmpty) {
      byGoal.putIfAbsent('Other', () => []).add(pr);
    } else {
      // Two server goals can share one display name ("Comfort & Mobility"):
      // a protocol in both is listed once.
      for (final g in names.toSet()) {
        final list = byGoal.putIfAbsent(g, () => []);
        if (!list.any((x) => x.id == pr.id)) list.add(pr);
      }
    }
  }
  // A Set, so a goal whose name two tags share is listed once.
  final order = <String>{
    for (final t in tags)
      if (byGoal.containsKey(t.name.trim())) t.name.trim(),
    for (final g in byGoal.keys)
      if (g != 'Other' && !tags.any((t) => t.name.trim() == g)) g,
    if (byGoal.containsKey('Other')) 'Other',
  };
  return [
    for (final g in order)
      _ProtoGroup('goal:$g', g, _protoCount(byGoal[g]!.length), byGoal[g]!),
  ];
}

/// Body mode: each body part's coach protocols (every support type), matched
/// to the library. Sub = the muscles the coach works · count.
List<_ProtoGroup> _bodyGroups(
    List<Protocol> all, List<(CoachBodyPart, SessionCoach)> catalog) {
  final byId = {for (final pr in all) pr.id: pr};
  // A body part can have one coach per support type: merge them.
  final parts = <String, CoachBodyPart>{};
  final coachesOf = <String, List<SessionCoach>>{};
  for (final (part, coach) in catalog) {
    parts.putIfAbsent(part.id, () => part);
    coachesOf.putIfAbsent(part.id, () => []).add(coach);
  }
  final out = <_ProtoGroup>[];
  for (final part in parts.values) {
    final coaches = coachesOf[part.id]!;
    final ids = <String>{
      for (final coach in coaches) ...[
        for (final r in coach.protocolsAll.all) r.id,
        for (final c in coach.protocolsByType.values)
          for (final r in c.all) r.id,
      ],
    };
    final items = [
      for (final id in ids)
        if (byId[id] != null) byId[id]!,
    ];
    final muscles = <String>{
      for (final coach in coaches)
        for (final sets in coach.sets.values)
          for (final s in sets)
            for (final m in s.muscleNames)
              if (m.trim().isNotEmpty) m.trim(),
    }.take(2).join(' & ');
    out.add(_ProtoGroup(
      'body:${part.id}',
      part.name,
      [if (muscles.isNotEmpty) muscles, _protoCount(items.length)].join(' · '),
      items,
    ));
  }
  return out;
}

class HubProtocols extends ConsumerStatefulWidget {
  final HubSize size;
  const HubProtocols(this.size, {super.key});

  @override
  ConsumerState<HubProtocols> createState() => _HubProtocolsState();
}

class _HubProtocolsState extends ConsumerState<HubProtocols> {
  /// 'goal' | 'body' (`S.v7xMode`).
  String _mode = 'goal';
  String? _openGroup;
  String? _openRow;

  void _openLibrary() => context.go(RoutePaths.protocols);

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);

    if (widget.size == HubSize.small) {
      return _CompactRow(
        label: 'Protocols',
        icon: HwIcons.book,
        sub: 'Open a goal, or browse by body part',
        onTap: _openLibrary,
      );
    }

    final listAsync = ref.watch(hubProtocolListProvider);
    final all = listAsync.valueOrNull ?? const <Protocol>[];
    final tags = ref.watch(goalTagListProvider).valueOrNull ?? const [];
    final goals = ref.watch(hubProtocolGoalsProvider).valueOrNull ?? const {};
    final catalogAsync =
        _mode == 'body' ? ref.watch(hubPadCatalogProvider) : null;

    final groups = _mode == 'goal'
        ? _goalGroups(all, tags, goals)
        : _bodyGroups(all, catalogAsync?.valueOrNull ?? const []);
    // v7 has no Medium for this card (E0 `protoLarge` for both sizes).
    final shown = groups;

    final loading = listAsync.isLoading ||
        (_mode == 'body' && (catalogAsync?.isLoading ?? false));
    final empty = _mode == 'goal'
        ? 'The protocol library has not loaded.'
        : 'Placement data has not loaded.';

    return _Section(
      title: 'Protocols',
      icon: HwIcons.book,
      helper: 'Open a goal, or browse by body part',
      // v7 `.card.v7x`: 14 / 15 / 15.
      padding: const EdgeInsets.fromLTRB(15, 14, 15, 15),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: _V7Seg(
              options: const [('goal', 'By goal'), ('body', 'By body part')],
              value: _mode,
              onChanged: (m) {
                HapticFeedback.selectionClick();
                setState(() {
                  _mode = m;
                  _openGroup = null;
                  _openRow = null;
                });
              },
            ),
          ),
          if (shown.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 6),
              child: Text(
                loading ? 'Loading protocols…' : empty,
                style: TextStyle(fontSize: 12.5, color: p.ink2),
              ),
            )
          else
            for (final g in shown)
              _ProtoGroupTile(
                group: g,
                open: _openGroup == g.key,
                openRow: _openRow,
                onToggle: () {
                  HapticFeedback.selectionClick();
                  setState(() {
                    _openGroup = _openGroup == g.key ? null : g.key;
                    _openRow = null;
                  });
                },
                onRow: (rowKey) => setState(
                    () => _openRow = _openRow == rowKey ? null : rowKey),
                onLibrary: _openLibrary,
              ),
          if (_mode == 'body' && shown.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(2, 12, 2, 0),
              child: Text(
                'Which protocols belong to each body part comes from the '
                'Session Coach setup.',
                style: TextStyle(fontSize: 11.5, height: 1.45, color: p.ink3),
              ),
            ),
          const SizedBox(height: 12),
          // v7 `.btn.soft.sm` keeps its natural width, left-aligned.
          Align(
            alignment: Alignment.centerLeft,
            child: _SoftButton(
              label: 'Browse the full library',
              trailingChev: true,
              onTap: _openLibrary,
            ),
          ),
        ],
      ),
    );
  }
}

/// `.seg` track with the copper-gradient pick (shared look with Pad
/// Placements' goal segment).
class _V7Seg extends StatelessWidget {
  final List<(String, String)> options;
  final String value;
  final ValueChanged<String> onChanged;
  const _V7Seg(
      {required this.options, required this.value, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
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
          for (var i = 0; i < options.length; i++) ...[
            if (i > 0) const SizedBox(width: 3),
            Expanded(
              child: Semantics(
                button: true,
                selected: options[i].$1 == value,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => onChanged(options[i].$1),
                  child: AnimatedContainer(
                    duration: HwMotion.t2,
                    constraints: const BoxConstraints(minHeight: 44),
                    alignment: Alignment.center,
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    decoration: BoxDecoration(
                      gradient: options[i].$1 == value
                          ? const LinearGradient(
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                              colors: [Color(0xFFDEB393), Color(0xFFB27D5C)],
                            )
                          : null,
                      borderRadius: BorderRadius.circular(HwRadius.pill),
                    ),
                    child: Text(
                      options[i].$2,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: .25,
                        color: options[i].$1 == value ? _V6.copperText : p.ink3,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// `.btn.soft.sm`: tan-soft fill, copper text, 44 tall.
class _SoftButton extends StatelessWidget {
  final String label;
  final VoidCallback onTap;
  final bool trailingChev;
  const _SoftButton(
      {required this.label, required this.onTap, this.trailingChev = false});

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final fg = dark ? const Color(0xFFC69E83) : const Color(0xFF845B40);
    return HwPress(
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(minHeight: 44),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        decoration: BoxDecoration(
          color: p.tanSoft,
          borderRadius: BorderRadius.circular(13),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 13, fontWeight: FontWeight.w600, color: fg),
              ),
            ),
            if (trailingChev) ...[
              const SizedBox(width: 4),
              HwIcon(HwIcons.chev, size: 14, color: fg),
            ],
          ],
        ),
      ),
    );
  }
}

class _ProtoGroupTile extends StatelessWidget {
  final _ProtoGroup group;
  final bool open;
  final String? openRow;
  final VoidCallback onToggle;
  final ValueChanged<String> onRow;
  final VoidCallback onLibrary;

  const _ProtoGroupTile({
    required this.group,
    required this.open,
    required this.openRow,
    required this.onToggle,
    required this.onRow,
    required this.onLibrary,
  });

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    return AnimatedContainer(
      duration: HwMotion.t2,
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: open ? p.card : p.card2,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: open ? p.cardline : p.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            button: true,
            expanded: open,
            child: HwPress(
              scale: .99,
              onTap: onToggle,
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 13, vertical: 12),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            group.title,
                            style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                height: 1.3,
                                color: p.ink),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            group.sub,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11.5, color: p.ink3),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 10),
                    AnimatedRotation(
                      turns: open ? .25 : 0,
                      duration: const Duration(milliseconds: 200),
                      child: HwIcon(HwIcons.chev, size: 16, color: p.ink3),
                    ),
                  ],
                ),
              ),
            ),
          ),
          AnimatedSize(
            duration: HwMotion.t3,
            curve: HwMotion.ease,
            alignment: Alignment.topCenter,
            child: !open
                ? const SizedBox(width: double.infinity)
                : Padding(
                    padding: const EdgeInsets.fromLTRB(10, 0, 10, 11),
                    child: group.items.isEmpty
                        ? Padding(
                            padding: const EdgeInsets.all(4),
                            child: Text('Nothing is published here yet.',
                                style:
                                    TextStyle(fontSize: 12.5, color: p.ink2)),
                          )
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              for (var i = 0; i < group.items.length; i++) ...[
                                if (i > 0) const SizedBox(height: 7),
                                _ProtoRow(
                                  protocol: group.items[i],
                                  goalLabel: group.key.startsWith('goal:')
                                      ? group.title
                                      : null,
                                  open: openRow ==
                                      '${group.key}|${group.items[i].id}',
                                  onTap: () => onRow(
                                      '${group.key}|${group.items[i].id}'),
                                  onLibrary: onLibrary,
                                ),
                              ],
                            ],
                          ),
                  ),
          ),
        ],
      ),
    );
  }
}

/// v7 KR `clock()`: minutes always two digits ("04:00", "10:00").
String _clock(int seconds) {
  final t = seconds < 0 ? 0 : seconds;
  return '${(t ~/ 60).toString().padLeft(2, '0')}:'
      '${(t % 60).toString().padLeft(2, '0')}';
}

/// v7 KR `kindOf()`: what a phase's pads do, read from its own cycles and
/// never how (no levels, seconds or repeats on the card).
enum _PadKind { warm, cool, red, blue, mix, pulse }

const _kKindLine = {
  _PadKind.warm: 'Both pads warm, with red light',
  _PadKind.cool: 'Both pads cool, with blue light',
  _PadKind.red: 'Red light on both pads',
  _PadKind.blue: 'Blue light on both pads',
  _PadKind.mix: 'Sun and Moon trade warm and cool',
  _PadKind.pulse: 'Both pads go warm, then cool, together',
};

_PadKind? _kindOf(Protocol x) {
  final live = [
    for (final c in x.cycles)
      if (c.durationSeconds > 0) c
  ];
  if (live.isEmpty) return null;
  bool hot(String f) => f.toLowerCase().contains('hot');
  bool cold(String f) => f.toLowerCase().contains('cold');
  final hotPwm = live.any((c) => c.hotPwm > 0) || x.hotdrop > 0;
  final coldPwm = live.any((c) => c.coldPwm > 0) || x.colddrop > 0;
  if (live.every((c) => hot(c.leftFunction) && hot(c.rightFunction))) {
    return hotPwm ? _PadKind.warm : _PadKind.red;
  }
  if (live.every((c) => cold(c.leftFunction) && cold(c.rightFunction))) {
    return coldPwm ? _PadKind.cool : _PadKind.blue;
  }
  if (live.any((c) => hot(c.leftFunction) != hot(c.rightFunction))) {
    return _PadKind.mix;
  }
  return _PadKind.pulse;
}

typedef _Phase = ({String name, int seconds, _PadKind? kind, String desc});

/// Phases of a protocol (v7 KR `phasesOf`): the sub-protocols of a
/// Protocol Plus stack, by name, length, what the pads do and their own
/// description; a single protocol is one phase of itself.
List<_Phase> _phases(WidgetRef ref, Protocol pr) {
  if (!pr.isProtocolPlus || pr.protocolPlusIds.isEmpty) {
    return [
      (
        name: pr.templateName,
        seconds: pr.totalDurationSeconds,
        kind: _kindOf(pr),
        desc: '',
      ),
    ];
  }
  final list = ref.watch(protocolListProvider).valueOrNull ?? const [];
  final byId = {for (final x in list) x.id: x};
  return [
    for (final id in pr.protocolPlusIds)
      (
        name: byId[id]?.templateName ?? 'Phase',
        seconds: byId[id]?.totalDurationSeconds ?? 0,
        kind: byId[id] == null ? null : _kindOf(byId[id]!),
        desc: (byId[id]?.description ?? '').trim(),
      ),
  ];
}

class _ProtoRow extends ConsumerWidget {
  final Protocol protocol;
  final String? goalLabel;
  final bool open;
  final VoidCallback onTap;
  final VoidCallback onLibrary;

  const _ProtoRow({
    required this.protocol,
    required this.goalLabel,
    required this.open,
    required this.onTap,
    required this.onLibrary,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = RefPalette.of(context);
    final pr = open
        ? (ref.watch(protocolDetailProvider(protocol.id)).valueOrNull ??
            protocol)
        : protocol;
    final phases = _phases(ref, pr);
    final lead =
        phases.length > 1 ? phases.map((x) => x.name).join(' · ') : null;
    final sub = [
      _clock(pr.totalDurationSeconds),
      if (lead != null) lead,
      if (!pr.active) 'Not in your plan',
    ].join(' · ');
    final units = _watchQuick(ref).units;

    return AnimatedContainer(
      duration: HwMotion.t2,
      decoration: BoxDecoration(
        color: p.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: open ? p.cardline : p.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            button: true,
            expanded: open,
            child: HwPress(
              scale: .99,
              onTap: onTap,
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 11, vertical: 10),
                child: Row(
                  children: [
                    Container(
                      width: 32,
                      height: 32,
                      decoration: BoxDecoration(
                        color: p.tanSoft,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Center(
                        child:
                            HwIcon(HwIcons.proto, size: 16, color: p.copperInk),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            pr.templateName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                                height: 1.3,
                                color: p.ink),
                          ),
                          const SizedBox(height: 1),
                          Text(
                            sub,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: p.ink3,
                              fontFeatures: const [
                                FontFeature.tabularFigures()
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    // v7: rows only show inside an open group, and
                    // `.v7x-grp.open .v7x-chev` turns their chevrons down too.
                    const RotatedBox(
                      quarterTurns: 1,
                      child: _InkChev(),
                    ),
                  ],
                ),
              ),
            ),
          ),
          AnimatedSize(
            duration: HwMotion.t3,
            curve: HwMotion.ease,
            alignment: Alignment.topCenter,
            child: !open
                ? const SizedBox(width: double.infinity)
                : _ProtoDetail(
                    protocol: pr,
                    goal: goalLabel ?? (pr.goalTagName ?? '').trim(),
                    phases: phases,
                    onLibrary: onLibrary,
                    onUse: () => _useProtocol(context, ref, pr, [
                      for (final u in units)
                        if (!u.busy) u
                    ]),
                  ),
          ),
        ],
      ),
    );
  }
}

/// v7 KR inline detail: hero (goal · one time · phase ribbon coloured by
/// what the pads do), what it supports, inside the protocol (or "what the
/// pads do" for a single one), the pad note, and the two actions.
class _ProtoDetail extends StatelessWidget {
  final Protocol protocol;
  final String goal;
  final List<_Phase> phases;
  final VoidCallback onLibrary;
  final VoidCallback onUse;

  /// Off on the protocol's own page, which is where "Read more" goes.
  final bool readMore;

  /// Shown between what the pads do and the actions.
  final Widget? extra;

  const _ProtoDetail({
    required this.protocol,
    required this.goal,
    required this.phases,
    required this.onLibrary,
    required this.onUse,
    this.readMore = true,
    this.extra,
  });

  static const _sun = Color(0xFFD98466);
  static const _moon = Color(0xFF6E9BC8);

  /// `.kr-ribbon i[data-k]` / `.kr-n` fill for a kind.
  static Decoration _fill(_PadKind? k,
      {required BorderRadius radius, bool diagonal = false}) {
    switch (k) {
      case _PadKind.warm:
      case _PadKind.red:
        return BoxDecoration(color: _sun, borderRadius: radius);
      case _PadKind.cool:
      case _PadKind.blue:
        return BoxDecoration(color: _moon, borderRadius: radius);
      case _PadKind.mix:
      case _PadKind.pulse:
        return BoxDecoration(
          borderRadius: radius,
          gradient: diagonal
              ? const LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [_sun, _sun, _moon, _moon],
                  stops: [0, .5, .5, 1],
                )
              : const LinearGradient(colors: [_sun, _moon]),
        );
      case null:
        return BoxDecoration(
            color: const Color.fromRGBO(255, 255, 255, .18),
            borderRadius: radius);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    final multi = phases.length > 1;
    final timed = multi && phases.every((x) => x.seconds > 0);
    final total = timed
        ? phases.fold<int>(0, (a, x) => a + x.seconds)
        : protocol.totalDurationSeconds;
    int weight(_Phase x) => math.max(1, x.seconds);

    Widget h4(String t) => Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(
            t.toUpperCase(),
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.32,
              color: p.ink3,
            ),
          ),
        );

    return Padding(
      padding: const EdgeInsets.fromLTRB(11, 7, 11, 11),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Hero
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              gradient: p.heroGrad,
              borderRadius: BorderRadius.circular(13),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (goal.isNotEmpty)
                  Text(
                    goal.toUpperCase(),
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 1.32,
                      color: Color(0xFFC69E83),
                    ),
                  ),
                const SizedBox(height: 4),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Text(
                      _clock(total),
                      style: const TextStyle(
                        fontSize: 28,
                        fontWeight: FontWeight.w800,
                        height: 1.1,
                        letterSpacing: -.56,
                        color: Color(0xFFF2E9E2),
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                    if (multi) ...[
                      const SizedBox(width: 10),
                      Text(
                        '${phases.length} phases',
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: Color.fromRGBO(242, 233, 226, .7),
                        ),
                      ),
                    ],
                  ],
                ),
                if (multi) ...[
                  const SizedBox(height: 12),
                  Semantics(
                    label: phases.map((x) => x.name).join(', '),
                    child: SizedBox(
                      height: 10,
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (var i = 0; i < phases.length; i++) ...[
                            if (i > 0) const SizedBox(width: 3),
                            Expanded(
                              flex: weight(phases[i]),
                              child: DecoratedBox(
                                decoration: _fill(phases[i].kind,
                                    radius: BorderRadius.circular(99)),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  ExcludeSemantics(
                    child: Row(
                      children: [
                        for (var i = 0; i < phases.length; i++) ...[
                          if (i > 0) const SizedBox(width: 3),
                          Expanded(
                            flex: weight(phases[i]),
                            child: Text(
                              phases[i].name,
                              maxLines: 1,
                              softWrap: false,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                                color: Color.fromRGBO(242, 233, 226, .75),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 16),
          if (protocol.description.trim().isNotEmpty) ...[
            h4('What it supports'),
            Text(protocol.description.trim(),
                style: TextStyle(fontSize: 13, height: 1.55, color: p.ink2)),
            const SizedBox(height: 16),
          ],
          h4(multi ? 'Inside the protocol' : 'What the pads do'),
          for (var i = 0; i < phases.length; i++) ...[
            if (i > 0) const SizedBox(height: 8),
            _PhaseCard(
              index: i,
              phase: phases[i],
              showTime: multi && phases[i].seconds > 0,
              number: _fill(phases[i].kind,
                  radius: BorderRadius.circular(11), diagonal: true),
            ),
          ],
          const SizedBox(height: 16),
          Text(_kPadAcrossNote,
              style: TextStyle(fontSize: 12, height: 1.5, color: p.ink3)),
          if (extra != null) ...[const SizedBox(height: 16), extra!],
          const SizedBox(height: 12),
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (readMore) ...[
                  Expanded(
                    child: _DetailButton(
                      label: 'Read more',
                      color: p.tanSoft,
                      ink: p.copperInk,
                      onTap: () => context.push('/protocols/${protocol.id}'),
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
                Expanded(
                  child: _DetailButton(
                    label: 'Use this protocol',
                    color: const Color(0xFF1E2A33),
                    ink: Colors.white,
                    shadow: p.shadow,
                    onTap: onUse,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// v7 `.btn.sm` in `.v7x-act`: equal halves, 11/14 padding, the label
/// wraps rather than cuts.
class _DetailButton extends StatelessWidget {
  final String label;
  final Color color;
  final Color ink;
  final List<BoxShadow>? shadow;
  final VoidCallback onTap;
  const _DetailButton({
    required this.label,
    required this.color,
    required this.ink,
    required this.onTap,
    this.shadow,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      child: HwPress(
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(13),
            boxShadow: shadow,
          ),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              letterSpacing: .13,
              color: ink,
            ),
          ),
        ),
      ),
    );
  }
}

/// v7 `.kr-ph`: number (coloured by what the pads do), name, the phase's
/// time, the two pad marks with one line, and the phase's description.
class _PhaseCard extends StatelessWidget {
  final int index;
  final _Phase phase;
  final bool showTime;
  final Decoration number;
  const _PhaseCard({
    required this.index,
    required this.phase,
    required this.showTime,
    required this.number,
  });

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    final k = phase.kind;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 12),
      decoration: BoxDecoration(
        color: p.card2,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: p.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 22,
                height: 22,
                decoration: number,
                alignment: Alignment.center,
                child: Text(
                  '${index + 1}',
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF2B1D12),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  phase.name,
                  style: TextStyle(
                      fontSize: 14, fontWeight: FontWeight.w700, color: p.ink),
                ),
              ),
              if (showTime) ...[
                const SizedBox(width: 10),
                Text(
                  _clock(phase.seconds),
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: p.ink2,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ],
          ),
          if (k != null) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                ExcludeSemantics(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _PadMark(label: 'Sun', kind: k, moon: false),
                      const SizedBox(width: 4),
                      if (k == _PadKind.mix)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: HwIcon(HwIcons.swap, size: 18, color: p.ink3),
                        )
                      else
                        const SizedBox(width: 6),
                      const SizedBox(width: 4),
                      _PadMark(label: 'Moon', kind: k, moon: true),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    _kKindLine[k]!,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      height: 1.35,
                      color: p.ink,
                    ),
                  ),
                ),
              ],
            ),
          ],
          if (phase.desc.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(phase.desc,
                style: TextStyle(fontSize: 12, height: 1.5, color: p.ink2)),
          ],
        ],
      ),
    );
  }
}

/// v7 `.kr-pad`: a 22px mark coloured by what that pad does, its name below.
class _PadMark extends StatelessWidget {
  final String label;
  final _PadKind kind;
  final bool moon;
  const _PadMark({required this.label, required this.kind, required this.moon});

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    const sun = _ProtoDetail._sun, mo = _ProtoDetail._moon;
    final BoxDecoration d;
    switch (kind) {
      case _PadKind.warm:
      case _PadKind.red:
        d = const BoxDecoration(
          shape: BoxShape.circle,
          gradient: RadialGradient(
              center: Alignment(-.2, -.3), colors: [Color(0xFFF2A487), sun]),
          boxShadow: [
            BoxShadow(color: Color.fromRGBO(217, 132, 102, .45), blurRadius: 10)
          ],
        );
      case _PadKind.cool:
      case _PadKind.blue:
        d = const BoxDecoration(
          shape: BoxShape.circle,
          gradient: RadialGradient(
              center: Alignment(-.2, -.3), colors: [Color(0xFFA9C8E8), mo]),
          boxShadow: [
            BoxShadow(color: Color.fromRGBO(110, 155, 200, .45), blurRadius: 10)
          ],
        );
      case _PadKind.mix:
        d = BoxDecoration(
          shape: BoxShape.circle,
          gradient: LinearGradient(
            colors: moon ? const [mo, mo, sun, sun] : const [sun, sun, mo, mo],
            stops: const [0, .5, .5, 1],
          ),
        );
      case _PadKind.pulse:
        d = const BoxDecoration(
          shape: BoxShape.circle,
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [sun, mo],
          ),
        );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(width: 22, height: 22, decoration: d),
        const SizedBox(height: 3),
        Text(
          label.toUpperCase(),
          style: TextStyle(
            fontSize: 9.5,
            fontWeight: FontWeight.w700,
            letterSpacing: .57,
            color: p.ink3,
          ),
        ),
      ],
    );
  }
}

/// LC `useProtocol(id)`: no free unit → Session tab with a note; one → set
/// it; more → pick. The Session tab restores a unit's picked protocol from
/// [selectedProtocolIdByDeviceProvider], so this is the same as choosing it
/// there. Locked protocols open the plan sheet instead.
Future<void> _useProtocol(
    BuildContext context, WidgetRef ref, Protocol pr, List<_Unit> free,
    {String verb = 'Use', String? forWho}) async {
  final messenger = ScaffoldMessenger.of(context);
  if (!pr.active) {
    await showPlanLockedSheet(context, protocolName: pr.templateName);
    return;
  }
  if (free.isEmpty) {
    context.go(RoutePaths.devices);
    messenger
        .showSnackBar(const SnackBar(content: Text('Connect a unit first')));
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
                Text('$verb ${pr.templateName} on which unit?',
                    style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        color: p.ink)),
                const SizedBox(height: 4),
                Text(
                  '${pr.templateName} · ${_mmss(pr.totalDurationSeconds)}'
                  '${forWho == null ? '' : ' · for $forWho'}. '
                  'Only the unit you pick changes.',
                  style: TextStyle(fontSize: 12.5, color: p.ink3),
                ),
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
  ref
      .read(selectedProtocolIdByDeviceProvider.notifier)
      .update((m) => {...m, unit.id: pr.id});
  context.go(RoutePaths.devices);
  messenger.showSnackBar(SnackBar(
      content: Text(
          '${unit.device.name} · ${pr.templateName}. Press Start when ready.')));
}

/// The same detail as a whole page (the Library and "Read more").
class ProtocolDetailBody extends ConsumerWidget {
  final Protocol protocol;

  /// A stack's own protocols, once loaded.
  final List<Protocol> steps;
  final Widget? extra;
  const ProtocolDetailBody({
    super.key,
    required this.protocol,
    this.steps = const [],
    this.extra,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Keeps the paired units loaded for the tap.
    ref.watch(hubPairedDevicesProvider);
    return _ProtoDetail(
      protocol: protocol,
      goal: (protocol.goalTagName ?? '').trim(),
      phases: steps.isEmpty
          ? _phases(ref, protocol)
          : [
              for (final x in steps)
                (
                  name: x.templateName,
                  seconds: x.totalDurationSeconds,
                  kind: _kindOf(x),
                  desc: x.description.trim(),
                ),
            ],
      readMore: false,
      extra: extra,
      onLibrary: () {},
      onUse: () => _useProtocol(context, ref, protocol, _freeUnitsNow(ref)),
    );
  }
}

/// "Go to Session" from a placement (v7 LC `startSessionFromFlow`): the same
/// unit choice, for that person.
Future<void> putProtocolOnUnit(
    BuildContext context, WidgetRef ref, Protocol pr,
    {String? forWho}) {
  return _useProtocol(context, ref, pr, _freeUnitsNow(ref),
      verb: 'Put', forWho: forWho);
}

/// "Run again" from a past session (v7 LC `runAgain`): the same unit choice as
/// the Hub's Use button, for callers outside the Hub.
Future<void> runProtocolOnUnit(
    BuildContext context, WidgetRef ref, Protocol pr,
    {required String forWho}) {
  return _useProtocol(context, ref, pr, _freeUnitsNow(ref),
      verb: 'Run', forWho: forWho);
}

class _InkChev extends StatelessWidget {
  const _InkChev();
  @override
  Widget build(BuildContext context) =>
      HwIcon(HwIcons.chev, size: 16, color: RefPalette.of(context).ink3);
}
