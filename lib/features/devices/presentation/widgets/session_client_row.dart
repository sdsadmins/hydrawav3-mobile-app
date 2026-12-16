import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../auth/presentation/providers/auth_provider.dart';
import '../../../clients/domain/client_model.dart';
import '../../../clients/presentation/providers/client_providers.dart';
import '../../../clients/presentation/widgets/new_client_sheet.dart';
import '../providers/session_plan_provider.dart';
import 'plan_sheet.dart';
import 'players_section.dart' show showAddPlayerSheet;
import 'session_plan_widgets.dart';

// ===========================================================================
// v7 Session Plan client row (`.ry-ses-ddbtn` + inline `.ry-ses-dd`) and the
// per-unit "Who is on Unit N?" sheet (`lc-who`).
// ===========================================================================

String sessionInitials(String name) {
  final parts = name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty);
  if (parts.isEmpty) return '?';
  return parts.take(2).map((p) => p[0].toUpperCase()).join();
}

/// "Football · #12", else age · gender, else "Client".
String sessionClientSubline(Client c) {
  final sport = c.sport?.trim() ?? '';
  final bits = <String>[
    if (sport.isNotEmpty) sport,
    if (c.jerseyNumber != null && c.jerseyNumber! > 0) '#${c.jerseyNumber}',
  ];
  if (bits.isNotEmpty) return bits.join(' · ');
  final b = <String>[
    if ((c.age ?? 0) > 0) '${c.age} yrs',
    if (c.gender != null && c.gender!.trim().isNotEmpty) c.gender!,
  ];
  return b.isEmpty ? 'Client' : b.join(' · ');
}

bool _university(WidgetRef ref) =>
    (ref.watch(authStateProvider).user?.organizationType ?? '').toUpperCase() ==
    'UNIVERSITY';

Color _ink(BuildContext c) =>
    PlanTones.dark(c) ? const Color(0xFFF4EFEA) : const Color(0xFF1A1A1A);
Color _ink3(BuildContext c) =>
    PlanTones.dark(c) ? const Color(0xFFAFA8A1) : const Color(0xFF948B82);

/// The session's client: a 56px row (avatar 40, name, subline, caret) that
/// opens an inline list under it: search, Guest, the roster (with sport
/// chips when the roster has sports), and "+ Add".
class SessionClientRow extends ConsumerStatefulWidget {
  /// How far below the row the list floats (v7 opens it under the SUPPORT
  /// row, so that stays visible).
  final double dropdownGap;

  /// Sits on the same line, right of the client (the Activation/Recovery
  /// switch). Outside the tap area; the list still opens full width.
  final Widget? trailing;
  const SessionClientRow({super.key, this.dropdownGap = 6, this.trailing});

  @override
  ConsumerState<SessionClientRow> createState() => _SessionClientRowState();
}

class _SessionClientRowState extends ConsumerState<SessionClientRow> {
  final _portal = OverlayPortalController();
  final _link = LayerLink();
  bool _open = false;
  String _q = '';
  String? _sport;

  void _setOpen(bool open) {
    if (open == _open) return;
    setState(() {
      _open = open;
      if (!open) _q = '';
    });
    open ? _portal.show() : _portal.hide();
  }

  void _pick(Client? c) {
    HapticFeedback.selectionClick();
    ref.read(selectedClientProvider.notifier).state = c;
    ref.read(sessionClientModeProvider.notifier).state =
        c == null ? ClientMode.guest : ClientMode.client;
    _setOpen(false);
  }

  @override
  Widget build(BuildContext context) {
    final dark = PlanTones.dark(context);
    final university = _university(ref);
    final client = ref.watch(selectedClientProvider);
    final guest = ref.watch(sessionClientModeProvider) == ClientMode.guest ||
        client == null;

    final row = Semantics(
      button: true,
      expanded: _open,
      label: guest ? 'Client: Guest' : 'Client: ${client.displayName}',
      excludeSemantics: true,
      child: PlanPress(
        scale: .99,
        onTap: () => _setOpen(!_open),
        child: Container(
          height: 56,
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 8),
          color: Colors.transparent,
          child: Row(
            children: [
              guest
                  ? const Opacity(
                      opacity: .75, child: PlanAvatar(initials: null, size: 40))
                  : PlanAvatar(
                      initials: sessionInitials(client.displayName), size: 40),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      guest ? 'Guest' : client.displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: _ink(context)),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      guest
                          ? 'No profile linked'
                          : sessionClientSubline(client),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: _ink3(context)),
                    ),
                  ],
                ),
              ),
              AnimatedRotation(
                turns: _open ? .5 : 0,
                duration: const Duration(milliseconds: 200),
                child: Icon(Icons.expand_more_rounded,
                    size: 18, color: _ink3(context)),
              ),
            ],
          ),
        ),
      ),
    );

    // `.ry-ses-dd` floats over the page (it does not push the units down);
    // a tap outside closes it.
    return LayoutBuilder(builder: (context, box) {
      final width = box.maxWidth;
      return CompositedTransformTarget(
        link: _link,
        child: OverlayPortal(
          controller: _portal,
          overlayChildBuilder: (overlay) => Stack(
            children: [
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _setOpen(false),
                ),
              ),
              Positioned(
                left: 0,
                top: 0,
                width: width,
                child: CompositedTransformFollower(
                  link: _link,
                  showWhenUnlinked: false,
                  targetAnchor: Alignment.bottomLeft,
                  offset: Offset(0, widget.dropdownGap),
                  child: Material(
                    type: MaterialType.transparency,
                    child: Container(
                      clipBehavior: Clip.antiAlias,
                      decoration: BoxDecoration(
                        color: PlanTones.card(context),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: dark
                              ? const Color.fromRGBO(255, 255, 255, .07)
                              : const Color.fromRGBO(26, 26, 26, .06),
                        ),
                        boxShadow: PlanTones.cardShadow(context),
                      ),
                      child: _list(context, university, client, guest),
                    ),
                  ),
                ),
              ),
            ],
          ),
          child: widget.trailing == null
              ? row
              : Row(
                  children: [
                    Expanded(child: row),
                    const SizedBox(width: 10),
                    widget.trailing!,
                  ],
                ),
        ),
      );
    });
  }

  Widget _list(
      BuildContext context, bool university, Client? selected, bool guest) {
    final dark = PlanTones.dark(context);
    final hair = dark
        ? const Color.fromRGBO(255, 255, 255, .08)
        : const Color.fromRGBO(26, 26, 26, .06);
    final link = dark ? const Color(0xFFE2C0A2) : const Color(0xFFB98457);
    final clientsAsync = ref.watch(clientListProvider);
    final q = _q.trim().toLowerCase();
    final all = (clientsAsync.valueOrNull ?? const <Client>[])
        .where((c) => !university || c.isPlayer)
        .toList();
    final sports = <String, int>{};
    for (final c in all) {
      final s = c.sport?.trim() ?? '';
      if (s.isNotEmpty) sports[s] = (sports[s] ?? 0) + 1;
    }
    final list = all.where((c) {
      if (_sport != null && (c.sport?.trim() ?? '') != _sport) return false;
      if (q.isEmpty) return true;
      return '${c.displayName} ${c.clientName} ${c.nickname ?? ''} '
              '${c.sport ?? ''}'
          .toLowerCase()
          .contains(q);
    }).toList();

    Widget divider() => Divider(height: 1, thickness: 1, color: hair);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // search
        Container(
          height: 38,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              Icon(Icons.search_rounded, size: 15, color: _ink3(context)),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  onChanged: (v) => setState(() => _q = v),
                  textAlignVertical: TextAlignVertical.center,
                  style: TextStyle(fontSize: 13, color: _ink(context)),
                  decoration: InputDecoration(
                    isDense: true,
                    contentPadding: EdgeInsets.zero,
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    filled: false,
                    hintText: university ? 'Search users…' : 'Search clients…',
                    hintStyle: TextStyle(fontSize: 13, color: _ink3(context)),
                  ),
                ),
              ),
            ],
          ),
        ),
        divider(),
        if (sports.length > 1) ...[
          SizedBox(
            height: 44,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              children: [
                _SportChip(
                  label: 'All',
                  on: _sport == null,
                  onTap: () => setState(() => _sport = null),
                ),
                for (final e in sports.entries) ...[
                  const SizedBox(width: 6),
                  _SportChip(
                    label: '${e.key} · ${e.value}',
                    on: _sport == e.key,
                    onTap: () =>
                        setState(() => _sport = _sport == e.key ? null : e.key),
                  ),
                ],
              ],
            ),
          ),
          divider(),
        ],
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 300),
          child: ListView(
            shrinkWrap: true,
            padding: EdgeInsets.zero,
            children: [
              if (q.isEmpty && _sport == null) ...[
                SessionWhoRow(
                  initials: null,
                  name: 'Guest',
                  subline: 'No profile linked',
                  selected: guest,
                  onTap: () => _pick(null),
                ),
                divider(),
              ],
              if (clientsAsync.isLoading && !clientsAsync.hasValue)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 16),
                  child: Center(
                    child: SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: PlanTones.copper),
                    ),
                  ),
                )
              else if (clientsAsync.hasError && !clientsAsync.hasValue)
                Padding(
                  padding: const EdgeInsets.all(14),
                  child: Text("Couldn't load the list. Check the connection.",
                      style: TextStyle(fontSize: 13, color: _ink3(context))),
                )
              else if (list.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(14),
                  child: Text(
                      all.isEmpty
                          ? (university
                              ? 'No users yet. Tap Add to create one.'
                              : 'No clients yet. Tap Add to create one.')
                          : 'No match.',
                      style: TextStyle(fontSize: 13, color: _ink3(context))),
                )
              else
                for (final c in list) ...[
                  SessionWhoRow(
                    initials: sessionInitials(c.displayName),
                    name: c.displayName,
                    subline: sessionClientSubline(c),
                    selected: !guest && selected?.id == c.id,
                    onTap: () => _pick(c),
                  ),
                  divider(),
                ],
            ],
          ),
        ),
        Semantics(
          button: true,
          label: university ? 'Add user' : 'Add client',
          excludeSemantics: true,
          child: PlanPress(
            onTap: () {
              _setOpen(false);
              university
                  ? showAddPlayerSheet(context, ref)
                  : showNewClientSheet(context, ref);
            },
            child: SizedBox(
              height: 39,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.add_rounded, size: 15, color: link),
                  const SizedBox(width: 4),
                  Text('Add',
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: link)),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _SportChip extends StatelessWidget {
  final String label;
  final bool on;
  final VoidCallback onTap;
  const _SportChip(
      {required this.label, required this.on, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final dark = PlanTones.dark(context);
    return PlanPress(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: on ? const Color.fromRGBO(198, 158, 131, .14) : null,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: on
                ? PlanTones.copper
                : (dark
                    ? const Color.fromRGBO(255, 255, 255, .1)
                    : const Color.fromRGBO(26, 26, 26, .1)),
            width: on ? 1.5 : 1,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: on ? FontWeight.w700 : FontWeight.w600,
            color: on
                ? (dark ? const Color(0xFFE2C0A2) : PlanTones.copperInk)
                : _ink3(context),
          ),
        ),
      ),
    );
  }
}

/// `.ry-ses-urow`: avatar 32, name + subline, the copper dot when chosen.
class SessionWhoRow extends StatelessWidget {
  final String? initials;
  final String name;
  final String subline;
  final bool selected;
  final VoidCallback onTap;
  const SessionWhoRow({
    super.key,
    required this.initials,
    required this.name,
    required this.subline,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final dark = PlanTones.dark(context);
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: selected
            ? (dark ? const Color(0xFF15171C) : PlanTones.warmFill)
            : Colors.transparent,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 54),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                children: [
                  PlanAvatar(initials: initials),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(name,
                            style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                color: _ink(context))),
                        const SizedBox(height: 1),
                        Text(subline,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style:
                                TextStyle(fontSize: 12, color: _ink3(context))),
                      ],
                    ),
                  ),
                  if (selected) ...[
                    const SizedBox(width: 8),
                    const PlanPickedDot(),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The `lc-who` chip on a unit card: who this unit is for.
class UnitWhoChip extends ConsumerWidget {
  final String deviceId;
  final String unitName;
  const UnitWhoChip(
      {super.key, required this.deviceId, required this.unitName});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dark = PlanTones.dark(context);
    final own = ref.watch(unitClientProvider)[deviceId];
    final session = ref.watch(selectedClientProvider);
    final sessionGuest =
        ref.watch(sessionClientModeProvider) == ClientMode.guest ||
            session == null;
    final name = own != null
        ? (own.guest ? 'Guest' : own.client!.displayName)
        : (sessionGuest ? 'Guest' : session.displayName);
    return Semantics(
      button: true,
      label: 'Who is on $unitName: $name. Change',
      excludeSemantics: true,
      child: PlanPress(
        scale: .97,
        onTap: () => showUnitWhoSheet(context, ref, deviceId, unitName),
        child: Container(
          height: 30,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: own != null
                  ? const Color.fromRGBO(198, 158, 131, .6)
                  : (dark
                      ? const Color.fromRGBO(255, 255, 255, .1)
                      : const Color.fromRGBO(26, 26, 26, .1)),
            ),
          ),
          child: Row(
            children: [
              Icon(Icons.person_outline_rounded,
                  size: 14, color: _ink3(context)),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: _ink(context)),
                ),
              ),
              Icon(Icons.expand_more_rounded, size: 14, color: _ink3(context)),
            ],
          ),
        ),
      ),
    );
  }
}

/// "Who is on Unit N?": only this unit changes; the first row puts it back
/// on the session's client.
Future<void> showUnitWhoSheet(
    BuildContext context, WidgetRef ref, String deviceId, String unitName) {
  return showPlanSheet<void>(
    context,
    title: 'Who is on $unitName?',
    subtitle: "Only this unit changes. The others stay with the session's "
        'client.',
    builder: (_) => _UnitWhoPicker(deviceId: deviceId),
  );
}

class _UnitWhoPicker extends ConsumerStatefulWidget {
  final String deviceId;
  const _UnitWhoPicker({required this.deviceId});

  @override
  ConsumerState<_UnitWhoPicker> createState() => _UnitWhoPickerState();
}

class _UnitWhoPickerState extends ConsumerState<_UnitWhoPicker> {
  String _q = '';

  void _set(UnitWho? who) {
    final map = {...ref.read(unitClientProvider)};
    if (who == null) {
      map.remove(widget.deviceId);
    } else {
      map[widget.deviceId] = who;
    }
    ref.read(unitClientProvider.notifier).state = map;
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final university = _university(ref);
    final own = ref.watch(unitClientProvider)[widget.deviceId];
    final session = ref.watch(selectedClientProvider);
    final sessionGuest =
        ref.watch(sessionClientModeProvider) == ClientMode.guest ||
            session == null;
    final all = (ref.watch(clientListProvider).valueOrNull ?? const <Client>[])
        .where((c) => !university || c.isPlayer)
        .toList();
    final q = _q.trim().toLowerCase();
    final list = q.isEmpty
        ? all
        : all
            .where((c) => '${c.displayName} ${c.clientName} ${c.sport ?? ''}'
                .toLowerCase()
                .contains(q))
            .toList();
    final hair = PlanTones.hairline(context);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PlanSearchField(
            hint: 'Find a client', onChanged: (v) => setState(() => _q = v)),
        const SizedBox(height: 12),
        Flexible(
          child: Container(
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              color: PlanTones.card(context),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: hair),
            ),
            child: ListView(
              shrinkWrap: true,
              padding: EdgeInsets.zero,
              children: [
                if (q.isEmpty) ...[
                  SessionWhoRow(
                    initials: null,
                    name: 'Same as the session',
                    subline: sessionGuest ? 'Guest' : session.displayName,
                    selected: own == null,
                    onTap: () => _set(null),
                  ),
                  Divider(height: 1, color: hair),
                  SessionWhoRow(
                    initials: null,
                    name: 'Guest',
                    subline: 'No profile linked',
                    selected: own?.guest == true,
                    onTap: () => _set(const UnitWho(null)),
                  ),
                  Divider(height: 1, color: hair),
                ],
                for (final c in list) ...[
                  SessionWhoRow(
                    initials: sessionInitials(c.displayName),
                    name: c.displayName,
                    subline: sessionClientSubline(c),
                    selected: own?.client?.id == c.id,
                    onTap: () => _set(UnitWho(c)),
                  ),
                  Divider(height: 1, color: hair),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 6),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        const SizedBox(height: 8),
      ],
    );
  }
}
