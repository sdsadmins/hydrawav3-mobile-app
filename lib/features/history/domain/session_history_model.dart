import '../../session_coach/domain/session_coach_models.dart';

class SessionHistoryItem {
  final String? id;
  final String? clientId;
  final String? clientType;
  final List<HistoryProtocol> protocols;
  final List<HistoryDiscomfort> discomfortAreas;
  final String? sessionNotes;
  final String sessionType;
  final SessionCoachRun? sessionCoach;
  final DateTime? createdAt;
  final String? createdBy;

  const SessionHistoryItem({
    this.id,
    this.clientId,
    this.clientType,
    this.createdBy,
    this.protocols = const [],
    this.discomfortAreas = const [],
    this.sessionNotes,
    this.sessionType = 'session',
    this.sessionCoach,
    this.createdAt,
  });

  bool get isGuest => (clientType ?? '').toLowerCase() == 'guest';
  bool get isSessionCoach =>
      sessionType == 'session_coach' || sessionCoach != null;

  /// The post-session check-in: did it help? A plain yes / no answer says so
  /// itself; any other preset answer counts as yes when ranked 4+ of 5. Null
  /// when it was not answered (or only with free text).
  bool? get checkIn {
    final answers = [
      for (final p in protocols)
        for (final qa in p.questionAnswers)
          if (qa.answer.trim().isNotEmpty) qa,
    ];
    for (final qa in answers) {
      final a = qa.answer.trim().toLowerCase();
      if (a == 'yes') return true;
      if (a == 'no') return false;
    }
    final ranks = [
      for (final qa in answers)
        if (qa.rank > 0) qa.rank,
    ];
    if (ranks.isEmpty) return null;
    return ranks.where((r) => r >= 4).length * 2 >= ranks.length;
  }

  SessionHistoryItem copyWith({
    String? sessionType,
    SessionCoachRun? sessionCoach,
    List<HistoryProtocol>? protocols,
  }) =>
      SessionHistoryItem(
        id: id,
        clientId: clientId,
        clientType: clientType,
        createdBy: createdBy,
        protocols: protocols ?? this.protocols,
        discomfortAreas: discomfortAreas,
        sessionNotes: sessionNotes,
        sessionType: sessionType ?? this.sessionType,
        sessionCoach: sessionCoach ?? this.sessionCoach,
        createdAt: createdAt,
      );

  factory SessionHistoryItem.fromJson(Map<String, dynamic> json) {
    return SessionHistoryItem(
      id: json['_id'] as String? ?? json['id'] as String?,
      clientId: json['clientId'] as String?,
      clientType: json['clientType'] as String?,
      protocols: (json['protocols'] as List<dynamic>?)
              ?.map((e) => HistoryProtocol.fromJson(e as Map<String, dynamic>))
              .toList() ??
          [],
      discomfortAreas: (json['discomfortAreas'] as List<dynamic>?)
              ?.map(
                  (e) => HistoryDiscomfort.fromJson(e as Map<String, dynamic>))
              .toList() ??
          [],
      sessionNotes: json['sessionNotes'] as String?,
      sessionType: (json['sessionType'] ?? 'session').toString(),
      sessionCoach: json['sessionCoach'] is Map
          ? SessionCoachRun.fromJson(
              Map<String, dynamic>.from(json['sessionCoach'] as Map))
          : null,
      createdBy: json['createdBy']?.toString(),
      // The server sends UTC ("…Z"); convert once here so every screen shows
      // the local clock time and "today" is the local day (Game Prep's
      // "Prepped ✓ · 9:40", History, Hub stats).
      createdAt: json['createdAt'] != null
          ? DateTime.tryParse(json['createdAt'] as String)?.toLocal()
          : null,
    );
  }
}

int? _parseHistoryDuration(Map<String, dynamic> json) {
  final raw = json['duration'] ??
      json['durationSeconds'] ??
      json['duration_seconds'] ??
      json['totalDurationSeconds'] ??
      json['totalDuration'];

  if (raw is num) return raw.toInt();
  if (raw is String) {
    final parsed = int.tryParse(raw);
    if (parsed != null) return parsed;
    return double.tryParse(raw)?.toInt();
  }
  return null;
}

class HistoryProtocol {
  final String? bodyPart;
  final String? protocol;
  final int? duration;
  final String? deviceName;
  final String? protocolId;
  final String? macAddress;
  final Map<String, dynamic>? advancedSettings;

  /// The post-session outcome check, as answered on the outcomes sheet and
  /// POSTed inside `protocols[].questionAnswers`. This — not the discomfort
  /// scores — is what the outcomes sheet actually collects, so it's the only
  /// source the history row can read an outcome from.
  final List<HistoryQuestionAnswer> questionAnswers;

  const HistoryProtocol({
    this.bodyPart,
    this.protocol,
    this.duration,
    this.deviceName,
    this.protocolId,
    this.macAddress,
    this.advancedSettings,
    this.questionAnswers = const [],
  });

  factory HistoryProtocol.fromJson(Map<String, dynamic> json) {
    return HistoryProtocol(
      bodyPart: json['bodyPart'] as String?,
      protocol: json['protocol'] as String?,
      duration: _parseHistoryDuration(json),
      deviceName: json['deviceName'] as String?,
      protocolId: json['protocolId']?.toString(),
      macAddress: json['macAddress']?.toString(),
      advancedSettings: json['advancedSettings'] is Map
          ? Map<String, dynamic>.from(json['advancedSettings'] as Map)
          : null,
      questionAnswers: (json['questionAnswers'] as List<dynamic>?)
              ?.whereType<Map>()
              .map((e) =>
                  HistoryQuestionAnswer.fromJson(Map<String, dynamic>.from(e)))
              .toList() ??
          const [],
    );
  }
}

/// One answered outcome-check question logged against a protocol.
class HistoryQuestionAnswer {
  final String question;
  final String answer;

  /// 1–5 for a preset answer (higher = better outcome), 0 for free text.
  final int rank;

  const HistoryQuestionAnswer({
    required this.question,
    required this.answer,
    this.rank = 0,
  });

  factory HistoryQuestionAnswer.fromJson(Map<String, dynamic> json) {
    return HistoryQuestionAnswer(
      question: (json['question'] ?? '').toString(),
      answer: (json['answer'] ?? '').toString(),
      rank: (json['rank'] as num?)?.toInt() ?? 0,
    );
  }
}

class HistoryDiscomfort {
  final String? bodyPart;
  final String? side;
  final int? discomfortBefore;
  final int? discomfortAfter;
  final String? behavior;
  final String? notes;

  const HistoryDiscomfort({
    this.bodyPart,
    this.side,
    this.discomfortBefore,
    this.discomfortAfter,
    this.behavior,
    this.notes,
  });

  factory HistoryDiscomfort.fromJson(Map<String, dynamic> json) {
    return HistoryDiscomfort(
      bodyPart:
          json['discompfortbodyPart'] as String? ?? json['bodyPart'] as String?,
      side: json['side'] as String?,
      discomfortBefore: json['discomfortBefore'] as int?,
      discomfortAfter: json['discomfortAfter'] as int?,
      behavior: json['behavior'] as String?,
      notes: json['notes'] as String?,
    );
  }
}

class DashboardStats {
  final int totalSessions;
  final int totalClients;
  final Map<String, dynamic> raw;

  const DashboardStats({
    this.totalSessions = 0,
    this.totalClients = 0,
    this.raw = const {},
  });

  factory DashboardStats.fromJson(Map<String, dynamic> json) {
    return DashboardStats(
      totalSessions: json['totalSessions'] as int? ?? 0,
      totalClients: json['totalClients'] as int? ?? 0,
      raw: json,
    );
  }
}

/// "2:35 pm".
String clockLabel(DateTime at) {
  final l = at.toLocal();
  final h = l.hour % 12 == 0 ? 12 : l.hour % 12;
  return '$h:${l.minute.toString().padLeft(2, '0')} '
      '${l.hour < 12 ? 'am' : 'pm'}';
}

/// "Today", "Yesterday", "Wed 2 Dec" (with the year when it is not this one).
String dayLabel(DateTime at, {DateTime? now}) {
  final l = at.toLocal();
  final n = now ?? DateTime.now();
  final days = DateTime.utc(n.year, n.month, n.day)
      .difference(DateTime.utc(l.year, l.month, l.day))
      .inDays;
  if (days == 0) return 'Today';
  if (days == 1) return 'Yesterday';
  const wk = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  const mo = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];
  return '${wk[l.weekday - 1]} ${l.day} ${mo[l.month - 1]}'
      '${l.year == n.year ? '' : ' ${l.year}'}';
}
