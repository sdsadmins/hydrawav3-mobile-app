import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/api_endpoints.dart';
import '../../../core/network/dio_client.dart';
import 'coach_plan_store.dart';
import '../domain/session_coach_models.dart';

/// Reads the Session Coach plans the admin authors on the website
/// (Node `session-coach` module). Read-only from the app.
class SessionCoachRepository {
  final Dio _dio;
  SessionCoachRepository(this._dio);

  /// Active body parts with their ids (`GET /body-part`). The endpoint pages
  /// (10 per page by default), so every page is read.
  Future<List<CoachBodyPart>> bodyParts() async {
    final list = <dynamic>[];
    for (var page = 1; page <= 20; page++) {
      final res = await _dio.get(ApiEndpoints.bodyParts,
          queryParameters: {'page': page, 'perPage': 100});
      final data = res.data;
      list.addAll(data is List
          ? data
          : (data is Map && data['data'] is List)
              ? data['data'] as List
              : const []);
      final paging = data is Map ? data['pagination'] : null;
      if (paging is! Map || paging['hasNextPage'] != true) break;
    }
    return list
        .whereType<Map>()
        .where((m) => m['isActive'] != false)
        .map((m) => CoachBodyPart(
              id: (m['_id'] ?? m['id'] ?? '').toString(),
              name: (m['partName'] ?? '').toString(),
            ))
        .where((b) => b.id.isNotEmpty && b.name.isNotEmpty)
        .toList();
  }

  /// Active coaches for one body part, newest first (server order). A body
  /// part with none returns an empty list.
  Future<List<SessionCoach>> byBodyPart(String bodyPartId) async {
    try {
      final res =
          await _dio.get(ApiEndpoints.sessionCoachByBodyPart(bodyPartId));
      final data = res.data;
      final list = data is List
          ? data
          : (data is Map && data['data'] is List)
              ? data['data'] as List
              : const [];
      final coaches = list
          .whereType<Map>()
          .map((m) => SessionCoach.fromJson(Map<String, dynamic>.from(m)))
          .toList();
      // The coach response doesn't always carry `meshMuscleName` (live
      // sends it on neither coach route); the website takes it from the
      // body part's muscle list instead, so do the same.
      if (!coaches.any((c) => c.hasMuscleWithoutMesh)) return coaches;
      final links = await muscleMeshLinks(bodyPartId);
      if (links.isEmpty) return coaches;
      return [for (final c in coaches) c.withMeshLinks(links)];
    } on DioException catch (e) {
      if (e.response?.statusCode == 404) return const [];
      rethrow;
    }
  }

  /// Muscle id → its linked Z-Anatomy nodes, from `GET muscle/bodyPart/:id`.
  /// Empty on any failure: the viewer then falls back to the muscle name, as
  /// before.
  Future<Map<String, List<String>>> muscleMeshLinks(String bodyPartId) async {
    try {
      final res = await _dio.get(ApiEndpoints.musclesByBodyPart(bodyPartId));
      final data = res.data;
      final list = data is List
          ? data
          : (data is Map && data['data'] is List)
              ? data['data'] as List
              : const [];
      return parseMuscleMeshLinks(list);
    } catch (_) {
      return const {};
    }
  }

  /// The client's latest saved Session Coach intake. Older server deployments
  /// may not have this route yet; callers can keep using the phone's cached
  /// plan in that case.
  Future<SessionCoachRun?> recentRun(String clientId) async {
    return (await recentPlan(clientId))?.run;
  }

  /// The client's latest Session Coach plan, including per-device advanced
  /// settings from the intake's `protocols[]` entries.
  Future<CoachPlanRecord?> recentPlan(String clientId) async {
    try {
      final res = await _dio.get(
        ApiEndpoints.recentSessionCoachByClient(clientId),
        queryParameters: {'limit': 1},
      );
      final data = res.data;
      final records = data is List
          ? data
          : data is Map && data['data'] is List
              ? data['data'] as List
              : data is Map
                  ? [data]
                  : const [];
      if (records.isEmpty || records.first is! Map) return null;
      final intake = Map<String, dynamic>.from(records.first as Map);
      return CoachPlanRecord.fromIntake(intake);
    } on DioException catch (e) {
      if (e.response?.statusCode == 404) return null;
      rethrow;
    }
  }
}

final sessionCoachRepositoryProvider = Provider<SessionCoachRepository>(
  (ref) => SessionCoachRepository(ref.read(nodeDioProvider)),
);

final coachBodyPartsProvider =
    FutureProvider.autoDispose<List<CoachBodyPart>>((ref) {
  return ref.read(sessionCoachRepositoryProvider).bodyParts();
});

final sessionCoachesByBodyPartProvider = FutureProvider.autoDispose
    .family<List<SessionCoach>, String>((ref, bodyPartId) {
  return ref.read(sessionCoachRepositoryProvider).byBodyPart(bodyPartId);
});
