import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/router/route_names.dart';
import '../../../../core/theme/hw_tokens.dart';
import '../../../../core/theme/widgets/hw_primitives.dart';

/// The AI Hub, ported from the UI spec's `renderAIHub()`
/// (app.js:2708).
class AiHubScreen extends ConsumerWidget {
  const AiHubScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = RefPalette.of(context);
    return Scaffold(
      backgroundColor: p.bg,
      body: SafeArea(
        bottom: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(18, 0, 18, 108),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              HwBackBar(
                title: 'AI Hub',
                subtitle: 'Chat about protocols, placement, and recovery',
                onBack: () => _back(context),
              ),
              const SizedBox(height: HwSpace.s2),

              // 1 — AI Assistant, on the dark hero fill.
              _HeroCard(
                title: 'AI Assistant',
                pill: 'Chat',
                body: 'Ask about protocols, placement, and recovery, '
                    'with streaming answers.',
                onTap: () => context.go(RoutePaths.assistant),
              ),

            ],
          ),
        ),
      ),
    );
  }

  void _back(BuildContext context) {
    if (context.canPop()) {
      context.pop();
    } else {
      context.go(RoutePaths.settings);
    }
  }
}

class _HeroCard extends StatelessWidget {
  final String title;
  final String pill;
  final String body;
  final VoidCallback onTap;

  const _HeroCard({
    required this.title,
    required this.pill,
    required this.body,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    const cream = Color(0xFFF2E9E2);

    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: HwPress(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(HwSpace.s4),
          decoration: BoxDecoration(
            gradient: p.heroGrad,
            borderRadius: BorderRadius.circular(HwRadius.lg),
            boxShadow: p.shadow,
          ),
          clipBehavior: Clip.antiAlias,
          child: Stack(
            children: [
              // `.tile-glow` — the soft radial bleed off the bottom-right.
              Positioned(
                right: -40,
                bottom: -52,
                child: Container(
                  width: 130,
                  height: 130,
                  decoration: const BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: RadialGradient(
                      colors: [
                        Color.fromRGBO(255, 255, 255, .28),
                        Colors.transparent
                      ],
                      stops: [0, .7],
                    ),
                  ),
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          title,
                          style: const TextStyle(
                            fontSize: HwType.md,
                            fontWeight: FontWeight.w600,
                            color: cream,
                          ),
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: const Color.fromRGBO(255, 255, 255, .15),
                          borderRadius: BorderRadius.circular(HwRadius.pill),
                        ),
                        child: Text(
                          pill,
                          style: const TextStyle(
                            fontSize: HwType.eyebrow,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFFDDCABF),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    body,
                    style: TextStyle(
                      fontSize: HwType.cap,
                      height: 1.45,
                      color: cream.withValues(alpha: .85),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
