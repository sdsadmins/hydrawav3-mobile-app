import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/constants/ble_constants.dart';
import '../../../../core/router/route_names.dart';
import '../../../ble/data/ble_repository.dart';
import '../../../ble/data/unit_names.dart';
import '../../../ble/presentation/providers/auto_connect_provider.dart';
import '../../../ble/presentation/providers/ble_scan_provider.dart';
import '../../../session/domain/session_model.dart';
import '../../../session/presentation/providers/session_target_provider.dart';
import 'ref_palette.dart';
import 'session_plan_widgets.dart';

/// University-only "Your other units" scan/connect section — reuses the SAME
/// BLE providers as the standard device manager (`startScanProvider`,
/// `bleScanResultsProvider`, `bleRepositoryProvider.connectDevice`,
/// `bleConnectingIdsProvider`), so scanning and connecting behave identically.
/// Styled in the copper handoff design. BLE-only (WiFi has no local scan).
class ScanUnitsSection extends ConsumerWidget {
  const ScanUnitsSection({super.key});

  Future<void> _connect(
    BuildContext context,
    WidgetRef ref,
    ScanResult result,
    String name,
  ) async {
    final id = result.device.remoteId.str;
    final connecting = ref.read(bleConnectingIdsProvider);
    if (connecting.contains(id)) return;

    ref.read(bleConnectingIdsProvider.notifier).state = {...connecting, id};
    final messenger = ScaffoldMessenger.of(context);
    try {
      final ok =
          await ref.read(bleRepositoryProvider).connectDevice(result.device);
      messenger.showSnackBar(
        SnackBar(
          content:
              Text(ok ? 'Connected to $name' : 'Failed to connect to $name'),
        ),
      );
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Connect failed: $e')));
    } finally {
      final cur = ref.read(bleConnectingIdsProvider);
      ref.read(bleConnectingIdsProvider.notifier).state = {...cur}..remove(id);
    }
  }

  String? _nameOf(WidgetRef ref, ScanResult r) {
    final n = unitDisplayName(ref
        .read(unitNameStoreProvider)
        .resolve(r.device.remoteId.str, r.device.platformName));
    return n.isEmpty ? null : n;
  }

  /// Hydrawav-only filter + de-dupe, mirroring the standard device manager.
  List<ScanResult> _visible(List<ScanResult> list) {
    final byId = <String, ScanResult>{};
    for (final r in list) {
      byId.putIfAbsent(r.device.remoteId.str, () => r);
    }
    const expected = BleConstants.preferredServiceUuid;
    if (expected == null || expected.isEmpty) return byId.values.toList();
    final target = BleConstants.normalizeUuid(expected);
    return byId.values.where((r) {
      return r.advertisementData.serviceUuids
          .any((u) => BleConstants.normalizeUuid(u.str) == target);
    }).toList();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = RefPalette.of(context);
    // Scan is a Bluetooth concept — hidden in WiFi mode (parity with the ref).
    if (ref.watch(sessionTargetProvider).transport != SessionTransport.ble) {
      return const SizedBox.shrink();
    }

    final scanAsync = ref.watch(bleScanResultsProvider);
    final connectingIds = ref.watch(bleConnectingIdsProvider);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // eyebrow + Scan button.
        Padding(
          padding: const EdgeInsets.fromLTRB(2, 12, 2, 0),
          child: Row(
            children: [
              const Expanded(child: PlanEyebrow('Your other units')),
              _ScanPill(onTap: () => ref.read(startScanProvider)()),
            ],
          ),
        ),
        scanAsync.when(
          loading: () => _hint(p, 'Scanning…'),
          error: (e, _) => _hint(p, 'Scan error: $e'),
          data: (list) {
            final visible = _visible(list);
            if (visible.isEmpty) {
              return _hint(
                p,
                'No units found yet. Tap Scan and make sure your unit is on.',
              );
            }
            return Column(
              children: [
                for (final r in visible)
                  _AvailRow(
                    palette: p,
                    name: _nameOf(ref, r) ?? 'Unknown unit',
                    mac: r.device.remoteId.str,
                    connecting: connectingIds.contains(r.device.remoteId.str),
                    onConnect: () => _connect(
                      context,
                      ref,
                      r,
                      _nameOf(ref, r) ?? 'unit',
                    ),
                  ),
              ],
            );
          },
        ),
        const SizedBox(height: 6),
        // "＋ Add a new unit · Unit Center" — moved here from the header.
        _AddUnitButton(
          palette: p,
          onTap: () => context.push(RoutePaths.deviceRegister),
        ),
      ],
    );
  }

  Widget _hint(RefPalette p, String text) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Text(
          text,
          style: TextStyle(fontSize: 12, height: 1.4, color: p.ink3),
        ),
      );
}

/// `.ry-ses-link.add` — "+ Add a new unit · Unit Center" as a copper link.
class _AddUnitButton extends StatelessWidget {
  final RefPalette palette;
  final VoidCallback onTap;
  const _AddUnitButton({required this.palette, required this.onTap});

  @override
  Widget build(BuildContext context) {
    // v7 `.ry-ses-link.add`: 12/700 #C8A187
    final link = PlanTones.dark(context)
        ? const Color(0xFFC8A187)
        : const Color(0xFFB98457);
    return PlanPress(
      onTap: onTap,
      scale: .97,
      child: SizedBox(
        height: 44,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.add_rounded, size: 14, color: link),
            const SizedBox(width: 4),
            Text(
              'Add a new unit · Unit Center',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: link,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// An available (offline) unit row with a Connect button — reference `avail`.
class _AvailRow extends StatelessWidget {
  final RefPalette palette;
  final String name;
  final String mac;
  final bool connecting;
  final VoidCallback onConnect;
  const _AvailRow({
    required this.palette,
    required this.name,
    required this.mac,
    required this.connecting,
    required this.onConnect,
  });

  @override
  Widget build(BuildContext context) {
    final p = palette;
    final dark = PlanTones.dark(context);
    // v7 `.ry-ses-card.ry-ses-other`: #1C1F26, 2px copper .3 ring,
    // radius 18, a soft copper glow, padding 11/12 (70 tall).
    Widget shell(Widget child) => dark
        ? Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            decoration: BoxDecoration(
              color: const Color(0xFF1C1F26),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                  color: const Color.fromRGBO(192, 157, 132, .3), width: 2),
              boxShadow: const [
                BoxShadow(
                  color: Color.fromRGBO(192, 157, 132, .35),
                  blurRadius: 24,
                  spreadRadius: -6,
                ),
              ],
            ),
            child: child,
          )
        : PlanCard(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            child: child,
          );
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: shell(Row(
        children: [
          Container(
            width: 36,
            height: 36,
            alignment: Alignment.center,
            // `.ry-ses-tile.o`: 36, #15171C, radius 12
            decoration: BoxDecoration(
              color: dark ? const Color(0xFF15171C) : PlanTones.fill(context),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(Icons.sensors_rounded,
                size: 18,
                color: dark ? const Color(0xFFAFA8A1) : PlanTones.sub(context)),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: dark ? const Color(0xFFF4EFEA) : p.ink,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  '$mac · last seen offline',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 12,
                      color: dark
                          ? const Color(0xFFAFA8A1)
                          : PlanTones.sub(context)),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          // `.ry-ses-cbtn` — CONNECT.
          PlanPress(
            onTap: connecting ? null : onConnect,
            scale: .94,
            // `.ry-ses-cbtn`: a 44px pill, 1px #9A9188
            child: SizedBox(
              height: 44,
              child: Center(
                child: Container(
                  height: 44,
                  constraints: const BoxConstraints(minWidth: 82),
                  alignment: Alignment.center,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                        color: dark
                            ? const Color(0xFF9A9188)
                            : const Color.fromRGBO(26, 26, 26, .18)),
                  ),
                  child: connecting
                      ? SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            valueColor: AlwaysStoppedAnimation<Color>(
                                dark ? const Color(0xFFE2C0A2) : p.copperInk),
                          ),
                        )
                      : Text(
                          'CONNECT',
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w800,
                            letterSpacing: .525,
                            color: dark ? const Color(0xFFC0B7AE) : p.ink2,
                          ),
                        ),
                ),
              ),
            ),
          ),
        ],
      )),
    );
  }
}

/// v7 `.ry-ses-spill`: SCAN, 30 tall, 2px #9A9188 ring (44px tap box).
class _ScanPill extends StatelessWidget {
  final VoidCallback onTap;
  const _ScanPill({required this.onTap});

  @override
  Widget build(BuildContext context) {
    final dark = PlanTones.dark(context);
    final fg = dark ? const Color(0xFFC0B7AE) : const Color(0xFF5C5650);
    return Semantics(
      button: true,
      label: 'Scan for units',
      excludeSemantics: true,
      child: PlanPress(
        onTap: onTap,
        scale: .94,
        child: SizedBox(
          height: 44,
          child: Center(
            widthFactor: 1,
            child: Container(
              height: 30,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: dark
                      ? const Color(0xFF9A9188)
                      : const Color.fromRGBO(26, 26, 26, .2),
                  width: 2,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.radar_rounded, size: 13, color: fg),
                  const SizedBox(width: 5),
                  Text(
                    'SCAN',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      letterSpacing: .55,
                      color: fg,
                    ),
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

/// Test hook: one "Your other units" row, as the scan list draws it.
@visibleForTesting
Widget debugOtherUnitRow(BuildContext context,
        {String name = 'Unit 6',
        String mac = '48:CA:43:6C:A3:DC',
        bool connecting = false}) =>
    _AvailRow(
      palette: RefPalette.of(context),
      name: name,
      mac: mac,
      connecting: connecting,
      onConnect: () {},
    );
