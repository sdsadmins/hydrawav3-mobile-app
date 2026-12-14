import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/storage/preferences.dart';

/// The longest name a practitioner can type (v7 `LK-unitname`).
const kUnitNameMax = 24;

/// The longest name that fits in a Bluetooth advertisement.
const _wireMax = 29;

const _prefix = 'Hydra-';

final _allowed = RegExp(r"^[A-Za-z0-9 .&'\-]+$");

/// One line, single spaces.
String cleanUnitName(String raw) => raw.replaceAll(RegExp(r'\s+'), ' ').trim();

/// The name as people see it: without the `Hydra-` the app puts in front.
/// "Hydra-56" stays whole: "56" alone would mean nothing.
String unitDisplayName(String name) {
  final n = name.trim();
  if (!n.toLowerCase().startsWith(_prefix.toLowerCase())) return n;
  final rest = n.substring(_prefix.length).trim();
  return rest.contains(RegExp('[A-Za-z]')) ? rest : n;
}

/// The name as it is written to the unit: `Hydra-` in front, unless that
/// would no longer fit in what the unit can broadcast.
String unitWireName(String name) {
  final n = cleanUnitName(name);
  if (n.toLowerCase().startsWith(_prefix.toLowerCase())) return n;
  return n.length + _prefix.length <= _wireMax ? '$_prefix$n' : n;
}

/// Why [name] can't be used, or null. [taken] are the other units' names.
String? unitNameProblem(String name, Iterable<String> taken) {
  if (name.length > kUnitNameMax) return 'Keep it to $kUnitNameMax characters';
  if (!_allowed.hasMatch(name)) {
    return "Use letters, numbers, spaces and . & ' -";
  }
  final low = unitDisplayName(unitWireName(name)).toLowerCase();
  if (taken.any((t) => unitDisplayName(t).toLowerCase() == low)) {
    return 'Another unit already has that name';
  }
  return null;
}

/// "Unit N": the first number, from [from] up, no other unit uses.
String defaultUnitName(Iterable<String> taken, {int from = 1}) {
  final used = {for (final t in taken) unitDisplayName(t).toLowerCase()};
  var n = from;
  while (used.contains('unit $n')) {
    n++;
  }
  return 'Unit $n';
}

/// Names given to units in the app.
///
/// A renamed unit saves the new name but keeps broadcasting the old one until
/// it is switched off and on, so the broadcast name can't be trusted until
/// then. This remembers both and says which to show.
class UnitNameStore {
  UnitNameStore(this._prefs);

  static const _key = 'unit_names_v1';
  final SharedPreferences? _prefs;
  Map<String, Map<String, String>>? _cache;

  Map<String, Map<String, String>> get _names {
    final cached = _cache;
    if (cached != null) return cached;
    final out = <String, Map<String, String>>{};
    try {
      final raw = jsonDecode(_prefs?.getString(_key) ?? '{}') as Map;
      for (final e in raw.entries) {
        out['${e.key}'] = Map<String, String>.from(e.value as Map);
      }
    } catch (_) {}
    return _cache = out;
  }

  /// [id] was renamed to [name] while still broadcasting [advertised].
  Future<void> set(String id, String name, String advertised) async {
    _names[id] = {'name': name, 'adv': advertised};
    await _prefs?.setString(_key, jsonEncode(_names));
  }

  /// The name to show for [id]: the new name while the unit still broadcasts
  /// the old one (or nothing), otherwise what it broadcasts.
  String resolve(String id, String advertised) {
    final rec = _names[id];
    if (rec == null) return advertised;
    final stale = advertised.isEmpty || advertised == rec['adv'];
    return stale ? (rec['name'] ?? advertised) : advertised;
  }
}

final unitNameStoreProvider = Provider<UnitNameStore>((ref) {
  SharedPreferences? prefs;
  try {
    prefs = ref.read(sharedPreferencesProvider);
  } catch (_) {
    // Not available (tests): kept in memory only.
  }
  return UnitNameStore(prefs);
});
