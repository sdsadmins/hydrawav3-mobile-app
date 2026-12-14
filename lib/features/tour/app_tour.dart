import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/router/app_router.dart' show rootNavigatorKey;
import '../../core/router/route_names.dart';
import '../../core/storage/preferences.dart';
import '../../core/theme/widgets/hw_icon.dart';

// ===========================================================================
// The app tour (v7.3 TR-tour).
//
// First launch: a welcome card, "Welcome to Hydrawav3 Pro", with Start the
// tour and Skip for now. Either answer is remembered, so it never pops up
// again by itself. The tour runs on the live screens: everything dims except
// the part being explained, and a card beside it says what it is, with
// N of 10, Back, Next and Skip tour. It moves between tabs, NEVER starts a
// session or changes a setting, and the tab it is on stays marked with a
// copper ring on the bottom nav (Annie UX-03).
//
// Replay any time: the ? on the Hub, the Hub's "New here?" card, or More >
// Replay the app tour.
//
// Targets: a screen wraps a part in `KeyedSubtree(key: tourKey('hub.quick'))`.
// A step whose targets are not on screen falls back to its bottom-nav tab, so
// the tour still points somewhere real.
// ===========================================================================

const String _kTourFinishedKey = 'app_tour_finished_v1';
const String _kTourCardClosedKey = 'app_tour_card_closed_v1';

/// v7 `KEY` (`hw3app_v6_v73tour_v1`): set once the welcome was answered or
/// the tour was started, so the welcome never offers itself twice.
const String _kTourSeenKey = 'app_tour_seen_v1';

/// Whether the tour has been finished (v7 `{how: 'finished'}`).
final appTourFinishedProvider = StateProvider<bool>((ref) {
  return ref.read(sharedPreferencesProvider).getBool(_kTourFinishedKey) ??
      false;
});

/// Whether the Hub's "New here?" card was closed (v7 `…_v73tour_v1_card`).
final appTourCardClosedProvider = StateProvider<bool>((ref) {
  return ref.read(sharedPreferencesProvider).getString(_kTourCardClosedKey) !=
      null;
});

/// True while the tour is on screen (v7 `html.tr-running`): the Hub hides
/// its "New here?" card meanwhile.
final appTourRunningProvider = StateProvider<bool>((ref) => false);

/// Hides the "New here?" card for good and remembers when.
void closeAppTourCard(WidgetRef ref) {
  ref
      .read(sharedPreferencesProvider)
      .setString(_kTourCardClosedKey, DateTime.now().toIso8601String());
  ref.read(appTourCardClosedProvider.notifier).state = true;
}

// ---------------------------------------------------------------------------
// Targets
// ---------------------------------------------------------------------------

final Map<String, GlobalKey> _tourKeys = {};

/// The stable key a screen puts on a part the tour explains.
GlobalKey tourKey(String id) =>
    _tourKeys.putIfAbsent(id, () => GlobalKey(debugLabel: 'tour:$id'));

Rect? _rectOf(String id) {
  final ctx = _tourKeys[id]?.currentContext;
  final box = ctx?.findRenderObject();
  if (box is! RenderBox || !box.attached || !box.hasSize) return null;
  if (box.size.isEmpty) return null;
  return box.localToGlobal(Offset.zero) & box.size;
}

// ---------------------------------------------------------------------------
// The ten steps (v7 PRO_STEPS, wording as approved 12-08)
// ---------------------------------------------------------------------------

class _TourStep {
  final String title;
  final String body;

  /// Where the step happens: the tab's route.
  final String route;

  /// The bottom-nav tab this step lives on (ring, and the fallback target).
  final int tab;
  final List<String> targets;

  /// Scroll the screen to the top first (the Hub header step).
  final bool toTop;

  /// A screen action run before the step shows (see [setTourAction]), e.g.
  /// opening the first unit's pad placement.
  final String? action;

  /// Page guides: the step is left out when this target is not on the page
  /// (v7 `need`), e.g. no unit connected.
  final String? need;

  const _TourStep({
    required this.title,
    required this.body,
    required this.route,
    required this.tab,
    this.targets = const [],
    this.toTop = false,
    this.action,
    this.need,
  });
}

// ---------------------------------------------------------------------------
// Screen actions a guide may run (it only shows and opens things, and puts
// back what it opened).
// ---------------------------------------------------------------------------

final Map<String, Future<void> Function()> _tourActions = {};

/// A screen registers (or, with null, removes) an action a guide step names.
void setTourAction(String id, Future<void> Function()? run) {
  if (run == null) {
    _tourActions.remove(id);
  } else {
    _tourActions[id] = run;
  }
}

Future<void> _runAction(String? id) async {
  final run = id == null ? null : _tourActions[id];
  if (run == null) return;
  try {
    await run();
  } catch (_) {}
}

// ---------------------------------------------------------------------------
// Page guides (v7.3 TR-tour PRO_PAGES): the ? at the top of a page replays a
// short guide to that page only. The ten-step app tour stays the overview.
// ---------------------------------------------------------------------------

class _TourPage {
  final String name;
  final List<_TourStep> steps;

  /// Run when the guide ends: puts back what the guide opened.
  final String? after;
  const _TourPage({required this.name, required this.steps, this.after});
}

const Map<String, _TourPage> _kProPages = {
  'session': _TourPage(
    name: 'Session',
    after: 'session.close',
    steps: [
      _TourStep(
        title: 'Who the session is for',
        body: 'Pick a client, or stay on Guest (Guest sessions are saved '
            'under Guest in Clients). Load last session brings back the '
            'units, protocols and pad placements from their last visit.',
        route: RoutePaths.devices,
        tab: 1,
        targets: ['session.who', 'session.last'],
        toTop: true,
        action: 'session.close',
      ),
      _TourStep(
        title: 'Each unit',
        body: 'Every connected unit has its own card. USE puts it in this '
            'session, tap the protocol to change what it runs, and Locate '
            'makes it chime so you know which one it is.',
        route: RoutePaths.devices,
        tab: 1,
        targets: ['session.unit'],
        action: 'session.close',
        need: 'session.unit',
      ),
      _TourStep(
        title: 'Auto-connect',
        body: 'With Auto-connect on, this phone links to every unit switched '
            'on nearby. If another phone at your practice uses the app, turn '
            'it off here so each of you connects only the units you pick.',
        route: RoutePaths.devices,
        tab: 1,
        targets: ['session.units'],
        action: 'session.close',
        need: 'session.units',
      ),
      _TourStep(
        title: 'Pad placement in 3D',
        body: 'Choose pad placement, pick the body part, then swipe Options '
            '1, 2 and 3. Mirror switches sides, expand opens the full 3D '
            'view, and Use this option sets it for this unit only.',
        route: RoutePaths.devices,
        tab: 1,
        targets: ['session.plan'],
        action: 'session.open',
        need: 'session.unit',
      ),
      _TourStep(
        title: 'Just this unit',
        body: 'Locate and Clear this unit sit right under the options. '
            'Advanced, on the card, holds this unit\u2019s own pad settings '
            'and Disconnect.',
        route: RoutePaths.devices,
        tab: 1,
        targets: ['session.acts'],
        action: 'session.open',
        need: 'session.unit',
      ),
      _TourStep(
        title: 'Start',
        body: 'Start runs every unit you switched on, each with its own '
            'protocol and pads. Check the summary above it before you press.',
        route: RoutePaths.devices,
        tab: 1,
        targets: ['session.start'],
        action: 'session.close',
      ),
    ],
  ),
  'assistant': _TourPage(
    name: 'Assistant',
    steps: [
      _TourStep(
        title: 'Ask in your own words',
        body: 'Type a question, like “who needs a session today?” or '
            '“pads for lower back”, and send it.',
        route: RoutePaths.assistant,
        tab: 2,
        targets: ['assistant.ask'],
      ),
      _TourStep(
        title: 'Today',
        body: 'How many clients still need a session today, and how many '
            'units are connected, before you ask anything.',
        route: RoutePaths.assistant,
        tab: 2,
        targets: ['assistant.today'],
        need: 'assistant.today',
      ),
      _TourStep(
        title: 'Recent and shortcuts',
        body: 'Your recent clients sit here. Tap one to pick up where you '
            'left off, or use a shortcut to jump straight to a task.',
        route: RoutePaths.assistant,
        tab: 2,
        targets: ['assistant.dock'],
        need: 'assistant.dock',
      ),
      _TourStep(
        title: 'Suggestions',
        body: 'Not sure what to ask? Tap a suggestion. Answers come back as '
            'cards with buttons like Load and 3D, so you can act on them '
            'straight away.',
        route: RoutePaths.assistant,
        tab: 2,
        targets: ['assistant.try'],
        need: 'assistant.try',
      ),
    ],
  ),
  'more': _TourPage(
    name: 'More',
    steps: [
      _TourStep(
        title: 'Your organization',
        body: 'The organization you are working in. Switch moves you to '
            'another one, or adds a new one.',
        route: RoutePaths.settings,
        tab: 4,
        targets: ['more.org'],
        toTop: true,
        need: 'more.org',
      ),
      _TourStep(
        title: 'Team',
        body: 'Add the other practitioners here. Each one gets their own '
            'login.',
        route: RoutePaths.settings,
        tab: 4,
        targets: ['more.team'],
        need: 'more.team',
      ),
      _TourStep(
        title: 'Plan & usage',
        body: 'Your plan and what is left on it.',
        route: RoutePaths.settings,
        tab: 4,
        targets: ['more.plan'],
      ),
      _TourStep(
        title: 'This guide and the tour',
        body: 'Replay the full app tour from here any time. Every page also '
            'has a ? at the top that replays its own guide.',
        route: RoutePaths.settings,
        tab: 4,
        targets: ['more.replay'],
      ),
    ],
  ),
  'clients': _TourPage(
    name: 'Clients',
    after: 'clients.list',
    steps: [
      _TourStep(
        title: 'Clients and History',
        body: 'Clients is your roster and History is every session. The '
            'numbers show who has had a session today and who has not yet.',
        route: RoutePaths.users,
        tab: 3,
        targets: ['clients.top', 'clients.stats'],
        toTop: true,
        action: 'clients.list',
      ),
      _TourStep(
        title: 'A client',
        body: 'Each row shows when they last had a session. Tap it to open '
            'their profile and past sessions.',
        route: RoutePaths.users,
        tab: 3,
        targets: ['clients.row'],
        action: 'clients.list',
        need: 'clients.row',
      ),
      _TourStep(
        title: 'Start for them',
        body: 'The play button opens Session with this client already picked, '
            'so you go straight to their units and pads.',
        route: RoutePaths.users,
        tab: 3,
        targets: ['clients.play'],
        action: 'clients.list',
        need: 'clients.play',
      ),
      _TourStep(
        title: 'History',
        body: 'Every session by day, newest first. Check-in shows whether the '
            'client answered how they felt afterward.',
        route: RoutePaths.users,
        tab: 3,
        targets: ['clients.top'],
        action: 'clients.history',
      ),
    ],
  ),
};

/// The ? at the top of a page: that page's own guide (v7 `HW3Tour.page`).
void startPageTour(BuildContext context, String page) {
  final c = _containerOf(context);
  final pg = _kProPages[page];
  if (c == null || pg == null) return;
  final overlay = rootNavigatorKey.currentState?.overlay ??
      Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) return;
  final steps = pg.steps
      .where((s) => s.need == null || _tourKeys[s.need]?.currentContext != null)
      .toList();
  if (steps.isEmpty) return;
  final router = GoRouter.of(context);
  _endTour(quiet: true);
  c.read(appTourRunningProvider.notifier).state = true;
  _entry = OverlayEntry(
    builder: (_) => _TourOverlay(
      steps: steps,
      label: pg.name,
      router: router,
      onEnd: (how) async {
        _endTour();
        c.read(appTourRunningProvider.notifier).state = false;
        await _runAction(pg.after);
        final ctx = rootNavigatorKey.currentContext;
        if (ctx != null && ctx.mounted) {
          ScaffoldMessenger.maybeOf(ctx)
            ?..clearSnackBars()
            ..showSnackBar(const SnackBar(
                content: Text('Tap ? at the top to see this again')));
        }
      },
    ),
  );
  overlay.insert(_entry!);
}

const List<_TourStep> _kProSteps = [
  _TourStep(
    title: 'Your Hub',
    body: 'Every day starts here. Switch teams at the top, see Rentals and '
        'Game day, and everything below is one tap from a session.',
    route: RoutePaths.home,
    tab: 0,
    targets: ['hub.greeting', 'hub.chips'],
    toTop: true,
  ),
  _TourStep(
    title: 'Quick Start',
    body: 'Run the same protocol on every connected unit with a single tap. '
        'Search for a protocol or pick a recently used one, then tap Start.',
    route: RoutePaths.home,
    tab: 0,
    targets: ['hub.quick'],
  ),
  _TourStep(
    title: 'Pad Placements',
    body: 'Choose Activation or Recovery and a body part to see Options 1, 2 '
        'and 3 on the 3D model. Mirror switches sides, the expand button '
        'shows the why and the muscles, and Use this option sets one unit.',
    route: RoutePaths.home,
    tab: 0,
    targets: ['hub.pads'],
  ),
  _TourStep(
    title: 'Protocols',
    body: 'Every protocol, grouped by goal. Open a goal to see its protocols, '
        'or browse by body part to find one for the area you are working on.',
    route: RoutePaths.home,
    tab: 0,
    targets: ['hub.protocols'],
  ),
  _TourStep(
    title: 'Your units',
    body: 'Each unit has its own card. USE turns it on, LOCATE makes it '
        'chime, tap the protocol to change it, and Choose pad placement sets '
        'where the pads go. With Auto-connect on, this phone links to every '
        'unit switched on nearby. Turn it off if another phone at your '
        'practice uses the app.',
    route: RoutePaths.devices,
    tab: 1,
    targets: ['session.units'],
  ),
  _TourStep(
    title: 'Who the session is for',
    body: 'Pick a client here, or stay on Guest. Guest sessions are saved '
        'under Guest in Clients. A client’s last session shows '
        'underneath, and Load sets every unit up exactly as it ran before.',
    route: RoutePaths.devices,
    tab: 1,
    targets: ['session.who'],
  ),
  _TourStep(
    title: 'Start',
    body: 'Press play to start every unit that is switched on. The live '
        'screen shows each unit’s timer, you can pause or stop any '
        'unit, and a short check-in follows.',
    route: RoutePaths.devices,
    tab: 1,
    targets: ['session.start'],
  ),
  _TourStep(
    title: 'Clients',
    body: 'See who has had a session today and who still needs one. The play '
        'button on a client opens the Session page with them picked. History '
        'is the next tab.',
    route: RoutePaths.users,
    tab: 3,
    targets: ['clients.top'],
  ),
  _TourStep(
    title: 'Assistant',
    body: 'Type in plain words: who still needs a session, what you ran for '
        'someone last time, or where the pads go for a body part. Answers '
        'come with buttons you can tap.',
    route: RoutePaths.assistant,
    tab: 2,
    targets: ['assistant.ask'],
  ),
  _TourStep(
    title: 'More',
    body: 'Your organization, team and rosters live here, with Unit Center, '
        'Client Rentals and your plan. Replay this tour from More any time.',
    route: RoutePaths.settings,
    tab: 4,
    targets: ['more.org'],
    toTop: true,
  ),
];

// ---------------------------------------------------------------------------
// Start / end
// ---------------------------------------------------------------------------

OverlayEntry? _entry;

ProviderContainer? _containerOf(BuildContext context) {
  try {
    return ProviderScope.containerOf(context, listen: false);
  } catch (_) {
    return null;
  }
}

void _markSeen(ProviderContainer c, String how) {
  c.read(sharedPreferencesProvider).setString(_kTourSeenKey, how);
}

/// v7 `start()`: runs the tour of the ten things used most.
Future<void> startAppTour(BuildContext context, WidgetRef ref) async {
  final c = _containerOf(context);
  if (c == null) return;
  _runTour(context, c);
}

/// The same, for callers with only a [BuildContext] (More's replay row).
void startAppTourFrom(BuildContext context) {
  final c = _containerOf(context);
  if (c != null) _runTour(context, c);
}

void _runTour(BuildContext context, ProviderContainer c) {
  final overlay = rootNavigatorKey.currentState?.overlay ??
      Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) return;
  final router = GoRouter.of(context);
  _endTour(quiet: true);
  _markSeen(c, 'started');
  c.read(appTourRunningProvider.notifier).state = true;
  _entry = OverlayEntry(
    builder: (_) => _TourOverlay(
      steps: _kProSteps,
      router: router,
      onEnd: (how) => _finish(c, router, how),
    ),
  );
  overlay.insert(_entry!);
}

void _endTour({bool quiet = false}) {
  _entry?.remove();
  _entry = null;
}

void _finish(ProviderContainer c, GoRouter router, String how) {
  _endTour();
  c.read(appTourRunningProvider.notifier).state = false;
  _markSeen(c, how);
  if (how == 'finished') {
    c.read(sharedPreferencesProvider).setBool(_kTourFinishedKey, true);
    c.read(appTourFinishedProvider.notifier).state = true;
  }
  router.go(RoutePaths.home);
  final ctx = rootNavigatorKey.currentContext;
  if (ctx != null) {
    ScaffoldMessenger.maybeOf(ctx)?.showSnackBar(const SnackBar(
        content: Text('You can replay the tour from More any time')));
  }
}

// ---------------------------------------------------------------------------
// The welcome card, first launch only
// ---------------------------------------------------------------------------

/// v7 `readyForWelcome` + `welcome()`: called by the Hub once it is on
/// screen. Waits ~2.8s (v7 polls 4 × 700ms), then offers the tour unless it
/// was answered before, the tour is running, or something sits over the Hub.
Future<void> maybeOfferAppTour(BuildContext context) async {
  final c = _containerOf(context);
  if (c == null) return;
  final prefs = c.read(sharedPreferencesProvider);
  if (prefs.getString(_kTourSeenKey) != null) return;
  await Future<void>.delayed(const Duration(milliseconds: 2800));
  if (!context.mounted) return;
  if (prefs.getString(_kTourSeenKey) != null) return;
  if (c.read(appTourRunningProvider)) return;
  if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
  final start = await showGeneralDialog<bool>(
    context: context,
    useRootNavigator: true,
    barrierDismissible: false,
    barrierLabel: 'Welcome',
    barrierColor: const Color.fromRGBO(6, 10, 13, .62),
    transitionDuration: const Duration(milliseconds: 300),
    pageBuilder: (ctx, _, __) => _cssText(ctx, const _WelcomeCard()),
    transitionBuilder: (ctx, anim, _, child) {
      final up = CurvedAnimation(parent: anim, curve: _kEase);
      return FadeTransition(
        opacity: anim,
        child: AnimatedBuilder(
          animation: up,
          builder: (_, c) => Transform.translate(
            offset: Offset(0, 24 * (1 - up.value)),
            child: c,
          ),
          child: child,
        ),
      );
    },
  );
  if (!context.mounted) return;
  if (start == true) {
    _runTour(context, c);
  } else {
    _markSeen(c, 'skipped');
  }
}

const Cubic _kEase = Cubic(.22, .61, .36, 1);

/// v7 text has no line-height / tracking of its own (CSS `normal`); drop the
/// Material 3 body defaults (height 1.43, spacing .25) the tour would inherit.
Widget _cssText(BuildContext context, Widget child) {
  final base = DefaultTextStyle.of(context).style;
  return DefaultTextStyle(
    style: TextStyle(
      fontFamily: base.fontFamily,
      fontFamilyFallback: base.fontFamilyFallback,
      fontSize: base.fontSize,
      fontWeight: base.fontWeight,
      color: base.color,
      decoration: TextDecoration.none,
    ),
    child: child,
  );
}

const Color _kCopper = Color(0xFFC69E83);
const Color _kCardBg = Color(0xFF1B242A);
const Color _kInk = Color(0xFFF2ECE6);
const Color _kBody = Color(0xFFD8CFC7);
const Color _kMuted = Color(0xFFAFA8A1);
const Gradient _kGoGrad = LinearGradient(
  // v7 linear-gradient(100deg, #DEB393 0%, #C69E83 45%, #B27D5C 100%)
  begin: Alignment(-1, -.18),
  end: Alignment(1, .18),
  colors: [Color(0xFFDEB393), Color(0xFFC69E83), Color(0xFFB27D5C)],
  stops: [0, .45, 1],
);

class _WelcomeCard extends StatelessWidget {
  const _WelcomeCard();

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Align(
        alignment: Alignment.bottomCenter,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Material(
              type: MaterialType.transparency,
              child: Container(
                padding: const EdgeInsets.fromLTRB(20, 22, 20, 16),
                decoration: BoxDecoration(
                  color: _kCardBg,
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(color: _kCopper.withValues(alpha: .45)),
                  boxShadow: const [
                    BoxShadow(
                        color: Color.fromRGBO(0, 0, 0, .55),
                        blurRadius: 44,
                        offset: Offset(0, 18)),
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 56,
                      height: 56,
                      decoration: BoxDecoration(
                        color: _kCopper.withValues(alpha: .14),
                        borderRadius: BorderRadius.circular(18),
                      ),
                      alignment: Alignment.center,
                      child: const HwIcon(HwIcons.replay,
                          size: 28, color: _kCopper),
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'Welcome to Hydrawav3 Pro',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w800,
                          color: _kInk),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Take a two-minute tour of the ten things you will use '
                      'most, from Quick Start to pad placement, your units and '
                      'your clients.',
                      textAlign: TextAlign.center,
                      style:
                          TextStyle(fontSize: 14, height: 1.5, color: _kBody),
                    ),
                    const SizedBox(height: 16),
                    _GoButton(
                      label: 'Start the tour',
                      height: 48,
                      fontSize: 15,
                      expand: true,
                      onTap: () => Navigator.of(context).pop(true),
                    ),
                    const SizedBox(height: 6),
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => Navigator.of(context).pop(false),
                      child: const SizedBox(
                        width: double.infinity,
                        height: 44,
                        child: Center(
                          child: Text(
                            'Skip for now',
                            style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                color: _kBody),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 2),
                    const Text(
                      'Replay it any time from More.',
                      style: TextStyle(fontSize: 12, color: _kMuted),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _GoButton extends StatelessWidget {
  final String label;
  final double height;
  final double fontSize;
  final bool expand;
  final VoidCallback onTap;
  const _GoButton({
    required this.label,
    required this.onTap,
    this.height = 44,
    this.fontSize = 14,
    this.expand = false,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      child: GestureDetector(
        onTap: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        child: Container(
          height: height,
          width: expand ? double.infinity : null,
          constraints: BoxConstraints(minWidth: expand ? 0 : 120),
          padding: const EdgeInsets.symmetric(horizontal: 22),
          decoration: BoxDecoration(
            gradient: _kGoGrad,
            borderRadius: BorderRadius.circular(999),
          ),
          alignment: Alignment.center,
          child: Text(
            label,
            style: TextStyle(
              fontSize: fontSize,
              fontWeight: FontWeight.w800,
              color: const Color(0xFF2B1D12),
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// The running tour
// ---------------------------------------------------------------------------

class _TourOverlay extends StatefulWidget {
  final List<_TourStep> steps;
  final GoRouter router;
  final ValueChanged<String> onEnd;

  /// A page guide's name before the count ("SESSION · 1 OF 6").
  final String label;
  const _TourOverlay({
    required this.steps,
    required this.router,
    required this.onEnd,
    this.label = '',
  });

  @override
  State<_TourOverlay> createState() => _TourOverlayState();
}

class _TourOverlayState extends State<_TourOverlay>
    with TickerProviderStateMixin {
  int _i = 0;
  bool _moving = true;
  int _gen = 0;

  /// Where the spotlight is heading (null = no target: card centred).
  Rect? _target;
  Rect? _ring;

  /// The spotlight as drawn, eased between steps (v7 .32s transition).
  late final AnimationController _move = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 320));
  Rect? _from;

  final _cardKey = GlobalKey();
  double _cardH = 220;
  late final Ticker _ticker = createTicker((_) => _track());

  _TourStep get _step => widget.steps[_i];

  @override
  void initState() {
    super.initState();
    _ticker.start();
    _show(0);
  }

  @override
  void dispose() {
    _ticker.dispose();
    _move.dispose();
    super.dispose();
  }

  String get _path {
    try {
      return widget.router.routeInformationProvider.value.uri.path;
    } catch (_) {
      return '';
    }
  }

  Future<void> _show(int i) async {
    final gen = ++_gen;
    setState(() {
      _i = i.clamp(0, widget.steps.length - 1);
      _moving = true;
    });
    final s = _step;
    if (_path != s.route) widget.router.go(s.route);
    await Future<void>.delayed(const Duration(milliseconds: 380));
    if (!mounted || gen != _gen) return;
    if (s.action != null) {
      await _runAction(s.action);
      await Future<void>.delayed(const Duration(milliseconds: 450));
    }
    if (!mounted || gen != _gen) return;
    if (s.toTop) {
      for (final id in s.targets) {
        final ctx = _tourKeys[id]?.currentContext;
        final pos = ctx == null || !ctx.mounted
            ? null
            : Scrollable.maybeOf(ctx)?.position;
        if (pos != null) {
          pos.jumpTo(pos.minScrollExtent);
          break;
        }
      }
    }
    _bringIn(force: true);
    await Future<void>.delayed(const Duration(milliseconds: 120));
    if (!mounted || gen != _gen) return;
    _from = _drawn;
    _target = _targetRect();
    _ring = _ringRect();
    _move.forward(from: 0);
    setState(() => _moving = false);
    // Other parts may still move the page (pictures load): look again.
    for (final ms in [450, 1100]) {
      Future<void>.delayed(Duration(milliseconds: ms), () {
        if (mounted && gen == _gen) _bringIn(force: false);
      });
    }
  }

  /// The union of the step's targets on screen; none → its nav tab.
  Rect? _targetRect() {
    Rect? r;
    for (final id in _step.targets) {
      final b = _rectOf(id);
      if (b == null) continue;
      r = r == null ? b : r.expandToInclude(b);
    }
    return r ?? _rectOf('nav.${_step.tab}');
  }

  bool get _targetIsNav =>
      _step.targets.every((id) => _rectOf(id) == null) &&
      _rectOf('nav.${_step.tab}') != null;

  ({double top, double bottom}) _bounds(Size screen, EdgeInsets pad) {
    var top = pad.top + 6;
    var bottom = screen.height - 6;
    final nav = _rectOf('nav.bar');
    if (nav != null && !_targetIsNav && nav.top > top + 200) {
      bottom = nav.top - 6;
    }
    // The Hub's pinned greeting and its section bar sit over the content.
    if (!_step.targets.contains('hub.greeting')) {
      for (final id in const ['hub.pinned', 'hub.bar']) {
        final r = _rectOf(id);
        if (r != null && r.bottom > top && r.bottom < pad.top + 220) {
          top = r.bottom + 6;
        }
      }
    }
    return (top: top, bottom: bottom);
  }

  void _bringIn({required bool force}) {
    if (_targetIsNav) return;
    final r0 = _targetRect();
    if (r0 == null) return;
    String? id;
    for (final t in _step.targets) {
      if (_rectOf(t) != null) {
        id = t;
        break;
      }
    }
    final ctx = id == null ? null : _tourKeys[id]?.currentContext;
    final pos = ctx == null ? null : Scrollable.maybeOf(ctx)?.position;
    if (pos == null) return;
    final mq = MediaQuery.of(context);
    final bd = _bounds(mq.size, mq.padding);
    final room = bd.bottom - bd.top - _cardH - 40;
    final tall = r0.height > room;
    final ok = r0.top >= bd.top - 2 &&
        (tall ? r0.top < bd.bottom - 120 : r0.bottom <= bd.bottom + 2);
    if (!force && ok) return;
    final delta = tall
        ? r0.top - (bd.top + 4)
        : r0.center.dy - (bd.top + (bd.bottom - bd.top - _cardH - 14) / 2);
    pos.jumpTo((pos.pixels + delta)
        .clamp(pos.minScrollExtent, pos.maxScrollExtent)
        .toDouble());
  }

  void _track() {
    if (!mounted) return;
    final t = _moving ? _target : _targetRect();
    final ring = _ringRect();
    final h = (_cardKey.currentContext?.findRenderObject() as RenderBox?)
            ?.size
            .height ??
        _cardH;
    if (t != _target || ring != _ring || (h - _cardH).abs() > .5) {
      setState(() {
        _target = t;
        _ring = ring;
        _cardH = h;
      });
    } else if (_move.isAnimating) {
      setState(() {});
    }
  }

  Rect? _ringRect() {
    if (_targetIsNav) return null;
    final b = _rectOf('nav.${_step.tab}');
    if (b == null) return null;
    return Rect.fromLTWH(b.left + 4, b.top + 3, math.max(0, b.width - 8),
        math.max(0, b.height - 6));
  }

  /// The spotlight hole for the current frame, clamped to the bounds.
  Rect? get _drawn {
    final r = _target;
    if (r == null) return null;
    final mq = MediaQuery.of(context);
    final bd = _bounds(mq.size, mq.padding);
    const pad = 8.0;
    var top = math.max(bd.top, r.top - pad);
    var bottom = math.min(bd.bottom, r.bottom + pad);
    final left = math.max(6.0, r.left - pad);
    final right = math.min(mq.size.width - 6, r.right + pad);
    // Card placement decides whether the hole is cut short (v7 place()).
    const gap = 14.0;
    if (!(bottom + gap + _cardH <= bd.bottom) &&
        !(top - gap - _cardH >= bd.top)) {
      final cy = bd.bottom - _cardH;
      bottom = math.max(top + 40, math.min(bottom, cy - gap));
    }
    if (bottom < top) bottom = top;
    return Rect.fromLTRB(left, top, math.max(left, right), bottom);
  }

  double _cardTop(Size screen, EdgeInsets pad) {
    final bd = _bounds(screen, pad);
    final r = _drawn;
    const gap = 14.0;
    if (r == null) return (screen.height - _cardH) / 2;
    double cy;
    if (r.bottom + gap + _cardH <= bd.bottom) {
      cy = r.bottom + gap;
    } else if (r.top - gap - _cardH >= bd.top) {
      cy = r.top - gap - _cardH;
    } else {
      cy = bd.bottom - _cardH;
    }
    return math.max(pad.top + 6, cy);
  }

  void _next() {
    if (_i == widget.steps.length - 1) {
      widget.onEnd('finished');
    } else {
      _show(_i + 1);
    }
  }

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final screen = mq.size;
    final cw = math.min(screen.width - 24, 380.0);
    final drawn = _drawn;
    final shown = _from == null || drawn == null || !_move.isAnimating
        ? drawn
        : Rect.lerp(_from, drawn, _kEase.transform(_move.value));
    final n = widget.steps.length;
    final last = _i == n - 1;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) widget.onEnd('skipped');
      },
      child: Stack(
        children: [
          // Swallows every tap: the tour never acts on the app.
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {},
              child: CustomPaint(painter: _SpotPainter(shown)),
            ),
          ),
          if (_ring != null)
            Positioned.fromRect(
              rect: _ring!,
              child: IgnorePointer(
                child: Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: _kCopper, width: 2),
                    color: _kCopper.withValues(alpha: .16),
                    boxShadow: [
                      BoxShadow(
                          color: _kCopper.withValues(alpha: .45),
                          blurRadius: 14),
                    ],
                  ),
                ),
              ),
            ),
          AnimatedPositioned(
            duration: const Duration(milliseconds: 320),
            curve: _kEase,
            left: (screen.width - cw) / 2,
            width: cw,
            top: _cardTop(screen, mq.padding),
            child: AnimatedOpacity(
              opacity: _moving ? .35 : 1,
              duration: const Duration(milliseconds: 200),
              child: Material(
                type: MaterialType.transparency,
                child: Builder(
                    builder: (context) => _cssText(
                        context,
                        Container(
                          key: _cardKey,
                          padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
                          decoration: BoxDecoration(
                            color: _kCardBg,
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(
                                color: _kCopper.withValues(alpha: .45)),
                            boxShadow: const [
                              BoxShadow(
                                  color: Color.fromRGBO(0, 0, 0, .55),
                                  blurRadius: 44,
                                  offset: Offset(0, 18)),
                            ],
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      '${widget.label.isEmpty ? '' : '${widget.label.toUpperCase()} · '}'
                                      '${_i + 1} OF $n',
                                      style: const TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w800,
                                        letterSpacing: 1.32,
                                        color: _kCopper,
                                      ),
                                    ),
                                  ),
                                  GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: () => widget.onEnd('skipped'),
                                    child: const Padding(
                                      padding: EdgeInsets.symmetric(
                                          horizontal: 2, vertical: 4),
                                      child: Text(
                                        'Skip tour',
                                        style: TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w700,
                                          color: _kMuted,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              Text(
                                _step.title,
                                style: const TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: -.18,
                                  color: _kInk,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                _step.body,
                                style: const TextStyle(
                                    fontSize: 14, height: 1.5, color: _kBody),
                              ),
                              const SizedBox(height: 12),
                              Row(
                                children: [
                                  for (var k = 0; k < n; k++) ...[
                                    if (k > 0) const SizedBox(width: 5),
                                    Expanded(
                                      child: Container(
                                        height: 3,
                                        decoration: BoxDecoration(
                                          borderRadius:
                                              BorderRadius.circular(2),
                                          color: k == _i
                                              ? _kCopper
                                              : k < _i
                                                  ? _kCopper.withValues(
                                                      alpha: .55)
                                                  : Colors.white
                                                      .withValues(alpha: .14),
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                              const SizedBox(height: 12),
                              Row(
                                children: [
                                  if (_i > 0)
                                    GestureDetector(
                                      onTap: () => _show(_i - 1),
                                      child: Container(
                                        height: 44,
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 18),
                                        decoration: BoxDecoration(
                                          borderRadius:
                                              BorderRadius.circular(999),
                                          border: Border.all(
                                              color: Colors.white
                                                  .withValues(alpha: .16)),
                                        ),
                                        alignment: Alignment.center,
                                        child: const Text(
                                          'Back',
                                          style: TextStyle(
                                            fontSize: 14,
                                            fontWeight: FontWeight.w700,
                                            color: _kInk,
                                          ),
                                        ),
                                      ),
                                    ),
                                  const Spacer(),
                                  _GoButton(
                                    label: last ? 'Finish' : 'Next',
                                    onTap: _next,
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ))),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Dims everything except [hole] (v7 `.tr-spot`: a 9999px rgba(6,10,13,.72)
/// shadow, radius 18, 2px copper outline 2px out).
class _SpotPainter extends CustomPainter {
  final Rect? hole;
  _SpotPainter(this.hole);

  @override
  void paint(Canvas canvas, Size size) {
    final dim = Paint()..color = const Color.fromRGBO(6, 10, 13, .72);
    final all = Path()..addRect(Offset.zero & size);
    if (hole == null || hole!.isEmpty) {
      canvas.drawPath(all, dim);
      return;
    }
    final rr = RRect.fromRectAndRadius(hole!, const Radius.circular(18));
    canvas.drawPath(
        Path.combine(PathOperation.difference, all, Path()..addRRect(rr)), dim);
    canvas.drawRRect(
      rr.inflate(3),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = _kCopper,
    );
  }

  @override
  bool shouldRepaint(_SpotPainter old) => old.hole != hole;
}
