part of 'hub_modules.dart';

// ===========================================================================
// v7 "Select protocol" sheet (E0 `v7Quick.sheet` + G4 rail + KS search + KU
// recent and tabs + LL "For this option").
//
// Header with close · search · Recently used · BROWSE BY GOAL tabs · the
// note · one goal panel of protocol cards. Searching hides the browse parts
// and shows every goal with a hit. Used by Quick Start (the default
// protocol) and Pad Placements (one option's protocol, with the "For this
// option" box on top).
// ===========================================================================

/// The LL "For this option" box: the coach's protocols for one option.
class ProtoSheetOwn {
  final String title;
  final String sub;

  /// (id, label under the name: "Recommended" / "Alternative")
  final List<(String, String)> items;
  const ProtoSheetOwn(
      {required this.title, required this.sub, required this.items});
}

/// Opens the sheet; resolves to the picked protocol (null when closed).
Future<Protocol?> showV7ProtocolSheet(
  BuildContext context, {
  String? currentId,
  ProtoSheetOwn? own,
}) {
  return _hubSheet<Protocol>(
    context: context,
    builder: (sheet) => _V7ProtoSheet(currentId: currentId, own: own),
  );
}

String _fold(String s) => s
    .toLowerCase()
    .replaceAll(RegExp('[àáâãäå]'), 'a')
    .replaceAll(RegExp('[èéêë]'), 'e')
    .replaceAll(RegExp('[ìíîï]'), 'i')
    .replaceAll(RegExp('[òóôõö]'), 'o')
    .replaceAll(RegExp('[ùúûü]'), 'u');

/// Tab label: the first word of the goal ("Performance & Readiness" →
/// "Performance"); the athlete category reads "Sport-specific".
String _goalTab(String goal) {
  if (RegExp('athlet|sport', caseSensitive: false).hasMatch(goal)) {
    return 'Sport-specific';
  }
  return goal.split(' & ').first.trim();
}

class _V7ProtoSheet extends ConsumerStatefulWidget {
  final String? currentId;
  final ProtoSheetOwn? own;
  const _V7ProtoSheet({this.currentId, this.own});

  @override
  ConsumerState<_V7ProtoSheet> createState() => _V7ProtoSheetState();
}

class _V7ProtoSheetState extends ConsumerState<_V7ProtoSheet> {
  final _search = TextEditingController();

  /// `.ks-search:focus-within`: copper hairline while typing.
  final _searchFocus = FocusNode();

  /// "Browse all N" scrolls here.
  final _browseKey = GlobalKey();
  String _q = '';
  String? _tab;

  @override
  void initState() {
    super.initState();
    _searchFocus.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  void _pick(Protocol pr) => Navigator.pop(context, pr);

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final listAsync = ref.watch(hubProtocolListProvider);
    final tags = ref.watch(goalTagListProvider).valueOrNull ?? const [];
    final goals = ref.watch(hubProtocolGoalsProvider).valueOrNull ?? const {};
    final usable = [
      for (final x in listAsync.valueOrNull ?? const <Protocol>[])
        if (x.active) x,
    ];
    final byId = {for (final x in usable) x.id: x};
    final groups = _goalGroups(usable, tags, goals)
      // Athlete / sport category last (v7 "Sport-specific").
      ..sort((a, b) {
        int w(_ProtoGroup g) => _goalTab(g.title) == 'Sport-specific' ? 1 : 0;
        return w(a).compareTo(w(b));
      });

    final words =
        _fold(_q).split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    final searching = words.isNotEmpty;
    bool hit(Protocol x) {
      final hay = _fold('${x.templateName} ${(goals[x.id] ?? [
            x.goalTagName ?? ''
          ]).join(' ')} ${x.description}');
      return words.every(hay.contains);
    }

    final current = widget.currentId;
    final tab = _tab ??
        groups
            .where((g) => g.items.any((x) => x.id == current))
            .firstOrNull
            ?.key ??
        groups.firstOrNull?.key;

    final recent = [
      for (final id in ref.watch(recentProtocolIdsProvider))
        if (byId[id] != null) byId[id]!,
    ].take(5).toList();

    const copper = Color(0xFFC69E83);
    final countOn = dark ? copper : const Color(0xFF845B40);

    final List<Widget> content;
    if (listAsync.isLoading && usable.isEmpty) {
      content = [
        const Padding(
          padding: EdgeInsets.all(32),
          child: Center(child: CircularProgressIndicator()),
        ),
      ];
    } else if (listAsync.hasError && usable.isEmpty) {
      content = [
        Padding(
          padding: const EdgeInsets.all(20),
          child: Text(
            "Couldn't load protocols. Check your connection and try again.",
            style: TextStyle(fontSize: 13, color: p.ink2),
          ),
        ),
      ];
    } else if (usable.isEmpty) {
      content = [
        Padding(
          padding: const EdgeInsets.all(20),
          child: Text('No protocols available for this organization yet.',
              style: TextStyle(fontSize: 13, color: p.ink2)),
        ),
      ];
    } else if (searching) {
      final hits = [
        for (final g in groups)
          if (g.items.any(hit))
            _ProtoGroup(g.key, g.title, g.sub, g.items.where(hit).toList()),
      ];
      final n = hits.fold<int>(0, (a, g) => a + g.items.length);
      content = [
        Padding(
          padding: const EdgeInsets.fromLTRB(2, 0, 2, 10),
          child: Text(
            n == 0
                ? 'No protocol matches “${_q.trim()}”. Try a goal, a body area '
                    'or a word from the description.'
                : '${_plural(n, 'protocol')} match',
            style: TextStyle(fontSize: 12, color: p.ink3),
          ),
        ),
        for (final g in hits) ..._panel(p, g, words),
      ];
    } else {
      final g = groups.where((x) => x.key == tab).firstOrNull;
      content = [
        if (widget.own != null) ...[
          _ownBox(p, widget.own!, byId),
          const SizedBox(height: 16),
        ],
        if (recent.isNotEmpty) ...[
          _recentBox(p, recent, copper),
          const SizedBox(height: 16),
        ],
        Text(
          'BROWSE BY GOAL',
          key: _browseKey,
          style: const TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w800,
            letterSpacing: 1.3,
            color: copper,
          ),
        ),
        const SizedBox(height: 2),
        // Underline tabs (KU `#sheet .v71x-gb`).
        Container(
          decoration:
              BoxDecoration(border: Border(bottom: BorderSide(color: p.line))),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final x in groups) ...[
                  if (x != groups.first) const SizedBox(width: 18),
                  Semantics(
                    button: true,
                    selected: x.key == tab,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        HapticFeedback.selectionClick();
                        setState(() => _tab = x.key);
                      },
                      child: Container(
                        constraints: const BoxConstraints(minHeight: 40),
                        alignment: Alignment.center,
                        padding: const EdgeInsets.symmetric(horizontal: 1),
                        decoration: BoxDecoration(
                          border: Border(
                            bottom: BorderSide(
                              color: x.key == tab ? copper : Colors.transparent,
                              width: 2,
                            ),
                          ),
                        ),
                        child: Text.rich(
                          TextSpan(children: [
                            TextSpan(
                              text: _goalTab(x.title),
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: x.key == tab
                                    ? FontWeight.w700
                                    : FontWeight.w600,
                                color: x.key == tab ? copper : p.ink2,
                              ),
                            ),
                            const WidgetSpan(child: SizedBox(width: 6)),
                            TextSpan(
                              text: '${x.items.length}',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: x.key == tab ? countOn : p.ink3,
                              ),
                            ),
                          ]),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 3),
        Text(
          'Grouped by goal, the same way the Session screen groups them.',
          style: TextStyle(fontSize: 12, color: p.ink3),
        ),
        const SizedBox(height: 12),
        if (g != null) ..._panel(p, g, const []),
      ];
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // v7 `#sheet h3` sits 45px under the sheet's top edge.
        const SizedBox(height: 11),
        Row(
          children: [
            Expanded(
              child: Text(
                'Select protocol',
                style: TextStyle(
                    fontSize: 20, fontWeight: FontWeight.w700, color: p.ink),
              ),
            ),
            Semantics(
              button: true,
              label: 'Close',
              excludeSemantics: true,
              child: HwPress(
                onTap: () => Navigator.pop(context),
                child: SizedBox(
                  width: 44,
                  height: 44,
                  child: Center(
                    child: HwIcon(HwIcons.x, size: 19, color: p.ink2),
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        // KS search box.
        Container(
          height: 42,
          padding: const EdgeInsets.fromLTRB(12, 0, 6, 0),
          decoration: BoxDecoration(
            color: p.card2,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: _searchFocus.hasFocus
                  ? const Color.fromRGBO(198, 158, 131, .6)
                  : p.line,
            ),
          ),
          child: Row(
            children: [
              HwIcon(HwIcons.search, size: 16, color: p.ink3),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  controller: _search,
                  focusNode: _searchFocus,
                  onChanged: (v) => setState(() => _q = v),
                  style: TextStyle(fontSize: 14, color: p.ink),
                  textInputAction: TextInputAction.search,
                  textAlignVertical: TextAlignVertical.center,
                  decoration: InputDecoration(
                    isCollapsed: true,
                    // The app theme's padding would win over isCollapsed.
                    contentPadding: EdgeInsets.zero,
                    filled: false,
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    hintText: 'Search protocols, goals, descriptions',
                    hintStyle: TextStyle(fontSize: 14, color: p.ink3),
                  ),
                ),
              ),
              if (_q.isNotEmpty)
                Semantics(
                  button: true,
                  label: 'Clear search',
                  excludeSemantics: true,
                  child: HwPress(
                    onTap: () {
                      _search.clear();
                      setState(() => _q = '');
                    },
                    child: SizedBox(
                      width: 30,
                      height: 30,
                      child: Center(
                          child: HwIcon(HwIcons.x, size: 14, color: p.ink3)),
                    ),
                  ),
                ),
            ],
          ),
        ),
        // `.ks-count{margin:-4px 2px 10px}` sits 6px under the field.
        SizedBox(height: searching ? 6 : 10),
        Flexible(
          child: ListView(
            shrinkWrap: true,
            padding: EdgeInsets.zero,
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            children: content,
          ),
        ),
      ],
    );
  }

  List<Widget> _panel(RefPalette p, _ProtoGroup g, List<String> words) => [
        Padding(
          padding: const EdgeInsets.fromLTRB(2, 2, 2, 8),
          child: Text(
            g.title.toUpperCase(),
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.5,
              color: p.copperInk,
            ),
          ),
        ),
        for (final x in g.items)
          _ProtoPickCard(
            protocol: x,
            selected: x.id == widget.currentId,
            words: words,
            onTap: () => _pick(x),
          ),
        const SizedBox(height: 6),
      ];

  Widget _recentBox(RefPalette p, List<Protocol> recent, Color copper) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: p.card2,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: p.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              HwIcon(HwIcons.clock, size: 15, color: copper),
              const SizedBox(width: 6),
              Expanded(
                child: Text('Recently used',
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        color: p.ink)),
              ),
              Text('Tap to use again',
                  style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: p.ink3)),
            ],
          ),
          const SizedBox(height: 10),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final x in recent) ...[
                  if (x != recent.first) const SizedBox(width: 8),
                  HwPress(
                    onTap: () => _pick(x),
                    // v7 KU `.ku-rchip`: 132×75, name up top, and at the
                    // foot either "✓ Selected" or the protocol's time.
                    child: Container(
                      width: 132,
                      height: 75,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 10),
                      decoration: BoxDecoration(
                        color: p.card,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: x.id == widget.currentId ? copper : p.line,
                          width: x.id == widget.currentId ? 1.5 : 1,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            x.templateName,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                height: 1.25,
                                color: p.ink),
                          ),
                          if (x.id == widget.currentId)
                            Row(
                              children: [
                                HwIcon(HwIcons.check, size: 12, color: copper),
                                const SizedBox(width: 4),
                                Text('Selected',
                                    style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w700,
                                        color: copper)),
                              ],
                            )
                          else
                            Text(
                              _mmss(x.totalDurationSeconds),
                              style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: p.ink3,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures()
                                  ]),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// LL box: the option's own protocols first.
  /// LL `.kp-forbox`: the option's own protocols as a row of chips, over
  /// the whole list ("Browse all N" scrolls down to it).
  Widget _ownBox(RefPalette p, ProtoSheetOwn own, Map<String, Protocol> byId) {
    final items = [
      for (final (id, label) in own.items)
        if (byId[id] != null) (byId[id]!, label),
    ];
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color.fromRGBO(198, 158, 131, .07),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color.fromRGBO(198, 158, 131, .45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              HwIcon(HwIcons.proto, size: 15, color: p.copperInk),
              const SizedBox(width: 6),
              Expanded(
                child: Text(own.title,
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        color: p.ink)),
              ),
              const SizedBox(width: 8),
              // `.kp-all`: v7 cancels its tap padding with a negative
              // margin, so the row is just the text's height.
              HwPress(
                onTap: () {
                  final c = _browseKey.currentContext;
                  if (c == null) return;
                  final still =
                      MediaQuery.maybeDisableAnimationsOf(context) ?? false;
                  Scrollable.ensureVisible(c,
                      duration: still
                          ? Duration.zero
                          : const Duration(milliseconds: 320),
                      curve: HwMotion.ease);
                },
                child: Text(
                  'Browse all ${byId.length}',
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: p.copperInk),
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 10),
            child: Text(own.sub,
                style: TextStyle(fontSize: 12, height: 1.35, color: p.ink2)),
          ),
          if (items.isEmpty)
            Text(
              'No protocol is suggested for this option yet. Pick any from '
              'the list.',
              style: TextStyle(fontSize: 12, height: 1.4, color: p.ink3),
            )
          else
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.only(bottom: 2),
              child: IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final (k, (x, label)) in items.indexed) ...[
                      if (k > 0) const SizedBox(width: 8),
                      _ownChip(p, x, label, first: k == 0),
                    ],
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// `.kp-fchip`: eyebrow, name (two lines), time or "✓ Selected".
  Widget _ownChip(RefPalette p, Protocol x, String label,
      {required bool first}) {
    final on = x.id == widget.currentId;
    final name = x.templateName.replaceFirst(RegExp(r'^BM\d[ab]?\.\s*'), '');
    return Semantics(
      button: true,
      selected: on,
      child: HwPress(
        scale: .98,
        onTap: () => _pick(x),
        child: Container(
          width: 148,
          constraints: const BoxConstraints(minHeight: 84),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: p.card,
            borderRadius: BorderRadius.circular(12),
            border: on
                ? Border.all(color: const Color(0xFFC69E83), width: 1.5)
                : Border.all(color: p.line),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label.toUpperCase(),
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w800,
                  letterSpacing: .8,
                  color: first ? p.copperInk : p.ink3,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    height: 1.25,
                    color: p.ink),
              ),
              const Spacer(),
              const SizedBox(height: 4),
              if (on)
                Row(
                  children: [
                    HwIcon(HwIcons.check, size: 12, color: p.copperInk),
                    const SizedBox(width: 4),
                    Text('Selected',
                        style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: p.copperInk)),
                  ],
                )
              else
                Text(
                  _mmss(x.totalDurationSeconds),
                  style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: p.ink3),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// `.pro-pcard`: drop mark · name · use line · time; picked = copper border,
/// warm fill and a "Selected" pill.
class _ProtoPickCard extends StatelessWidget {
  final Protocol protocol;
  final bool selected;
  final List<String> words;
  final VoidCallback onTap;

  const _ProtoPickCard({
    required this.protocol,
    required this.selected,
    required this.words,
    required this.onTap,
  });

  /// KS `.ks-hit`: an excerpt of the description around the first matched
  /// word, when the name itself doesn't carry every word.
  InlineSpan? _excerpt(RefPalette p) {
    if (words.isEmpty) return null;
    final name = _fold(protocol.templateName);
    if (words.every(name.contains)) return null;
    final desc = protocol.description.trim();
    final folded = _fold(desc);
    final at = words
        .map(folded.indexOf)
        .where((i) => i >= 0)
        .fold<int?>(null, (a, i) => a == null || i < a ? i : a);
    if (at == null) return null;
    final start = math.max(0, at - 30);
    final end = math.min(desc.length, at + 70);
    final text =
        '${start > 0 ? '…' : ''}${desc.substring(start, end)}${end < desc.length ? '…' : ''}';
    final f = _fold(text);
    final marks = List<bool>.filled(text.length, false);
    for (final w in words) {
      var i = f.indexOf(w);
      while (i >= 0) {
        for (var k = i; k < i + w.length && k < marks.length; k++) {
          marks[k] = true;
        }
        i = f.indexOf(w, i + w.length);
      }
    }
    final spans = <TextSpan>[];
    var i = 0;
    while (i < text.length) {
      final on = marks[i];
      var j = i;
      while (j < text.length && marks[j] == on) {
        j++;
      }
      spans.add(TextSpan(
        text: text.substring(i, j),
        style: on
            ? const TextStyle(
                color: Color(0xFFC69E83), fontWeight: FontWeight.w700)
            : null,
      ));
      i = j;
    }
    return TextSpan(
        style: TextStyle(fontSize: 11.5, height: 1.4, color: p.ink3),
        children: spans);
  }

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final use =
        protocol.description.trim().split(RegExp(r'(?<=[.!?])\s')).first;
    final excerpt = _excerpt(p);
    return Semantics(
      button: true,
      selected: selected,
      child: HwPress(
        scale: .99,
        onTap: onTap,
        child: Container(
          margin: const EdgeInsets.only(bottom: 10),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
          decoration: BoxDecoration(
            color: selected
                ? (dark ? const Color(0xFF2A2521) : const Color(0xFFFBF6F2))
                : p.card,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected ? const Color(0xFFC69E83) : p.line,
              width: 1.5,
            ),
          ),
          // v7 `.pro-pcard`: the icon centred on the card, the Selected
          // pill level with the name.
          child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(child: HwIcon(HwIcons.proto, size: 16, color: p.ink2)),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        protocol.templateName,
                        style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: p.ink),
                      ),
                      if (use.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          use,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12.5, color: p.ink2),
                        ),
                      ],
                      const SizedBox(height: 2),
                      Text(
                        _clock(protocol.totalDurationSeconds),
                        style: TextStyle(
                          fontSize: 12.5,
                          color: p.ink2,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      if (excerpt != null) ...[
                        const SizedBox(height: 4),
                        Text.rich(excerpt,
                            maxLines: 2, overflow: TextOverflow.ellipsis),
                      ],
                    ],
                  ),
                ),
                if (selected) ...[
                  const SizedBox(width: 8),
                  Align(
                    alignment: Alignment.topCenter,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: p.tanSoft,
                        borderRadius: BorderRadius.circular(HwRadius.pill),
                      ),
                      child: Text(
                        'Selected',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: dark
                              ? const Color(0xFFC69E83)
                              : const Color(0xFF8A5F42),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
