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
    return _sideOfName(muscleName);
  }
}

// ─── mirroring (left ⇄ right), the website's Session Coach "Mirror" ─────────
// Ported from Hydrawav3-ai components/admin/addSessionCoach.tsx
// (`mirrorMarker`, `mirrorMuscleContent`, `mirrorActiveSet`): the admin saves
// one side only — Mirror there is a preview — so the app builds the other
// side the same way to show what the admin saw.

const _kMuscleRed = '#EF4444';
const _kMuscleBlue = '#3B82F6';
const _kPadRed = '#EF4444';
const _kPadIndigo = '#818CF8';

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

bool _sameColor(String a, String b) => a.toUpperCase() == b.toUpperCase();

/// A pad reflected across the body's midline: the viewer centres the model
/// on x = 0, so it is the same point and normal with x negated; the mesh
/// swaps `.l` / `.r`.
Map<String, dynamic> _mirrorMarker(Map<String, dynamic> marker, int n,
    {String? type}) {
  List<dynamic> flipX(dynamic v) {
    if (v is! List || v.length != 3) return v is List ? v : const [];
    final x = v[0];
    return [x is num ? -x : x, v[1], v[2]];
  }

  final side = marker['side'];
  final mesh = marker['mesh'];
  return {
    ...marker,
    'id': '${marker['id'] ?? 'pad'}_mirror$n',
    'position': flipX(marker['position']),
    'normal': flipX(marker['normal']),
    if (mesh is String && mesh.isNotEmpty) 'mesh': _swapMeshSide(mesh),
    if (side == 'left' || side == 'right') 'side': _otherSide(side as String),
    if (type != null) 'type': type,
  };
}

/// What the opposite-side muscle gets: muscle colour always swapped (red ⇄
/// blue); one pad only → the OTHER pad in the opposite colour (a red Sun
/// becomes an indigo Moon); Sun and Moon → both carried across as they are.
CoachMuscle _mirrorMuscle(CoachMuscle src, String toSide, int n) {
  final muscleColor =
      _sameColor(src.muscleColor, _kMuscleRed) ? _kMuscleBlue : _kMuscleRed;
  String oppositePad(String c) =>
      _sameColor(c, _kPadRed) ? _kPadIndigo : _kPadRed;
  final onlySun = src.sun != null && src.moon == null;
  final onlyMoon = src.moon != null && src.sun == null;
  final base = (
    id: '${src.muscleId}~mirror',
    name: _swapSideInName(src.muscleName, toSide),
    meshes: [for (final m in src.meshNames) _swapMeshSide(m)],
  );
  if (onlySun || onlyMoon) {
    return CoachMuscle(
      muscleId: base.id,
      muscleName: base.name,
      meshNames: base.meshes,
      side: toSide,
      muscleColor: muscleColor,
      sun: onlyMoon ? _mirrorMarker(src.moon!, n, type: 'sun') : null,
      moon: onlySun ? _mirrorMarker(src.sun!, n, type: 'moon') : null,
      sunColor: oppositePad(src.moonColor),
      moonColor: oppositePad(src.sunColor),
    );
  }
  return CoachMuscle(
    muscleId: base.id,
    muscleName: base.name,
    meshNames: base.meshes,
    side: toSide,
    muscleColor: muscleColor,
    sun: src.sun == null ? null : _mirrorMarker(src.sun!, n),
    moon: src.moon == null ? null : _mirrorMarker(src.moon!, n),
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

  /// The set with its other side added, as the website's Mirror button
  /// previews it: the side holding more pads (then more muscles, then left)
  /// is copied to the other side; centre muscles stay single. A muscle whose
  /// twin is already in the set is replaced by the mirror of the source,
  /// except a Sun on one side and a Moon on the other (already a cross-body
  /// pair), which is left as placed. Unchanged when no muscle has a side.
  CoachSet mirrored() {
    int pads(String side) => muscles.where((m) => m.bodySide == side).fold(
        0, (n, m) => n + (m.sun != null ? 1 : 0) + (m.moon != null ? 1 : 0));
    int count(String side) => muscles.where((m) => m.bodySide == side).length;
    if (count('left') + count('right') == 0) return this;
    final diff = (pads('right') - pads('left')) != 0
        ? pads('right') - pads('left')
        : count('right') - count('left');
    final from = diff > 0 ? 'right' : 'left';
    final to = _otherSide(from);

    String key(CoachMuscle m) => m.meshNames.isNotEmpty
        ? ([for (final n in m.meshNames) n.toLowerCase()]..sort()).join('|')
        : m.muscleName.trim().toLowerCase();
    bool onePad(CoachMuscle m) => (m.sun != null) != (m.moon != null);

    final out = [...muscles];
    var n = 0;
    for (final src in muscles.where((m) => m.bodySide == from)) {
      final twin = _mirrorMuscle(src, to, n++);
      final at = out.indexWhere((m) => m != src && key(m) == key(twin));
      if (at == -1) {
        out.add(twin);
        continue;
      }
      final existing = out[at];
      if (onePad(src) &&
          onePad(existing) &&
          (src.sun != null) != (existing.sun != null)) {
        continue; // already a Sun/Moon pair across the body
      }
      out[at] = CoachMuscle(
        muscleId: existing.muscleId,
        muscleName: existing.muscleName,
        meshNames:
            existing.meshNames.isNotEmpty ? existing.meshNames : twin.meshNames,
        side: to,
        muscleColor: twin.muscleColor,
        sun: twin.sun,
        moon: twin.moon,
        sunColor: twin.sunColor,
        moonColor: twin.moonColor,
      );
    }
    return CoachSet(id: id, name: name, muscles: out);
  }

  /// `{name, color, meshes?}` per muscle for the viewer's highlightMuscles:
  /// `meshes` (the API's exact node link) wins over the name.
  List<Map<String, Object>> get muscleHighlights => [
        for (final m in muscles)
          if (m.muscleName.trim().isNotEmpty || m.meshNames.isNotEmpty)
            {
              'name': m.muscleName,
              'color': m.muscleColor,
              if (m.meshNames.isNotEmpty) 'meshes': m.meshNames,
            },
      ];

  List<CoachPadLabel> get padLabels => [
        for (final m in muscles) ...[
          if (m.sun != null)
            CoachPadLabel(
                type: 'sun', muscleName: m.muscleName, color: m.sunColor),
          if (m.moon != null)
            CoachPadLabel(
                type: 'moon', muscleName: m.muscleName, color: m.moonColor),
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
          if (m.sun != null) m.muscleName
      ];
  List<String> get moonMuscles => [
        for (final m in muscles)
          if (m.moon != null) m.muscleName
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
