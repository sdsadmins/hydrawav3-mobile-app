import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/storage/preferences.dart';
import '../../../clients/domain/client_model.dart';
import '../../../session_coach/domain/session_coach_models.dart';

// ===========================================================================
// v7 Session Plan state (`#scr-setup`, KT-unitplan).
//
// Planning is per unit: each unit card picks its own body area, option,
// protocol and Mirror. There is no bulk assign. Kept in providers (not the
// screen's State) because the tab shell disposes the Session screen on
// navigation.
// ===========================================================================

const _kGoalPref = 'session_support_goal_v7';

/// The SUPPORT switch (Activation | Recovery). It filters the body areas a
/// unit card offers and sets the default protocol for units nobody has
/// picked a protocol on. Persisted, like the prototype's `localStorage`.
class SessionGoalNotifier extends StateNotifier<String> {
  final Ref _ref;
  SessionGoalNotifier(this._ref) : super(_read(_ref));

  static String _read(Ref ref) {
    try {
      final v = ref.read(sharedPreferencesProvider).getString(_kGoalPref);
      if (v == kSupportActivation || v == kSupportRecovery) return v!;
    } catch (_) {}
    return kSupportRecovery;
  }

  bool get saved {
    try {
      return _ref.read(sharedPreferencesProvider).getString(_kGoalPref) != null;
    } catch (_) {
      return false;
    }
  }

  /// The default protocol's side, used until the practitioner picks one.
  /// Not saved.
  void suggest(String goal) {
    if (saved || state == goal) return;
    if (goal == kSupportActivation || goal == kSupportRecovery) state = goal;
  }

  void set(String goal) {
    if (goal != kSupportActivation && goal != kSupportRecovery) return;
    state = goal;
    try {
      _ref.read(sharedPreferencesProvider).setString(_kGoalPref, goal);
    } catch (_) {}
  }
}

final sessionGoalProvider =
    StateNotifierProvider<SessionGoalNotifier, String>(
        (ref) => SessionGoalNotifier(ref));

/// One unit's pad placement plan ("Use this option" on that unit's card).
class UnitPadPlan {
  /// The admin Session Coach the option came from (intake `sessionCoach`).
  final String coachId;
  final String bodyPartId;
  final String bodyPartName;
  final String goal;

  /// 0-based option index.
  final int option;
  final String setId;
  final String setName;
  final String protocolId;
  final String protocolName;

  /// 'recommended' | 'alternative' | 'pick'
  final String kind;
  final bool mirror;

  /// "Sun right · Moon left" for the padline, when the set has sides.
  final String sides;

  const UnitPadPlan({
    required this.coachId,
    required this.bodyPartId,
    required this.bodyPartName,
    required this.goal,
    required this.option,
    required this.setId,
    required this.setName,
    required this.protocolId,
    required this.protocolName,
    this.kind = 'recommended',
    this.mirror = false,
    this.sides = '',
  });

  UnitPadPlan copyWith({
    String? protocolId,
    String? protocolName,
    String? kind,
  }) =>
      UnitPadPlan(
        coachId: coachId,
        bodyPartId: bodyPartId,
        bodyPartName: bodyPartName,
        goal: goal,
        option: option,
        setId: setId,
        setName: setName,
        protocolId: protocolId ?? this.protocolId,
        protocolName: protocolName ?? this.protocolName,
        kind: kind ?? this.kind,
        mirror: mirror,
        sides: sides,
      );

  /// "Pads: Lower back · Option 1 · Sun right · Moon left".
  String get padline => [
        'Pads: $bodyPartName',
        'Option ${option + 1}',
        if (sides.isNotEmpty) sides,
      ].join(' · ');
}

/// deviceId → that unit's plan. Cleared per unit by Reset / Clear this unit,
/// and for every unit by Reset all. Picking a client never clears it.
final unitPadPlansProvider =
    StateProvider<Map<String, UnitPadPlan>>((ref) => const {});

/// deviceId → the body area chosen on that unit's card before an option is
/// used (the prototype's coach `draft[devId].area`). Null / missing = the
/// card asks "Which area are we working on?".
final unitPadAreaProvider =
    StateProvider<Map<String, String>>((ref) => const {});

/// The person on one unit when it is not the session's client (v7 `d._who`,
/// the `lc-who` chip). Missing = same as the session. A value with a null
/// client is a guest on that unit. Cleared after Start.
class UnitWho {
  final Client? client;
  const UnitWho(this.client);
  bool get guest => client == null;
}

final unitClientProvider =
    StateProvider<Map<String, UnitWho>>((ref) => const {});

/// The card whose pad placement body is open (one at a time, v7 H0).
final openUnitCardProvider = StateProvider<String?>((ref) => null);
