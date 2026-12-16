import '../config/app_config_store.dart';

class AppConstants {
  AppConstants._();

  // Timeouts
  static const Duration connectTimeout = Duration(seconds: 15);
  static const Duration receiveTimeout = Duration(seconds: 30);
  static const Duration aiAnalysisTimeout = Duration(minutes: 5);
  static const Duration aiChatTimeout = Duration(minutes: 2);

  /// `performance-chat/message` and `recovery-chat/message`. Each turn embeds
  /// the message and runs a model round trip server-side — measured at ~95 s
  /// per turn against the dev backend, so the 30 s [receiveTimeout] default
  /// aborted EVERY send and the assistant answered "Couldn't reach the
  /// assistant" no matter what was typed.
  static const Duration padChatTimeout = Duration(minutes: 3);

  // Token
  static const Duration tokenRefreshBuffer = Duration(minutes: 5);
  static const Duration accessTokenExpiry = Duration(days: 1);
  static const Duration refreshTokenExpiry = Duration(days: 7);

  // Pagination
  static const int defaultPageSize = 50;
  static const int defaultPage = 1;

  // Protocol cache
  static const Duration protocolCacheStaleness = Duration(hours: 1);

  // Presets
  static const int maxPresets = 3;

  // Discomfort scale
  static const int discomfortMin = 0;
  static const int discomfortMax = 10;

  // Subscription tiers
  static const String tierFree = 'free';
  static const String tierPaid = 'practitioner';

  // App info
  static const String appName = 'Hydrawav3';
  static const String supportEmail = 'support@hydrawav3.com';
  static const String privacyPolicyUrl = 'https://www.hydrawav3.com/privacy';
  static const String termsUrl = 'https://www.hydrawav3.com/terms';

  // Version and Release Notes
  /// The installed build's version and build number (read from the package in
  /// `main()`), so Legal/More always match what is installed. The literals are
  /// only a fallback for tests, where no package info is loaded.
  static String get appVersion => AppConfigStore.appVersion.isNotEmpty
      ? AppConfigStore.appVersion
      : '1.0.11';
  static String get buildNumber => AppConfigStore.appBuild.isNotEmpty
      ? AppConfigStore.appBuild
      : '18';
}
