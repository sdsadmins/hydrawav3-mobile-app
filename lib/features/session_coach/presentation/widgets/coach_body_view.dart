import 'dart:convert';

import 'package:flutter/foundation.dart' show Factory;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../../../../core/theme/hw_tokens.dart';
import '../../../../core/theme/widgets/hw_tablet.dart';
import '../../../../core/utils/logger.dart';
import '../../domain/session_coach_models.dart';

/// Lets a parent drive the camera (the full-screen page's Front/Back buttons).
class CoachBodyController {
  _CoachBodyViewState? _s;
  void setView(String view) => _s?._setView(view);

  /// Camera distance × [factor] (<1 closer, >1 further), the viewer's own
  /// `zoom()` — the v7 full window's + / − buttons.
  void zoom(double factor) => _s?._zoom(factor);
}

/// The Session Coach's 3D body: the SAME Z-Anatomy viewer the admin places the
/// pads with on the website (`Hydrawav3-ai/public/anatomy-viewer`, copied to
/// `assets/3d/coach_viewer.html` + `coach_viewer.bundle.js`), opened read-only.
/// Markers go in exactly as the server stored them — same model, same
/// coordinates — so a pad lands where the admin put it.
///
/// Deliberately separate from `AnatomySceneView` / `PadAnatomyView`: those
/// drive a different build of the viewer and are left untouched.
class CoachBodyView extends StatefulWidget {
  /// Tests only: widget tests have no web view, so the 3D stage is drawn as
  /// its empty backdrop instead. Never set in the app.
  @visibleForTesting
  static bool debugNoWebView = false;

  /// The selected set's markers (`{id, type, position, normal, …}`).
  final List<Map<String, dynamic>> markers;

  /// The selected set's muscle names and authored highlight colors.
  final List<Map<String, Object>> muscleHighlights;

  /// Top-right button (the card's expand). Hidden when null.
  final IconData actionIcon;
  final String actionLabel;
  final VoidCallback? onAction;

  /// The view switch + action overlay. Off on the full-screen page, which
  /// draws its own controls.
  final bool showControls;

  /// The Front/Back/Left/Right strip (off on the card's small view).
  final bool showViewSwitch;

  /// The prototype's light stage (`.v6pg-3d`): a soft vertical gradient
  /// behind the body (navy-dark in dark mode). Off = the viewer's own navy.
  final bool lightStage;

  final CoachBodyController? controller;

  /// What the view is showing (e.g. body part + option). Each key keeps its
  /// own camera: a zoom on one option or body part doesn't carry over to the
  /// next, and coming back to an option shows it as you left it (a key seen
  /// for the first time starts from the full body). Null = never switch.
  final Object? viewKey;

  const CoachBodyView({
    super.key,
    required this.markers,
    this.muscleHighlights = const [],
    this.actionIcon = Icons.open_in_full_rounded,
    this.actionLabel = 'Expand',
    this.onAction,
    this.showControls = true,
    this.showViewSwitch = true,
    this.lightStage = false,
    this.controller,
    this.viewKey,
  });

  @override
  State<CoachBodyView> createState() => _CoachBodyViewState();
}

class _CoachBodyViewState extends State<CoachBodyView> {
  // Same localhost server the other 3D surfaces use; `shared: true` makes a
  // concurrent bind legal.
  static final InAppLocalhostServer _server = InAppLocalhostServer(
    documentRoot: 'assets/3d',
    port: 8080,
    shared: true,
  );

  InAppWebViewController? _controller;
  bool _serverReady = false;
  bool _ready = false;
  String? _error;
  String _view = 'front';

  @override
  void initState() {
    super.initState();
    widget.controller?._s = this;
    if (CoachBodyView.debugNoWebView) return;
    _startServer();
  }

  @override
  void dispose() {
    if (widget.controller?._s == this) widget.controller?._s = null;
    super.dispose();
  }

  @override
  void didUpdateWidget(CoachBodyView old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller?._s = null;
      widget.controller?._s = this;
    }
    if (_ready && old.viewKey != widget.viewKey) {
      _switchCamera(old.viewKey, widget.viewKey);
    }
    if (_ready && jsonEncode(old.markers) != jsonEncode(widget.markers)) {
      _loadMarkers();
    }
    if (_ready &&
        jsonEncode(old.muscleHighlights) !=
            jsonEncode(widget.muscleHighlights)) {
      _highlightMuscles();
    }
  }

  Future<void> _startServer() async {
    try {
      if (!_server.isRunning()) await _server.start();
      if (mounted) setState(() => _serverReady = true);
    } catch (e) {
      if (_server.isRunning()) {
        if (mounted) setState(() => _serverReady = true);
        return;
      }
      if (mounted) setState(() => _error = 'Couldn’t start the 3D viewer.');
    }
  }

  Future<void> _eval(String js) async {
    try {
      await _controller?.evaluateJavascript(source: js);
    } catch (_) {}
  }

  /// Set while [_finishReady] runs, so the event and the poll can't both
  /// set the viewer up.
  bool _finishing = false;

  /// The viewer's own events (`coach_viewer.html` → `hwViewer` handler):
  /// "ready" the moment the model is parsed — no waiting for the next poll.
  void _onViewerEvent(List<dynamic> args) {
    if (args.isEmpty) return;
    try {
      final raw = args.first;
      final msg = raw is String ? jsonDecode(raw) : raw;
      if (msg is! Map) return;
      if (msg['type'] == 'ready') _finishReady();
    } catch (_) {}
  }

  /// Fallback for the event: the viewer also reports `ready` through
  /// `getState()` once the model is parsed.
  Future<void> _whenReady() async {
    for (var i = 0; i < 150 && mounted; i++) {
      if (_ready || _finishing) return;
      final raw = await _controller?.evaluateJavascript(
          source: 'window.getState ? window.getState() : null');
      if (raw is String && raw.contains('"ready":true')) {
        await _finishReady();
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    if (mounted && !_ready && !_finishing) {
      setState(() => _error = '3D model didn’t load.');
    }
  }

  Future<void> _finishReady() async {
    if (_ready || _finishing || !mounted) return;
    _finishing = true;
    await _eval('window.setReadOnly(true)');
    await _eval('window.setPalette(false)');
    if (widget.lightStage) {
      final dark = mounted && Theme.of(context).brightness == Brightness.dark;
      await _eval(
          "window.setBackground && window.setBackground('${stageCss(dark)}')");
    }
    if (!mounted) return;
    setState(() => _ready = true);
    await _highlightMuscles();
    await _loadMarkers();
    if (_view != 'front') await _eval("window.setView('$_view')");
  }

  /// Camera per [CoachBodyView.viewKey], as the viewer's own JSON.
  final Map<Object?, String> _cameras = {};

  Future<void> _switchCamera(Object? from, Object? to) async {
    try {
      final cam = await _controller?.evaluateJavascript(
          source: 'window.hwGetCam ? window.hwGetCam() : null');
      if (cam is String && cam.isNotEmpty) _cameras[from] = cam;
    } catch (_) {}
    final saved = _cameras[to];
    if (saved != null) {
      await _eval('window.hwSetCam && window.hwSetCam(${jsonEncode(saved)})');
    } else {
      await _eval(_view == 'front'
          ? 'window.resetView && window.resetView()'
          : "window.resetView();window.setView('$_view')");
    }
  }

  Future<void> _loadMarkers() =>
      _eval('window.loadMarkers(${jsonEncode(widget.markers)})');

  Future<void> _highlightMuscles() => _eval(
      'window.highlightMuscles && window.highlightMuscles(${jsonEncode(widget.muscleHighlights)})');

  void _zoom(double f) {
    if (_ready) _eval('window.zoom && window.zoom($f)');
  }

  /// A side view, re-centred on the body (so a pan doesn't carry over).
  void _setView(String v) {
    setState(() => _view = v);
    if (_ready) _eval("window.resetView();window.setView('$v')");
  }

  /// `.v6pg-3d` / `.v6mx-stage` background, as CSS for the viewer page.
  static String stageCss(bool dark) => dark
      ? 'linear-gradient(180deg,#1C2731,#111A21)'
      : 'linear-gradient(180deg,#FBF7F2,#EFE3D8)';

  /// The same gradient for the box behind the WebView (seen while loading).
  static LinearGradient stageGradient(bool dark) => LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: dark
            ? const [Color(0xFF1C2731), Color(0xFF111A21)]
            : const [Color(0xFFFBF7F2), Color(0xFFEFE3D8)],
      );

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    return DecoratedBox(
      decoration: widget.lightStage
          ? BoxDecoration(gradient: stageGradient(dark))
          : const BoxDecoration(color: Color(0xFF0A192F)),
      child: Stack(
        children: [
          if (_serverReady && _error == null)
            Positioned.fill(
              child: Opacity(
                // Hidden until the background is applied, so the viewer's
                // navy never flashes on the light page.
                opacity: _ready ? 1 : 0,
                child: InAppWebView(
                  initialUrlRequest: URLRequest(
                    url: WebUri('http://localhost:8080/coach_viewer.html'),
                  ),
                  initialSettings: InAppWebViewSettings(
                    javaScriptEnabled: true,
                    hardwareAcceleration: true,
                    // Android: hybrid composition syncs every Flutter frame
                    // with the platform view, so a WebView inside the
                    // scrolling Session Plan made the whole page lag. The
                    // texture mode keeps the page smooth; the 3D still draws.
                    useHybridComposition: false,
                    transparentBackground: true,
                    supportZoom: false,
                    overScrollMode: OverScrollMode.NEVER,
                    verticalScrollBarEnabled: false,
                    horizontalScrollBarEnabled: false,
                  ),
                  // One finger rotates, two fingers pan, pinch zooms toward
                  // the fingers; without this the page scroll steals drags.
                  gestureRecognizers: {
                    const Factory<EagerGestureRecognizer>(
                      EagerGestureRecognizer.new,
                    ),
                  },
                  onWebViewCreated: (c) {
                    _controller = c;
                    c.addJavaScriptHandler(
                      handlerName: 'hwViewer',
                      callback: _onViewerEvent,
                    );
                  },
                  onLoadStop: (c, url) => _whenReady(),
                  onConsoleMessage: (c, msg) =>
                      appLogger.i('[CoachBody JS] ${msg.message}'),
                ),
              ),
            ),
          if (_error != null)
            Center(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  _error!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Color(0xFF8892B0)),
                ),
              ),
            )
          else if (!_ready)
            Center(
              child: SizedBox(
                width: 26,
                height: 26,
                child: CircularProgressIndicator(
                    strokeWidth: 2.5, color: p.copper),
              ),
            ),
          if (widget.showControls) ...[
            // front / back / left / right — the admin page's view switch.
            if (widget.showViewSwitch)
              Positioned(
                left: 10,
                top: 10,
                child: Container(
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    color: const Color(0xE6112240),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: const Color(0xFF233554)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final v in const ['front', 'back', 'left', 'right'])
                        _ViewChip(
                          label: v[0].toUpperCase() + v.substring(1),
                          on: _view == v,
                          onTap: _ready ? () => _setView(v) : null,
                        ),
                    ],
                  ),
                ),
              ),
            if (widget.onAction != null)
              Positioned(
                right: 10,
                top: 10,
                // `.v6pg-3d .max`: 42px, 13 radius, 60% black, faint border,
                // and the prototype's "open full" mark.
                child: Semantics(
                  button: true,
                  label: widget.actionLabel,
                  child: Material(
                    color: const Color.fromRGBO(26, 26, 26, .6),
                    borderRadius: BorderRadius.circular(13),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(13),
                      onTap: widget.onAction,
                      child: Container(
                        width: 42,
                        height: 42,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(13),
                          border: Border.all(
                              color: const Color.fromRGBO(255, 255, 255, .24)),
                        ),
                        child: widget.actionIcon == Icons.open_in_full_rounded
                            ? const CustomPaint(
                                size: Size(22, 22), painter: _MaxGlyph())
                            : Icon(widget.actionIcon,
                                size: 20, color: Colors.white),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }
}

class _ViewChip extends StatelessWidget {
  final String label;
  final bool on;
  final VoidCallback? onTap;
  const _ViewChip({required this.label, required this.on, this.onTap});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(999),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: on ? const Color(0xFFB87333) : Colors.transparent,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w800,
            color: on ? Colors.white : const Color(0xFF8892B0),
          ),
        ),
      ),
    );
  }
}

// ── full screen ─────────────────────────────────────────────────────────────

/// One set as the full-screen page shows it.
class CoachFullSet {
  final String name;
  final List<Map<String, dynamic>> markers;
  final List<String> sunMuscles;
  final List<String> moonMuscles;
  final List<CoachPadLabel> padLabels;
  final List<Map<String, Object>> muscleHighlights;

  /// The unit this set is on, or null when it isn't in the session yet.
  final String? unitName;
  final String protocolName;
  final String duration;

  const CoachFullSet({
    required this.name,
    required this.markers,
    required this.sunMuscles,
    required this.moonMuscles,
    this.padLabels = const [],
    this.muscleHighlights = const [],
    required this.unitName,
    required this.protocolName,
    required this.duration,
  });
}

/// The coach's 3D body full screen (prototype v6 "pad full"): title, set
/// pills, Front/Back/Left/Right, and the selected set's card underneath.
class CoachBodyFullScreen extends StatefulWidget {
  final String title;
  final List<CoachFullSet> sets;
  final int initialIndex;

  /// Test seam: widget tests can't host the WebView.
  final Widget Function(List<Map<String, dynamic>> markers)? bodyBuilder;

  const CoachBodyFullScreen({
    super.key,
    required this.title,
    required this.sets,
    this.initialIndex = 0,
    this.bodyBuilder,
  });

  static Future<void> open(
    BuildContext context, {
    required String title,
    required List<CoachFullSet> sets,
    int initialIndex = 0,
  }) {
    return Navigator.of(context).push(MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => CoachBodyFullScreen(
          title: title, sets: sets, initialIndex: initialIndex),
    ));
  }

  @override
  State<CoachBodyFullScreen> createState() => _CoachBodyFullScreenState();
}

class _CoachBodyFullScreenState extends State<CoachBodyFullScreen> {
  late int _i = widget.initialIndex.clamp(0, widget.sets.length - 1);
  String _view = 'front';
  final _body = CoachBodyController();

  void _setView(String v) {
    setState(() => _view = v);
    _body.setView(v);
  }

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    final sets = widget.sets;
    final set = sets[_i];
    final assigned = sets.where((s) => s.unitName != null).length;
    final side =
        HwTablet.sidePadding(context, column: HwTablet.wide, phone: 16);

    return Scaffold(
      backgroundColor: p.bg,
      body: SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(side, 10, side, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // ── header ────────────────────────────────────────────────
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(widget.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 19,
                                fontWeight: FontWeight.w800,
                                color: p.ink)),
                        const SizedBox(height: 2),
                        Text(
                          '$assigned of ${sets.length} '
                          '${sets.length == 1 ? 'set' : 'sets'} assigned',
                          style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: p.ink3),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Semantics(
                    button: true,
                    label: 'Close',
                    child: Material(
                      color: p.card,
                      borderRadius: BorderRadius.circular(16),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(16),
                        onTap: () => Navigator.of(context).maybePop(),
                        child: Container(
                          width: 50,
                          height: 50,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: p.cardline),
                          ),
                          child: Icon(Icons.close_rounded,
                              size: 24, color: p.ink2),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),

              // ── the body ──────────────────────────────────────────────
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(22),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      border: Border.all(color: p.cardline),
                      borderRadius: BorderRadius.circular(22),
                    ),
                    child: Stack(
                      children: [
                        Positioned.fill(
                          child: widget.bodyBuilder?.call(set.markers) ??
                              CoachBodyView(
                                markers: set.markers,
                                muscleHighlights: set.muscleHighlights,
                                showControls: false,
                                lightStage: true,
                                controller: _body,
                              ),
                        ),
                        // set pills
                        Positioned(
                          left: 12,
                          top: 12,
                          right: 110,
                          child: Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (var k = 0; k < sets.length; k++)
                                _SetPill(
                                  label: 'Set ${k + 1}',
                                  sub: sets[k].unitName ?? 'Off',
                                  on: k == _i,
                                  onTap: () => setState(() => _i = k),
                                ),
                            ],
                          ),
                        ),
                        // views
                        Positioned(
                          right: 12,
                          top: 12,
                          child: Column(
                            children: [
                              for (final v in const [
                                'front',
                                'back',
                                'left',
                                'right'
                              ]) ...[
                                _ViewButton(
                                  label: v[0].toUpperCase() + v.substring(1),
                                  on: _view == v,
                                  onTap: () => _setView(v),
                                ),
                                const SizedBox(height: 8),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),

              // ── the selected set ──────────────────────────────────────
              _SetCard(index: _i, set: set),
            ],
          ),
        ),
      ),
    );
  }
}

class _SetPill extends StatelessWidget {
  final String label;
  final String sub;
  final bool on;
  final VoidCallback onTap;
  const _SetPill(
      {required this.label,
      required this.sub,
      required this.on,
      required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    return Semantics(
      button: true,
      selected: on,
      label: '$label, $sub',
      child: Material(
        color: on ? p.tanSoft : const Color(0xB3606060),
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(minWidth: 64),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                  color: on ? p.copper : Colors.white.withValues(alpha: .25)),
            ),
            child: ExcludeSemantics(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(label,
                      style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w800,
                          color: on ? p.ink : Colors.white)),
                  Text(sub,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: on ? p.ink2 : Colors.white70)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ViewButton extends StatelessWidget {
  final String label;
  final bool on;
  final VoidCallback onTap;
  const _ViewButton(
      {required this.label, required this.on, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    return Semantics(
      button: true,
      selected: on,
      child: Material(
        color: on ? p.copper : const Color(0xB3606060),
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: Container(
            width: 84,
            height: 40,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: Colors.white.withValues(alpha: .25)),
            ),
            child: Text(label,
                style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    color: Colors.white)),
          ),
        ),
      ),
    );
  }
}

class _SetCard extends StatelessWidget {
  final int index;
  final CoachFullSet set;
  const _SetCard({required this.index, required this.set});

  @override
  Widget build(BuildContext context) {
    final p = RefPalette.of(context);
    final muscles = <String>{...set.sunMuscles, ...set.moonMuscles}.join(' · ');
    const dim = Color(0xFFD9D2CB);
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        gradient: p.heroGrad,
        borderRadius: BorderRadius.circular(22),
      ),
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 12, 14, 12),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: .05),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: Colors.white.withValues(alpha: .14)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Container(
              width: 30,
              height: 30,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: p.copper,
              ),
              child: Text('${index + 1}',
                  style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                      color: Color(0xFF2A1A12))),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    muscles.isEmpty ? set.name : muscles,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                        color: Colors.white),
                  ),
                  const SizedBox(height: 4),
                  for (final pad in set.padLabels)
                    _PadText(
                      sun: pad.type == 'sun',
                      text: pad.muscleName,
                      color: coachColorFromHex(pad.color),
                    ),
                  const SizedBox(height: 4),
                  Text(
                    [
                      if (set.protocolName.isNotEmpty) set.protocolName,
                      set.unitName ?? 'Not assigned',
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12.5, color: dim),
                  ),
                ],
              ),
            ),
            if (set.duration.isNotEmpty) ...[
              const SizedBox(width: 10),
              Text(set.duration,
                  style: const TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                      fontFeatures: [FontFeature.tabularFigures()])),
            ],
          ],
        ),
      ),
    );
  }
}

class _PadText extends StatelessWidget {
  final bool sun;
  final String text;
  final Color color;
  const _PadText({
    required this.sun,
    required this.text,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Row(
        children: [
          Icon(sun ? Icons.wb_twilight_rounded : Icons.nightlight_round,
              size: 15, color: color),
          const SizedBox(width: 6),
          Expanded(
            child: Text(text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13, color: Color(0xFFD9D2CB))),
          ),
        ],
      ),
    );
  }
}

Color coachColorFromHex(String value) {
  final hex = value.substring(1);
  final normalized = hex.length == 3
      ? '${hex[0]}${hex[0]}${hex[1]}${hex[1]}${hex[2]}${hex[2]}'
      : hex;
  return Color(int.parse(normalized, radix: 16) | 0xFF000000);
}

/// `.v6pg-3d .max span`: a 15px rounded square outline with a corner bracket
/// sticking out of its top-right.
class _MaxGlyph extends CustomPainter {
  const _MaxGlyph();

  @override
  void paint(Canvas canvas, Size size) {
    final white = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.square;
    // the square, nudged down-left so the bracket fits in the box
    const sq = Rect.fromLTWH(2, 5, 15, 15);
    canvas.drawRRect(
        RRect.fromRectAndRadius(sq.deflate(1), const Radius.circular(3)),
        white);
    // the bracket: 7px, its corner 5px outside the square's top-right
    final x = sq.right + 5 - 1;
    final y = sq.top - 5 + 1;
    canvas.drawPath(
        Path()
          ..moveTo(x - 6, y)
          ..lineTo(x, y)
          ..lineTo(x, y + 6),
        white);
  }

  @override
  bool shouldRepaint(_MaxGlyph old) => false;
}
