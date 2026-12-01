import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logger/logger.dart';

import '../constants/api_endpoints.dart';
import '../constants/app_constants.dart';
import 'auth_interceptor.dart';

final loggerProvider = Provider<Logger>((ref) => Logger(
      printer: PrettyPrinter(methodCount: 0, printTime: true),
    ));

/// Dio instance for Django backend (auth, profile, organizations, sensors)
final djangoDioProvider = Provider<Dio>((ref) {
  final dio = Dio(BaseOptions(
    baseUrl: ApiEndpoints.djangoBaseUrl,
    connectTimeout: AppConstants.connectTimeout,
    receiveTimeout: AppConstants.receiveTimeout,
    headers: {
      'Content-Type': 'application/json',
      'Accept': 'application/json',
    },
  ));

  dio.interceptors.add(ref.read(authInterceptorProvider));
  if (kDebugMode) dio.interceptors.add(_requestLog(ref));

  return dio;
});

/// Request log for debug builds only. Headers are never printed — they carry
/// the `Authorization: Bearer …` token.
LogInterceptor _requestLog(Ref ref) => LogInterceptor(
      requestHeader: false,
      requestBody: false,
      responseHeader: false,
      responseBody: false,
      logPrint: (obj) => ref.read(loggerProvider).d(obj),
    );

/// Dio instance for Node.js backend (clients, protocols, payments, intake)
final nodeDioProvider = Provider<Dio>((ref) {
  final dio = Dio(BaseOptions(
    baseUrl: ApiEndpoints.nodeBaseUrl,
    connectTimeout: AppConstants.connectTimeout,
    receiveTimeout: AppConstants.receiveTimeout,
    headers: {
      'Content-Type': 'application/json',
      'Accept': 'application/json',
    },
  ));

  dio.interceptors.add(ref.read(authInterceptorProvider));
  if (kDebugMode) dio.interceptors.add(_requestLog(ref));

  return dio;
});

/// Dio instance for device control (Wi-Fi commands)
final deviceDioProvider = Provider<Dio>((ref) {
  final dio = Dio(BaseOptions(
    baseUrl: ApiEndpoints.deviceControlUrl,
    connectTimeout: AppConstants.connectTimeout,
    receiveTimeout: AppConstants.receiveTimeout,
    headers: {'Content-Type': 'application/json'},
  ));

  dio.interceptors.add(ref.read(authInterceptorProvider));

  return dio;
});
