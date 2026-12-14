import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../clients/presentation/providers/client_providers.dart';
import '../../../history/data/history_repository.dart';
import '../../../history/domain/session_history_model.dart';
import '../../../protocols/domain/protocol_model.dart';
import '../../../protocols/presentation/providers/protocol_provider.dart';
import '../../../session_coach/data/coach_plan_store.dart';
import '../../../session_coach/domain/session_coach_models.dart';
import '../providers/session_plan_provider.dart';
import 'plan_sheet.dart';
import 'session_plan_widgets.dart';

/// "Load this session" / "Past week" tapped in the Assistant: the card does it
/// once that person's sessions are here. Old requests are dropped, so one that
/// could not run (no unit switched on) never loads by surprise later.
class SessionLoadRequest {
  final String clientId;
  final bool week;
  final DateTime at;
  SessionLoadRequest(this.clientId, {this.week = false}) : at = DateTime.now();

  bool get stale => DateTime.now().difference(at) > const Duration(seconds: 15);
}

final sessionLoadRequestProvider =
    StateProvider<SessionLoadRequest?>((ref) => null);

/// v7.3 KV-recent: "Name's last session · Load" on the Session page.
///
/// Guest has one too ("Last guest session"). The last session comes back from server History (so
/// it is shared between phones): every unit that ran, its body area and
/// protocol. A Session Coach session restores each
/// unit's own plan (the per-unit restore hand-off,
/// `coachHistoryRestoreRequestProvider`); an older session that only has a
/// protocol puts each unit's own protocol back. "Recent sessions"
/// opens the past week to load another one. Nothing is cleared by picking a
/// client: Load is the only thing that changes the units.
class ContinueLastProtocol extends ConsumerStatefulWidget {
  /// The units that will run (Use on, connected, free).
  final List<String> unitIds;

  /// What each unit is set to now.
  final Map<String, String> protocolIdByUnit;

  /// Puts a protocol on one unit (the unit picker's own path).
  final Future<bool> Function(String unitId, String protocolId) onApply;
  final CoachPlanRecord? savedCoachPlan;

  /// Unit id or MAC → its name, for the per-unit rows.
  final Map<String, String> unitNames;

  /// Unit id → MAC, to find a saved session's units again.
  final Map<String, String> unitMacs;

  /// Puts a unit's saved advanced settings back.
  final void Function(String unitId, Map<String, dynamic> settings)? onSettings;

  const ContinueLastProtocol({
    super.key,
    required this.unitIds,
    required this.protocolIdByUnit,
    required this.onApply,
    this.savedCoachPlan,
    this.unitNames = const {},
    this.unitMacs = const {},
    this.onSettings,
  });

  @override
  ConsumerState<ContinueLastProtocol> createState() =>
      _ContinueLastProtocolState();
}

/// One unit of a saved session: what it ran and where its pads went.
class _LoadUnit {
  final String? mac;

  /// The device id it ran under (the intake's `deviceName`).
  final String? device;
  final ProtocolSelectionOption? option;
  final String protocolName;

  /// "Lower back · Option 1"; null = it ran on the protocol alone.
  final String? where;
  final Map<String, dynamic>? settings;
  const _LoadUnit({
    this.mac,
    this.device,
    this.option,
    this.protocolName = '',
    this.where,
    this.settings,
  });

  bool isUnit(String id) {
    final n = id.trim().toUpperCase();
    return n.isNotEmpty &&
        (n == mac?.trim().toUpperCase() || n == device?.trim().toUpperCase());
  }
}

/// One loadable session: every unit that ran in it, and the Session Coach
/// plan when it had one.
class _Loadable {
  final DateTime at;
  final CoachPlanRecord? plan;
  final List<_LoadUnit> units;

  /// "Activation" / "Recovery", when the session says so.
  final String? goal;
  const _Loadable({
    required this.at,
    required this.units,
    this.plan,
    this.goal,
  });

  String get key =>
      '${at.millisecondsSinceEpoch}|${plan?.bodyPartId ?? units.map((u) => u.protocolName).join(',')}';

  String get what => {
        for (final u in units)
          if (u.protocolName.isNotEmpty) u.protocolName
      }.join(', ');
}

class _ContinueLastProtocolState extends ConsumerState<ContinueLastProtocol> {
  bool _busy = false;
  String? _loadedKey;

  static String _norm(String s) => s.trim().toLowerCase();

  static CoachPlanRecord? _planOf(SessionHistoryItem session) {
    if (!session.isSessionCoach || session.sessionCoach?.isValid != true) {
      return null;
    }
    final settingsByMac = <String, Map<String, dynamic>>{
      for (final protocol in session.protocols)
        if (protocol.macAddress?.trim().isNotEmpty == true &&
            protocol.advancedSettings != null)
          protocol.macAddress!.trim(): protocol.advancedSettings!,
    };
    return CoachPlanRecord.fromRun(
      session.sessionCoach!,
      savedAt: session.createdAt,
      advancedSettingsByMac: settingsByMac,
    );
  }

  static String? _goalLabel(String? goal) {
    final g = (goal ?? '').toLowerCase();
    if (g.contains('activ')) return 'Activation';
    if (g.contains('recover')) return 'Recovery';
    return null;
  }

  /// The one goal every unit's protocol is for; null when mixed or unknown.
  static String? _goalOf(List<_LoadUnit> units) {
    final goals = {
      for (final u in units)
        _goalLabel(u.protocolName) ?? _goalLabel(u.option?.goalTagName),
    };
    return goals.length == 1 ? goals.first : null;
  }

  static String _where(CoachPlanRecord plan, CoachPlanSet set) =>
      '${plan.bodyPartName} · Option ${set.index + 1}';

  static _Loadable _fromPlan(CoachPlanRecord plan, DateTime at,
          [List<_LoadUnit> units = const []]) =>
      _Loadable(
        at: at,
        plan: plan,
        goal: _goalLabel(plan.goal),
        units: [
          ...units,
          for (final set in plan.sets)
            if (set.unitId == null || !units.any((u) => u.isUnit(set.unitId!)))
              _LoadUnit(
                mac: set.unitId,
                protocolName: set.protocolName ?? '',
                where: _where(plan, set),
              ),
        ],
      );

  _Loadable? _loadableOf(
      SessionHistoryItem s, List<ProtocolSelectionOption>? options) {
    final at = s.createdAt ?? DateTime.now();
    final plan = _planOf(s);
    final units = <_LoadUnit>[];
    for (final p in s.protocols) {
      final name = p.protocol ?? '';
      final open = options?.where((o) => o.active) ?? const [];
      final option = open.where((o) => o.id == p.protocolId).firstOrNull ??
          open
              .where((o) =>
                  name.isNotEmpty && _norm(o.templateName) == _norm(name))
              .firstOrNull;
      var u = _LoadUnit(
        mac: p.macAddress,
        device: p.deviceName,
        option: option,
        protocolName: option?.templateName ?? name,
        settings: p.advancedSettings,
      );
      final set = plan?.sets
          .where((x) => x.unitId != null && u.isUnit(x.unitId!))
          .firstOrNull;
      if (set != null) {
        u = _LoadUnit(
          mac: u.mac,
          device: u.device,
          option: u.option,
          protocolName: u.protocolName,
          settings: u.settings,
          where: _where(plan!, set),
        );
      }
      units.add(u);
    }
    if (plan != null) return _fromPlan(plan, at, units);
    if (!units.any((u) => u.option != null)) return null;
    return _Loadable(at: at, units: units, goal: _goalOf(units));
  }

  static String _when(DateTime at) =>
      '${_day(at)} · ${DateFormat('h:mm a').format(at)}';

  static String _day(DateTime at) {
    final now = DateTime.now();
    final d = DateTime(now.year, now.month, now.day)
        .difference(DateTime(at.year, at.month, at.day))
        .inDays;
    if (d <= 0) return 'Today';
    if (d == 1) return 'Yesterday';
    if (d < 7) return DateFormat('EEEE').format(at);
    return DateFormat('MMM d').format(at);
  }

  /// The switched-on unit a saved unit is now; null = off or not connected.
  String? _idOf(_LoadUnit u) => widget.unitIds
      .where((id) => u.isUnit(id) || u.isUnit(widget.unitMacs[id] ?? ''))
      .firstOrNull;

  Future<void> _load(_Loadable l, String whose) async {
    if (_busy) return;
    final matched = <String, _LoadUnit>{};
    final missing = <String>[];
    for (var i = 0; i < l.units.length; i++) {
      final u = l.units[i];
      final id = _idOf(u);
      if (id != null) {
        matched[id] = u;
      } else {
        missing.add(_unitName(u, i));
      }
    }
    // units that ran on a protocol alone (the plan puts back the others)
    final alone = {
      for (final e in matched.entries)
        if (e.value.where == null && e.value.option != null) e.key: e.value,
    };
    void clearPlans(Iterable<String> ids) {
      ref
          .read(unitPadPlansProvider.notifier)
          .update((m) => {...m}..removeWhere((id, _) => ids.contains(id)));
      ref
          .read(unitPadAreaProvider.notifier)
          .update((m) => {...m}..removeWhere((id, _) => ids.contains(id)));
    }

    Future<int> applyAlone() async {
      var n = 0;
      for (final e in alone.entries) {
        if (!await widget.onApply(e.key, e.value.option!.id)) continue;
        final settings = e.value.settings;
        if (settings != null && mounted) {
          widget.onSettings?.call(e.key, settings);
        }
        n++;
      }
      return n;
    }

    final plan = l.plan;
    if (plan != null) {
      clearPlans(alone.keys);
      ref.read(coachHistoryRestoreRequestProvider.notifier).state = plan;
      setState(() => _loadedKey = l.key);
      await applyAlone();
      return;
    }

    final String message;
    setState(() => _busy = true);
    var done = 0;
    if (l.goal != null) {
      ref
          .read(sessionGoalProvider.notifier)
          .set(l.goal == 'Activation' ? kSupportActivation : kSupportRecovery);
    }
    final same = {for (final u in l.units) u.option?.id};
    if (alone.isEmpty && same.length == 1 && same.first != null) {
      // none of those units is here, but they all ran one protocol: put it
      // on the units that are
      clearPlans(widget.unitIds);
      for (final id in widget.unitIds) {
        if (await widget.onApply(id, same.first!)) done++;
      }
      message = 'Set ${l.units.first.option!.templateName} on $done '
          'unit${done == 1 ? '' : 's'}';
    } else if (alone.isEmpty) {
      message = 'None of those units are connected right now';
    } else {
      clearPlans(alone.keys);
      done = await applyAlone();
      message = 'Loaded $whose session from ${_day(l.at).toLowerCase()} · '
          '$done unit${done == 1 ? '' : 's'}'
          '${missing.isEmpty ? '' : '. ${missing.join(', ')} '
              '${missing.length == 1 ? 'is' : 'are'} not connected'}';
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (done > 0) _loadedKey = l.key;
    });
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  String _unitName(_LoadUnit u, int i) {
    for (final e in widget.unitNames.entries) {
      if (e.value.isNotEmpty && u.isUnit(e.key)) return e.value;
    }
    return 'Unit ${i + 1}';
  }

  String _sub(_Loadable l) {
    final n = l.units.length;
    return [
      _when(l.at),
      '$n unit${n == 1 ? '' : 's'}',
      l.goal ?? l.plan?.bodyPartName ?? l.what,
    ].where((s) => s.isNotEmpty).join(' · ');
  }

  /// "UNIT 1 · Lower back · Option 1 · Performance Activation", per unit.
  List<Widget> _rows(_Loadable l) => [
        for (var i = 0; i < l.units.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 7),
            child: _KvUnitRow(
              unit: _unitName(l.units[i], i),
              title: l.units[i].where ?? 'Body area not chosen',
              faint: l.units[i].where == null,
              sub: l.units[i].protocolName,
            ),
          ),
      ];

  @override
  Widget build(BuildContext context) {
    final client = ref.watch(selectedClientProvider);
    final mode = ref.watch(sessionClientModeProvider);
    if (widget.unitIds.isEmpty) return const SizedBox.shrink();
    final guest = client == null || mode == ClientMode.guest;
    final history = ref
            .watch(
                guest ? guestHistoryProvider : clientHistoryProvider(client.id))
            .valueOrNull ??
        const <SessionHistoryItem>[];
    final options =
        ref.watch(protocolSelectionOptionsProvider(null)).valueOrNull;
    final sorted = [...history]..sort((a, b) =>
        (b.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0))
            .compareTo(a.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0)));
    final loadables = [
      for (final s in sorted)
        if (_loadableOf(s, options) case final l?) l,
    ];

    // this phone's own copy only stands in until the session is in History
    final saved = guest ? null : widget.savedCoachPlan;
    final newest = loadables.firstOrNull;
    final _Loadable? last0 =
        saved != null && (newest == null || saved.savedAt.isAfter(newest.at))
            ? _fromPlan(saved, saved.savedAt)
            : newest;
    if (last0 == null) return const SizedBox.shrink();
    final last = last0;
    final weekAgo = DateTime.now().subtract(const Duration(days: 7));
    final week = loadables.where((l) => l.at.isAfter(weekAgo)).toList();
    final first =
        guest ? 'Guest' : client.displayName.split(RegExp(r'\s+')).first;
    final whose = guest ? 'the guest' : "$first's";
    final loaded = _loadedKey != null && _loadedKey == last.key;

    final request = ref.watch(sessionLoadRequestProvider);
    final ready = options != null &&
        !guest &&
        ref.watch(clientHistoryProvider(client.id)).hasValue;
    if (request != null && ready && request.clientId == client.id) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || ref.read(sessionLoadRequestProvider) != request) return;
        ref.read(sessionLoadRequestProvider.notifier).state = null;
        if (request.stale) return;
        request.week
            ? _openWeek(this.context, week, first, whose)
            : _load(last, whose);
      });
    }

    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: _KvCard(
        loaded: loaded,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
              child: Row(
                children: [
                  _KvIcon(ok: loaded),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          loaded
                              ? 'Loaded $whose session'
                              : guest
                                  ? 'Last guest session'
                                  : "$first's last session",
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w800,
                            color: _ink(context),
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          loaded
                              ? 'Each unit has its own plan. Change any card below.'
                              : _sub(last),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12, color: _ink3(context)),
                        ),
                      ],
                    ),
                  ),
                  if (!loaded) ...[
                    const SizedBox(width: 10),
                    _KvLoad(
                      busy: _busy,
                      label: 'Load',
                      semantics: guest
                          ? 'Load the last guest session'
                          : "Load $first's last session",
                      onTap: () => _load(last, whose),
                    ),
                  ],
                ],
              ),
            ),
            if (!loaded && last.units.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(62, 0, 14, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: _rows(last),
                ),
              ),
            if (week.length > 1)
              _KvWeekRow(
                text: 'Recent sessions · ${week.length} in the past week',
                onTap: () => _openWeek(context, week, first, whose),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _openWeek(
      BuildContext context, List<_Loadable> week, String first, String whose) {
    return showPlanSheet<void>(
      context,
      title: "$first's past week",
      subtitle: 'Load a session onto the units. Each unit gets its own plan.',
      builder: (sheet) => SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final l in week)
              Container(
                margin: const EdgeInsets.only(bottom: 12),
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                decoration: BoxDecoration(
                  color: PlanTones.dark(sheet)
                      ? const Color.fromRGBO(255, 255, 255, .04)
                      : PlanTones.warmFill,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: PlanTones.hairline(sheet)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.baseline,
                      textBaseline: TextBaseline.alphabetic,
                      children: [
                        Expanded(
                          child: Text(
                            l.plan?.bodyPartName ?? l.goal ?? l.what,
                            style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w800,
                                color: _ink(sheet)),
                          ),
                        ),
                        Text(
                          _when(l.at),
                          style: TextStyle(fontSize: 12, color: _ink3(sheet)),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    ..._rows(l),
                    const SizedBox(height: 6),
                    _KvLoad(
                      full: true,
                      busy: false,
                      label: 'Load this session',
                      semantics: 'Load this session',
                      onTap: () {
                        Navigator.of(sheet).pop();
                        _load(l, whose);
                      },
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

Color _ink(BuildContext c) =>
    PlanTones.dark(c) ? const Color(0xFFF2ECE6) : const Color(0xFF1A1A1A);
Color _ink3(BuildContext c) =>
    PlanTones.dark(c) ? const Color(0xFFAFA8A1) : const Color(0xFF948B82);

/// `#scr-setup .kv-card`: copper-washed card; green once loaded.
class _KvCard extends StatelessWidget {
  final bool loaded;
  final Widget child;
  const _KvCard({required this.loaded, required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        gradient: loaded
            ? null
            : const LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Color.fromRGBO(198, 158, 131, .10),
                  Color.fromRGBO(198, 158, 131, .03),
                ],
              ),
        color: loaded ? const Color.fromRGBO(111, 191, 152, .06) : null,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: loaded
              ? const Color.fromRGBO(111, 191, 152, .45)
              : const Color.fromRGBO(198, 158, 131, .4),
          width: 1.5,
        ),
      ),
      child: child,
    );
  }
}

class _KvIcon extends StatelessWidget {
  final bool ok;
  const _KvIcon({required this.ok});

  @override
  Widget build(BuildContext context) {
    final c = ok ? const Color(0xFF6FBF98) : const Color(0xFFC69E83);
    return Container(
      width: 36,
      height: 36,
      decoration: BoxDecoration(
        color: c.withValues(alpha: .16),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Icon(ok ? Icons.check_rounded : Icons.history_rounded,
          size: 18, color: c),
    );
  }
}

class _KvLoad extends StatelessWidget {
  final bool busy;
  final bool full;
  final String label;
  final String semantics;
  final VoidCallback onTap;
  const _KvLoad({
    required this.busy,
    required this.label,
    required this.semantics,
    required this.onTap,
    this.full = false,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: semantics,
      excludeSemantics: true,
      child: PlanPress(
        scale: .97,
        onTap: busy ? null : onTap,
        child: Container(
          height: full ? 42 : 36,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              begin: Alignment(-1, -.2),
              end: Alignment(1, .2),
              colors: [Color(0xFFDEB393), Color(0xFFC69E83), Color(0xFFB27D5C)],
              stops: [0, .45, 1],
            ),
            borderRadius: BorderRadius.circular(999),
          ),
          child: busy
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: PlanTones.copperText),
                )
              : Text(
                  label,
                  style: TextStyle(
                    fontSize: full ? 14 : 13,
                    fontWeight: FontWeight.w800,
                    color: PlanTones.copperText,
                  ),
                ),
        ),
      ),
    );
  }
}

/// `.kv-urow`: "UNIT 1" + what it ran.
class _KvUnitRow extends StatelessWidget {
  final String unit;
  final String title;
  final String sub;

  /// "Body area not chosen" reads quieter than a real area.
  final bool faint;
  const _KvUnitRow({
    required this.unit,
    required this.title,
    required this.sub,
    this.faint = false,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 52,
          child: Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Text(
              unit.toUpperCase(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w800,
                letterSpacing: .63,
                color: Color(0xFFC69E83),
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
                title,
                style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    height: 1.3,
                    color: faint ? _ink3(context) : _ink(context)),
              ),
              if (sub.isNotEmpty)
                Text(
                  sub,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, color: _ink3(context)),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _KvWeekRow extends StatelessWidget {
  final String text;
  final VoidCallback onTap;
  const _KvWeekRow({required this.text, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final dark = PlanTones.dark(context);
    return Semantics(
      button: true,
      label: text,
      excludeSemantics: true,
      child: PlanPress(
        scale: .99,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
          decoration: BoxDecoration(
            border: Border(
              top: BorderSide(
                color: dark
                    ? const Color.fromRGBO(255, 255, 255, .07)
                    : const Color.fromRGBO(26, 26, 26, .06),
              ),
            ),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  text,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: dark
                        ? const Color(0xFFD8CFC7)
                        : const Color(0xFF5C5650),
                  ),
                ),
              ),
              Icon(Icons.chevron_right_rounded,
                  size: 15, color: _ink3(context)),
            ],
          ),
        ),
      ),
    );
  }
}
