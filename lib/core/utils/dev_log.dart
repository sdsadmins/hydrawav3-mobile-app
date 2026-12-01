import 'package:flutter/foundation.dart';

/// Console line for debug builds only. Plain `print` (and `debugPrint`) still
/// reach logcat in a release build, so anything about requests, tokens or
/// user data must go through this instead.
void devPrint(Object? message) {
  if (kDebugMode) debugPrint('$message');
}
