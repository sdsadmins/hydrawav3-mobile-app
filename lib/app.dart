import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/config/app_config_gate.dart';
import 'core/router/app_router.dart';
import 'core/constants/theme_constants.dart';
import 'core/theme/app_theme.dart';
import 'core/theme/theme_mode_provider.dart';
import 'core/theme/text_scale_provider.dart';
import 'features/session/presentation/widgets/session_outcome_gate.dart';
import 'features/session/services/plus_reconnect_watchdog.dart';

class HydrawavApp extends ConsumerWidget {
  const HydrawavApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(routerProvider);
    final themeMode = ref.watch(themeModeProvider);
    final textScale = ref.watch(textScaleProvider);
    final platformBrightness =
        WidgetsBinding.instance.platformDispatcher.platformBrightness;
    final effectiveBrightness = switch (themeMode) {
      ThemeMode.dark => Brightness.dark,
      ThemeMode.system => platformBrightness,
      _ => Brightness.light,
    };

    ThemeConstants.useBrightness(effectiveBrightness);

    return MaterialApp.router(
      title: 'Hydrawav3',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: themeMode,
      scrollBehavior: const _AppScrollBehavior(),
      routerConfig: router,
      // Sits above every route so a session that ends off-screen still gets its
      // post-session screen — see [SessionOutcomeGate]. PlusReconnectWatchdog
      // is nested the same way so its "bring the device back in range" nag is
      // visible from any screen (session screen, device list, anywhere), not
      // just while SessionScreen itself is mounted.
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          // The phone's own text size (Android 14+ scales big text less, so
          // it can't be read off one size) times the in-app text size.
          textScaler: _AppTextScaler(
            MediaQuery.textScalerOf(context),
            textScale,
          ),
        ),
        // Update required / maintenance (server mobile-app-config) cover
        // everything below them.
        child: AppConfigGate(
          child: SessionOutcomeGate(
            child: PlusReconnectWatchdog(
              child: child ?? const SizedBox.shrink(),
            ),
          ),
        ),
      ),
    );
  }
}

class _AppScrollBehavior extends MaterialScrollBehavior {
  const _AppScrollBehavior();

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) {
    return const ClampingScrollPhysics();
  }
}

/// The system [TextScaler] multiplied by the in-app text size, kept between
/// 0.8x and 2x of the original font size.
class _AppTextScaler extends TextScaler {
  final TextScaler base;
  final double factor;
  const _AppTextScaler(this.base, this.factor);

  @override
  double scale(double fontSize) {
    final v = base.scale(fontSize) * factor;
    return v.clamp(fontSize * 0.8, fontSize * 2.0).toDouble();
  }

  @override
  // ignore: deprecated_member_use
  double get textScaleFactor =>
      // ignore: deprecated_member_use
      (base.textScaleFactor * factor).clamp(0.8, 2.0).toDouble();

  @override
  bool operator ==(Object other) =>
      other is _AppTextScaler && other.base == base && other.factor == factor;

  @override
  int get hashCode => Object.hash(base, factor);
}
