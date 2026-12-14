import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../../core/network/connectivity_service.dart';
import '../../../../core/router/route_names.dart';
import '../../../../core/theme/hw_tokens.dart';
import '../../../../core/theme/widgets/hw_icon.dart';
import '../../../../core/theme/widgets/hw_primitives.dart';
import '../../../../core/theme/widgets/hw_tablet.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import '../../../auth/presentation/widgets/org_switch_sheet.dart';
import '../../../clients/presentation/providers/client_providers.dart';
import '../../../devices/presentation/providers/players_provider.dart'
    show orgSportsProvider;
import '../../../history/data/history_repository.dart';
import '../../../notifications/presentation/providers/notification_provider.dart';
import '../../../devices/presentation/providers/wifi_devices_provider.dart';
import '../../../ble/services/unit_firmware_provider.dart';
import '../../../session/domain/active_session_model.dart';
// Needed again if the Active devices card is re-enabled in _HubBody.
// import '../../../session/presentation/providers/live_sessions_provider.dart';
import '../../../session/presentation/widgets/live_sessions_banner.dart';
import '../../../session/presentation/widgets/smoothed_countdown.dart';
import '../../../tour/app_tour.dart';
import '../providers/hub_prefs_provider.dart';
import '../widgets/hub_modules.dart';
import '../widgets/hub_motion.dart';

/// The Hub — nav tab 0, ported from the v6 practitioner-app prototype
/// (hydrawav3-app `hydrawav3-pro-v6.html`: the v4 Hub, v5 `10-hub.js` section
/// headings / sticky bar / S·M·L sizes, v5.1 merged header, v6 bell).
///
/// Every number on this screen comes from a live provider. Where the data
/// doesn't exist yet the card renders its empty-state copy; nothing here is
/// seeded or estimated.
class HubScreen extends ConsumerStatefulWidget {
  const HubScreen({super.key});

  @override
  ConsumerState<HubScreen> createState() => _HubScreenState();
}

class _HubScreenState extends ConsumerState<HubScreen> {
  final _scroll = ScrollController();

  /// Drives the wordmark fade/parallax and the sticky bar. Kept in a
  /// ValueNotifier so scrolling repaints small widgets, not the whole Hub.
  final _scrollOffset = ValueNotifier<double>(0);

  /// The section currently under the sticky bar (scroll-spy).
  final _current = ValueNotifier<HubModule?>(null);

  final _sectionKeys = {for (final m in HubModule.values) m: GlobalKey()};
  final _stackKey = GlobalKey();

  /// v7 `.topbar` is `position:sticky`: the greeting row scrolls up under
  /// the wordmark, then stays pinned at the top while the Hub scrolls, and
  /// the section bar docks just under it (v5 10-hub.js spy()). [_greetKey]
  /// measures the in-flow greeting; [_greetTop] is how far it sits below the
  /// top of the scroll content, [_greetH] its height.
  final _greetKey = GlobalKey();
  double? _greetTop;
  final _greetH = ValueNotifier<double>(0);
  final _pinned = ValueNotifier<bool>(false);

  /// Space the pinned greeting adds above itself. v7 `.topbar` padding is
  /// `0 18px 14px` (measured), so the pinned avatar sits flush at the top.
  static const double _pinPadTop = 0;

  static const double _barHeight = 52;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _measureGreeting();
      // v7: the welcome card offers the tour once, on first launch.
      if (mounted) maybeOfferAppTour(context);
    });
  }

  void _measureGreeting() {
    if (!mounted) return;
    final box = _greetKey.currentContext?.findRenderObject() as RenderBox?;
    final stackBox = _stackKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || stackBox == null || !box.hasSize) return;
    final off = _scroll.hasClients ? _scroll.offset : 0.0;
    _greetTop = box.localToGlobal(Offset.zero, ancestor: stackBox).dy +
        off -
        MediaQuery.paddingOf(context).top -
        _pinPadTop;
    _greetH.value = box.size.height + _pinPadTop;
    _onScroll();
  }

  @override
  void dispose() {
    _scroll.dispose();
    _scrollOffset.dispose();
    _current.dispose();
    _greetH.dispose();
    _pinned.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    _scrollOffset.value = _scroll.offset;
    final top = _greetTop;
    _pinned.value = top != null && _scroll.offset >= top;
    _spy();
    // A scroll event arrives before the new layout: measure again once the
    // frame is laid out, so the bar never names the section above.
    if (!_spyQueued) {
      _spyQueued = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _spyQueued = false;
        if (mounted) _spy();
      });
    }
  }

  bool _spyQueued = false;

  /// Bottom of the pinned greeting (0 while it is not pinned yet).
  double get _pinnedBottom => _greetH.value;

  List<HubModule> get _visible => ref.read(hubOrderProvider);

  /// Set while the jump menu scrolls to a section: the bar names it from
  /// the tap, not from where the scroll passes.
  HubModule? _jumping;

  /// v5 `spy()`: the last section whose top has passed `scrollTop + 72`
  /// (10-hub.js:498); at the very bottom of the page the last section wins
  /// even if it is short.
  void _spy() {
    if (_jumping != null) {
      if (_current.value != _jumping) _current.value = _jumping;
      return;
    }
    final stackBox = _stackKey.currentContext?.findRenderObject() as RenderBox?;
    if (stackBox == null) return;
    final line = MediaQuery.paddingOf(context).top + 72;
    HubModule? cur;
    for (final m in _visible) {
      final box =
          _sectionKeys[m]!.currentContext?.findRenderObject() as RenderBox?;
      if (box == null || !box.attached) continue;
      final top = box.localToGlobal(Offset.zero, ancestor: stackBox).dy;
      if (cur == null || top <= line) cur = m;
      if (top > line) break;
    }
    if (_scroll.hasClients &&
        _scroll.position.pixels >= _scroll.position.maxScrollExtent - 4 &&
        _visible.isNotEmpty) {
      cur = _visible.last;
    }
    if (cur != _current.value) _current.value = cur;
  }

  void _jumpTo(HubModule m) {
    final ctx = _sectionKeys[m]!.currentContext;
    if (ctx == null) return;
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final box = ctx.findRenderObject() as RenderBox;
    final stackBox = _stackKey.currentContext!.findRenderObject() as RenderBox;
    final top = box.localToGlobal(Offset.zero, ancestor: stackBox).dy;
    final target = (_scroll.offset +
            top -
            MediaQuery.paddingOf(context).top -
            _pinnedBottom -
            _barHeight -
            8)
        .clamp(0.0, _scroll.position.maxScrollExtent);
    _jumping = m;
    _current.value = m;
    void done() {
      if (_jumping == m) _jumping = null;
    }

    if (still) {
      _scroll.jumpTo(target);
      WidgetsBinding.instance.addPostFrameCallback((_) => done());
    } else {
      _scroll
          .animateTo(target,
              duration: const Duration(milliseconds: 420), curve: HwMotion.ease)
          .whenComplete(done);
    }
  }

  void _toTop() {
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (still) {
      _scroll.jumpTo(0);
    } else {
      _scroll.animateTo(0,
          duration: const Duration(milliseconds: 420), curve: HwMotion.ease);
    }
  }

  Future<void> _refresh() async {
    ref.invalidate(allSessionsProvider);
    ref.invalidate(clientListProvider);
    ref.invalidate(notificationsProvider);
    await ref.read(allSessionsProvider.future);
  }

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    final editing = ref.watch(hubEditModeProvider);

    // Android Back while customizing leaves customize mode instead of
    // closing the app (the Hub is a root tab).
    return PopScope(
      canPop: !editing,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && ref.read(hubEditModeProvider)) {
          ref.read(hubEditModeProvider.notifier).state = false;
        }
      },
      child: Scaffold(
        backgroundColor: p.bg,
        body: HubTextScope(
          child: Stack(
            key: _stackKey,
            children: [
              // Drifting copper glow behind everything (light theme).
              const Positioned.fill(child: HubAmbientGlow()),
              RefreshIndicator(
                onRefresh: _refresh,
                color: p.copper,
                backgroundColor: p.card,
                child: CustomScrollView(
                  controller: _scroll,
                  physics: const AlwaysScrollableScrollPhysics(),
                  slivers: [
                    SliverToBoxAdapter(
                      child: SafeArea(
                        bottom: false,
                        child: Padding(
                          // 18px gutters on a phone; on a tablet the content sits
                          // in the centred 786px "wide" column (97-tablet.js).
                          // 108px at the bottom clears the nav.
                          padding: EdgeInsets.fromLTRB(
                            HwTablet.sidePadding(context),
                            0,
                            HwTablet.sidePadding(context),
                            108,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              _Wordmark(offset: _scrollOffset),
                              // The greeting assembles once per visit: avatar
                              // pops, the text slides in, the buttons pop.
                              HubReveal(
                                lift: false,
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    // Hidden while its pinned copy is showing,
                                    // so the two never draw at once.
                                    ValueListenableBuilder<bool>(
                                      valueListenable: _pinned,
                                      builder: (context, pinned, child) =>
                                          Opacity(
                                              opacity: pinned ? 0 : 1,
                                              child: child),
                                      child: KeyedSubtree(
                                        key: tourKey('hub.greeting'),
                                        child: KeyedSubtree(
                                          key: _greetKey,
                                          child: NotificationListener<
                                              SizeChangedLayoutNotification>(
                                            onNotification: (_) {
                                              WidgetsBinding.instance
                                                  .addPostFrameCallback((_) =>
                                                      _measureGreeting());
                                              return false;
                                            },
                                            child:
                                                const SizeChangedLayoutNotifier(
                                                    child: _GreetingBar()),
                                          ),
                                        ),
                                      ),
                                    ),
                                    KeyedSubtree(
                                        key: tourKey('hub.chips'),
                                        child: const _ContextChips()),
                                  ],
                                ),
                              ),
                              if (editing)
                                const _HubEditList()
                              else
                                _HubBody(sectionKeys: _sectionKeys),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              _StickyBar(
                offset: _scrollOffset,
                current: _current,
                editing: editing,
                onTop: _toTop,
                onJump: _jumpTo,
                topInset: _greetH,
              ),
              // The pinned greeting, drawn over the section bar so the bar
              // slides out from under it.
              ValueListenableBuilder<bool>(
                valueListenable: _pinned,
                builder: (context, pinned, child) => pinned
                    ? Positioned(left: 0, right: 0, top: 0, child: child!)
                    : const SizedBox.shrink(),
                child: ColoredBox(
                  key: tourKey('hub.pinned'),
                  color: p.bg,
                  child: SafeArea(
                    bottom: false,
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                        HwTablet.sidePadding(context),
                        _pinPadTop,
                        HwTablet.sidePadding(context),
                        0,
                      ),
                      child: const _GreetingBar(),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Header chrome
// ---------------------------------------------------------------------------

/// The brand wordmark, which fades out over the first 70px of scroll and
/// parallaxes up as it goes.
class _Wordmark extends StatelessWidget {
  final ValueNotifier<double> offset;
  const _Wordmark({required this.offset});

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return ValueListenableBuilder<double>(
      valueListenable: offset,
      builder: (context, t, child) {
        final opacity = (1 - t / 70).clamp(0.0, 1.0);
        return Opacity(
          opacity: opacity,
          child: Transform.translate(
            offset: Offset(0, -math.min(math.max(t, 0), 90) * 0.35),
            child: child,
          ),
        );
      },
      // v5 `#hublogo`: 14 / 18 padding, the mark 236 wide (glyphs ~231 x
      // 40). Our asset carries margins inside its viewBox, so it is drawn
      // at 274 to land the same glyph size, and clipped to a 43px band.
      child: Padding(
        padding: const EdgeInsets.fromLTRB(0, 14, 0, 18),
        child: Center(
          child: SizedBox(
            width: 274,
            child: ClipRect(
              child: Align(
                alignment: Alignment.center,
                heightFactor: 43 / (274 * 226.2 / 643.8),
                child: SvgPicture.asset(
                  dark
                      ? 'assets/images/Hydrawav3_White_Logo.svg'
                      : 'assets/images/Hydrawav3_Black_Logo.svg',
                  fit: BoxFit.fitWidth,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// One Hub header (v7, KN-greeting): avatar, then "Good evening," over the
/// first name (22/800, wraps rather than truncates) and the long date; the
/// bell and Customize Hub on the right. Top-aligned, as the prototype renders.
class _GreetingBar extends ConsumerWidget {
  const _GreetingBar();

  static String _greeting() {
    final h = DateTime.now().hour;
    if (h < 12) return 'Good morning';
    if (h < 17) return 'Good afternoon';
    return 'Good evening';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = RefPalette.of(context);
    final auth = ref.watch(authStateProvider);
    final editing = ref.watch(hubEditModeProvider);

    final name = (auth.user?.displayName ?? '').trim();
    final firstName = name.isEmpty ? '' : name.split(RegExp(r'\s+')).first;
    final initials = name.isEmpty
        ? '?'
        : name
            .split(RegExp(r'\s+'))
            .where((w) => w.isNotEmpty)
            .take(2)
            .map((w) => w.characters.first.toUpperCase())
            .join();

    return Padding(
      // v7 `.topbar`: a 14px foot (the pinned copy keeps the same height).
      padding: const EdgeInsets.only(top: 0, bottom: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          HubPop(
            startMs: 120,
            child: Semantics(
              button: true,
              label: 'Account & settings',
              child: HwPress(
                onTap: () => context.go(RoutePaths.settings),
                // 42px tile, radius 14, sun gradient (J7 dark-ink initials);
                // padded to a 44px target.
                child: SizedBox(
                  width: 44,
                  height: 44,
                  child: Center(
                    child: Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(
                        gradient: p.sunGrad,
                        borderRadius: BorderRadius.circular(14),
                        boxShadow: p.shadow,
                      ),
                      child: Center(
                        child: Text(
                          initials,
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF2B1D12),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: HubSlideIn(
              startMs: 180,
              child: Semantics(
                header: true,
                label: firstName.isEmpty
                    ? _greeting()
                    : '${_greeting()}, $firstName',
                excludeSemantics: true,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      firstName.isEmpty ? _greeting() : '${_greeting()},',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        letterSpacing: .13,
                        height: 1.3,
                        color: p.ink2,
                      ),
                    ),
                    if (firstName.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 1),
                        child: Text(
                          firstName,
                          // wraps, never truncates (KN:69)
                          style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -.44,
                            height: 1.15,
                            color: p.ink,
                          ),
                        ),
                      ),
                    const SizedBox(height: 3),
                    Text(
                      // "Wednesday, December 9" (75-refine.js:109)
                      DateFormat('EEEE, MMMM d').format(DateTime.now()),
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: HwType.cap,
                        fontWeight: FontWeight.w600,
                        // `.micro` line-height
                        height: 1.4,
                        color: p.ink3,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 12),
          // v7 TR-tour `.tr-help`: the tour is always under the ?.
          HubPop(
            startMs: 280,
            child: _HeaderIconButton(
              icon: HwIcons.help,
              label: 'Take the app tour',
              onTap: () => startAppTour(context, ref),
            ),
          ),
          const SizedBox(width: 18),
          const HubPop(startMs: 300, child: _Bell()),
          const SizedBox(width: 12),
          HubPop(
            startMs: 340,
            child: _HeaderIconButton(
              icon: editing ? HwIcons.check : HwIcons.sliders,
              label: editing ? 'Done customizing' : 'Customize Hub',
              // v7 header: the ✓ keeps the plain `.iconbtn` look.
              onTap: () =>
                  ref.read(hubEditModeProvider.notifier).state = !editing,
            ),
          ),
        ],
      ),
    );
  }
}

class _HeaderIconButton extends StatelessWidget {
  final String icon;
  final String label;
  final VoidCallback onTap;
  final Widget? badge;

  /// Wraps the glyph (the bell's wiggle).
  final Widget Function(Widget icon)? wrapIcon;

  const _HeaderIconButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.badge,
    this.wrapIcon,
  });

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    return Semantics(
      button: true,
      label: label,
      child: HwPress(
        onTap: onTap,
        child: SizedBox(
          width: 44,
          height: 44,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Container(
                // `.iconbtn` (v7): card fill, radius 12, the control hairline
                // (J8 --line-ctl).
                decoration: BoxDecoration(
                  color: p.card,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: p.lineCtl),
                  boxShadow: p.shadow,
                ),
                child: Center(
                  child: () {
                    final glyph = HwIcon(icon, size: 19, color: p.ink2);
                    return wrapIcon?.call(glyph) ?? glyph;
                  }(),
                ),
              ),
              if (badge != null) Positioned(top: 7, right: 7, child: badge!),
            ],
          ),
        ),
      ),
    );
  }
}

/// v6: the bell returns to the Hub header. The bell itself is ink; the dot is
/// the only copper, because the dot is what asks you to act.
class _Bell extends ConsumerWidget {
  const _Bell();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = RefPalette.of(context);
    final n = ref.watch(unreadNotificationCountProvider);
    return _HeaderIconButton(
      icon: HwIcons.bell,
      label:
          n > 0 ? 'Notifications, $n unread' : 'Notifications, all caught up',
      // push (not go): Back returns to the Hub, not Settings
      onTap: () => context.push(RoutePaths.notifications),
      // `.v6bell.has svg`: the bell tips a few times while there's unread
      wrapIcon: n > 0 ? (icon) => _BellWiggle(child: icon) : null,
      // `.v6bell-dot`: the unread count in a small copper badge
      badge: n == 0
          ? null
          : Container(
              constraints:
                  BoxConstraints(minWidth: n > 9 ? 15 : 13, minHeight: 13),
              padding: EdgeInsets.symmetric(horizontal: n > 9 ? 3 : 0),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [Color(0xFFDEB393), Color(0xFFB27D5C)],
                ),
                borderRadius: BorderRadius.circular(HwRadius.pill),
                border: Border.all(color: p.card, width: 2),
              ),
              child: Text(
                n > 9 ? '9+' : '$n',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 9,
                  height: 1,
                  fontWeight: FontWeight.w800,
                  color: Color(0xFF2B1D12),
                ),
              ),
            ),
    );
  }
}

/// `v6bellTip`: over a 4s beat the bell rests, then tips 9° / −7° / 4° near
/// the end; three beats after a 1.2s pause, then still.
class _BellWiggle extends StatefulWidget {
  final Widget child;
  const _BellWiggle({required this.child});

  @override
  State<_BellWiggle> createState() => _BellWiggleState();
}

class _BellWiggleState extends State<_BellWiggle>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 4000));
  int _beats = 0;
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) return;
    _c.addStatusListener((s) {
      if (s == AnimationStatus.completed && ++_beats < 3 && mounted) {
        _c.forward(from: 0);
      }
    });
    Future.delayed(const Duration(milliseconds: 1200), () {
      if (mounted) _c.forward(from: 0);
    });
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  // 0–88% still, 91% 9°, 94% −7°, 97% 4°, 100% 0
  double _deg(double t) {
    const keys = [(.88, 0.0), (.91, 9.0), (.94, -7.0), (.97, 4.0), (1.0, 0.0)];
    if (t <= keys.first.$1) return 0;
    for (var i = 1; i < keys.length; i++) {
      if (t <= keys[i].$1) {
        final (t0, a0) = keys[i - 1];
        final (t1, a1) = keys[i];
        final f = Curves.easeInOut.transform((t - t0) / (t1 - t0));
        return a0 + (a1 - a0) * f;
      }
    }
    return 0;
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: _c,
        builder: (context, child) => Transform.rotate(
          angle: _deg(_c.value) * 3.14159265 / 180,
          // swings from the top, like a bell
          alignment: Alignment.topCenter,
          child: child,
        ),
        child: widget.child,
      );
}

/// v7 header chip row (KO-hubrow): one line, never wraps.
/// `[● team ............ ⌄] [⌂ Rentals] [◎ Game day]`. The plan/credits badge
/// moved to More (KO:73-74).
class _ContextChips extends ConsumerWidget {
  const _ContextChips();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final rentals = _RentalsChip.state(ref);
    final sports = _isSportsOrg(ref);
    return Padding(
      // v7 `.v51-hdrchips`: 4px under the topbar, 14px over the first card.
      padding: const EdgeInsets.fromLTRB(2, 4, 2, 12),
      child: Row(
        children: [
          const Expanded(child: HubSlideIn(startMs: 260, child: _OrgChip())),
          if (rentals.show) ...[
            const SizedBox(width: 6),
            HubPop(startMs: 360, child: _RentalsChip(count: rentals.count)),
          ],
          if (sports) ...[
            const SizedBox(width: 6),
            const HubPop(startMs: 400, child: _GameDayChip()),
          ],
        ],
      ),
    );
  }
}

/// `sportsOrg()` (K1:117-122): Game day only exists for orgs with a sport.
bool _isSportsOrg(WidgetRef ref) =>
    (ref.watch(orgSportsProvider).valueOrNull ?? const [])
        .any((s) => s.isActive && s.name.trim().isNotEmpty);

/// `.org-chip` (v7): the team name only, radius 11, 44 tall, the control
/// hairline, copper dot, caret pushed hard right.
class _OrgChip extends ConsumerWidget {
  const _OrgChip();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = RefPalette.of(context);
    final org = ref.watch(authStateProvider).selectedOrgName;
    if (org == null || org.isEmpty) return const SizedBox.shrink();
    final team = org.split(' · ').first.trim();

    return Semantics(
      button: true,
      label: 'Team: $org. Switch team',
      excludeSemantics: true,
      child: HwPress(
        // Switching happens right here in a sheet — the practitioner stays on
        // the Hub instead of bouncing to another tab.
        onTap: () => showOrgSwitchSheet(context),
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: p.card,
            borderRadius: BorderRadius.circular(HwRadius.sm),
            border: Border.all(color: p.lineCtl),
          ),
          child: Row(
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: const BoxDecoration(
                    color: Color(0xFFC69E83), shape: BoxShape.circle),
              ),
              const SizedBox(width: 6),
              // The name takes all the room (Flexible + Spacer split it in
              // half and cut "Gulf Coast Tarpons" short); caret hard right.
              Expanded(
                child: Text(
                  team,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: p.ink2,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Opacity(
                opacity: .6,
                child: HwIcon(HwIcons.caret, size: 12, color: p.ink2),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The 40px header action chip shared by Rentals and Game day (E0 `.v7-lease`
/// + J3/KO): radius 13, card fill, control hairline, 12/700 label, 16px icon.
/// Under 340px wide the label hides (G9).
class _HeaderActionChip extends StatelessWidget {
  final String icon;
  final String label;
  final String semantics;
  final VoidCallback onTap;
  final Color? fill;
  final Color? ink;
  final Color? iconColor;
  final Widget? badge;
  final bool? pressed;

  const _HeaderActionChip({
    required this.icon,
    required this.label,
    required this.semantics,
    required this.onTap,
    this.fill,
    this.ink,
    this.iconColor,
    this.badge,
    this.pressed,
  });

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    final narrow = MediaQuery.sizeOf(context).width < 340;
    return Semantics(
      button: true,
      toggled: pressed,
      label: semantics,
      excludeSemantics: true,
      child: HwPress(
        onTap: onTap,
        child: SizedBox(
          height: 44,
          child: Center(
            child: Container(
              height: 40,
              padding: EdgeInsets.symmetric(horizontal: narrow ? 11 : 8),
              decoration: BoxDecoration(
                color: fill ?? p.card,
                borderRadius: BorderRadius.circular(13),
                border: Border.all(color: p.lineCtl),
                boxShadow: p.shadow,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Stack(
                    clipBehavior: Clip.none,
                    children: [
                      HwIcon(icon, size: 16, color: iconColor ?? p.copperInk),
                      if (badge != null)
                        Positioned(top: -6, left: 15, child: badge!),
                    ],
                  ),
                  if (!narrow) ...[
                    const SizedBox(width: 4),
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        height: 1,
                        color: ink ?? p.ink2,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Rentals (E0 `mountLease`, renamed by KI). Shown when a unit runs firmware
/// 1.69+ or the account already has rentals out (K1 `leaseEligible`). Until
/// the rentals API exists, "rentals" are the clients with an active device
/// lease; the chip opens Users, where leases live.
class _RentalsChip extends StatelessWidget {
  final int count;
  const _RentalsChip({required this.count});

  static ({bool show, int count}) state(WidgetRef ref) {
    final clients = ref.watch(clientListProvider).valueOrNull ?? const [];
    final count = clients.where((c) => c.leaseActive).length;
    // K1 `cmpFw(fw, '1.69') >= 0` over every unit. The unit reports its
    // firmware over Bluetooth; the server record is checked too in case it
    // ever carries one.
    final devices = ref.watch(wifiDevicesByOrgProvider).valueOrNull ?? const [];
    final ble = ref.watch(unitFirmwareProvider).values;
    final eligible = ble.any((fw) => firmwareAtLeast(fw, const [1, 69])) ||
        devices.any((d) => firmwareAtLeast(d.firmware, const [1, 69]));
    return (show: eligible || count > 0, count: count);
  }

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    return _HeaderActionChip(
      icon: HwIcons.home2,
      label: 'Rentals',
      semantics: 'Client rentals, $count active',
      onTap: () => context.go(RoutePaths.users),
      badge: count == 0
          ? null
          : Container(
              constraints: const BoxConstraints(minWidth: 17),
              height: 17,
              padding: const EdgeInsets.symmetric(horizontal: 4),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: const Color(0xFFC69E83),
                borderRadius: BorderRadius.circular(HwRadius.pill),
                boxShadow: [BoxShadow(color: p.bg, spreadRadius: 2)],
              ),
              child: Text(
                '$count',
                style: const TextStyle(
                  fontSize: 10,
                  height: 1,
                  fontWeight: FontWeight.w800,
                  color: Color(0xFF1A1A1A),
                ),
              ),
            ),
    );
  }
}

/// Game day (G3-gamemode): the one switch that starts and ends game day.
/// On, it turns live-green and Game Prep moves to the top of the Hub.
class _GameDayChip extends ConsumerWidget {
  const _GameDayChip();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = RefPalette.of(context);
    final on = ref.watch(gameDayActiveProvider);
    return _HeaderActionChip(
      icon: HwIcons.target,
      label: 'Game day',
      pressed: on,
      semantics: on
          ? 'Game day is on. Game Prep is at the top of the Hub.'
          : 'Start game day and bring Game Prep to the top.',
      fill: on ? p.liveSoft : null,
      ink: on ? p.liveInk : null,
      iconColor: on ? p.live : null,
      onTap: () async {
        final n = ref.read(gameDayActiveProvider.notifier);
        final messenger = ScaffoldMessenger.of(context);
        if (on) {
          await n.end();
          messenger
              .showSnackBar(const SnackBar(content: Text('Game day ended')));
        } else {
          await n.activate();
          messenger.showSnackBar(const SnackBar(
              content: Text('Game day active, prep the roster')));
        }
      },
    );
  }
}

// ---------------------------------------------------------------------------
// Sticky condensed header (v5 `.v5h-bar`): appears once the greeting has
// scrolled away, names the section you're in, and jumps between sections.
// ---------------------------------------------------------------------------

class _StickyBar extends ConsumerStatefulWidget {
  final ValueNotifier<double> offset;
  final ValueNotifier<HubModule?> current;
  final bool editing;
  final VoidCallback onTop;
  final ValueChanged<HubModule> onJump;

  const _StickyBar({
    required this.offset,
    required this.current,
    required this.editing,
    required this.onTop,
    required this.onJump,
    required this.topInset,
  });

  /// Height of the pinned greeting the bar docks under.
  final ValueListenable<double> topInset;

  @override
  ConsumerState<_StickyBar> createState() => _StickyBarState();
}

class _StickyBarState extends ConsumerState<_StickyBar> {
  bool _menu = false;

  static const double _threshold = 190;

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    final top = MediaQuery.paddingOf(context).top;
    final visible = ref.watch(hubOrderProvider);

    return ValueListenableBuilder<double>(
      valueListenable: widget.offset,
      builder: (context, off, _) {
        final show = off > _threshold;
        if (!show && _menu) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) setState(() => _menu = false);
          });
        }
        return Positioned(
          left: 0,
          right: 0,
          top: top + widget.topInset.value,
          child: IgnorePointer(
            ignoring: !show,
            child: AnimatedSlide(
              offset: show ? Offset.zero : const Offset(0, -1.05),
              duration: const Duration(milliseconds: 280),
              curve: HwMotion.ease,
              child: AnimatedOpacity(
                opacity: show ? 1 : 0,
                duration: HwMotion.t2,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    DecoratedBox(
                      decoration: BoxDecoration(
                        boxShadow: [
                          BoxShadow(
                            color:
                                Theme.of(context).brightness == Brightness.dark
                                    ? const Color.fromRGBO(0, 0, 0, .35)
                                    : const Color.fromRGBO(31, 43, 51, .08),
                            blurRadius: 18,
                            offset: const Offset(0, 6),
                          ),
                        ],
                      ),
                      child: ClipRect(
                        // `.v5h-bar`: backdrop blur(14px) under a 90% bg.
                        child: BackdropFilter(
                          filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                          child: Container(
                            key: tourKey('hub.bar'),
                            padding: EdgeInsets.fromLTRB(
                                // `.v5h-bar` padding 0 12 0 16; the 32px button
                                // sits inside a 44px target.
                                HwTablet.sidePadding(context, phone: 10),
                                0,
                                HwTablet.sidePadding(context, phone: 12),
                                0),
                            decoration: BoxDecoration(
                              color: p.bg.withValues(alpha: .9),
                            ),
                            child: Column(
                              children: [
                                SizedBox(
                                  height: _HubScreenState._barHeight,
                                  child: Row(
                                    children: [
                                      _HubPill(onTap: () {
                                        setState(() => _menu = false);
                                        widget.onTop();
                                      }),
                                      const SizedBox(width: 4),
                                      Expanded(
                                        child:
                                            ValueListenableBuilder<HubModule?>(
                                          valueListenable: widget.current,
                                          builder: (context, cur, _) {
                                            final title = widget.editing
                                                ? 'Customize Hub'
                                                : (cur == null
                                                    ? ''
                                                    : kHubModuleMeta[cur]!
                                                        .label);
                                            final pos = cur == null
                                                ? ''
                                                : '${visible.indexOf(cur) + 1}/${visible.length}';
                                            return GestureDetector(
                                              behavior: HitTestBehavior.opaque,
                                              onTap: widget.editing
                                                  ? null
                                                  : () => setState(
                                                      () => _menu = !_menu),
                                              child: Row(
                                                children: [
                                                  Flexible(
                                                    child: AnimatedSwitcher(
                                                      duration: const Duration(
                                                          milliseconds: 280),
                                                      transitionBuilder:
                                                          (child, anim) =>
                                                              FadeTransition(
                                                        opacity: anim,
                                                        child: SlideTransition(
                                                          position: Tween(
                                                            begin: const Offset(
                                                                0, .35),
                                                            end: Offset.zero,
                                                          ).animate(anim),
                                                          child: child,
                                                        ),
                                                      ),
                                                      child: Text(
                                                        title,
                                                        key: ValueKey(title),
                                                        maxLines: 1,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style: TextStyle(
                                                          fontSize: HwType.lg,
                                                          fontWeight:
                                                              FontWeight.w800,
                                                          letterSpacing: -.17,
                                                          color: p.ink,
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                  // v7 keeps the caret in Customize
                                                  // mode (the menu just won't open).
                                                  ...[
                                                    const SizedBox(width: 6),
                                                    AnimatedRotation(
                                                      turns: _menu ? .5 : 0,
                                                      duration: HwMotion.t2,
                                                      child: HwIcon(
                                                          HwIcons.caret,
                                                          size: 14,
                                                          color: Theme.of(context)
                                                                      .brightness ==
                                                                  Brightness
                                                                      .dark
                                                              ? p.copper
                                                              : p.copperInk),
                                                    ),
                                                  ],
                                                  const Spacer(),
                                                  Text(
                                                    widget.editing ? '' : pos,
                                                    style: TextStyle(
                                                      fontSize: HwType.cap,
                                                      fontWeight:
                                                          FontWeight.w700,
                                                      color: p.ink3,
                                                      fontFeatures: const [
                                                        FontFeature
                                                            .tabularFigures()
                                                      ],
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            );
                                          },
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                // Copper hairline, fading out at both ends.
                                const SizedBox(
                                  height: 1.5,
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(
                                      gradient: LinearGradient(
                                        colors: [
                                          Color.fromRGBO(198, 158, 131, 0),
                                          Color(0xFFC69E83),
                                          Color(0xFFC69E83),
                                          Color.fromRGBO(198, 158, 131, 0),
                                        ],
                                        stops: [0, .3, .7, 1],
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (_menu)
                      _JumpMenu(
                        sections: visible,
                        current: widget.current.value,
                        onPick: (m) {
                          setState(() => _menu = false);
                          widget.onJump(m);
                        },
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Back to top (J3-header): v5's copper "HUB" pill became a 32px round icon
/// button with an up arrow, padded to a 44px target.
class _HubPill extends StatelessWidget {
  final VoidCallback onTap;
  const _HubPill({required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    return Semantics(
      button: true,
      label: 'Back to top',
      child: HwPress(
        onTap: onTap,
        child: SizedBox(
          width: 44,
          height: 44,
          child: Center(
            child: Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: p.card2,
                shape: BoxShape.circle,
                border: Border.all(color: p.lineCtl),
              ),
              child: Center(
                child: HwIcon(HwIcons.arrowUp, size: 16, color: p.ink2),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _JumpMenu extends StatelessWidget {
  final List<HubModule> sections;
  final HubModule? current;
  final ValueChanged<HubModule> onPick;

  const _JumpMenu({
    required this.sections,
    required this.current,
    required this.onPick,
  });

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
      child: Container(
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(
          color: p.card,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: p.line),
          // `.v5h-menu` shadow: 0 14px 34px (.5 black dark, slate .18 light).
          boxShadow: [
            BoxShadow(
              color: dark
                  ? const Color.fromRGBO(0, 0, 0, .5)
                  : const Color.fromRGBO(31, 43, 51, .18),
              blurRadius: 34,
              offset: const Offset(0, 14),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final m in sections)
              HwPress(
                scale: .98,
                onTap: () => onPick(m),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                  decoration: BoxDecoration(
                    color: m == current ? p.tanSoft : null,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    kHubModuleMeta[m]!.label,
                    style: TextStyle(
                      fontSize: HwType.base,
                      fontWeight: FontWeight.w600,
                      height: 1.18,
                      color: m == current
                          ? (dark
                              ? const Color(0xFFDDCABF)
                              : const Color(0xFF6E4A33))
                          : p.ink,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Body — live/offline notices, then the customizable module stack
// ---------------------------------------------------------------------------

class _HubBody extends ConsumerWidget {
  final Map<HubModule, GlobalKey> sectionKeys;
  const _HubBody({required this.sectionKeys});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final layout = ref.watch(hubLayoutProvider);
    final order = ref.watch(hubOrderProvider);
    final online = ref.watch(isOnlineProvider);
    // Active devices card hidden from the Hub for now (kept, not deleted —
    // uncomment these two lines to bring it back).
    // final live = ref.watch(liveSessionsProvider);

    final showTour = !ref.watch(appTourFinishedProvider) &&
        !ref.watch(appTourCardClosedProvider) &&
        !ref.watch(appTourRunningProvider);
    final children = <Widget>[
      if (!online) const _OfflineBanner(),
      if (showTour) const _TourCard(),
      // if (live.isNotEmpty) _ActiveDevicesCard(live),
    ];
    Widget section(int i, HubModule m, {required EdgeInsets padding}) {
      return Padding(
        key: sectionKeys[m],
        padding: padding,
        child: Semantics(
          container: true,
          label: kHubModuleMeta[m]!.label,
          // Springs up as it scrolls into view; the ones on screen at first
          // paint stagger 90ms apart.
          child: HubReveal(
            order: i,
            child: KeyedSubtree(
              key: switch (m) {
                HubModule.quick => tourKey('hub.quick'),
                HubModule.pads => tourKey('hub.pads'),
                HubModule.protocols => tourKey('hub.protocols'),
                _ => null,
              },
              child: HubModuleView(m, layout.sizeOf(m)),
            ),
          ),
        ),
      );
    }

    // Tablet: the Hub becomes a board — widgets side by side, as many
    // columns as fit at 340px each, with the first widget (Quick Start)
    // keeping the full width (97-tablet.js §2).
    if (HwTablet.of(context)) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ...children,
          HwAutoGrid(
            fullWidth: const {0},
            children: [
              for (final (i, m) in order.indexed)
                section(i, m, padding: EdgeInsets.zero),
            ],
          ),
        ],
      );
    }

    for (final (i, m) in order.indexed) {
      final size = layout.sizeOf(m);
      // The offline line and the tour card carry their own 14px bottom
      // margin (v7 .tr-hubcard margin 2 0 14), so the first widget adds none.
      final first = i == 0;
      // Sections breathe: 24px between widgets, 14 above a compact row.
      children.add(section(i, m,
          padding: EdgeInsets.only(
              top: first ? 0 : (size == HubSize.small ? 14 : 24))));
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }
}

/// v7 offline status line (LJ-offline `.lj-line`), under the chip row. The
/// allowance count ("2 days or 12 sessions left") arrives with offline mode;
/// until then it says what still works. Never names the transport.
class _OfflineBanner extends StatelessWidget {
  const _OfflineBanner();

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    return Semantics(
      liveRegion: true,
      child: Container(
        margin: const EdgeInsets.only(top: 4, bottom: 14),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: p.card2,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: p.line),
        ),
        child: Text(
          'Offline · Connected units keep running. Connect when you can.',
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            height: 1.4,
            color: p.ink,
          ),
        ),
      ),
    );
  }
}

/// v7 TR-tour `.tr-hubcard`: "New here?" under the chip row until the tour is
/// finished or the card is closed. Never in Customize mode.
class _TourCard extends ConsumerWidget {
  const _TourCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = RefPalette.of(context);
    return Container(
      margin: const EdgeInsets.only(top: 2, bottom: 14),
      padding: const EdgeInsets.fromLTRB(14, 14, 8, 14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color.fromRGBO(198, 158, 131, .45)),
        gradient: const LinearGradient(
          begin: Alignment(-0.98, -0.17),
          end: Alignment(0.98, 0.17),
          colors: [
            Color.fromRGBO(198, 158, 131, .16),
            Color.fromRGBO(198, 158, 131, .05),
          ],
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: const Color.fromRGBO(198, 158, 131, .18),
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Center(
              child: HwIcon(HwIcons.replay, size: 22, color: Color(0xFFC69E83)),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('New here?',
                    style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        color: p.ink)),
                const SizedBox(height: 2),
                Text(
                  'Take the 2-minute tour of the ten things you will use most.',
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.35,
                    color: p.ink.withValues(alpha: .8),
                  ),
                ),
                const SizedBox(height: 10),
                HwPress(
                  onTap: () => startAppTour(context, ref),
                  // v7 .tr-hc-go: natural width, left-aligned (a Container
                  // with `alignment` would stretch it across the card).
                  child: Container(
                    height: 36,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    decoration: BoxDecoration(
                      gradient: p.sunGrad,
                      borderRadius: BorderRadius.circular(HwRadius.pill),
                    ),
                    child: const Center(
                      widthFactor: 1,
                      child: Text(
                        'Start tour',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w800,
                          color: Color(0xFF2B1D12),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Semantics(
            button: true,
            label: 'Hide this',
            excludeSemantics: true,
            child: HwPress(
              onTap: () {
                closeAppTourCard(ref);
                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                    content:
                        Text('The tour is always under the ? at the top')));
              },
              child: SizedBox(
                width: 44,
                height: 44,
                child: Center(
                  child: Opacity(
                    opacity: .6,
                    child: HwIcon(HwIcons.x, size: 16, color: p.ink),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Live runs, straight off the backend feed the nav badge already uses. Quick
/// Start marks its own units Live; this card also covers WiFi units and runs
/// started from the web or another phone.
class _ActiveDevicesCard extends StatelessWidget {
  final List<ActiveSession> sessions;
  const _ActiveDevicesCard(this.sessions);

  static String _mmss(int seconds) {
    final s = seconds < 0 ? 0 : seconds;
    final m = (s ~/ 60).toString().padLeft(2, '0');
    return '$m:${(s % 60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    // One row per running unit — a Duo/Studio run shows both pads separately.
    final rows = <Widget>[];
    for (final s in sessions) {
      if (s.liveDevices.isEmpty) {
        rows.add(_DeviceRow(
          title: s.protocolName,
          subtitle: s.deviceNames.values.join(', '),
          remaining: s.totalDurationSeconds - s.elapsedSeconds,
          session: s,
          frozen: s.status == SessionStatus.paused,
        ));
        continue;
      }
      for (final d in s.liveDevices) {
        rows.add(_DeviceRow(
          title: d.protocol?.isNotEmpty == true ? d.protocol! : s.protocolName,
          subtitle: [d.deviceName, d.bodyPart]
              .where((e) => e != null && e.isNotEmpty)
              .join(' · '),
          remaining: d.remainingSeconds,
          session: s,
          frozen: d.status == SessionStatus.paused,
        ));
      }
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
      decoration: BoxDecoration(
        color: p.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color.fromRGBO(63, 143, 107, .35)),
        boxShadow: p.shadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          HwCardHeader(
            'Active units',
            trailing: HwPill('${rows.length} running', tone: HwPillTone.good),
          ),
          for (final r in rows) r,
        ],
      ),
    );
  }
}

class _DeviceRow extends ConsumerWidget {
  final String title;
  final String subtitle;
  final int remaining;
  final ActiveSession session;

  /// True while this device's session is paused — [SmoothedCountdown] shows
  /// [remaining] exactly as given rather than ticking it down locally.
  final bool frozen;

  const _DeviceRow({
    required this.title,
    required this.subtitle,
    required this.remaining,
    required this.session,
    required this.frozen,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return HwRow(
      leading: Container(
        width: 26,
        height: 26,
        decoration: const BoxDecoration(
          shape: BoxShape.circle,
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFF7FC2A3), Color(0xFF3F8F6B)],
          ),
        ),
        child: Center(
          child: Container(
            width: 7,
            height: 7,
            decoration: const BoxDecoration(
                color: Colors.white, shape: BoxShape.circle),
          ),
        ),
      ),
      title: title,
      subtitle: subtitle.isEmpty ? null : subtitle,
      trailing: SmoothedCountdown(
        remaining: Duration(seconds: remaining < 0 ? 0 : remaining),
        frozen: frozen,
        builder: (context, liveRemaining) => HwPill(
          _ActiveDevicesCard._mmss(liveRemaining.inSeconds),
          tone: HwPillTone.good,
          tabular: true,
        ),
      ),
      // Straight into the live session (own engine if this phone owns it, the
      // remote view otherwise) — the fastest way to a manual Stop, which
      // matters most for a run that outlived its timer (see the overrun
      // watchdog in live_sessions_provider.dart).
      onTap: () => openLiveSession(context, ref, session),
    );
  }
}

// ---------------------------------------------------------------------------
// Customize Hub — reorder, S / M / L per tile, hide / restore
// ---------------------------------------------------------------------------

class _HubEditList extends ConsumerWidget {
  const _HubEditList();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = RefPalette.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final layout = ref.watch(hubLayoutProvider);
    final notifier = ref.read(hubLayoutProvider.notifier);
    final visible = layout.visible;
    final hidden = HubModule.values.where(layout.hidden.contains).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _MotionSwitchCard(),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          margin: const EdgeInsets.only(bottom: 12),
          decoration: BoxDecoration(
            color: p.tanSoft,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Text.rich(
            const TextSpan(children: [
              TextSpan(
                text: 'Customize your Hub. ',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              TextSpan(
                text: 'Drag ⠿ to reorder, pick S / M / L for each tile, or '
                    'hide it. Hidden tiles restore below.',
              ),
            ]),
            style: TextStyle(
                fontSize: HwType.cap, height: 1.4, color: p.copperInk),
          ),
        ),
        ReorderableListView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          buildDefaultDragHandles: false,
          itemCount: visible.length,
          onReorder: (from, to) {
            // The visible list can be a subset of the full order, so map the
            // visible indices back onto positions in `layout.order`.
            final fromIdx = layout.order.indexOf(visible[from]);
            final toIdx = to >= visible.length
                ? layout.order.length
                : layout.order.indexOf(visible[to]);
            notifier.reorder(fromIdx, toIdx);
          },
          itemBuilder: (context, i) {
            final m = visible[i];
            final meta = kHubModuleMeta[m]!;
            final size = layout.sizeOf(m);
            return Padding(
              key: ValueKey(m),
              padding: const EdgeInsets.only(bottom: 10),
              child: Container(
                // `.v5h-erow`: padding 10/10/10/12, 9px gaps.
                padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
                decoration: BoxDecoration(
                  color: p.card,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: p.cardline),
                  boxShadow: p.shadow,
                ),
                child: Row(
                  children: [
                    ReorderableDragStartListener(
                      index: i,
                      child: SizedBox(
                        width: 18,
                        height: 44,
                        child: Center(
                          child: HwIcon(HwIcons.drag, size: 18, color: p.ink3),
                        ),
                      ),
                    ),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            meta.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: HwType.base,
                              fontWeight: FontWeight.w600,
                              height: 1.2,
                              color: p.ink,
                            ),
                          ),
                          // v7 leaves `.v5h-etxt .s` unstyled: body 16px ink.
                          Text(
                            kHubSizeCaption[size]!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 16, height: 1.2, color: p.ink),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 9),
                    _SizeSegment(
                      value: size,
                      dark: dark,
                      onChanged: (s) => notifier.setSize(m, s),
                    ),
                    const SizedBox(width: 9),
                    // `.iconbtn.v5h-ehide` renders as the 44px icon button.
                    _HeaderIconButton(
                      icon: HwIcons.x,
                      label: 'Hide ${meta.label}',
                      onTap: () => notifier.setHidden(m, true),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
        if (hidden.isNotEmpty) ...[
          // `.eyebrow` with margin 16 2 8 (the row above already gives 10).
          Padding(
            padding: const EdgeInsets.fromLTRB(2, 6, 2, 8),
            child: Text(
              'HIDDEN TILES',
              style: TextStyle(
                fontSize: HwType.eyebrow,
                fontWeight: FontWeight.w700,
                letterSpacing: 1.32,
                color: dark ? p.copper : p.copperInk,
              ),
            ),
          ),
          for (final m in hidden)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Opacity(
                opacity: .85,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: p.card,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: p.cardline),
                    boxShadow: p.shadow,
                  ),
                  // v7 lays the Restore button straight after the label.
                  child: Row(
                    children: [
                      SizedBox(
                        width: 24,
                        child: Center(
                          child: HwIcon(kHubModuleMeta[m]!.icon,
                              size: 19, color: p.ink3),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Flexible(
                        child: Text(
                          kHubModuleMeta[m]!.label,
                          style: TextStyle(
                            fontSize: HwType.base,
                            fontWeight: FontWeight.w600,
                            color: p.ink,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      HwPress(
                        onTap: () => notifier.setHidden(m, false),
                        // `.btn.soft.sm`
                        child: Container(
                          constraints: const BoxConstraints(minHeight: 44),
                          alignment: Alignment.center,
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          decoration: BoxDecoration(
                            color: p.tanSoft,
                            borderRadius: BorderRadius.circular(13),
                          ),
                          child: Text(
                            'Restore',
                            style: TextStyle(
                              fontSize: HwType.sm,
                              fontWeight: FontWeight.w600,
                              letterSpacing: .13,
                              color: dark ? p.copper : p.copperInk,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
        const SizedBox(height: 8),
        HwPress(
          onTap: () => ref.read(hubEditModeProvider.notifier).state = false,
          // `.btn.primary`: 16px padding, 15/600, radius 12, sun gradient.
          child: Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              gradient: p.sunGrad,
              borderRadius: BorderRadius.circular(12),
              boxShadow: const [
                BoxShadow(
                  color: Color(0xD9A87B5C),
                  offset: Offset(0, 8),
                  blurRadius: 20,
                  spreadRadius: -10,
                ),
              ],
            ),
            child: const Center(
              child: Text(
                'Done',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  letterSpacing: .15,
                  height: 1.25,
                  color: Color(0xFF2B1D12),
                ),
              ),
            ),
          ),
        ),
        HwPress(
          onTap: notifier.reset,
          child: SizedBox(
            height: 44,
            child: Center(
              child: Text(
                'Reset to default layout',
                style: TextStyle(
                  fontSize: HwType.sm,
                  fontWeight: FontWeight.w600,
                  color: p.ink3,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// S / M / L radio segment (v5 `.v5h-eseg`).
class _SizeSegment extends StatelessWidget {
  final HubSize value;
  final bool dark;
  final ValueChanged<HubSize> onChanged;

  const _SizeSegment({
    required this.value,
    required this.dark,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    const letters = {
      HubSize.small: 'S',
      HubSize.medium: 'M',
      HubSize.large: 'L'
    };
    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: p.card2,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: p.line),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final s in HubSize.values)
            Semantics(
              selected: s == value,
              button: true,
              label: kHubSizeCaption[s],
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => onChanged(s),
                child: AnimatedContainer(
                  duration: HwMotion.t2,
                  width: 30,
                  height: 28,
                  decoration: BoxDecoration(
                    gradient: s == value
                        ? (dark
                            ? const LinearGradient(
                                colors: [Color(0xFFDEB393), Color(0xFFB27D5C)])
                            : p.heroGrad)
                        : null,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Center(
                    child: Text(
                      letters[s]!,
                      style: TextStyle(
                        fontSize: HwType.cap,
                        fontWeight: FontWeight.w800,
                        color: s == value
                            ? (dark
                                ? const Color(0xFF2B1D12)
                                : const Color(0xFFF2E9E2))
                            : p.ink2,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// "Hub animations" — the switch at the top of Customize Hub.
class _MotionSwitchCard extends ConsumerWidget {
  const _MotionSwitchCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = RefPalette.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final on = ref.watch(hubMotionProvider);
    final reduced = MediaQuery.maybeDisableAnimationsOf(context) ?? false;

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: p.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: p.cardline),
        boxShadow: p.shadow,
      ),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            // `.v5m-tic`: sun gradient, sparkle in #2B1D12.
            decoration: BoxDecoration(
              gradient: p.sunGrad,
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Center(
              child:
                  HwIcon(HwIcons.sparkle, size: 17, color: Color(0xFF2B1D12)),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Hub animations',
                  style: TextStyle(
                    fontSize: HwType.sm,
                    fontWeight: FontWeight.w700,
                    color: p.ink,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  reduced
                      ? 'Reduced motion is on in your device settings'
                      : 'Gentle motion as cards appear, graphs draw and you '
                          'tap',
                  style: TextStyle(fontSize: HwType.cap, color: p.ink3),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          _MotionSwitch(
            value: on && !reduced,
            dark: dark,
            onChanged: reduced
                ? null
                : (v) => ref.read(hubMotionProvider.notifier).set(v),
          ),
        ],
      ),
    );
  }
}

/// `.v5m-sw`: 46×28 track (#C69E83 on; #3A3E47 dark / #CBD5E1 light off),
/// 22px white thumb sliding 18px with a soft overshoot.
class _MotionSwitch extends StatelessWidget {
  final bool value;
  final bool dark;
  final ValueChanged<bool>? onChanged;

  const _MotionSwitch({
    required this.value,
    required this.dark,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final off = dark ? const Color(0xFF3A3E47) : const Color(0xFFCBD5E1);
    return Semantics(
      toggled: value,
      enabled: onChanged != null,
      label: 'Hub animations',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onChanged == null ? null : () => onChanged!(!value),
        child: Opacity(
          opacity: onChanged == null ? .5 : 1,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 280),
            width: 46,
            height: 28,
            decoration: BoxDecoration(
              color: value ? const Color(0xFFC69E83) : off,
              borderRadius: BorderRadius.circular(999),
            ),
            child: AnimatedAlign(
              duration: const Duration(milliseconds: 280),
              curve: const Cubic(.34, 1.56, .64, 1),
              alignment: value ? const Alignment(1, 0) : const Alignment(-1, 0),
              child: Container(
                width: 22,
                height: 22,
                margin: const EdgeInsets.all(3),
                decoration: const BoxDecoration(
                  color: Colors.white,
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(
                        color: Color(0x40000000),
                        offset: Offset(0, 1),
                        blurRadius: 3),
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
