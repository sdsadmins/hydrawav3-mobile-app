import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'ble_connector.dart';

/// Firmware version each unit reports over Bluetooth, by BLE device id.
///
/// The firmware puts `"fw":"1.69"` on every telemetry packet (V26 Pass 3,
/// `PublishBLETelemetry`). The server's device record has no firmware value
/// (`DeviceInfo.firmware` comes back empty), so this is the only place the app
/// can learn it. Kept for the app run; a unit seen once stays known.
final unitFirmwareProvider =
    StateNotifierProvider<UnitFirmwareNotifier, Map<String, String>>((ref) {
  final n = UnitFirmwareNotifier();
  final sub = ref.watch(bleConnectorProvider).notifications.listen(n.onFrame);
  ref.onDispose(sub.cancel);
  return n;
});

class UnitFirmwareNotifier extends StateNotifier<Map<String, String>> {
  UnitFirmwareNotifier() : super(const {});

  static final _fw = RegExp(r'"fw"\s*:\s*"([^"]{1,24})"');

  void onFrame(BleNotification n) {
    final String text;
    try {
      text = utf8.decode(n.value, allowMalformed: true);
    } catch (_) {
      return;
    }
    final m = _fw.firstMatch(text);
    if (m == null) return;
    final v = m.group(1)!.trim();
    if (v.isEmpty || state[n.deviceId] == v) return;
    state = {...state, n.deviceId: v};
  }
}

/// Per-segment numeric compare: "1.70" ≥ "1.69", "V1.7" handled.
bool firmwareAtLeast(String? fw, List<int> min) {
  final digits = RegExp(r'\d+')
      .allMatches(fw ?? '')
      .map((m) => int.parse(m.group(0)!))
      .toList();
  if (digits.isEmpty) return false;
  for (var i = 0; i < min.length; i++) {
    final v = i < digits.length ? digits[i] : 0;
    if (v != min[i]) return v > min[i];
  }
  return true;
}
