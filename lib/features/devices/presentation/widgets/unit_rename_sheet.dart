import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/constants/ble_constants.dart';
import '../../../../core/theme/widgets/hw_tablet.dart';
import '../../../ble/data/ble_command_service.dart';
import '../../../ble/data/ble_repository.dart';
import '../../../ble/data/unit_names.dart';
import '../../../ble/domain/ble_device_model.dart';
import '../../../ble/presentation/providers/ble_connection_provider.dart';
import '../../../ble/presentation/providers/ble_scan_provider.dart';
import '../../../ble/services/ble_connector.dart';
import '../../../session/presentation/providers/active_sessions_provider.dart';
import '../../../session/presentation/providers/busy_devices_provider.dart';
import '../../data/device_repository.dart';
import '../../domain/device_model.dart';
import '../providers/wifi_devices_provider.dart';
import '../screens/device_list_screen.dart' show pairedDevicesProvider;
import 'device_center_widgets.dart' show unitRssiProvider;
import 'plan_sheet.dart';
import 'session_plan_widgets.dart';

/// A unit the phone can reach: connected already, or just found.
class NearbyUnit {
  final String id;

  /// The whole name ("Hydra-Utah Jazz"); [label] is the one to show.
  final String name;

  /// The unit's own MAC; empty when it isn't known (iOS, not connected yet).
  final String mac;
  final int rssi;
  final bool busy;
  const NearbyUnit({
    required this.id,
    required this.name,
    this.mac = '',
    this.rssi = -70,
    this.busy = false,
  });

  String get label => unitDisplayName(name);
}

final _macForm = RegExp(r'^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$');

/// Units connected to this phone plus those the search has found.
final nearbyUnitsProvider = Provider.autoDispose<List<NearbyUnit>>((ref) {
  final names = ref.watch(unitNameStoreProvider);
  final connector = ref.watch(bleConnectorProvider);
  final paired = ref.watch(pairedDevicesProvider).valueOrNull ?? const [];
  final states = ref.watch(bleConnectionStatesProvider).valueOrNull ?? const {};
  final scan = ref.watch(bleScanResultsProvider).valueOrNull ?? const [];
  ref.watch(activeSessionsProvider);
  final mine = ref.read(activeSessionsProvider.notifier).getBusyDevices();

  String macOf(String id) =>
      connector.getHardwareMac(id) ?? (_macForm.hasMatch(id) ? id : '');
  NearbyUnit unit(String id, String name, int? rssi) {
    final mac = macOf(id);
    return NearbyUnit(
      id: id,
      name: name.isEmpty ? 'Unknown unit' : name,
      mac: mac,
      rssi: rssi ?? -70,
      busy: mine.contains(id) ||
          ref.watch(isDeviceBusyProvider(id)) ||
          (mac.isNotEmpty && ref.watch(isDeviceBusyProvider(mac))),
    );
  }

  final out = <String, NearbyUnit>{};
  for (final p in paired) {
    if (states[p.id] != BleConnectionStatus.connected) continue;
    out[p.id] =
        unit(p.id, p.name, ref.watch(unitRssiProvider(p.id)).valueOrNull);
  }
  final service =
      BleConstants.normalizeUuid(BleConstants.preferredServiceUuid ?? '');
  for (final r in scan) {
    final id = r.device.remoteId.str;
    if (out.containsKey(id)) continue;
    final ours = r.advertisementData.serviceUuids
        .any((u) => BleConstants.normalizeUuid(u.str) == service);
    if (!ours) continue;
    out[id] = unit(id, names.resolve(id, r.device.platformName), r.rssi);
  }
  return out.values.toList();
});

/// What happened to a rename: did the unit confirm it, and did the
/// organization's own record of the unit take the new name.
typedef RenameResult = ({bool confirmed, bool synced});

final unitRenamerProvider = Provider<UnitRenamer>(UnitRenamer.new);

class UnitRenamer {
  UnitRenamer(this._ref);
  final Ref _ref;

  Future<void> scan() => _ref.read(startScanProvider)();

  Future<bool> connect(String id) async {
    final repo = _ref.read(bleRepositoryProvider);
    if (repo.isConnected(id)) return true;
    // On iOS only a unit the search found can be connected.
    final found = repo.currentScanResults
        .where((r) => r.device.remoteId.str == id)
        .firstOrNull;
    return repo.connectDevice(
        found?.device ?? BluetoothDevice(remoteId: DeviceIdentifier(id)));
  }

  bool isConnected(String id) =>
      _ref.read(bleRepositoryProvider).isConnected(id);

  List<DeviceInfo> get _org =>
      _ref.read(wifiDevicesByOrgProvider).valueOrNull ?? const [];

  /// The organization's record of [unit]: by its exact MAC first, then by the
  /// ±1 a unit's Bluetooth MAC can be off by, then by name.
  DeviceInfo? _recordOf(NearbyUnit unit) {
    String norm(String s) => s.trim().toUpperCase();
    DeviceInfo? by(bool Function(DeviceInfo) test) =>
        _org.where(test).firstOrNull;
    final ids = [unit.mac, unit.id].where((s) => s.isNotEmpty).map(norm);
    for (final id in ids) {
      final d = by((d) => norm(d.macAddress) == id);
      if (d != null) return d;
    }
    for (final id in ids) {
      final near = macAddressVariants(id).toSet();
      final d = by((d) => near.contains(norm(d.macAddress)));
      if (d != null) return d;
    }
    return by((d) => d.name.trim() == unit.name.trim());
  }

  /// Every other unit's name.
  List<String> namesTaken(NearbyUnit unit, Iterable<NearbyUnit> nearby) {
    final own = _recordOf(unit);
    return [
      for (final d in _org)
        if (!identical(d, own)) d.name,
      for (final u in nearby)
        if (u.id != unit.id) u.name,
    ];
  }

  /// "Unit N", N being the unit's own place in the organization's list.
  String defaultName(NearbyUnit unit, Iterable<NearbyUnit> nearby) {
    final own = _recordOf(unit);
    final at = own == null ? -1 : _org.indexOf(own);
    return defaultUnitName(namesTaken(unit, nearby), from: math.max(1, at + 1));
  }

  Future<RenameResult> rename(NearbyUnit unit, String name) async {
    final wire = unitWireName(name);
    final own = _recordOf(unit);
    var confirmed = false;
    try {
      confirmed =
          await _ref.read(bleCommandServiceProvider).sendRename(unit.id, wire);
    } catch (_) {}
    if (!confirmed) return (confirmed: false, synced: false);
    try {
      await _ref.read(bleRepositoryProvider).renamePairedDevice(unit.id, wire);
    } catch (_) {}
    if (own?.id == null) return (confirmed: true, synced: true);
    try {
      await _ref
          .read(deviceRepositoryProvider)
          .renameDevice(own!.id!, wire)
          .timeout(const Duration(seconds: 8));
      _ref.invalidate(wifiDevicesByOrgProvider);
      return (confirmed: true, synced: true);
    } catch (_) {
      return (confirmed: true, synced: false);
    }
  }
}

/// v7 `LK-unitname`: find units nearby, connect, rename, and "Name changed"
/// once the unit confirms it. [deviceId] is the unit whose pencil was tapped.
Future<void> showUnitRenameSheet(BuildContext context, String deviceId) {
  final sheetColor = PlanTones.dark(context)
      ? const Color(0xFF1B242A)
      : PlanTones.card(context);
  const barrier = Color.fromRGBO(8, 10, 12, .55);
  if (HwTablet.of(context)) {
    return showDialog<void>(
      context: context,
      barrierColor: barrier,
      builder: (ctx) => Dialog(
        backgroundColor: sheetColor,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: UnitRenameFlow(deviceId: deviceId, grab: false),
        ),
      ),
    );
  }
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: sheetColor,
    barrierColor: barrier,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
    ),
    clipBehavior: Clip.antiAlias,
    builder: (ctx) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
      child: UnitRenameFlow(deviceId: deviceId),
    ),
  );
}

enum _Step { scan, list, connecting, connected, saving, done }

class UnitRenameFlow extends ConsumerStatefulWidget {
  final String deviceId;
  final bool grab;
  const UnitRenameFlow({super.key, required this.deviceId, this.grab = true});

  @override
  ConsumerState<UnitRenameFlow> createState() => _UnitRenameFlowState();
}

class _UnitRenameFlowState extends ConsumerState<UnitRenameFlow> {
  static const _scanFor = Duration(milliseconds: 2500);

  var _step = _Step.scan;
  NearbyUnit? _unit;
  String _old = '';
  String _new = '';
  bool _synced = true;
  String? _error;

  /// The list's order, fixed once shown so rows don't move under a finger.
  final _order = <String>[];
  Timer? _scanTimer;
  final _name = TextEditingController();

  @override
  void initState() {
    super.initState();
    _startScan();
  }

  @override
  void dispose() {
    _scanTimer?.cancel();
    _name.dispose();
    super.dispose();
  }

  void _startScan() {
    _scanTimer?.cancel();
    _order.clear();
    _error = null;
    _step = _Step.scan;
    unawaited(ref.read(unitRenamerProvider).scan().catchError((_) {}));
    _scanTimer = Timer(_scanFor, () {
      if (mounted && _step == _Step.scan) setState(() => _step = _Step.list);
    });
  }

  void _fail(_Step step, String message) {
    if (!mounted) return;
    HapticFeedback.heavyImpact();
    setState(() {
      _step = step;
      _error = message;
    });
  }

  Future<void> _connect(NearbyUnit u) async {
    if (u.busy) {
      return _fail(_Step.list,
          '${u.label} is in a session. Rename it when the session ends.');
    }
    setState(() {
      _unit = u;
      _error = null;
      _step = _Step.connecting;
    });
    var ok = false;
    try {
      ok = await ref.read(unitRenamerProvider).connect(u.id);
    } catch (_) {}
    if (!mounted || _step != _Step.connecting) return;
    if (!ok) {
      return _fail(
          _Step.list,
          "Couldn't connect to ${u.label}. Keep it on and close, "
          'then try again.');
    }
    // The MAC may only be known once connected.
    _unit = ref
            .read(nearbyUnitsProvider)
            .where((x) => x.id == u.id)
            .firstOrNull ??
        u;
    final label = _unit!.label;
    _name.value = TextEditingValue(
      text: label,
      selection: TextSelection(baseOffset: 0, extentOffset: label.length),
    );
    setState(() => _step = _Step.connected);
  }

  Future<void> _save() async {
    final u = _unit;
    if (u == null || _step != _Step.connected) return;
    final renamer = ref.read(unitRenamerProvider);
    final nearby = ref.read(nearbyUnitsProvider);
    final typed = cleanUnitName(_name.text);
    final name = typed.isEmpty ? renamer.defaultName(u, nearby) : typed;
    if (name == u.label || unitDisplayName(unitWireName(name)) == u.label) {
      return _fail(_Step.connected, 'That is already the unit name');
    }
    if (typed.isNotEmpty) {
      final p = unitNameProblem(typed, renamer.namesTaken(u, nearby));
      if (p != null) return _fail(_Step.connected, p);
    }
    if (nearby.any((x) => x.id == u.id && x.busy)) {
      return _fail(_Step.list,
          '${u.label} is in a session. Rename it when the session ends.');
    }
    if (!renamer.isConnected(u.id)) {
      return _fail(_Step.list,
          'The connection to ${u.label} was lost. Connect and try again.');
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _old = u.label;
      _new = unitDisplayName(unitWireName(name));
      _error = null;
      _step = _Step.saving;
    });
    // The unit is already saving: this carries on if the sheet is closed.
    final res = await renamer.rename(u, name);
    if (!mounted) return;
    if (!res.confirmed) {
      return _fail(
          _Step.connected,
          "The unit didn't confirm the new name. Keep it on and close, "
          'then try again.');
    }
    HapticFeedback.mediumImpact();
    setState(() {
      _synced = res.synced;
      _step = _Step.done;
    });
  }

  void _close() => Navigator.of(context).pop();

  // ── drawing ──────────────────────────────────────────────────────────────

  bool get _dark => PlanTones.dark(context);
  Color get _ink => _dark ? const Color(0xFFF4EFEA) : const Color(0xFF1A1A1A);
  Color get _muted => _dark ? const Color(0xFFC0B7AE) : const Color(0xFF5C5650);
  Color get _line => _dark
      ? const Color.fromRGBO(244, 239, 234, .12)
      : const Color.fromRGBO(26, 26, 26, .1);

  @override
  Widget build(BuildContext context) {
    // Keeps the search and the connected units' signal alive throughout.
    final nearby = ref.watch(nearbyUnitsProvider);
    final body = switch (_step) {
      _Step.scan => _scan(),
      _Step.list => _list(nearby),
      _Step.connecting => _wait(
          'Connecting to ${_unit?.label ?? 'the unit'}', 'One moment',
          cancel: true),
      _Step.connected => _rename(),
      _Step.saving =>
        _wait('Saving the name on $_old', 'Waiting for the unit to confirm'),
      _Step.done => _done(),
    };
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(20, widget.grab ? 16 : 24, 20, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.grab)
              Center(
                child: Container(
                  width: 40,
                  height: 4.5,
                  margin: const EdgeInsets.only(bottom: 16),
                  decoration: BoxDecoration(
                    color: _dark ? const Color(0xFF31383D) : _line,
                    borderRadius: BorderRadius.circular(99),
                  ),
                ),
              ),
            Flexible(
              child: SingleChildScrollView(
                child: AnimatedSize(
                  duration: const Duration(milliseconds: 200),
                  alignment: Alignment.topCenter,
                  child: KeyedSubtree(key: ValueKey(_step), child: body),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _col(List<Widget> children) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      );

  Widget _title(String text, {bool dot = false}) => Row(
        children: [
          if (dot)
            Container(
              width: 9,
              height: 9,
              margin: const EdgeInsets.only(right: 8),
              decoration: const BoxDecoration(
                  shape: BoxShape.circle, color: Color(0xFF4CAF7D)),
            ),
          Expanded(
            child: Text(text,
                style: TextStyle(
                    fontSize: 17, fontWeight: FontWeight.w700, color: _ink)),
          ),
        ],
      );

  Widget _sub(String text, {double bottom = 12}) => Padding(
        padding: EdgeInsets.only(top: 6, bottom: bottom),
        child: Text(text,
            style: TextStyle(fontSize: 13, height: 1.4, color: _muted)),
      );

  Widget _center(String text) => Text(text,
      textAlign: TextAlign.center,
      style: TextStyle(fontSize: 12, color: _muted));

  Widget _problem() => _error == null
      ? const SizedBox.shrink()
      : Semantics(
          liveRegion: true,
          child: Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(
              _error!,
              style: TextStyle(
                fontSize: 13,
                height: 1.35,
                fontWeight: FontWeight.w600,
                color: _dark ? const Color(0xFFF0A08C) : const Color(0xFFB3402A),
              ),
            ),
          ),
        );

  /// `.skiplink`
  Widget _link(String text, VoidCallback onTap) => Semantics(
        button: true,
        label: text,
        excludeSemantics: true,
        child: PlanPress(
          onTap: onTap,
          child: SizedBox(
            height: 46,
            child: Center(
              child: Text(text,
                  style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: _muted)),
            ),
          ),
        ),
      );

  /// `.btn.ghost`
  Widget _ghost(String text, VoidCallback onTap) => Semantics(
        button: true,
        label: text,
        excludeSemantics: true,
        child: PlanPress(
          onTap: onTap,
          child: Container(
            height: 50,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: _ink.withValues(alpha: .05)),
            ),
            child: Text(text,
                style: TextStyle(
                    fontSize: 15, fontWeight: FontWeight.w700, color: _ink)),
          ),
        ),
      );

  Widget _scan() => _col([
        _title('Find units nearby'),
        _sub('Keep the unit switched on and close to this phone.'),
        const Center(child: _Radar()),
        _center('Looking for units'),
        const SizedBox(height: 8),
        _link('Cancel', _close),
      ]);

  Widget _wait(String title, String note, {bool cancel = false}) => _col([
        _title(title),
        const SizedBox(height: 18),
        const Center(
          child: SizedBox(
            width: 44,
            height: 44,
            child: CircularProgressIndicator(
                strokeWidth: 3, color: PlanTones.copper),
          ),
        ),
        const SizedBox(height: 10),
        _center(note),
        const SizedBox(height: 12),
        if (cancel) _link('Cancel', _close),
      ]);

  Widget _list(List<NearbyUnit> nearby) {
    final byId = {for (final u in nearby) u.id: u};
    // nearest first; later finds join at the end
    final fresh = nearby.where((u) => !_order.contains(u.id)).toList()
      ..sort((a, b) => b.rssi - a.rssi);
    _order.addAll(fresh.map((u) => u.id));
    final rows = [
      for (final id in _order)
        if (byId[id] != null) byId[id]!
    ];
    return _col([
      _title('Units nearby'),
      _sub(
          rows.isEmpty
              ? 'No unit answered. Switch it on and search again.'
              : 'Pick the unit to rename. The nearest is at the top.',
          bottom: 14),
      _problem(),
      for (final u in rows) _row(u),
      const SizedBox(height: 4),
      _ghost('Search again', () => setState(_startScan)),
      _link('Cancel', _close),
    ]);
  }

  Widget _row(NearbyUnit u) {
    final me = u.id == widget.deviceId;
    final note = [
      if (u.mac.isNotEmpty) u.mac,
      if (me) 'this unit',
      if (u.busy) 'in a session',
    ].join(' · ');
    return Container(
      constraints: const BoxConstraints(minHeight: 66),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: me ? PlanTones.copper : _line),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(u.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: _ink)),
                if (note.isNotEmpty)
                  Text(note,
                      style: TextStyle(
                          fontSize: 11.5,
                          fontFamily: 'monospace',
                          color: _ink.withValues(alpha: .75))),
              ],
            ),
          ),
          const SizedBox(width: 10),
          _Bars(u.rssi, off: _line),
          const SizedBox(width: 10),
          Semantics(
            button: true,
            enabled: !u.busy,
            label: 'Connect ${u.label}',
            excludeSemantics: true,
            child: Opacity(
              opacity: u.busy ? .45 : 1,
              child: PlanPress(
                scale: .95,
                onTap: () => _connect(u),
                child: Container(
                  height: 44,
                  alignment: Alignment.center,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(13),
                    border: me ? null : Border.all(color: _line),
                    gradient: me
                        ? const LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [
                              Color(0xFFDEB393),
                              Color(0xFFC69E83),
                              Color(0xFFB27D5C),
                            ],
                          )
                        : null,
                  ),
                  child: Text('Connect',
                      style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: me ? PlanTones.copperText : _ink)),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _rename() {
    final u = _unit!;
    OutlineInputBorder border(Color c) => OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: c),
        );
    return _col([
      _title('Connected to ${u.label}', dot: true),
      u.mac.isEmpty ? const SizedBox(height: 14) : _sub(u.mac, bottom: 14),
      Text('New name',
          style: TextStyle(
              fontSize: 12, fontWeight: FontWeight.w700, color: _muted)),
      const SizedBox(height: 6),
      TextField(
        controller: _name,
        autofocus: true,
        autocorrect: false,
        enableSuggestions: false,
        textInputAction: TextInputAction.done,
        inputFormatters: [LengthLimitingTextInputFormatter(kUnitNameMax)],
        onChanged: (_) {
          if (_error != null) setState(() => _error = null);
        },
        onSubmitted: (_) => _save(),
        style: TextStyle(fontSize: 16, color: _ink),
        decoration: InputDecoration(
          isDense: true,
          filled: true,
          fillColor: _dark ? const Color(0xFF212C33) : PlanTones.warmFill,
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
          border: border(_line),
          enabledBorder: border(_line),
          focusedBorder: border(PlanTones.copper),
        ),
      ),
      const SizedBox(height: 9),
      Text(
        'Up to $kUnitNameMax characters: letters, numbers, spaces and '
        ". & ' -. Leave it blank for the default name.",
        style: TextStyle(fontSize: 12, height: 1.4, color: _muted),
      ),
      const SizedBox(height: 12),
      _problem(),
      PlanPrimaryButton(label: 'Save name', onTap: _save),
      _link('Cancel', _close),
    ]);
  }

  Widget _done() => _col([
        const SizedBox(height: 10),
        Center(
          child: Container(
            width: 58,
            height: 58,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: _dark
                  ? const Color(0xFF223A37)
                  : const Color.fromRGBO(76, 175, 125, .16),
            ),
            child: const Icon(Icons.check_rounded,
                size: 32, color: Color(0xFF4CAF7D)),
          ),
        ),
        const SizedBox(height: 10),
        Semantics(
          liveRegion: true,
          child: Text('Name changed',
              textAlign: TextAlign.center,
              style: TextStyle(
                  fontSize: 18, fontWeight: FontWeight.w700, color: _ink)),
        ),
        const SizedBox(height: 6),
        Text.rich(
          TextSpan(children: [
            TextSpan(text: '$_old is now '),
            TextSpan(
                text: _new,
                style: const TextStyle(fontWeight: FontWeight.w700)),
            const TextSpan(text: '. The unit confirmed it.'),
            if (!_synced)
              const TextSpan(
                  text: "\nYour organization's unit list couldn't be updated. "
                      'When you are online, rename it in Unit Center.'),
          ]),
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 13, height: 1.4, color: _muted),
        ),
        const SizedBox(height: 14),
        PlanPrimaryButton(label: 'Done', onTap: _close),
        const SizedBox(height: 12),
      ]);
}

/// `.lk-bars`: four rising bars, copper for the ones lit.
class _Bars extends StatelessWidget {
  final int rssi;
  final Color off;
  const _Bars(this.rssi, {required this.off});

  @override
  Widget build(BuildContext context) {
    final n = rssi >= -55 ? 4 : (rssi >= -65 ? 3 : (rssi >= -75 ? 2 : 1));
    return Semantics(
      label: 'Signal $n of 4',
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (var i = 1; i <= 4; i++)
            Container(
              width: 3,
              height: 4.0 + i * 3,
              margin: EdgeInsets.only(left: i == 1 ? 0 : 2),
              decoration: BoxDecoration(
                color: i <= n ? PlanTones.copper : off,
                borderRadius: BorderRadius.circular(1),
              ),
            ),
        ],
      ),
    );
  }
}

/// `.radar`: a dashed ring with a copper sweep and three blips.
class _Radar extends StatefulWidget {
  const _Radar();

  @override
  State<_Radar> createState() => _RadarState();
}

class _RadarState extends State<_Radar> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 1600))
    ..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Container(
        width: 128,
        height: 128,
        margin: const EdgeInsets.symmetric(vertical: 14),
        child: CustomPaint(
          painter: _RadarPainter(
            _c,
            PlanTones.dark(context)
                ? const Color.fromRGBO(244, 239, 234, .2)
                : const Color.fromRGBO(26, 26, 26, .15),
          ),
        ),
      );
}

class _RadarPainter extends CustomPainter {
  final Animation<double> t;
  final Color line;
  _RadarPainter(this.t, this.line) : super(repaint: t);

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.width / 2;
    final rect = Rect.fromCircle(center: c, radius: r);
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..shader = SweepGradient(
          colors: const [
            Color.fromRGBO(198, 158, 131, .55),
            Color.fromRGBO(198, 158, 131, 0),
            Color.fromRGBO(198, 158, 131, 0),
          ],
          stops: const [0, 65 / 360, 1],
          transform: GradientRotation(t.value * 2 * math.pi - math.pi / 2),
        ).createShader(rect),
    );
    final ring = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..color = line;
    const n = 60;
    for (var i = 0; i < n; i++) {
      canvas.drawArc(rect.deflate(.75), i * 2 * math.pi / n, math.pi / n * 1.1,
          false, ring);
    }
    const blips = [(.62, .30, 0.0), (.24, .56, .31), (.68, .72, .56)];
    for (final (x, y, d) in blips) {
      final k = (math.sin(((t.value - d) % 1) * 2 * math.pi) + 1) / 2;
      canvas.drawCircle(
        Offset(size.width * x + 4, size.height * y + 4),
        4,
        Paint()..color = PlanTones.copperDeep.withValues(alpha: .2 + .8 * k),
      );
    }
  }

  @override
  bool shouldRepaint(_RadarPainter old) => old.line != line;
}
