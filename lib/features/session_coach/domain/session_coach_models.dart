/// Session Coach — what the Node `session-coach` module returns (admin builds
/// it on the website: Usage protocols → Session coach → Add). One coach per
/// body part: per support type, a default protocol (+ secondaries) and 1–3
/// sets of muscles, each with a Sun and/or Moon pad placed on the Z-Anatomy
/// body.
///
/// The pad markers are kept as the raw maps the server sent: they go straight
/// back into the same Z-Anatomy viewer that placed them, so nothing here
/// reinterprets a position.
library;

const kSupportActivation = 'Support activation';
const kSupportRecovery = 'Support recovery';
const kDefaultCoachMuscleColor = '#EF4444';
const kDefaultCoachSunColor = '#FBBF24';
const kDefaultCoachMoonColor = '#818CF8';

String _referenceId(dynamic value) {
  if (value is Map) return (value['_id'] ?? value['id'] ?? '').toString();
  return (value ?? '').toString();
}

String _referenceName(dynamic value, dynamic fallback) {
  if (value is Map) {
    final name = (value['partName'] ?? value['name'] ?? '').toString();
    if (name.isNotEmpty) return name;
  }
  return (fallback ?? '').toString();
}

/// A body part from `GET /body-part` (id + name; the coach is looked up by id).
class CoachBodyPart {
  final String id;
  final String name;
  const CoachBodyPart({required this.id, required this.name});
}

/// A protocol reference as the coach returns it (populated `template_name`).
class CoachProtocolRef {
  final String id;
  final String name;
  const CoachProtocolRef({required this.id, required this.name});

  static CoachProtocolRef? fromRef(dynamic raw) {
    if (raw is String && raw.isNotEmpty) {
      return CoachProtocolRef(id: raw, name: '');
    }
    if (raw is Map) {
      final id = (raw['_id'] ?? raw['id'] ?? '').toString();
      if (id.isEmpty) return null;
      return CoachProtocolRef(
        id: id,
        name: (raw['template_name'] ?? raw['templateName'] ?? '').toString(),
      );
    }
    return null;
  }
}

class CoachMuscle {
  final String muscleId;
  final String muscleName;
  final Map<String, dynamic>? sun;
  final Map<String, dynamic>? moon;

  /// The admin-selected 3D muscle highlight and Sun/Moon pad colours.
  final String muscleColor;
  final String sunColor;
  final String moonColor;

  /// The exact Z-Anatomy nodes the API links this muscle to
  /// (`meshMuscleName`, e.g. "Extensor digitorum.l"). Like the website, the
  /// viewer lights these first and falls back to the name only when empty.
  final List<String> meshNames;

  /// Body side the website stores with the muscle: "left", "right", "center"
  /// or "" (not known).
  final String side;

  const CoachMuscle({
    required this.muscleId,
    required this.muscleName,
    this.sun,
    this.moon,
    this.muscleColor = kDefaultCoachMuscleColor,
    this.sunColor = kDefaultCoachSunColor,
    this.moonColor = kDefaultCoachMoonColor,
    this.meshNames = const [],
    this.side = '',
  });

  factory CoachMuscle.fromJson(Map<String, dynamic> j) {
    Map<String, dynamic>? marker(dynamic m) =>
        m is Map ? Map<String, dynamic>.from(m) : null;
    final rawMesh = j['meshMuscleName'];
    return CoachMuscle(
      muscleId: (j['muscleId'] ?? '').toString(),
      muscleName: (j['muscleName'] ?? '').toString(),
      sun: marker(j['sun']),
      moon: marker(j['moon']),
      muscleColor: _hexColor(
        j['muscleColor'],
        fallback: kDefaultCoachMuscleColor,
      ),
      sunColor: _hexColor(j['sunColor'], fallback: kDefaultCoachSunColor),
      moonColor: _hexColor(j['moonColor'], fallback: kDefaultCoachMoonColor),
      meshNames: _meshNameList(rawMesh),
      side: (j['side'] ?? '').toString().trim().toLowerCase(),
    );
  }

  /// "left" / "right" from the linked nodes (all `.l` / all `.r`), else the
  /// stored side, else a side word in the name — as the website decides it.
  String? get bodySide {
    if (meshNames.isNotEmpty) {
      if (meshNames
          .every((n) => RegExp(r'\.l$', caseSensitive: false).hasMatch(n))) {
        return 'left';
      }
      if (meshNames
          .every((n) => RegExp(r'\.r$', caseSensitive: false).hasMatch(n))) {
        return 'right';
      }
    }
    if (side == 'left' || side == 'right') return side;
    final namedSide = _sideOfName(muscleName);
    if (namedSide != null) return namedSide;

    // Some coach records omit the muscle's own side and mesh link even
    // though the pad records have them. Use the pad metadata as a fallback so
    // mirroring moves its colored muscle highlight along with the pad. Only
    // infer a side when every available pad agrees; cross-body placements are
    // ambiguous and must keep the muscle as authored.
    String? markerSide(Map<String, dynamic>? marker) {
      if (marker == null) return null;
      final markerSide = marker['side']?.toString().trim().toLowerCase();
      if (markerSide == 'left' || markerSide == 'right') return markerSide;
      final markerMesh = marker['mesh']?.toString().trim() ?? '';
      if (RegExp(r'\.l$', caseSensitive: false).hasMatch(markerMesh)) {
        return 'left';
      }
      if (RegExp(r'\.r$', caseSensitive: false).hasMatch(markerMesh)) {
        return 'right';
      }
      final named = _sideOfName((marker['region'] ?? '').toString());
      if (named != null) return named;
      // Last: where the pad sits. The model is centred on x = 0 with the
      // body's left at +x (perf_mesh_anchors.json); a pad on the midline
      // tells nothing.
      final pos = marker['position'];
      if (pos is List && pos.length == 3 && pos[0] is num) {
        final x = (pos[0] as num).toDouble();
        if (x > _kMidlineX) return 'left';
        if (x < -_kMidlineX) return 'right';
      }
      return null;
    }

    final padSides = [markerSide(sun), markerSide(moon)]
        .whereType<String>()
        .toSet();
    return padSides.length == 1 ? padSides.first : null;
  }
}

// ─── mirroring (left ⇄ right) ─────────────────────────────────────────────
// The admin saves one side only (left). The app's Mirror checkbox shows the
// same set on the OTHER side instead — only that side, not both: every pad is
// reflected across the midline and each sided muscle swaps to its twin. Pad
// types and colours stay as saved.

/// How far from the midline (model units) a pad must sit to count as one
/// side; closer is a centre placement and is not flipped.
const _kMidlineX = 0.02;

/// The name with its side, for the viewer: "Latissimus dorsi" on the left
/// lights "Latissimus dorsi (Left)" only, not both sides.
String _withSide(String name, String side) => _sideOfName(name) != null
    ? name
    : '$name (${side[0].toUpperCase()}${side.substring(1)})';

/// Side word in a name: "Left Soleus", "Extensor digitorum (Left)".
final _sideWordRe =
    RegExp(r'(^|[\s(-])(left|right)(?=[\s)-]|$)', caseSensitive: false);

String? _sideOfName(String name) =>
    _sideWordRe.firstMatch(name)?.group(2)?.toLowerCase();

String _otherSide(String side) => side == 'left' ? 'right' : 'left';

/// "Extensor digitorum (Left)" → "Extensor digitorum (Right)", keeping the
/// side word's casing; a name without one gets " (Right)" / " (Left)".
String _swapSideInName(String name, String toSide) {
  if (_sideWordRe.hasMatch(name)) {
    return name.replaceFirstMapped(_sideWordRe, (m) {
      final word = m.group(2)!;
      final flipped = _otherSide(word.toLowerCase());
      final cased = word == word.toUpperCase()
          ? flipped.toUpperCase()
          : word[0] == word[0].toUpperCase()
              ? '${flipped[0].toUpperCase()}${flipped.substring(1)}'
              : flipped;
      return '${m.group(1)}$cased';
    });
  }
  return '$name (${toSide[0].toUpperCase()}${toSide.substring(1)})';
}

String _swapMeshSide(String name) => name.replaceFirstMapped(
      RegExp(r'\.(l|r)$', caseSensitive: false),
      (m) => m.group(1)!.toLowerCase() == 'l' ? '.r' : '.l',
    );

/// A pad reflected across the body's midline: the viewer centres the model
/// on x = 0, so it is the same point and normal with x negated; the mesh
/// swaps `.l` / `.r`.
Map<String, dynamic> _mirrorMarker(Map<String, dynamic> marker) {
  List<dynamic> flipX(dynamic v) {
    if (v is! List || v.length != 3) return v is List ? v : const [];
    final x = v[0];
    return [x is num ? -x : x, v[1], v[2]];
  }

  final side = marker['side'];
  final mesh = marker['mesh'];
  return {
    ...marker,
    'id': '${marker['id'] ?? 'pad'}_mirror',
    'position': flipX(marker['position']),
    'normal': flipX(marker['normal']),
    if (mesh is String && mesh.isNotEmpty) 'mesh': _swapMeshSide(mesh),
    if (side == 'left' || side == 'right') 'side': _otherSide(side as String),
  };
}

/// The muscle on the other side: name, nodes and side swapped (a centre
/// muscle keeps them), pads reflected, colours and pad types as saved.
// The web's colours (Types/sessionCoachTypes.ts): muscles red ⇄ blue, pads
// red ⇄ indigo.
const _kRed = '#EF4444';
const _kMuscleBlue = '#3B82F6';
const _kPadIndigo = '#818CF8';
bool _isRed(String c) => c.toUpperCase() == _kRed;
String _oppositeMuscleColor(String c) => _isRed(c) ? _kMuscleBlue : _kRed;
String _oppositePadColor(String c) => _isRed(c) ? _kPadIndigo : _kRed;

CoachMuscle _flipMuscle(CoachMuscle src) {
  final from = src.bodySide;
  final to = from == null ? null : _otherSide(from);
  // Web parity (addSessionCoach `mirrorMuscleContent`): the other side's
  // muscle takes the opposite colour, and a muscle with one pad gets the
  // opposite pad (a Sun becomes a Moon) in the opposite colour. A muscle
  // with both pads keeps them as they are. A centre muscle is unchanged.
  if (to != null && (src.sun == null) != (src.moon == null)) {
    final onlySun = src.sun != null;
    final pad = _mirrorMarker(onlySun ? src.sun! : src.moon!);
    return CoachMuscle(
      muscleId: src.muscleId,
      muscleName: _swapSideInName(src.muscleName, to),
      meshNames: [for (final m in src.meshNames) _swapMeshSide(m)],
      side: to,
      muscleColor: _oppositeMuscleColor(src.muscleColor),
      sun: onlySun ? null : {...pad, 'type': 'sun'},
      moon: onlySun ? {...pad, 'type': 'moon'} : null,
      sunColor: _oppositePadColor(src.moonColor),
      moonColor: _oppositePadColor(src.sunColor),
    );
  }
  return CoachMuscle(
    muscleId: src.muscleId,
    muscleName:
        to == null ? src.muscleName : _swapSideInName(src.muscleName, to),
    meshNames: to == null
        ? src.meshNames
        : [for (final m in src.meshNames) _swapMeshSide(m)],
    side: to ?? src.side,
    muscleColor:
        to == null ? src.muscleColor : _oppositeMuscleColor(src.muscleColor),
    sun: src.sun == null ? null : _mirrorMarker(src.sun!),
    moon: src.moon == null ? null : _mirrorMarker(src.moon!),
    sunColor: src.sunColor,
    moonColor: src.moonColor,
  );
}

/// `#RRGGBB` (or `#RGB`) as sent, else a safe viewer-compatible default.
String _hexColor(dynamic raw, {required String fallback}) {
  final v = (raw ?? '').toString().trim();
  return RegExp(r'^#([0-9a-fA-F]{3}|[0-9a-fA-F]{6})$').hasMatch(v)
      ? v
      : fallback;
}

/// The Session Coach selection attached to an intake record.
class SessionCoachRun {
  final String sessionCoachId;
  final String bodyPartId;
  final String bodyPartName;
  final String supportType;
  final List<SessionCoachRunSet> sets;

  const SessionCoachRun({
    required this.sessionCoachId,
    required this.bodyPartId,
    required this.bodyPartName,
    required this.supportType,
    required this.sets,
  });

  bool get isValid =>
      sessionCoachId.isNotEmpty &&
      bodyPartId.isNotEmpty &&
      bodyPartName.isNotEmpty &&
      supportType.isNotEmpty &&
      sets.isNotEmpty &&
      sets.every((set) =>
          set.setId.isNotEmpty &&
          set.name.isNotEmpty &&
          set.protocolId.isNotEmpty &&
          set.protocolName.isNotEmpty &&
          set.macAddress.isNotEmpty);

  SessionCoachRun copyWith({List<SessionCoachRunSet>? sets}) => SessionCoachRun(
        sessionCoachId: sessionCoachId,
        bodyPartId: bodyPartId,
        bodyPartName: bodyPartName,
        supportType: supportType,
        sets: sets ?? this.sets,
      );

  Map<String, dynamic> toJson() => {
        'sessionCoachId': sessionCoachId,
        'bodyPartId': bodyPartId,
        'bodyPartName': bodyPartName,
        'supportType': supportType,
        'sets': [for (final set in sets) set.toJson()],
      };

  factory SessionCoachRun.fromJson(Map<String, dynamic> json) =>
      SessionCoachRun(
        sessionCoachId: (json['sessionCoachId'] ?? '').toString(),
        bodyPartId: _referenceId(json['bodyPartId']),
        bodyPartName: _referenceName(json['bodyPartId'], json['bodyPartName']),
        supportType: (json['supportType'] ?? '').toString(),
        sets: (json['sets'] is List ? json['sets'] as List : const [])
            .whereType<Map>()
            .map((set) =>
                SessionCoachRunSet.fromJson(Map<String, dynamic>.from(set)))
            .toList(),
      );
}

class SessionCoachRunSet {
  final int index;
  final String setId;
  final String name;
  final String protocolId;
  final String protocolName;
  final String macAddress;
  final int? startDelay;

  const SessionCoachRunSet({
    required this.index,
    required this.setId,
    required this.name,
    required this.protocolId,
    required this.protocolName,
    required this.macAddress,
    this.startDelay,
  });

  Map<String, dynamic> toJson() => {
        'index': index,
        'setId': setId,
        'name': name,
        'protocolId': protocolId,
        'protocolName': protocolName,
        'macAddress': macAddress,
        if (startDelay != null) 'startDelay': startDelay,
      };

  factory SessionCoachRunSet.fromJson(Map<String, dynamic> json) =>
      SessionCoachRunSet(
        index: (json['index'] as num?)?.toInt() ?? 0,
        setId: (json['setId'] ?? '').toString(),
        name: (json['name'] ?? '').toString(),
        protocolId: (json['protocolId'] ?? '').toString(),
        protocolName: (json['protocolName'] ?? '').toString(),
        macAddress: (json['macAddress'] ?? '').toString(),
        startDelay: (json['startDelay'] as num?)?.toInt(),
      );
}

class CoachSet {
  final String id;
  final String name;
  final List<CoachMuscle> muscles;

  const CoachSet({required this.id, required this.name, required this.muscles});

  factory CoachSet.fromJson(Map<String, dynamic> j) => CoachSet(
        id: (j['id'] ?? '').toString(),
        name: (j['name'] ?? '').toString(),
        muscles: (j['muscles'] is List ? j['muscles'] as List : const [])
            .whereType<Map>()
            .map((m) => CoachMuscle.fromJson(Map<String, dynamic>.from(m)))
            .toList(),
      );

  /// The set shown on the other side of the body only (saved left → shown
  /// right): every muscle and pad flipped, nothing duplicated. Unchanged
  /// when no muscle has a side.
  CoachSet mirrored() {
    if (!muscles.any((m) => m.bodySide != null)) return this;
    return CoachSet(
        id: id, name: name, muscles: [for (final m in muscles) _flipMuscle(m)]);
  }

  /// `{name, color, meshes?}` per muscle for the viewer's highlightMuscles:
  /// `meshes` (the API's exact node link) wins over the name.
  List<Map<String, Object>> get muscleHighlights => [
        for (final m in muscles)
          if (m.muscleName.trim().isNotEmpty || m.meshNames.isNotEmpty)
            {
              // a muscle whose side came only from its pad lights that side
              'name': m.meshNames.isEmpty && m.bodySide != null
                  ? _withSide(m.muscleName, m.bodySide!)
                  : m.muscleName,
              'color': m.muscleColor,
              if (m.meshNames.isNotEmpty) 'meshes': m.meshNames,
            },
      ];

  /// Where a pad sits, from the pad's own `mesh` / `region` (the database's
  /// location), not from the muscle entry it is stored under: the admin page
  /// can store a pad under a different muscle of the set than the one it was
  /// placed on.
  ///   1. its mesh is linked to a muscle of this set → that muscle's name;
  ///   2. else its `region` (+ side), e.g. "Transverse part of trapezius (Left)";
  ///   3. else the muscle it is stored under (older pads without either).
  String padPlace(Map<String, dynamic> pad, CoachMuscle storedUnder) {
    final mesh = (pad['mesh'] ?? '').toString().trim().toLowerCase();
    if (mesh.isNotEmpty) {
      if (storedUnder.meshNames.any((n) => n.trim().toLowerCase() == mesh)) {
        return storedUnder.muscleName;
      }
      for (final m in muscles) {
        if (m.muscleName.trim().isNotEmpty &&
            m.meshNames.any((n) => n.trim().toLowerCase() == mesh)) {
          return m.muscleName;
        }
      }
    }
    final region = (pad['region'] ?? '').toString().trim();
    if (region.isNotEmpty) {
      final side = (pad['side'] ?? '').toString().trim().toLowerCase();
      final name = '${region[0].toUpperCase()}${region.substring(1)}';
      return side == 'left' || side == 'right'
          ? '$name (${side[0].toUpperCase()}${side.substring(1)})'
          : name;
    }
    return storedUnder.muscleName;
  }

  List<CoachPadLabel> get padLabels => [
        for (final m in muscles) ...[
          if (m.sun != null)
            CoachPadLabel(
                type: 'sun',
                muscleName: padPlace(m.sun!, m),
                color: m.sunColor),
          if (m.moon != null)
            CoachPadLabel(
                type: 'moon',
                muscleName: padPlace(m.moon!, m),
                color: m.moonColor),
        ],
      ];

  /// Every placed pad in this set, with the admin-selected color attached.
  List<Map<String, dynamic>> get markers => [
        for (final m in muscles) ...[
          if (m.sun != null) {...m.sun!, 'color': m.sunColor},
          if (m.moon != null) {...m.moon!, 'color': m.moonColor},
        ],
      ];

  /// The set's muscles, in order, for the viewer to light up.
  List<String> get muscleNames => [
        for (final m in muscles)
          if (m.muscleName.trim().isNotEmpty) m.muscleName,
      ];

  List<String> get sunMuscles => [
        for (final m in muscles)
          if (m.sun != null) padPlace(m.sun!, m)
      ];
  List<String> get moonMuscles => [
        for (final m in muscles)
          if (m.moon != null) padPlace(m.moon!, m)
      ];
}

class CoachPadLabel {
  final String type;
  final String muscleName;
  final String color;

  const CoachPadLabel({
    required this.type,
    required this.muscleName,
    required this.color,
  });
}

/// `meshMuscleName` (a node name or a list of them) as a clean list.
List<String> _meshNameList(dynamic raw) => [
      for (final n in raw is List ? raw : [raw])
        if (n != null && n.toString().trim().isNotEmpty) n.toString().trim(),
    ];

/// Muscle id → linked Z-Anatomy nodes, from `GET muscle/bodyPart/:id` rows
/// (`{_id, name, meshMuscleName}`). Rows without a link are left out.
Map<String, List<String>> parseMuscleMeshLinks(List<dynamic> rows) => {
      for (final r in rows.whereType<Map>())
        if ((r['_id'] ?? r['id']) != null &&
            _meshNameList(r['meshMuscleName']).isNotEmpty)
          (r['_id'] ?? r['id']).toString(): _meshNameList(r['meshMuscleName']),
    };

/// [sets] with each set's other side added when [mirror] is on.
List<CoachSet> mirroredSets(List<CoachSet> sets, {required bool mirror}) =>
    mirror ? [for (final s in sets) s.mirrored()] : sets;

/// A support type's protocols: `protocols[type]` on the coach.
class CoachProtocolChoice {
  final CoachProtocolRef? defaultProtocol;
  final List<CoachProtocolRef> secondaryProtocols;

  const CoachProtocolChoice({
    this.defaultProtocol,
    this.secondaryProtocols = const [],
  });

  factory CoachProtocolChoice.fromJson(Map j) => CoachProtocolChoice(
        defaultProtocol: CoachProtocolRef.fromRef(j['defaultProtocolId']),
        secondaryProtocols: (j['secondaryProtocolIds'] is List
                ? j['secondaryProtocolIds'] as List
                : const [])
            .map(CoachProtocolRef.fromRef)
            .whereType<CoachProtocolRef>()
            .toList(),
      );

  /// Default first, then the secondaries (de-duplicated, server order).
  List<CoachProtocolRef> get all {
    final out = <CoachProtocolRef>[];
    for (final p in [
      if (defaultProtocol != null) defaultProtocol!,
      ...secondaryProtocols,
    ]) {
      if (!out.any((x) => x.id == p.id)) out.add(p);
    }
    return out;
  }
}

class SessionCoach {
  final String id;
  final String bodyPartName;

  /// Coach-wide protocols: the older shape, with `defaultProtocolId` /
  /// `secondaryProtocolIds` at the top level. Used for a support type that
  /// has no entry in [protocolsByType].
  final CoachProtocolChoice protocolsAll;

  /// Support type → its protocols (`protocols` on the coach).
  final Map<String, CoachProtocolChoice> protocolsByType;
  final List<String> supportTypes;
  final Map<String, List<CoachSet>> sets;
  final DateTime? updatedAt;

  const SessionCoach({
    required this.id,
    required this.bodyPartName,
    this.protocolsAll = const CoachProtocolChoice(),
    this.protocolsByType = const {},
    required this.supportTypes,
    required this.sets,
    this.updatedAt,
  });

  factory SessionCoach.fromJson(Map<String, dynamic> j) {
    final rawSets = j['sets'] is Map ? j['sets'] as Map : const {};
    final bodyPart = j['bodyPartId'];
    final byType = j['protocols'] is Map ? j['protocols'] as Map : const {};
    return SessionCoach(
      id: (j['_id'] ?? j['id'] ?? '').toString(),
      bodyPartName:
          bodyPart is Map ? (bodyPart['partName'] ?? '').toString() : '',
      protocolsAll: CoachProtocolChoice.fromJson(j),
      protocolsByType: {
        for (final e in byType.entries)
          if (e.value is Map)
            e.key.toString(): CoachProtocolChoice.fromJson(e.value as Map),
      },
      supportTypes:
          (j['supportTypes'] is List ? j['supportTypes'] as List : const [])
              .map((e) => e.toString())
              .toList(),
      sets: {
        for (final e in rawSets.entries)
          e.key.toString(): (e.value is List ? e.value as List : const [])
              .whereType<Map>()
              .map((s) => CoachSet.fromJson(Map<String, dynamic>.from(s)))
              .toList(),
      },
      updatedAt: DateTime.tryParse((j['updatedAt'] ?? '').toString()),
    );
  }

  /// Any muscle the API sent without its `meshMuscleName` link.
  bool get hasMuscleWithoutMesh => sets.values.any(
      (list) => list.any((s) => s.muscles.any((m) => m.meshNames.isEmpty)));

  /// This coach with each unlinked muscle given its nodes from [links]
  /// (muscle id → nodes, from `GET muscle/bodyPart/:id`). A link the coach
  /// already carries is kept.
  SessionCoach withMeshLinks(Map<String, List<String>> links) {
    CoachMuscle link(CoachMuscle m) {
      final nodes = links[m.muscleId];
      if (m.meshNames.isNotEmpty || nodes == null || nodes.isEmpty) return m;
      return CoachMuscle(
        muscleId: m.muscleId,
        muscleName: m.muscleName,
        sun: m.sun,
        moon: m.moon,
        muscleColor: m.muscleColor,
        sunColor: m.sunColor,
        moonColor: m.moonColor,
        meshNames: nodes,
        side: m.side,
      );
    }

    return SessionCoach(
      id: id,
      bodyPartName: bodyPartName,
      protocolsAll: protocolsAll,
      protocolsByType: protocolsByType,
      supportTypes: supportTypes,
      sets: {
        for (final e in sets.entries)
          e.key: [
            for (final s in e.value)
              CoachSet(
                  id: s.id,
                  name: s.name,
                  muscles: [for (final m in s.muscles) link(m)]),
          ],
      },
      updatedAt: updatedAt,
    );
  }

  /// Sets for one support type (empty when the type isn't enabled).
  List<CoachSet> setsFor(String supportType) =>
      supportTypes.contains(supportType)
          ? (sets[supportType] ?? const [])
          : const [];

  CoachProtocolChoice _choiceFor(String? supportType) {
    final own = protocolsByType[supportType];
    return own != null && own.all.isNotEmpty ? own : protocolsAll;
  }

  /// The support type's default protocol.
  CoachProtocolRef? defaultProtocolFor(String? supportType) =>
      _choiceFor(supportType).defaultProtocol;

  /// The support type's protocols: default first, then the secondaries
  /// (de-duplicated, server order).
  List<CoachProtocolRef> protocolsFor(String? supportType) =>
      _choiceFor(supportType).all;
}

/// "Set 2 · Hamstrings", or just "Set 2" when the stored name is empty or is
/// itself "Set N" (coach runs save names like "Set 1", which read
/// "Set 1 · Set 1").
String setTitle(int index, String name) {
  final n = name.trim();
  final label = 'Set ${index + 1}';
  if (n.isEmpty || RegExp(r'^set\s*\d+$', caseSensitive: false).hasMatch(n)) {
    return label;
  }
  return '$label · $n';
}
