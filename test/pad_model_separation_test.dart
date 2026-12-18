// Guards the 2026-12-18 fix: the pad placement viewers (Assistant sport flow,
// kinetic chain) must load their OWN body model, z-anatomy-muscles-pads.glb,
// the exact file they were built and calibrated on (same as Play Store 1.0.11+18).
// The Session Coach viewer uses the newer z-anatomy-muscles.glb, whose parts are
// in a different order; when the pad viewers shared it, every sport showed the
// wrong muscles. If one of these checks fails, someone re-pointed a viewer or
// replaced the pad model: undo that rather than "fixing" the test.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _padModel = 'z-anatomy-muscles-pads.glb';
const _coachModel = 'z-anatomy-muscles.glb';

/// Size and FNV-1a checksum of the pad model as shipped in Play Store
/// 1.0.11+18 (git 07c3a46; md5 4f7f3e6395199a1ee67489cccd4cead4).
const _padModelBytes = 1485292;
const _padModelFnv = 0x14be6c4f;

int _fnv1a(List<int> bytes) {
  var h = 0x811c9dc5;
  for (final b in bytes) {
    h = ((h ^ b) * 0x01000193) & 0xffffffff;
  }
  return h;
}

String _read(String path) => File(path).readAsStringSync();

void main() {
  test('pad model file is the original one the pad viewers were built on', () {
    final bytes = File('assets/3d/$_padModel').readAsBytesSync();
    expect(bytes.length, _padModelBytes);
    expect(_fnv1a(bytes), _padModelFnv);
  });

  for (final name in ['anatomy_scene', 'pad_placement', 'viewer']) {
    test('$name viewer loads the pad model (bundle and source)', () {
      final bundle = _read('assets/3d/$name.bundle.js');
      expect(bundle.contains('"$_padModel"'), isTrue,
          reason: '$name.bundle.js must load $_padModel');
      expect(bundle.contains('="$_coachModel"'), isFalse,
          reason: '$name.bundle.js must not load the coach model');

      final src = _read('tool/kinetic_chain_viewer/$name.src.js');
      expect(src.contains('const MODEL_PATH = "$_padModel"'), isTrue,
          reason: '$name.src.js must keep MODEL_PATH on $_padModel, '
              'or a rebuild brings the bug back');
    });
  }

  test('Session Coach viewer keeps the newer coach model', () {
    final bundle = _read('assets/3d/coach_viewer.bundle.js');
    expect(bundle.contains('="$_coachModel"'), isTrue);
    expect(bundle.contains(_padModel), isFalse);
  });
}
