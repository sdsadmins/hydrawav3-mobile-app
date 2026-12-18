import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../core/theme/widgets/hw_tablet.dart';

/// What the calm view shows for one unit.
class LiveCalmUnit {
  final String unit;
  final Duration remaining;

  /// 0–1 of the whole run.
  final double progress;

  /// "Paused", "Resting between protocols", or the running stage's name.
  final String stage;

  /// The treatment: the Protocol Plus name, or the protocol.
  final String treatment;
  final bool paused;

  /// Whose page the unit sits on: the client's name, or "Guest" (all guests
  /// share one page). Null when it isn't known here.
  final String? who;

  /// Tells two clients with the same name apart; [who] is used when null.
  final String? personKey;
  const LiveCalmUnit({
    required this.unit,
    required this.remaining,
    required this.progress,
    required this.stage,
    required this.treatment,
    this.paused = false,
    this.who,
    this.personKey,
  });

  LiveCalmUnit withPerson(String? who, String? personKey) => LiveCalmUnit(
        unit: unit,
        remaining: remaining,
        progress: progress,
        stage: stage,
        treatment: treatment,
        paused: paused,
        who: who,
        personKey: personKey,
      );
}

/// One swipeable page: a person and the units running on them.
class _CalmPerson {
  final String? who;
  final List<LiveCalmUnit> units = [];
  _CalmPerson(this.who);
}

/// The live screen's **Simple** view (v6 `30-calm` + v7.3 `LB-records` §4): a
/// calm full-screen lens for the client — a plain copper ring per unit with the
/// time left, the stage and the treatment, and a slow breath glow. One page per
/// person, swiped sideways; guests share a page. "Tap for controls" leaves it.
/// The live screen and its controls keep running underneath, untouched.
class LiveCalmView extends StatefulWidget {
  /// Read fresh every second.
  final List<LiveCalmUnit> Function() read;
  final VoidCallback onExit;
  const LiveCalmView({super.key, required this.read, required this.onExit});

  @override
  State<LiveCalmView> createState() => _LiveCalmViewState();
}

class _LiveCalmViewState extends State<LiveCalmView> {
  Timer? _tick;
  final PageController _pages = PageController();
  int _page = 0;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      // nothing left running: back to the normal view
      if (widget.read().isEmpty) {
        widget.onExit();
        return;
      }
      setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    _pages.dispose();
    super.dispose();
  }

  static List<_CalmPerson> _people(List<LiveCalmUnit> units) {
    final byKey = <String, _CalmPerson>{};
    for (final u in units) {
      (byKey[u.personKey ?? u.who ?? ''] ??= _CalmPerson(u.who)).units.add(u);
    }
    return byKey.values.toList();
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final tablet = HwTablet.of(context);
    final units = widget.read();
    final n = units.length;
    final people = _people(units);
    final page = people.isEmpty ? 0 : _page.clamp(0, people.length - 1);
    // someone's session ended: don't stay on a page that's gone
    if (page != _page) _page = page;
    return Material(
      color: Colors.transparent,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: dark
                ? const [Color(0xFF18222A), Color(0xFF0D1318)]
                : const [
                    Color(0xFFFBF7F2),
                    Color(0xFFF1E6DC),
                    Color(0xFFEADDD1)
                  ],
          ),
        ),
        child: SafeArea(
          child: Column(
            children: [
              const SizedBox(height: 18),
              const Text(
                'HYDRAWAV3',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 2.9,
                  color: Color(0xFFB27D5C),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                people.length > 1
                    ? '${people.length} clients · $n sessions'
                    : n <= 1
                        ? 'Session in progress'
                        : '$n sessions in progress',
                style: TextStyle(
                  fontSize: 13,
                  color:
                      dark ? const Color(0xFF9AA4AD) : const Color(0xFF9A918A),
                ),
              ),
              Expanded(
                child: PageView.builder(
                  controller: _pages,
                  itemCount: people.length,
                  onPageChanged: (i) => setState(() => _page = i),
                  itemBuilder: (context, i) => _CalmPage(
                    person: people[i],
                    tablet: tablet,
                    dark: dark,
                  ),
                ),
              ),
              if (people.length > 1)
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    for (var i = 0; i < people.length; i++)
                      Semantics(
                        button: true,
                        container: true,
                        selected: i == page,
                        label: people[i].who ?? 'Session',
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => _pages.animateToPage(
                            i,
                            duration: const Duration(milliseconds: 300),
                            curve: Curves.easeOut,
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 14),
                            child: Container(
                              width: i == page ? 10 : 8,
                              height: i == page ? 10 : 8,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: i == page
                                    ? const Color(0xFFC69E83)
                                    : (dark
                                        ? const Color.fromRGBO(
                                            222, 179, 147, .3)
                                        : const Color.fromRGBO(
                                            120, 96, 78, .26)),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              Padding(
                padding: const EdgeInsets.only(bottom: 22, top: 8),
                child: _TapForControls(onTap: widget.onExit, dark: dark),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One person's page: their name over the rings running on them.
class _CalmPage extends StatelessWidget {
  final _CalmPerson person;
  final bool tablet;
  final bool dark;
  const _CalmPage({
    required this.person,
    required this.tablet,
    required this.dark,
  });

  @override
  Widget build(BuildContext context) {
    final n = person.units.length;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (person.who != null && person.who!.isNotEmpty) ...[
              Text(
                person.who!,
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                  color:
                      dark ? const Color(0xFFF1EDE7) : const Color(0xFF2A2320),
                ),
              ),
              const SizedBox(height: 14),
            ],
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 18,
              runSpacing: 26,
              children: [
                for (final u in person.units)
                  _CalmCell(
                    unit: u,
                    // every ring says which unit it is
                    showName: true,
                    size: n == 1
                        ? (tablet ? 300.0 : 236.0)
                        : (tablet ? 220.0 : 150.0),
                    dark: dark,
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _CalmCell extends StatelessWidget {
  final LiveCalmUnit unit;
  final bool showName;
  final double size;
  final bool dark;
  const _CalmCell({
    required this.unit,
    required this.showName,
    required this.size,
    required this.dark,
  });

  static String _mmss(Duration d) {
    final s = d.inSeconds.clamp(0, 359999);
    return '${(s ~/ 60).toString().padLeft(2, '0')}:'
        '${(s % 60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final ink = dark ? const Color(0xFFF1EDE7) : const Color(0xFF2A2320);
    final sub = dark ? const Color(0xFF9AA4AD) : const Color(0xFF9A918A);
    final timeSize = (size * .26).clamp(40.0, 72.0);
    return SizedBox(
      width: size,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showName) ...[
            Text(
              unit.unit.toUpperCase(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w800,
                letterSpacing: 1.2,
                color: sub,
              ),
            ),
            const SizedBox(height: 8),
          ],
          SizedBox(
            width: size,
            height: size,
            child: Stack(
              alignment: Alignment.center,
              children: [
                _Breath(still: unit.paused, size: size),
                CustomPaint(
                  size: Size.square(size),
                  painter: _CalmRing(progress: unit.progress, dark: dark),
                ),
                Padding(
                  padding: EdgeInsets.all(size * .14),
                  // shrinks to fit the smaller rings of a multi-unit view
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: size * .72),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          // Always one line ("30:44", never "30:4" / "4"):
                          // shrinks instead of wrapping when the ring is
                          // narrow or the phone's text is large.
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              _mmss(unit.remaining),
                              maxLines: 1,
                              softWrap: false,
                              style: TextStyle(
                                fontSize: timeSize,
                                fontWeight: FontWeight.w300,
                                height: 1,
                                color: ink,
                                fontFeatures: const [
                                  FontFeature.tabularFigures()
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            unit.stage,
                            textAlign: TextAlign.center,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 12.5, color: sub),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Text(
            unit.treatment,
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: showName ? 15 : 20,
              fontWeight: FontWeight.w700,
              color: ink,
            ),
          ),
        ],
      ),
    );
  }
}

/// The plain thin copper ring, filling with the run's progress.
class _CalmRing extends CustomPainter {
  final double progress;
  final bool dark;
  _CalmRing({required this.progress, required this.dark});

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = math.max(4.0, size.width * .022);
    final rect = (Offset.zero & size).deflate(stroke / 2 + size.width * .04);
    canvas.drawArc(
      rect,
      0,
      math.pi * 2,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..color = const Color.fromRGBO(178, 125, 92, .16),
    );
    final p = progress.clamp(0.0, 1.0);
    if (p > 0) {
      canvas.drawArc(
        rect,
        -math.pi / 2,
        math.pi * 2 * p,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke
          ..strokeCap = StrokeCap.round
          ..color = const Color(0xFFC69E83),
      );
    }
  }

  @override
  bool shouldRepaint(_CalmRing old) =>
      old.progress != progress || old.dark != dark;
}

/// A slow 7s "breath" glow behind the ring; still when paused or when the
/// system asks for less motion.
class _Breath extends StatefulWidget {
  final bool still;
  final double size;
  const _Breath({required this.still, required this.size});

  @override
  State<_Breath> createState() => _BreathState();
}

class _BreathState extends State<_Breath> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 7000));

  void _sync() {
    final calm =
        widget.still || (MediaQuery.maybeDisableAnimationsOf(context) ?? false);
    if (calm) {
      _c.stop();
    } else if (!_c.isAnimating) {
      _c.repeat(reverse: true);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(_Breath old) {
    super.didUpdateWidget(old);
    _sync();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: _c,
        builder: (context, _) {
          final t = Curves.easeInOut.transform(_c.value);
          return Container(
            width: widget.size * (.78 + .1 * t),
            height: widget.size * (.78 + .1 * t),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(colors: [
                const Color(0xFFDEB393).withValues(alpha: .20 + .14 * t),
                const Color(0xFFDEB393).withValues(alpha: 0),
              ]),
            ),
          );
        },
      );
}

/// Back to the controls: a tap (v7.3), and holding still works.
class _TapForControls extends StatelessWidget {
  final VoidCallback onTap;
  final bool dark;
  const _TapForControls({required this.onTap, required this.dark});

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      container: true,
      excludeSemantics: true,
      label: 'Back to the controls',
      onTap: onTap,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        onLongPress: onTap,
        child: Container(
          width: 196,
          height: 46,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: dark
                ? const Color.fromRGBO(255, 255, 255, .06)
                : const Color.fromRGBO(255, 255, 255, .7),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: const Color.fromRGBO(178, 125, 92, .3)),
          ),
          child: Text(
            'Tap for controls',
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: dark ? const Color(0xFFDDCABF) : const Color(0xFF8A5F42),
            ),
          ),
        ),
      ),
    );
  }
}
