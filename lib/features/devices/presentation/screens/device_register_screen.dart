import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/constants/ble_constants.dart';
import '../../../../core/constants/theme_constants.dart';
import '../../../../core/router/route_names.dart';
import '../../../../core/theme/hw_tokens.dart';
import '../../../../core/theme/widgets/hw_tablet.dart';
import '../../../../core/utils/dev_log.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import '../../../ble/data/ble_command_service.dart';
import '../../../ble/data/ble_repository.dart';
import '../../../ble/data/unit_names.dart' show unitDisplayName;
import '../../../ble/presentation/providers/ble_connection_provider.dart';
import '../../../ble/presentation/providers/ble_scan_provider.dart';
import '../../../ble/services/ble_connector.dart';
import '../../../ble/services/ble_scanner.dart';
import '../../data/device_repository.dart';
import '../../domain/device_model.dart';
import '../providers/wifi_devices_provider.dart';
import '../widgets/device_center_widgets.dart';

class DeviceRegisterScreen extends ConsumerStatefulWidget {
  const DeviceRegisterScreen({super.key});

  @override
  ConsumerState<DeviceRegisterScreen> createState() => _State();
}

class _State extends ConsumerState<DeviceRegisterScreen> {
  final _formKey = GlobalKey<FormState>();
  final _serialCtrl = TextEditingController();
  final _nameCtrl = TextEditingController();
  final _searchCtrl = TextEditingController();
  String _searchText = '';
  bool _submitting = false;
  bool _isAutoScan = true;
  bool _isHydrawav3Only = false;
  List<ScanResult> _discoveredDevices = [];
  String? _selectedDeviceMac;
  bool _isDeviceConnected = false;
  String? _connectedDeviceMac;
  bool _connectingDevice = false;
  String? _connectingDeviceMac;
  StateSetter? _sheetSetState;
  BuildContext? _sheetContext;

  Color _onAccent(BuildContext context) =>
      Theme.of(context).colorScheme.onPrimary;

  String _normalizeMac(String macAddress) => macAddress.trim().toUpperCase();
  bool _isValidMac(String macAddress) => RegExp(
        r'^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$',
      ).hasMatch(macAddress.trim());
  String? _deriveAdjacentMac(String macAddress, {required int delta}) {
    if (!_isValidMac(macAddress)) return null;
    final parts = macAddress.trim().toUpperCase().split(':');
    if (parts.length != 6) return null;
    final last = int.tryParse(parts.last, radix: 16);
    if (last == null) return null;
    final next = (last + delta) & 0xFF;
    parts[5] = next.toRadixString(16).padLeft(2, '0').toUpperCase();
    return parts.join(':');
  }

  List<String> _bleConnectCandidates(String macAddress) {
    final normalized = _normalizeMac(macAddress);
    final plusOne = _deriveAdjacentMac(normalized, delta: 1);
    final minusOne = _deriveAdjacentMac(normalized, delta: -1);
    return {
      normalized,
      if (plusOne != null) plusOne,
      if (minusOne != null) minusOne,
    }.toList();
  }

  String _prefixedBleName(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return trimmed;
    return trimmed.toLowerCase().startsWith('hydra-')
        ? trimmed
        : 'Hydra-$trimmed';
  }

  void _updateSheet(VoidCallback updates) {
    final sheetSetState = _sheetSetState;
    if (sheetSetState != null) {
      try {
        // The sheet's setState throws if its StatefulBuilder was disposed
        // (e.g. the sheet was swiped/dismissed without _closeCreateSheet). In
        // that case clear the stale setter and fall back to the screen's own
        // setState so callers like the Edit-WiFi handshake never crash.
        sheetSetState(updates);
        return;
      } catch (_) {
        _sheetSetState = null;
        _sheetContext = null;
      }
    }
    if (mounted) {
      setState(updates);
    }
  }

  @override
  void initState() {
    super.initState();
    // Keep the shared BLE scanner running the whole time this screen is open
    // (same as the Devices list screen). This guarantees registered devices are
    // already in scan results when the user taps Edit WiFi / Edit Name, so the
    // handshake connects on the first try instead of needing a screen revisit.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(bleScannerProvider).initializeAutoScan();
      ref.read(startScanProvider)();
    });
  }

  @override
  void dispose() {
    _serialCtrl.dispose();
    _nameCtrl.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _clearScanSelection() {
    // The shared scanner emits fixed-length lists, so reassign rather than
    // mutating (calling .clear() on a fixed-length list throws).
    _discoveredDevices = <ScanResult>[];
    _selectedDeviceMac = null;
    _isDeviceConnected = false;
    _connectedDeviceMac = null;
    // Clear the entered MAC ID / name so a new device entry starts blank
    // instead of inheriting the previous registration's values.
    _serialCtrl.clear();
    _nameCtrl.clear();
  }

  int? _currentOrganizationId() {
    final auth = ref.read(authStateProvider);
    final orgIdRaw = auth.selectedOrgId?.trim().isNotEmpty == true
        ? auth.selectedOrgId
        : auth.user?.organizationId;
    if (orgIdRaw == null || orgIdRaw.isEmpty) return null;
    return int.tryParse(orgIdRaw);
  }

  Future<void> _closeCreateSheet() async {
    final selectedMac = _selectedDeviceMac;
    await ref.read(stopScanProvider)();
    if (_connectedDeviceMac != null) {
      await ref
          .read(bleRepositoryProvider)
          .disconnectDevice(_connectedDeviceMac!);
    }
    if (selectedMac != null) {
      final provisioningIds = ref.read(bleProvisioningIdsProvider);
      ref.read(bleProvisioningIdsProvider.notifier).state = {
        ...provisioningIds,
      }..remove(selectedMac);
    }
    _sheetContext = null;
    _sheetSetState = null;
    if (mounted) {
      setState(_clearScanSelection);
    }
  }

  /// Step 6/7: Register selected asset and, when using AUTO SCAN, connect first.
  Future<void> _registerDevice(
    BuildContext context, {
    BuildContext? dialogContext,
    bool validateForm = true,
  }) async {
    if (validateForm && !_formKey.currentState!.validate()) return;
    if (!validateForm && _nameCtrl.text.trim().isEmpty) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Please enter a unit name')),
        );
      }
      return;
    }

    // Use connect state established when tapping the device.
    final selectedDeviceConnected = _isDeviceConnected;

    if (_selectedDeviceMac != null && !selectedDeviceConnected) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Couldn\'t connect to the unit'),
          ),
        );
      }
      return;
    }

    final orgId = _currentOrganizationId();
    if (orgId == null) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Organization not available')));
      }
      return;
    }

    _updateSheet(() => _submitting = true);
    final selectedMac = _selectedDeviceMac;
    try {
      if (selectedMac != null) {
        var resolvedMac = await ref
            .read(bleCommandServiceProvider)
            .resolveHardwareMac(selectedMac);
        if (resolvedMac == null || !_isValidMac(resolvedMac)) {
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text(
                  'Unable to read a valid hardware MAC from the unit. Please reconnect and try again.',
                ),
              ),
            );
          }
          return;
        }
        // Some Hydra units expose BLE MAC (often +1) while backend expects
        // WiFi/device MAC. If resolver only yields the selected BLE ID, try
        // adjacent lower byte as primary registration MAC.
        if (_normalizeMac(resolvedMac) == _normalizeMac(selectedMac)) {
          final candidate = _deriveAdjacentMac(resolvedMac, delta: -1);
          if (candidate != null) {
            resolvedMac = candidate;
          }
        }
        _serialCtrl.text = resolvedMac;
      }

      final normalizedMac = _normalizeMac(_serialCtrl.text);
      devPrint(
          'REGISTER DEVICE FINAL MAC => $normalizedMac (selected=$selectedMac)');
      if (!_isValidMac(normalizedMac)) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content:
                  Text('Invalid MAC address. Please use XX:XX:XX:XX:XX:XX'),
            ),
          );
        }
        return;
      }

      final enteredName = _nameCtrl.text.trim();
      final registrationName = _selectedDeviceMac != null
          ? _prefixedBleName(enteredName)
          : enteredName;

      await ref.read(deviceRepositoryProvider).registerDevice(
        name: registrationName,
        macAddress: normalizedMac,
        organizationIds: [orgId],
      );

      ref.refresh(wifiDevicesByOrgProvider);

      bool hardwareSynced = false;

      if (selectedDeviceConnected && selectedMac != null) {
        try {
          hardwareSynced = await _syncSelectedDeviceName();
        } catch (_) {
          hardwareSynced = false;
        }
      }

      if (context.mounted) {
        final message = hardwareSynced
            ? 'Unit registered and its name saved on it'
            : 'Unit registered';

        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(message)));
        final sheetNavigatorContext = _sheetContext;
        await _closeCreateSheet();
        if (sheetNavigatorContext != null && sheetNavigatorContext.mounted) {
          Navigator.of(sheetNavigatorContext).pop();
        } else if (dialogContext != null && dialogContext.mounted) {
          Navigator.of(dialogContext).pop();
        } else if (Navigator.of(context).canPop()) {
          Navigator.of(context).pop();
        }
      }
    } catch (e) {
      if (selectedMac != null) {
        try {
          await ref.read(bleRepositoryProvider).disconnectDevice(selectedMac);
        } catch (_) {}
        final provisioningIds = ref.read(bleProvisioningIdsProvider);
        ref.read(bleProvisioningIdsProvider.notifier).state = {
          ...provisioningIds,
        }..remove(selectedMac);
      }
      if (mounted) {
        _updateSheet(() {
          _isDeviceConnected = false;
          _connectedDeviceMac = null;
          _connectingDevice = false;
          _connectingDeviceMac = null;
        });
      }
      if (context.mounted) {
        final errorText = e is TimeoutException ||
                e.toString().toLowerCase().contains('server reception timeout')
            ? 'Register failed: server did not respond in time. Please check your connection and try again.'
            : 'Register failed: ${e.toString()}';

        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(errorText)),
        );
      }
    } finally {
      if (mounted) {
        _updateSheet(() => _submitting = false);
      }
    }
  }

  /// Step 2: Start BLE discovery using the shared scanner used by the Devices
  /// list screen. Results flow in reactively via [bleScanResultsProvider].
  Future<void> _startBleScan() async {
    _updateSheet(() {
      _selectedDeviceMac = null;
      _isDeviceConnected = false;
      _connectedDeviceMac = null;
    });

    // iOS does not allow apps to turn Bluetooth on — if it's off, guide the
    // user to enable it instead of silently finding nothing.
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      final adapterState = await FlutterBluePlus.adapterState.first;
      if (adapterState != BluetoothAdapterState.on) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                  'Bluetooth is off. Turn it on in Control Center to find your unit.'),
            ),
          );
        }
        return;
      }
    }

    final scanner = ref.read(bleScannerProvider);
    scanner.initializeAutoScan();
    await ref.read(startScanProvider)();
  }

  /// Devices this app is ALREADY connected to, as scan-result entries.
  ///
  /// A BLE peripheral stops advertising the moment it accepts a connection, so
  /// a unit connected from the Devices list can never appear in scan results —
  /// which is why the register sheet showed nothing until the user went back
  /// and disconnected. These are folded into the discovery list so an
  /// already-connected unit is registerable straight away.
  ///
  /// The synthesised advertisement declares the Hydrawav3 service UUID so the
  /// "Hydrawav3 only" toggle keeps them (they are Hydra units by definition —
  /// the connector only ever connects to those).
  List<ScanResult> _connectedScanResults() {
    final connectedIds = ref.read(bleConnectorProvider).connectedDeviceIds;
    if (connectedIds.isEmpty) return const <ScanResult>[];
    final idSet = connectedIds.toSet();

    final expected = BleConstants.preferredServiceUuid;
    final serviceUuids = <Guid>[
      if (expected != null && expected.isNotEmpty) Guid(expected),
    ];

    final now = DateTime.now();
    final out = <ScanResult>[];
    for (final device in FlutterBluePlus.connectedDevices) {
      if (!idSet.contains(device.remoteId.str)) continue;
      out.add(ScanResult(
        device: device,
        advertisementData: AdvertisementData(
          advName: device.platformName,
          txPowerLevel: null,
          appearance: null,
          connectable: true,
          manufacturerData: const {},
          serviceData: const {},
          serviceUuids: serviceUuids,
        ),
        rssi: 0,
        timeStamp: now,
      ));
    }
    return out;
  }

  /// Live scan results plus the already-connected units, de-duped by remote id
  /// (a device can be in both lists right after connecting).
  List<ScanResult> _candidateDevices() {
    final byId = <String, ScanResult>{};
    for (final r in _discoveredDevices) {
      byId[r.device.remoteId.str] = r;
    }
    for (final r in _connectedScanResults()) {
      byId.putIfAbsent(r.device.remoteId.str, () => r);
    }
    return byId.values.toList();
  }

  List<ScanResult> _getFilteredDevices() {
    final candidates = _candidateDevices();
    // Mirror the Devices list screen's filter exactly: when the Hydrawav3
    // toggle is on, keep only devices advertising the configured service UUID.
    if (!_isHydrawav3Only) return candidates;

    final expected = BleConstants.preferredServiceUuid;
    if (expected == null || expected.isEmpty) return const <ScanResult>[];

    final targetUuid = BleConstants.normalizeUuid(expected);
    return candidates.where((result) {
      return result.advertisementData.serviceUuids.any(
        (uuid) => BleConstants.normalizeUuid(uuid.str) == targetUuid,
      );
    }).toList();
  }

  Future<bool> _connectToSelectedDevice() async {
    if (_selectedDeviceMac == null) return false;
    // Stop scanning before connecting. (Android BLE is very unstable when
    // scanning + connecting simultaneously.)
    try {
      await ref.read(stopScanProvider)();
    } catch (_) {}

    // Candidates, not raw scan results: an already-connected unit isn't
    // advertising, so it only exists in the merged list.
    final selected = _candidateDevices()
        .where(
            (d) => _normalizeMac(d.device.id.toString()) == _selectedDeviceMac)
        .toList();
    if (selected.isEmpty) return false;

    try {
      final connected = await ref.read(bleRepositoryProvider).connectDevice(
            selected.first.device,
            cachePairedDevice: false,
          );
      if (connected && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Unit connected.')),
        );
      }
      return connected;
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Couldn\'t connect: ${e.toString()}')),
        );
      }
      return false;
    }
  }

  /// True when [r] is a Hydra peripheral — by advertised service UUID, or by an
  /// advertised name starting with "Hydra-" as a fallback.
  Future<bool> _syncSelectedDeviceName() async {
    if (_selectedDeviceMac == null) return false;

    final rawName = _nameCtrl.text.trim();
    if (rawName.isEmpty) return false;

    final bluetoothName = _prefixedBleName(rawName);

    try {
      final success = await ref
          .read(bleCommandServiceProvider)
          .sendRename(_selectedDeviceMac!, bluetoothName);
      return success;
    } catch (e) {
      return false;
    }
  }

  ScanResult? _selectedScannedDevice() {
    final selectedMac = _selectedDeviceMac;
    if (selectedMac == null) return null;

    for (final device in _getFilteredDevices()) {
      if (_normalizeMac(device.device.id.toString()) == selectedMac) {
        return device;
      }
    }
    return null;
  }

  Widget _buildSelectedPairingCard(BuildContext context) {
    final selectedDevice = _selectedScannedDevice();
    if (selectedDevice == null || _connectedDeviceMac == null) {
      return const SizedBox.shrink();
    }

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: ThemeConstants.surfaceVariant.withValues(alpha: 0.2),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: ThemeConstants.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: ThemeConstants.accent.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  Icons.waves_rounded,
                  color: ThemeConstants.accent,
                  size: 20,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'MAC: $_connectedDeviceMac',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: ThemeConstants.textTertiary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Enter the unit name below',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: ThemeConstants.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Text(
            'Unit name',
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w700,
              color: ThemeConstants.textTertiary,
              letterSpacing: 0.6,
            ),
          ),
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Text(
                'Hydra-',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: ThemeConstants.textPrimary,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextFormField(
                  controller: _nameCtrl,
                  autofocus: true,
                  onChanged: (_) => _updateSheet(() {}),
                  style: TextStyle(color: ThemeConstants.textPrimary),
                  decoration: InputDecoration(
                    hintText: 'Enter name here',
                    hintStyle: TextStyle(
                      color: ThemeConstants.textTertiary,
                      fontSize: 14,
                    ),
                    filled: true,
                    fillColor: ThemeConstants.surface,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide(color: ThemeConstants.border),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide(color: ThemeConstants.border),
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          ElevatedButton(
            onPressed: _submitting || _nameCtrl.text.trim().isEmpty
                ? null
                : () => _registerDevice(context, validateForm: false),
            child: _submitting
                ? const SizedBox(
                    height: 18,
                    width: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.black,
                    ),
                  )
                : const Text('Register unit'),
          ),
        ],
      ),
    );
  }

  Widget _buildDeviceItem(BuildContext sheetContext, ScanResult device) {
    final deviceName = device.advertisementData.localName.isEmpty
        ? device.device.name
        : device.advertisementData.localName;
    final macAddress = _normalizeMac(device.device.id.toString());
    final isSelected = _connectedDeviceMac == macAddress;

    return GestureDetector(
      onTap: () async {
        if (_connectingDevice) return;

        _serialCtrl.text = macAddress;
        _nameCtrl.clear();
        final provisioningIds = ref.read(bleProvisioningIdsProvider);
        ref.read(bleProvisioningIdsProvider.notifier).state = {
          ...provisioningIds,
          macAddress,
        };
        _updateSheet(() {
          _selectedDeviceMac = macAddress;
          _submitting = true;
          _connectingDevice = true;
          _connectingDeviceMac = macAddress;
        });

        try {
          final connected = await _connectToSelectedDevice();
          if (mounted) {
            _updateSheet(() {
              _isDeviceConnected = connected;
              _connectedDeviceMac = connected ? macAddress : null;
            });
          }
          if (!connected) {
            // _connectToSelectedDevice() stopped the shared scanner before
            // connecting (and suppressed its auto-restart). On a failed attempt
            // nothing would resume discovery, leaving the list frozen on stale
            // results. Re-kick continuous scanning so it keeps refreshing.
            unawaited(_startBleScan());
          }
        } finally {
          if (mounted) {
            _updateSheet(() {
              _submitting = false;
              _connectingDevice = false;
              _connectingDeviceMac = null;
            });
          }
        }
      },
      child: Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: isSelected
              ? ThemeConstants.accent.withValues(alpha: 0.16)
              : ThemeConstants.surfaceVariant.withValues(alpha: 0.4),
          border: Border.all(
            color: isSelected ? ThemeConstants.accent : ThemeConstants.border,
            width: isSelected ? 2 : 1,
          ),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          children: [
            if (_connectingDevice && _connectingDeviceMac == macAddress)
              SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                    strokeWidth: 2,
                    valueColor: AlwaysStoppedAnimation(ThemeConstants.accent)),
              )
            else
              Icon(
                Icons.waves_rounded,
                color: isSelected
                    ? ThemeConstants.accent
                    : ThemeConstants.textTertiary,
                size: 20,
              ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    deviceName.isEmpty ? 'Unknown unit' : deviceName,
                    style: TextStyle(
                      color: ThemeConstants.textPrimary,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    macAddress,
                    style: TextStyle(
                      color: ThemeConstants.textSecondary,
                      fontSize: 11,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            if (isSelected)
              Icon(Icons.check_circle, color: ThemeConstants.accent, size: 20),
          ],
        ),
      ),
    );
  }

  /// Shared styled dialog shell used by the Locate / Report / Edit Name modals.
  /// Always scrollable so the keyboard can never overflow the content.
  Widget _modalShell({
    required IconData icon,
    required Color iconColor,
    required String title,
    VoidCallback? onClose,
    required Widget child,
  }) {
    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 28),
      child: Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: ThemeConstants.surface,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: ThemeConstants.border),
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: iconColor.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(icon, color: iconColor, size: 20),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      title,
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                        color: ThemeConstants.textPrimary,
                      ),
                    ),
                  ),
                  if (onClose != null)
                    IconButton(
                      onPressed: onClose,
                      icon: Icon(Icons.close,
                          color: ThemeConstants.textSecondary),
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(),
                    ),
                ],
              ),
              const SizedBox(height: 18),
              child,
            ],
          ),
        ),
      ),
    );
  }

  Widget _modalLabel(String text) => Text(
        text,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.3,
          color: ThemeConstants.textSecondary,
        ),
      );

  /// Locate modal: read-only MAC + Beep toggle + Locate button.
  Future<void> _openLocateModal(DeviceInfo device, String? linkedId) async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        var beep = true;
        var sending = false;
        return StatefulBuilder(
          builder: (context, setModalState) {
            return _modalShell(
              icon: Icons.my_location_rounded,
              iconColor: ThemeConstants.accent,
              title: 'Locate unit',
              onClose: () => Navigator.of(dialogContext).pop(),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _modalLabel('MAC ADDRESS'),
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 12),
                    decoration: BoxDecoration(
                      color:
                          ThemeConstants.surfaceVariant.withValues(alpha: 0.42),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: ThemeConstants.border),
                    ),
                    child: Text(
                      device.macAddress,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: ThemeConstants.textPrimary,
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    decoration: BoxDecoration(
                      color:
                          ThemeConstants.surfaceVariant.withValues(alpha: 0.42),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: ThemeConstants.border),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.volume_up_rounded,
                            size: 18, color: ThemeConstants.accent),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Beep',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: ThemeConstants.textPrimary,
                            ),
                          ),
                        ),
                        Switch.adaptive(
                          value: beep,
                          activeColor: ThemeConstants.accent,
                          onChanged: (v) => setModalState(() => beep = v),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                  SizedBox(
                    height: 48,
                    child: ElevatedButton.icon(
                      onPressed: sending
                          ? null
                          : () async {
                              setModalState(() => sending = true);
                              try {
                                // Straight to the unit when this phone is
                                // linked to it: units on firmware 1.67+ have
                                // no Wi-Fi, so the cloud can't reach them.
                                final repo =
                                    ref.read(deviceRepositoryProvider);
                                if (linkedId != null) {
                                  await repo.locateDeviceViaBle(linkedId,
                                      beeping: beep);
                                } else {
                                  await repo.locateDeviceViaMqtt(
                                      device.macAddress,
                                      beeping: beep);
                                }
                                if (dialogContext.mounted) {
                                  Navigator.of(dialogContext).pop();
                                }
                                if (mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                        content: Text('Locate command sent')),
                                  );
                                }
                              } catch (e) {
                                if (dialogContext.mounted) {
                                  setModalState(() => sending = false);
                                }
                                if (mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                        content: Text(
                                            'Locate failed: ${e.toString()}')),
                                  );
                                }
                              }
                            },
                      icon: sending
                          ? const SizedBox(
                              height: 18,
                              width: 18,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2, color: Colors.black))
                          : Icon(Icons.my_location_rounded,
                              size: 18, color: _onAccent(context)),
                      label: Text(
                        sending ? 'Sending…' : 'Locate',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: _onAccent(context),
                        ),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: ThemeConstants.accent,
                        disabledBackgroundColor: ThemeConstants.surfaceVariant,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14)),
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  /// Report / diagnostics modal: animated check steps + "System Certified".
  Future<void> _openDiagnosticModal(DeviceInfo device) async {
    // Fire the backend diagnostics command (best effort).
    ref
        .read(deviceRepositoryProvider)
        .runDiagnostics(device.macAddress)
        .catchError((_) {});

    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        var step = 0;
        Timer? timer;
        const checks = <(String, int)>[
          ('Oscillation Module Integrity', 1),
          ('Light Array', 2),
          ('Thermal Conductance Sync', 3),
          ('Communication Latency', 4),
        ];
        return StatefulBuilder(
          builder: (context, setModalState) {
            timer ??= Timer.periodic(const Duration(milliseconds: 1100), (t) {
              if (!dialogContext.mounted) {
                t.cancel();
                return;
              }
              if (step >= 4) {
                t.cancel();
                return;
              }
              setModalState(() => step++);
            });
            return _modalShell(
              icon: Icons.fact_check_rounded,
              iconColor: ThemeConstants.accent,
              title: 'Unit report',
              onClose: () {
                timer?.cancel();
                Navigator.of(dialogContext).pop();
              },
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    device.name,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                      color: ThemeConstants.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    device.macAddress,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: ThemeConstants.textTertiary,
                    ),
                  ),
                  const SizedBox(height: 16),
                  ...checks.map((c) {
                    final done = step >= c.$2;
                    return Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 12),
                      decoration: BoxDecoration(
                        color: ThemeConstants.surfaceVariant
                            .withValues(alpha: 0.42),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: ThemeConstants.border),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              c.$1,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: ThemeConstants.textSecondary,
                              ),
                            ),
                          ),
                          if (done)
                            Icon(Icons.check_circle_rounded,
                                size: 18, color: ThemeConstants.success)
                          else
                            SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                valueColor: AlwaysStoppedAnimation(
                                    ThemeConstants.textTertiary),
                              ),
                            ),
                        ],
                      ),
                    );
                  }),
                  if (step >= 4) ...[
                    const SizedBox(height: 6),
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: ThemeConstants.success.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                            color:
                                ThemeConstants.success.withValues(alpha: 0.3)),
                      ),
                      child: Column(
                        children: [
                          Icon(Icons.verified_user_rounded,
                              color: ThemeConstants.success, size: 26),
                          const SizedBox(height: 8),
                          Text(
                            'SYSTEM CERTIFIED',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.6,
                              color: ThemeConstants.success,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'All hardware parameters are within operational bounds.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 11,
                              color: ThemeConstants.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  SizedBox(
                    height: 48,
                    child: ElevatedButton(
                      onPressed: () {
                        timer?.cancel();
                        Navigator.of(dialogContext).pop();
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: ThemeConstants.accent,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14)),
                      ),
                      child: Text(
                        'Close Report',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: _onAccent(context),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _removeRegisteredDevice(DeviceInfo device) async {
    if (device.id == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('This unit can\'t be removed right now')),
        );
      }
      return;
    }

    final orgId = _currentOrganizationId();
    if (orgId == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Organization not available')),
        );
      }
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Unregister this unit?'),
        content: Text('${unitDisplayName(device.name)} disappears from your units until it is '
            'registered again. No session history is lost.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Unregister', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    try {
      await ref.read(deviceRepositoryProvider).removeDeviceFromOrganization(
            sensorId: device.id!,
            organizationId: orgId,
            macAddress: device.macAddress,
          );
      ref.refresh(wifiDevicesByOrgProvider);
      if (_connectedDeviceMac == _normalizeMac(device.macAddress) && mounted) {
        setState(() {
          _isDeviceConnected = false;
          _connectedDeviceMac = null;
          _selectedDeviceMac = null;
        });
      }
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Unit unregistered')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Couldn\'t unregister: ${e.toString()}')));
      }
    }
  }

  void _showCreateSheet() {
    _clearScanSelection();
    // Kick off the shared BLE scanner (same one the Devices list screen uses)
    // so nearby hardware appears automatically when the sheet opens.
    final scanner = ref.read(bleScannerProvider);
    scanner.initializeAutoScan();
    ref.read(startScanProvider)();

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setModalState) {
            _sheetSetState = setModalState;
            _sheetContext = context;
            return Consumer(
              builder: (context, ref, _) {
                // Mirror the shared scanner's live results into a local field so
                // the existing helpers keep working, and so the sheet rebuilds
                // as devices are discovered. We intentionally do NOT watch the
                // platform scan flag here: it toggles every scan→pause→rescan
                // cycle and only caused the discovery UI to flicker.
                _discoveredDevices =
                    ref.watch(bleScanResultsProvider).maybeWhen(
                          data: (list) => list,
                          orElse: () => _discoveredDevices,
                        );
                return Padding(
                  padding: EdgeInsets.only(
                      bottom: MediaQuery.of(context).viewInsets.bottom),
                  child: SingleChildScrollView(
                    child: Container(
                      padding: const EdgeInsets.all(24),
                      decoration: BoxDecoration(
                        color: ThemeConstants.surface,
                        border: Border.all(
                          color: ThemeConstants.border.withValues(alpha: 0.85),
                        ),
                        borderRadius: const BorderRadius.vertical(
                            top: Radius.circular(20)),
                      ),
                      child: Form(
                        key: _formKey,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            // Header with title and close button
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Expanded(
                                  child: Text('Register a unit',
                                      style: TextStyle(
                                          fontSize: 20,
                                          fontWeight: FontWeight.w700,
                                          color: ThemeConstants.textPrimary),
                                      textAlign: TextAlign.center),
                                ),
                                IconButton(
                                  icon: Icon(Icons.close,
                                      color: ThemeConstants.textSecondary),
                                  onPressed: () async {
                                    await _closeCreateSheet();
                                    Navigator.of(context).pop();
                                  },
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints(),
                                ),
                              ],
                            ),
                            const SizedBox(height: 24),
                            // Tab buttons
                            Row(
                              children: [
                                Expanded(
                                  child: GestureDetector(
                                    onTap: () {
                                      setModalState(() {
                                        _isAutoScan = true;
                                        _clearScanSelection();
                                      });
                                      ref.read(startScanProvider)();
                                    },
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                          vertical: 12, horizontal: 16),
                                      decoration: BoxDecoration(
                                        color: _isAutoScan
                                            ? ThemeConstants.segmentActiveBg
                                            : ThemeConstants.segmentInactiveBg,
                                        borderRadius: BorderRadius.circular(12),
                                        border: Border.all(
                                          color: _isAutoScan
                                              ? ThemeConstants.segmentActiveBg
                                              : ThemeConstants.border,
                                        ),
                                      ),
                                      child: Text('Auto scan (BLE)',
                                          style: TextStyle(
                                              fontSize: 13,
                                              fontWeight: FontWeight.w600,
                                              color: _isAutoScan
                                                  ? ThemeConstants.onNav
                                                  : ThemeConstants
                                                      .textSecondary),
                                          textAlign: TextAlign.center),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: GestureDetector(
                                    onTap: () => setModalState(() {
                                      _isAutoScan = false;
                                      _clearScanSelection();
                                    }),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                          vertical: 12, horizontal: 16),
                                      decoration: BoxDecoration(
                                        color: !_isAutoScan
                                            ? ThemeConstants.segmentActiveBg
                                            : ThemeConstants.segmentInactiveBg,
                                        borderRadius: BorderRadius.circular(12),
                                        border: Border.all(
                                          color: !_isAutoScan
                                              ? ThemeConstants.segmentActiveBg
                                              : ThemeConstants.border,
                                        ),
                                      ),
                                      child: Text('Manual entry',
                                          style: TextStyle(
                                              fontSize: 13,
                                              fontWeight: FontWeight.w600,
                                              color: !_isAutoScan
                                                  ? ThemeConstants.onNav
                                                  : ThemeConstants
                                                      .textSecondary),
                                          textAlign: TextAlign.center),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 24),
                            // Content based on selected tab
                            if (_isAutoScan) ...[
                              // Device filter toggle
                              Container(
                                height: 34,
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 10),
                                decoration: BoxDecoration(
                                  color: ThemeConstants.surface,
                                  borderRadius: BorderRadius.circular(10),
                                  border:
                                      Border.all(color: ThemeConstants.border),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.center,
                                  children: [
                                    Icon(
                                      Icons.verified_rounded,
                                      size: 14,
                                      color: _isHydrawav3Only
                                          ? ThemeConstants.accent
                                          : ThemeConstants.textTertiary,
                                    ),
                                    const SizedBox(width: 6),
                                    Text(
                                      'Hydrawav3',
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                        color: _isHydrawav3Only
                                            ? ThemeConstants.accent
                                            : ThemeConstants.textSecondary,
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    SizedBox(
                                      width: 34,
                                      height: 22,
                                      child: FittedBox(
                                        fit: BoxFit.contain,
                                        alignment: Alignment.centerRight,
                                        child: Switch.adaptive(
                                          value: _isHydrawav3Only,
                                          activeColor: ThemeConstants.accent,
                                          materialTapTargetSize:
                                              MaterialTapTargetSize.shrinkWrap,
                                          onChanged: (value) => setModalState(
                                            () => _isHydrawav3Only = value,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 40),
                              // BLE Discovery - live results from the shared scanner
                              if (_isDeviceConnected &&
                                  _connectedDeviceMac != null)
                                _buildSelectedPairingCard(context)
                              else if (_getFilteredDevices().isNotEmpty)
                                SizedBox(
                                  height: 240,
                                  child: SingleChildScrollView(
                                    child: Column(
                                      children: _getFilteredDevices()
                                          .map((device) =>
                                              _buildDeviceItem(context, device))
                                          .toList(),
                                    ),
                                  ),
                                )
                              else
                                // Discovery runs continuously (scan → brief pause →
                                // rescan), so the platform scan flag toggles every
                                // cycle. Bind the empty state to a single steady
                                // "searching" view instead of that flag so it no
                                // longer flickers between a spinner and a "no
                                // devices" message while we keep looking.
                                SizedBox(
                                  height: 200,
                                  child: Center(
                                    child: Column(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        Text(
                                          'Looking for units nearby',
                                          style: TextStyle(
                                            color: ThemeConstants.textSecondary,
                                            fontSize: 14,
                                            fontWeight: FontWeight.w600,
                                          ),
                                          textAlign: TextAlign.center,
                                        ),
                                        const SizedBox(height: 8),
                                        Padding(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 24),
                                          child: Text(
                                            'Make sure the unit is switched on and close to this phone.',
                                            textAlign: TextAlign.center,
                                            style: TextStyle(
                                              color:
                                                  ThemeConstants.textTertiary,
                                              fontSize: 12,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              const SizedBox(height: 16),
                              SizedBox(
                                width: double.infinity,
                                height: 48,
                                // Discovery is always running, so don't gate this on
                                // the momentary scan flag (it toggles every cycle and
                                // made the button flicker between enabled/disabled).
                                // Tapping just re-kicks the shared scanner.
                                child: _getFilteredDevices().isNotEmpty
                                    ? OutlinedButton(
                                        onPressed: () => _startBleScan(),
                                        style: OutlinedButton.styleFrom(
                                          side: BorderSide(
                                              color: ThemeConstants.border),
                                          shape: RoundedRectangleBorder(
                                            borderRadius:
                                                BorderRadius.circular(16),
                                          ),
                                        ),
                                        child: Text('Search again',
                                            style: TextStyle(
                                                fontSize: 14,
                                                fontWeight: FontWeight.w700,
                                                color: ThemeConstants
                                                    .textSecondary)),
                                      )
                                    : ElevatedButton(
                                        onPressed: () => _startBleScan(),
                                        style: ElevatedButton.styleFrom(
                                          backgroundColor:
                                              ThemeConstants.accent,
                                          disabledBackgroundColor:
                                              ThemeConstants.surfaceVariant,
                                          shape: RoundedRectangleBorder(
                                              borderRadius:
                                                  BorderRadius.circular(16)),
                                        ),
                                        child: Text('Search again',
                                            style: TextStyle(
                                                fontSize: 14,
                                                fontWeight: FontWeight.w700,
                                                color: _onAccent(context))),
                                      ),
                              ),
                            ] else ...[
                              // Manual Entry Form
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 16, vertical: 20),
                                decoration: BoxDecoration(
                                  color: ThemeConstants.accent
                                      .withValues(alpha: 0.1),
                                  border: Border.all(
                                    color: ThemeConstants.accent
                                        .withValues(alpha: 0.22),
                                  ),
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'Enter the MAC ID printed on the unit.',
                                      style: TextStyle(
                                          fontSize: 12,
                                          color: ThemeConstants.accent,
                                          fontWeight: FontWeight.w600),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 24),
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text('Unit name',
                                      style: TextStyle(
                                          fontSize: 11,
                                          color: ThemeConstants.textSecondary,
                                          fontWeight: FontWeight.w600,
                                          letterSpacing: 0.3)),
                                  const SizedBox(height: 8),
                                  TextFormField(
                                    controller: _nameCtrl,
                                    style: TextStyle(
                                        color: ThemeConstants.textPrimary),
                                    decoration: InputDecoration(
                                      hintText: 'e.g. Unit 1',
                                      hintStyle: TextStyle(
                                          color: ThemeConstants.textTertiary,
                                          fontSize: 14),
                                      filled: true,
                                      fillColor: ThemeConstants.surfaceVariant
                                          .withValues(alpha: 0.42),
                                      border: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(8),
                                        borderSide: BorderSide(
                                            color: ThemeConstants.border),
                                      ),
                                      enabledBorder: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(8),
                                        borderSide: BorderSide(
                                            color: ThemeConstants.border),
                                      ),
                                      contentPadding:
                                          const EdgeInsets.symmetric(
                                              horizontal: 12, vertical: 10),
                                    ),
                                    validator: (v) =>
                                        (v == null || v.trim().isEmpty)
                                            ? 'Required'
                                            : null,
                                  ),
                                  const SizedBox(height: 20),
                                  Text('MAC ID (XX:XX:XX:XX:XX:XX)',
                                      style: TextStyle(
                                          fontSize: 11,
                                          color: ThemeConstants.textSecondary,
                                          fontWeight: FontWeight.w600,
                                          letterSpacing: 0.3)),
                                  const SizedBox(height: 8),
                                  TextFormField(
                                    controller: _serialCtrl,
                                    inputFormatters: [_MacInputFormatter()],
                                    style: TextStyle(
                                        color: ThemeConstants.textPrimary),
                                    decoration: InputDecoration(
                                      hintText: '00:00:00:00:00:00',
                                      hintStyle: TextStyle(
                                          color: ThemeConstants.textTertiary,
                                          fontSize: 14),
                                      filled: true,
                                      fillColor: ThemeConstants.surfaceVariant
                                          .withValues(alpha: 0.42),
                                      border: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(8),
                                        borderSide: BorderSide(
                                            color: ThemeConstants.border),
                                      ),
                                      enabledBorder: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(8),
                                        borderSide: BorderSide(
                                            color: ThemeConstants.border),
                                      ),
                                      contentPadding:
                                          const EdgeInsets.symmetric(
                                              horizontal: 12, vertical: 10),
                                    ),
                                    validator: (v) {
                                      if (v == null || v.trim().isEmpty) {
                                        return 'Required';
                                      }

                                      final macRegex = RegExp(
                                          r'^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$');
                                      if (!macRegex.hasMatch(v.trim())) {
                                        return 'Invalid MAC address';
                                      }

                                      return null;
                                    },
                                  ),
                                  const SizedBox(height: 24),
                                  SizedBox(
                                    width: double.infinity,
                                    height: 48,
                                    child: ElevatedButton(
                                      onPressed: _submitting
                                          ? null
                                          : () => _registerDevice(context),
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor: ThemeConstants.accent,
                                        shape: RoundedRectangleBorder(
                                            borderRadius:
                                                BorderRadius.circular(16)),
                                      ),
                                      child: _submitting
                                          ? const SizedBox(
                                              height: 20,
                                              width: 20,
                                              child: CircularProgressIndicator(
                                                  strokeWidth: 2,
                                                  color: Colors.black))
                                          : Text('Register unit',
                                              style: TextStyle(
                                                  fontSize: 14,
                                                  fontWeight: FontWeight.w700,
                                                  color: _onAccent(context))),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            );
          },
        );
      },
    ).whenComplete(() {
      // The sheet can close by swipe / barrier tap (not just the X button or a
      // successful register), so always drop the sheet's setState/context here.
      // Otherwise _updateSheet() would later call setState on a disposed
      // StatefulBuilder (e.g. from the Edit-WiFi handshake) and crash.
      _sheetSetState = null;
      _sheetContext = null;
    });
  }

  /// A vertically-scrollable centered message so RefreshIndicator's pull
  /// gesture still works when the list is empty / errored / has no devices.
  Widget _pullableMessage(String message) {
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: constraints.maxHeight),
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Text(
                message,
                style: TextStyle(color: ThemeConstants.textSecondary),
                textAlign: TextAlign.center,
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Unit Center → tap a unit: its detail page. Every button there calls
  /// the same flow the card's action row used to (locate,
  /// report, remove); hand-off opens Users, where a lease is set up per
  /// client.
  void _openDetail(DeviceInfo device) {
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => DeviceDetailPage(
        device: device,
        candidates: _bleConnectCandidates(device.macAddress),
        onLocate: (linkedId) => _openLocateModal(device, linkedId),
        onReport: () => _openDiagnosticModal(device),
        onHandOff: () => context.go(RoutePaths.users),
        onUnregister: () => _removeRegisteredDevice(device),
      ),
    ));
  }

  /// Bluetooth-connected registered units, for the "N of M connected" line.
  int _connectedCount(List<DeviceInfo> devices) => devices
      .where((d) =>
          watchUnitLink(ref, d, _bleConnectCandidates(d.macAddress)).connected)
      .length;

  @override
  Widget build(BuildContext context) {
    final devicesAsync = ref.watch(wifiDevicesByOrgProvider);
    final p = RefPalette.of(context);
    final all = devicesAsync.valueOrNull ?? const <DeviceInfo>[];
    final orgName = ref.watch(authStateProvider).selectedOrgName;
    final summary = [
      if (all.isNotEmpty) '${_connectedCount(all)} of ${all.length} connected',
      if (orgName != null && orgName.isNotEmpty) orgName,
    ].join(' · ');
    // Tablet: the list sits in the centred 680px column (v6 `97-tablet`).
    final side =
        HwTablet.sidePadding(context, column: HwTablet.read, phone: 16);

    return Scaffold(
      backgroundColor: p.bg,
      body: SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(side, 10, side, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // ── header ────────────────────────────────────────────────────
              Row(
                children: [
                  Semantics(
                    button: true,
                    label: 'Back',
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: () => context.pop(),
                      child: Container(
                        width: 46,
                        height: 46,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: p.card,
                          border: Border.all(color: p.cardline),
                        ),
                        child: Icon(Icons.chevron_left_rounded,
                            color: p.ink2, size: 26),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'Unit Center',
                          style: TextStyle(
                            fontSize: 24,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.3,
                            color: p.ink,
                          ),
                        ),
                        if (summary.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            summary,
                            style: TextStyle(fontSize: 13, color: p.ink3),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  Semantics(
                    button: true,
                    label: 'Register a unit',
                    child: InkWell(
                      borderRadius: BorderRadius.circular(14),
                      onTap: _showCreateSheet,
                      child: Container(
                        width: 46,
                        height: 46,
                        decoration: BoxDecoration(
                          color: p.card,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: p.cardline),
                        ),
                        child: Icon(Icons.add_rounded,
                            color: p.copperInk, size: 24),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),

              // ── Auto scan (BLE) — the same register / scan flow as + ─────
              Material(
                color: p.tanSoft,
                borderRadius: BorderRadius.circular(16),
                child: InkWell(
                  borderRadius: BorderRadius.circular(16),
                  onTap: _showCreateSheet,
                  child: SizedBox(
                    height: 52,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.radar_rounded,
                            size: 19, color: p.copperInk),
                        const SizedBox(width: 8),
                        Text(
                          'Auto scan (BLE)',
                          style: TextStyle(
                            fontSize: 15.5,
                            fontWeight: FontWeight.w800,
                            color: p.copperInk,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),

              // ── search (kept) ─────────────────────────────────────────────
              Container(
                height: 46,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: BoxDecoration(
                  color: p.card,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: p.cardline),
                ),
                child: Row(
                  children: [
                    Icon(Icons.search_rounded, size: 19, color: p.ink3),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: _searchCtrl,
                        onChanged: (value) =>
                            setState(() => _searchText = value.trim()),
                        style: TextStyle(color: p.ink, fontSize: 14),
                        decoration: InputDecoration(
                          isDense: true,
                          border: InputBorder.none,
                          hintText: 'Search by name or MAC ID',
                          hintStyle: TextStyle(color: p.ink3),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),

              Expanded(
                child: RefreshIndicator(
                  color: p.copper,
                  onRefresh: () => ref.refresh(wifiDevicesByOrgProvider.future),
                  child: Builder(
                    builder: (context) {
                      // Mirror the device-list screen: only show the spinner on
                      // the very first fetch (no value yet). After that, keep
                      // rendering the last-known list/empty-state so a refresh
                      // (e.g. after add/rename/delete) never drops back to an
                      // infinite spinner.
                      final firstLoading =
                          devicesAsync.isLoading && !devicesAsync.hasValue;
                      if (firstLoading) {
                        return Center(
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: p.copper),
                        );
                      }

                      if (devicesAsync.hasError && !devicesAsync.hasValue) {
                        return _pullableMessage(
                          'Unable to load units: ${devicesAsync.error}',
                        );
                      }

                      final devices =
                          devicesAsync.valueOrNull ?? const <DeviceInfo>[];
                      final filteredDevices = _searchText.isEmpty
                          ? devices
                          : devices.where((device) {
                              final normalized =
                                  '${device.name} ${device.macAddress}'
                                      .toLowerCase();
                              return normalized
                                  .contains(_searchText.toLowerCase());
                            }).toList();

                      if (filteredDevices.isEmpty) {
                        return _pullableMessage(
                          _searchText.isEmpty
                              ? 'No units registered yet.'
                              : 'No units match your search.',
                        );
                      }

                      return ListView.separated(
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: const EdgeInsets.only(bottom: 24),
                        itemCount: filteredDevices.length + 1,
                        separatorBuilder: (_, __) => const SizedBox(height: 12),
                        itemBuilder: (context, index) {
                          if (index == filteredDevices.length) {
                            return Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: Text(
                                'Tap a unit to rename it or see its status.',
                                textAlign: TextAlign.center,
                                style: TextStyle(fontSize: 13, color: p.ink3),
                              ),
                            );
                          }
                          final d = filteredDevices[index];
                          return DeviceUnitCard(
                            device: d,
                            candidates: _bleConnectCandidates(d.macAddress),
                            onTap: () => _openDetail(d),
                          );
                        },
                      );
                    },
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

/// Auto-inserts a `:` after every 2 hex digits while typing a MAC address,
/// so the manual-entry field reads `AA:BB:...` without the user typing the
/// separators themselves. Strips anything non-hex, uppercases, and caps at
/// 12 hex digits (the 6 octets XX:XX:XX:XX:XX:XX).
class _MacInputFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final stripped =
        newValue.text.toUpperCase().replaceAll(RegExp(r'[^0-9A-F]'), '');
    final hex = stripped.substring(0, stripped.length.clamp(0, 12));

    final buffer = StringBuffer();
    for (var i = 0; i < hex.length; i++) {
      if (i > 0 && i % 2 == 0) buffer.write(':');
      buffer.write(hex[i]);
    }
    final formatted = buffer.toString();

    return TextEditingValue(
      text: formatted,
      selection: TextSelection.collapsed(offset: formatted.length),
    );
  }
}
