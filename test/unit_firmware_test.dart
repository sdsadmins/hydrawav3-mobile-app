import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hydrawav3/features/ble/services/ble_connector.dart';
import 'package:hydrawav3/features/ble/services/unit_firmware_provider.dart';

void main() {
  BleNotification frame(String id, String s) =>
      BleNotification(deviceId: id, value: utf8.encode(s));

  test('reads fw from device-info and telemetry frames', () {
    final n = UnitFirmwareNotifier();
    n.onFrame(frame('a', '{"info":true,"tn":"x","fw":"1.69","mac":"AA"}'));
    n.onFrame(frame('b', '{"m":0,"rs":"stop","lm":"practitioner","fw":"1.50"}'));
    n.onFrame(frame('c', '{"m":0,"rs":"stop"}'));
    expect(n.state, {'a': '1.69', 'b': '1.50'});
  });

  test('firmwareAtLeast compares per segment', () {
    expect(firmwareAtLeast('1.69', const [1, 69]), isTrue);
    expect(firmwareAtLeast('1.70', const [1, 69]), isTrue);
    expect(firmwareAtLeast('2.0', const [1, 69]), isTrue);
    expect(firmwareAtLeast('1.68', const [1, 69]), isFalse);
    expect(firmwareAtLeast('1.50', const [1, 69]), isFalse);
    expect(firmwareAtLeast(null, const [1, 69]), isFalse);
  });
}
