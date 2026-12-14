import 'package:flutter/material.dart';
import '../../../tour/app_tour.dart'
    show setTourAction, startPageTour, tourKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/router/route_names.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import '../../../devices/presentation/providers/players_provider.dart';
import '../../../devices/presentation/widgets/players_section.dart';
import '../../../../core/theme/hw_tokens.dart';
import '../../../../core/theme/widgets/hw_icon.dart';
import '../../../../core/theme/widgets/hw_primitives.dart';
import '../../../history/data/history_repository.dart';
import '../../../history/domain/session_history_model.dart';
import '../../../home/presentation/providers/hub_prefs_provider.dart';
import '../../../home/presentation/widgets/hub_modules.dart';
import '../../../notifications/presentation/providers/notification_provider.dart';
import '../../../history/presentation/screens/history_list_screen.dart';
import '../../domain/client_model.dart';
import '../providers/client_providers.dart';
import '../widgets/new_client_sheet.dart';

enum _UsersTab { users, history }

/// The org roster (`GET clients`), v7 Clients page: who has had a session today
/// and who has not — plus the Session History list as the second segment. A
/// client's AI reports are on their profile.
class UsersScreen extends ConsumerStatefulWidget {
  const UsersScreen({super.key});

  @override
  ConsumerState<UsersScreen> createState() => _UsersScreenState();
}

class _UsersScreenState extends ConsumerState<UsersScreen> {
  _UsersTab _tab = _UsersTab.users;
  final _search = TextEditingController();

  /// History opens on Guest's sessions (from the Guest row).
  bool _guestHistory = false;

  void _show(_UsersTab t, {bool guest = false}) {
    if (!mounted) return;
    setState(() {
      _tab = t;
      _guestHistory = guest;
    });
  }

  @override
  void initState() {
    super.initState();
    // The page guide's steps switch tabs.
    setTourAction('clients.list', () async => _show(_UsersTab.users));
    setTourAction('clients.history', () async => _show(_UsersTab.history));
  }

  @override
  void dispose() {
    setTourAction('clients.list', null);
    setTourAction('clients.history', null);
    _search.dispose();
    super.dispose();
  }

  bool get _isUniversity =>
      (ref.watch(authStateProvider).user?.organizationType ?? '')
          .toUpperCase() ==
      'UNIVERSITY';

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    final university = _isUniversity;
    final clients = ref.watch(clientListProvider);
    final count = clients.asData?.value.length ?? 0;
    final orgName = ref.watch(authStateProvider).selectedOrgName ?? '';

    return Scaffold(
      backgroundColor: p.bg,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              // `.topbar` — 20px top, 18px sides
              padding: const EdgeInsets.fromLTRB(18, 20, 18, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Clients',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          // `.h-page` — 24/800
                          style: TextStyle(
                            fontSize: 24,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.48,
                            color: p.ink,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Semantics(
                        button: true,
                        label: 'Show me around',
                        child: _IconBtn(
                          icon: Icons.help_outline_rounded,
                          color: p.ink2,
                          palette: p,
                          onTap: () => startPageTour(context, 'clients'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      // Notification bell with an unread dot — the spec puts
                      // it in this topbar (app.js:4268).
                      Stack(
                        clipBehavior: Clip.none,
                        children: [
                          _IconBtn(
                            icon: Icons.notifications_none_rounded,
                            color: p.ink2,
                            palette: p,
                            onTap: () => context.push(RoutePaths.notifications),
                          ),
                          if (ref.watch(unreadNotificationCountProvider) > 0)
                            Positioned(
                              top: 9,
                              right: 9,
                              child: Container(
                                width: 9,
                                height: 9,
                                decoration: BoxDecoration(
                                  color: p.low,
                                  shape: BoxShape.circle,
                                  border: Border.all(color: p.card, width: 2),
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(width: 10),
                      // the bare + as a labelled pill (`.v5i-addbtn`)
                      _AddPill(
                        palette: p,
                        onTap: () async {
                          university
                              ? await showAddPlayerSheet(context, ref)
                              : await showNewClientSheet(context, ref);
                          ref.invalidate(clientListProvider);
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  _OrgChip(
                    palette: p,
                    label: [
                      '$count ${count == 1 ? 'client' : 'clients'}',
                      if (orgName.isNotEmpty) orgName,
                    ].join(' · '),
                  ),
                  const SizedBox(height: 8),
                  _Segments(
                    key: tourKey('clients.top'),
                    palette: p,
                    tab: _tab,
                    onChanged: _show,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            Expanded(child: _body(p, university, clients)),
          ],
        ),
      ),
    );
  }

  Widget _body(
    RefPalette p,
    bool university,
    AsyncValue<List<Client>> clients,
  ) {
    switch (_tab) {
      case _UsersTab.history:
        // The History screen renders without its own title/Scaffold here — the
        // page header above already names the screen.
        return HistoryListScreen(
          key: ValueKey(_guestHistory),
          embedded: true,
          guest: _guestHistory,
        );
      case _UsersTab.users:
        return clients.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, _) => _Empty(
            palette: p,
            title: 'Couldn\'t load clients',
            subtitle: 'Pull down to retry. ($e)',
            onRetry: () => ref.invalidate(clientListProvider),
          ),
          data: (all) => _roster(p, university, all),
        );
    }
  }

  Widget _roster(RefPalette p, bool university, List<Client> all) {
    if (all.isEmpty) {
      return _Empty(
        palette: p,
        title: 'No clients yet',
        subtitle: university
            ? 'Tap + to add your first player.'
            : 'Tap + to add your first client.',
        onRetry: () => ref.invalidate(clientListProvider),
      );
    }

    // Everything here comes from the one history feed the Hub already loads.
    final sessions = ref.watch(allSessionsProvider).asData?.value;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final weekFrom = DateTime(now.year, now.month, now.day - 6);
    final ids = {for (final c in all) c.id};
    final last = <String, SessionHistoryItem>{};
    final hadToday = <String>{};
    var week = 0;
    var guests = 0;
    for (final s in sessions ?? const <SessionHistoryItem>[]) {
      if (s.isGuest) {
        guests++;
        continue;
      }
      final id = s.clientId;
      final at = s.createdAt;
      if (id == null || at == null || !ids.contains(id)) continue;
      if (!at.isBefore(today)) hadToday.add(id);
      if (!at.isBefore(weekFrom)) week++;
      final was = last[id]?.createdAt;
      if (was == null || at.isAfter(was)) last[id] = s;
    }
    final total = all.length;
    final sports = university || all.any((c) => (c.sport ?? '').isNotEmpty);

    final gameDay = ref.watch(gameDayActiveProvider);

    // Search — `filteredClientsProvider` exists but is wired only into the
    // legacy clients list, so filter locally against the same fields.
    final query = _search.text.trim().toLowerCase();
    if (query.isNotEmpty) {
      all = all
          .where((c) =>
              c.clientName.toLowerCase().contains(query) ||
              (c.nickname?.toLowerCase().contains(query) ?? false) ||
              (c.sport?.toLowerCase().contains(query) ?? false))
          .toList();
    }

    // Position ObjectId → display name, from the org's sport mappings.
    final positionNames = <String, String>{};
    for (final sport
        in ref.watch(orgSportsProvider).asData?.value ?? const []) {
      for (final pos in sport.positions) {
        if (pos.id.isNotEmpty) positionNames[pos.id] = pos.name;
      }
    }

    // v7: sports rosters split by today; a clinic's list stays plain.
    final toDo = [
      for (final c in all)
        if (!hadToday.contains(c.id)) c
    ];
    final done = [
      for (final c in all)
        if (hadToday.contains(c.id)) c
    ];
    final groups = sports && toDo.isNotEmpty && done.isNotEmpty
        ? [('Not yet today', toDo), ('Had a session today', done)]
        : [('', all)];
    String? tile(int n) => sessions == null ? null : '$n';

    Widget row(Client c) => _UserRow(
          key: ValueKey(c.id),
          // the guide points at the first person in the list
          tour: c == groups.first.$2.first,
          palette: p,
          client: c,
          initials: _initials(c.displayName),
          subline: _subline(c, university, positionNames),
          last: sessions == null ? '' : _lastLine(last[c.id]),
          hadToday: hadToday.contains(c.id),
          showPrepped: gameDay && hadToday.isNotEmpty,
          onTap: () async {
            await context.pushNamed(
              RouteNames.clientDetail,
              extra: {'clientId': c.id, 'title': c.displayName},
            );
            ref.invalidate(clientListProvider);
          },
          onPlay: () {
            ref.read(sessionClientModeProvider.notifier).state =
                ClientMode.client;
            ref.read(selectedClientProvider.notifier).state = c;
            final messenger = ScaffoldMessenger.of(context);
            context.go(RoutePaths.devices);
            messenger
              ..clearSnackBars()
              ..showSnackBar(SnackBar(
                  content: Text('${c.displayName} selected for this session')));
          },
        );

    return RefreshIndicator(
      color: p.copperInk,
      onRefresh: () async {
        ref.invalidate(clientListProvider);
        ref.invalidate(allSessionsProvider);
        await ref.read(clientListProvider.future);
      },
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(18, 0, 18, 24),
        children: [
          KeyedSubtree(
            key: tourKey('clients.stats'),
            child: IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _StatTile(tile(hadToday.length), 'Had a session today',
                      copper: true),
                  const SizedBox(width: 8),
                  _StatTile(tile(total - hadToday.length), 'Not yet today'),
                  const SizedBox(width: 8),
                  _StatTile(tile(week), 'Sessions this week'),
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),
          _SearchField(
            palette: p,
            controller: _search,
            hint: 'Search clients',
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 14),
          // On game day the board belongs here too, not just on the Hub —
          // this is the screen a coach works from while prepping the squad.
          if (gameDay) ...[
            const HubGameReadyCard(),
            const SizedBox(height: 6),
          ],
          if (all.isEmpty && !_guestMatches(query))
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 40),
              child: Text(
                'Nobody matches "${_search.text.trim()}".',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: HwType.sm, color: p.ink2),
              ),
            ),
          if (all.isNotEmpty)
            _RosterCard(
              palette: p,
              children: [
                for (final (label, people) in groups) ...[
                  if (label.isNotEmpty)
                    _GroupHeader(
                        palette: p, label: label, count: people.length),
                  for (final (i, c) in people.indexed) ...[
                    if (i > 0)
                      Divider(height: 1, thickness: 1, color: p.line2),
                    row(c),
                  ],
                ],
              ],
            ),
          if (_guestMatches(query)) ...[
            const SizedBox(height: 14),
            _RosterCard(
              palette: p,
              children: [
                _GuestRow(
                  palette: p,
                  sessions: sessions == null ? null : guests,
                  onTap: () => _show(_UsersTab.history, guest: true),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  static bool _guestMatches(String query) =>
      query.isEmpty || 'guest'.contains(query);

  /// "Last · Protocol · Today 2:35 pm".
  static String _lastLine(SessionHistoryItem? s) {
    final at = s?.createdAt;
    if (s == null || at == null) return 'No sessions yet';
    final name = (s.protocols.firstOrNull?.protocol ?? '').trim();
    return [
      'Last',
      if (name.isNotEmpty) name,
      '${dayLabel(at)} ${clockLabel(at)}',
    ].join(' · ');
  }

  /// v6 row (`${pl.pos} · ${sportLabel(pl)}`): position name(s) then sport,
  /// resolved from the org's sport mappings, for anyone who has them — not
  /// only University orgs. Falls back to age · gender.
  String _subline(
      Client c, bool university, Map<String, String> positionNames) {
    final names = [
      for (final id in c.positions ?? const <String>[])
        if ((positionNames[id] ?? '').trim().isNotEmpty) positionNames[id]!,
    ];
    final sport = (c.sport ?? '').trim();
    if (names.isNotEmpty || sport.isNotEmpty) {
      return [...names, if (sport.isNotEmpty) sport].join(' · ');
    }
    if (university) return 'Player';
    final bits = <String>[
      if (c.age != null) '${c.age} yrs',
      if ((c.gender ?? '').trim().isNotEmpty) c.gender!,
    ];
    return bits.isEmpty ? 'Client' : bits.join(' · ');
  }

  static String _initials(String name) {
    final parts = name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty);
    if (parts.isEmpty) return '?';
    return parts.take(2).map((p) => p[0].toUpperCase()).join();
  }
}

/// `--shadow` on this screen's white controls.
const _softShadow = [
  BoxShadow(color: Color(0x0A1F2B33), blurRadius: 2, offset: Offset(0, 1)),
  BoxShadow(color: Color(0x0F1F2B33), blurRadius: 14, offset: Offset(0, 4)),
];

/// `.iconbtn` — 44px white square, faint border, soft shadow.
class _IconBtn extends StatelessWidget {
  final IconData icon;
  final Color color;
  final RefPalette palette;
  final VoidCallback onTap;

  const _IconBtn({
    required this.icon,
    required this.color,
    required this.palette,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final p = palette;
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        boxShadow: _softShadow,
      ),
      child: Material(
        color: p.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: p.line),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: SizedBox(
            width: 44,
            height: 44,
            child: Icon(icon, size: 20, color: color),
          ),
        ),
      ),
    );
  }
}

/// `.v5i-addbtn` — "＋ Add client", a white pill beside the bell.
class _AddPill extends StatelessWidget {
  final RefPalette palette;
  final VoidCallback onTap;

  const _AddPill({required this.palette, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = palette;
    return Container(
      decoration: const BoxDecoration(
        borderRadius: BorderRadius.all(Radius.circular(999)),
        boxShadow: _softShadow,
      ),
      child: Material(
        color: p.card,
        shape: StadiumBorder(side: BorderSide(color: p.line)),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: onTap,
          child: Container(
            height: 44,
            padding: const EdgeInsets.fromLTRB(10, 0, 14, 0),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.add_rounded, size: 18, color: p.copperInk),
                const SizedBox(width: 6),
                Text(
                  'Add client',
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: p.copperInk,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// `.org-chip` — white pill, copper dot, "N clients · Org".
class _OrgChip extends StatelessWidget {
  final RefPalette palette;
  final String label;

  const _OrgChip({required this.palette, required this.label});

  @override
  Widget build(BuildContext context) {
    final p = palette;
    return Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: p.card,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: p.line),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(shape: BoxShape.circle, color: p.copper),
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: p.ink2,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// `.seg` — a pill track; the selected segment in the copper gradient.
class _Segments extends StatelessWidget {
  final RefPalette palette;
  final _UsersTab tab;
  final ValueChanged<_UsersTab> onChanged;

  const _Segments({
    super.key,
    required this.palette,
    required this.tab,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final p = palette;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: dark ? p.bg2 : const Color(0xFFF7F3F0),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: p.line),
      ),
      child: Row(
        children: [
          _seg('Clients', _UsersTab.users, p),
          const SizedBox(width: 3),
          _seg('History', _UsersTab.history, p),
        ],
      ),
    );
  }

  Widget _seg(String label, _UsersTab value, RefPalette p) {
    final selected = tab == value;
    return Expanded(
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: () => onChanged(value),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          height: 44,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            gradient: selected ? p.sunGrad : null,
            borderRadius: BorderRadius.circular(999),
            boxShadow: selected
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
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.24,
              color: selected ? const Color(0xFF2B1D12) : p.ink3,
            ),
          ),
        ),
      ),
    );
  }
}

/// "NOT YET TODAY ··· 6" inside the roster card.
class _GroupHeader extends StatelessWidget {
  final RefPalette palette;
  final String label;
  final int count;

  const _GroupHeader({
    required this.palette,
    required this.label,
    required this.count,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 10, bottom: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: HwEyebrow(label)),
          Text('$count', style: TextStyle(fontSize: 12, color: palette.ink3)),
        ],
      ),
    );
  }
}

/// One of the three numbers over the roster. A dash until history loads.
class _StatTile extends StatelessWidget {
  final String? value;
  final String label;
  final bool copper;
  const _StatTile(this.value, this.label, {this.copper = false});

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: p.card,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: p.cardline),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              value ?? '–',
              style: TextStyle(
                fontSize: 22,
                height: 1.1,
                fontWeight: FontWeight.w800,
                color: copper ? p.copperInk : p.ink,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 11,
                height: 1.25,
                fontWeight: FontWeight.w600,
                color: p.ink3,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The card the roster rows sit in.
class _RosterCard extends StatelessWidget {
  final RefPalette palette;
  final List<Widget> children;
  const _RosterCard({required this.palette, required this.children});

  @override
  Widget build(BuildContext context) {
    final p = palette;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
      decoration: BoxDecoration(
        color: p.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
            color: dark ? p.line : const Color.fromRGBO(26, 26, 26, .06)),
        boxShadow: _softShadow,
      ),
      // the rows' ink draws on the card, not under its colour
      child: Material(
        type: MaterialType.transparency,
        child: Column(children: children),
      ),
    );
  }
}

/// Round initials; copper once they have had a session today.
class _Avatar extends StatelessWidget {
  final RefPalette palette;
  final String initials;
  final bool copper;
  const _Avatar(this.palette, this.initials, {this.copper = false});

  @override
  Widget build(BuildContext context) {
    final p = palette;
    return Container(
      width: 46,
      height: 46,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: copper ? null : p.card2,
        gradient: copper ? p.sunGrad : null,
        border: copper ? null : Border.all(color: p.line, width: 1.5),
      ),
      child: Text(
        initials,
        style: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w700,
          color: copper ? const Color(0xFF2B1D12) : p.ink2,
        ),
      ),
    );
  }
}

/// Sessions run with no client picked, kept under Guest (v7 LO).
class _GuestRow extends StatelessWidget {
  final RefPalette palette;
  final int? sessions;
  final VoidCallback onTap;
  const _GuestRow({
    required this.palette,
    required this.sessions,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final p = palette;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 14),
        child: Row(
          children: [
            _Avatar(p, 'GU'),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Guest',
                      style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: p.ink)),
                  const SizedBox(height: 2),
                  Text('Sessions run with no client picked',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 13, color: p.ink2)),
                  if (sessions != null) ...[
                    const SizedBox(height: 2),
                    Text('$sessions session${sessions == 1 ? '' : 's'}',
                        style: TextStyle(fontSize: 12.5, color: p.ink3)),
                  ],
                ],
              ),
            ),
            Icon(Icons.chevron_right_rounded, size: 20, color: p.ink3),
          ],
        ),
      ),
    );
  }
}

/// `.pro-search` — a white box with a faint border.
class _SearchField extends StatelessWidget {
  final RefPalette palette;
  final TextEditingController controller;
  final String hint;
  final ValueChanged<String> onChanged;

  const _SearchField({
    required this.palette,
    required this.controller,
    required this.hint,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final p = palette;
    return Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: p.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: p.line),
      ),
      child: Row(
        children: [
          Icon(Icons.search_rounded, size: 19, color: p.ink),
          const SizedBox(width: 10),
          Expanded(
            child: TextField(
              controller: controller,
              onChanged: onChanged,
              textInputAction: TextInputAction.search,
              style: TextStyle(fontSize: 15, color: p.ink),
              decoration: InputDecoration(
                isDense: true,
                // The container draws the box; the theme's enabled/focused
                // borders and fill would draw a second one inside it.
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                filled: false,
                hintText: hint,
                hintStyle: TextStyle(fontSize: 15, color: p.ink3),
                contentPadding: const EdgeInsets.symmetric(vertical: 10),
              ),
            ),
          ),
          if (controller.text.isNotEmpty)
            GestureDetector(
              onTap: () {
                controller.clear();
                onChanged('');
              },
              child: Icon(Icons.close_rounded, size: 18, color: p.ink3),
            ),
        ],
      ),
    );
  }
}

class _UserRow extends StatelessWidget {
  final RefPalette palette;
  final Client client;
  final String initials;
  final String subline;
  final String last;
  final bool hadToday;
  final bool showPrepped;
  final bool tour;
  final VoidCallback onTap;
  final VoidCallback onPlay;

  const _UserRow({
    super.key,
    required this.palette,
    required this.client,
    required this.initials,
    required this.subline,
    required this.last,
    required this.hadToday,
    required this.showPrepped,
    required this.tour,
    required this.onTap,
    required this.onPlay,
  });

  @override
  Widget build(BuildContext context) {
    final p = palette;
    return InkWell(
      key: tour ? tourKey('clients.row') : null,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 14),
        child: Row(
          children: [
            _Avatar(p, initials, copper: hadToday),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    // Top-aligned so a name that wraps to 2+ lines doesn't
                    // vertically center the jersey badge against the middle
                    // of the whole wrapped block.
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Flexible(
                        child: Text(
                          // "Name - Nickname", same as the Select Client
                          // sheet (Client.displayName). Wraps to a 2nd line
                          // for a long name instead of being cut to one.
                          client.displayName,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            color: p.ink,
                          ),
                        ),
                      ),
                      if (client.jerseyNumber != null &&
                          client.jerseyNumber! > 0) ...[
                        const SizedBox(width: 6),
                        Text(
                          '#${client.jerseyNumber}',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: p.ink3,
                          ),
                        ),
                      ],
                      // Has a unit on lease (or one registered, not yet on it).
                      if (client.isLeaseActive || client.isLeasePending) ...[
                        const SizedBox(width: 6),
                        _LeaseBadge(palette: p, active: client.isLeaseActive),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subline,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, color: p.ink2),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    last,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12.5, color: p.ink3),
                  ),
                  if (showPrepped) ...[
                    const SizedBox(height: 6),
                    HwPill(hadToday ? 'Prepped ✓' : 'To prep',
                        tone: hadToday ? HwPillTone.good : HwPillTone.mid),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 6),
            Semantics(
              button: true,
              label: 'Start a session for ${client.displayName}',
              excludeSemantics: true,
              onTap: onPlay,
              child: InkResponse(
                key: tour ? tourKey('clients.play') : null,
                radius: 26,
                onTap: onPlay,
                // 38 px ring in a 46 px touch area
                child: SizedBox(
                  width: 46,
                  height: 46,
                  child: Center(
                    child: Container(
                      width: 38,
                      height: 38,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                            color: const Color.fromRGBO(198, 158, 131, .55),
                            width: 1.5),
                      ),
                      child: HwIcon(HwIcons.play, size: 16, color: p.copperInk),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  final RefPalette palette;
  final String title;
  final String subtitle;
  final VoidCallback onRetry;

  const _Empty({
    required this.palette,
    required this.title,
    required this.subtitle,
    required this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    final p = palette;
    return RefreshIndicator(
      color: p.copperInk,
      onRefresh: () async => onRetry(),
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 60, 16, 24),
        children: [
          Icon(Icons.people_outline_rounded, size: 42, color: p.ink3),
          const SizedBox(height: 12),
          Text(
            title,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: p.ink,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            subtitle,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: p.ink3),
          ),
        ],
      ),
    );
  }
}

/// A key next to the name: green "Lease active" when the person has a unit on
/// lease, amber "Lease pending" when one is registered but not yet on the unit.
class _LeaseBadge extends StatelessWidget {
  final RefPalette palette;
  final bool active;
  const _LeaseBadge({required this.palette, required this.active});

  @override
  Widget build(BuildContext context) {
    final p = palette;
    final fg = active ? p.good : p.mid;
    return Semantics(
      label: active ? 'Lease active' : 'Lease pending',
      child: Container(
        margin: const EdgeInsets.only(top: 1),
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: BoxDecoration(
          color: active ? p.goodSoft : p.midSoft,
          borderRadius: BorderRadius.circular(HwRadius.pill),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.key_rounded, size: 12, color: fg),
            const SizedBox(width: 3),
            Text(
              active ? 'Lease active' : 'Lease pending',
              style: TextStyle(
                  fontSize: 11, fontWeight: FontWeight.w700, color: fg),
            ),
          ],
        ),
      ),
    );
  }
}
