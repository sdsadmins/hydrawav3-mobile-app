import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../../../core/theme/hw_tokens.dart';
import '../../../../core/services/chime_service.dart';
import '../../../../core/services/local_notification_service.dart';
import '../../../../core/storage/preferences.dart';
import '../../../../core/theme/widgets/hw_info_dialog.dart';
import '../../../../core/theme/widgets/hw_tablet.dart';
import '../../../../core/utils/extensions.dart';
import '../../../../core/utils/logger.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import '../../../advanced_settings/domain/advanced_settings_model.dart';
import '../../../protocols/domain/protocol_model.dart';
import '../../../protocols/presentation/providers/protocol_provider.dart';
import '../../../musics/presentation/providers/music_provider.dart';
import '../../../musics/services/session_music_controller.dart';
import '../../services/session_engine.dart';
import '../widgets/live_dial.dart';
import '../widgets/live_calm_view.dart';
import '../../../clients/presentation/providers/client_providers.dart';
import '../widgets/smoothed_countdown.dart';
import '../widgets/stop_all_sheet.dart';
import '../../services/protocol_plus_controller.dart';
import '../../../protocols/presentation/providers/protocol_plus_detail_provider.dart';
import '../../services/session_sync_service.dart';
import '../../domain/session_model.dart';
import '../../../ble/data/ble_repository.dart';
import '../../../ble/domain/ble_device_model.dart';
import '../../../ble/presentation/providers/ble_connection_provider.dart';
import '../../../ble/services/auto_connect_manager.dart';
import '../../../devices/data/device_repository.dart';
import '../../../devices/presentation/providers/wifi_devices_provider.dart';
import '../../../intake/presentation/providers/guided_assessment_provider.dart';
import '../../../session/domain/session_model.dart' as session_model;
import '../../../session/domain/active_session_model.dart' as active_session;
import '../../../session/presentation/providers/active_sessions_provider.dart';
import '../../../session/presentation/providers/live_sessions_provider.dart';
import '../../../session/services/background_session_runtime.dart';
import '../../../session/services/wifi_remote_control.dart';

/// Session-screen device layout preference: `true` = vertical (all device cards
/// in one scroll), `false` = horizontal pager (swipe + dot indicator). Persisted
/// so the user's choice sticks across launches.
final sessionDevicesVerticalProvider =
    StateNotifierProvider<SessionDeviceLayoutController, bool>((ref) {
  return SessionDeviceLayoutController(ref.read(preferencesProvider));
});

class SessionDeviceLayoutController extends StateNotifier<bool> {
  SessionDeviceLayoutController(this._prefs)
      : super(_prefs.sessionDevicesVertical);

  final PreferencesService _prefs;

  Future<void> toggle() async {
    state = !state;
    await _prefs.setSessionDevicesVertical(state);
  }
}

class SessionScreen extends ConsumerStatefulWidget {
  final String? sessionId;
  final String protocolId;
  final Protocol? protocol;
  final List<String> deviceIds;
  final Map<String, String> protocolByDeviceId;
  final bool skipEngineBootstrap;

  /// 'ble' or 'wifi'
  final String transport;

  /// Epoch ms when WiFi MQTT config last succeeded Ã¢â‚¬â€ aligns app timer with device.
  final int? sessionClockAnchorMs;

  final AdvancedSettings advancedSettings;
  final Map<String, AdvancedSettings> advancedSettingsByDevice;
  final String? delayedDeviceId;
  final bool wifiConfigAlreadyPublished;

  /// Protocol Plus wiring (null for a normal single-protocol run).
  /// When set, this screen opens the `/sessions` socket and applies each
  /// server `START_PROTOCOL` switch to the running engine.
  final String? protocolPlusId;
  final String? protocolPlusServerSessionId;
  final String? protocolPlusMac;

  /// Per-device Protocol Plus bindings for a multi-device session. When
  /// non-empty this takes precedence over the single [protocolPlusServerSessionId]
  /// / [protocolPlusMac] fields (which remain for the single-device path).
  final List<ProtocolPlusBinding> protocolPlusBindings;

  /// True when this is a Protocol Plus run whose server registration is still
  /// in flight at navigation time (the instant-UI launch). The screen then
  /// watches [protocolPlusBindingsProvider] and wires its socket when the
  /// bindings arrive, instead of receiving them up-front in [protocolPlusBindings].
  final bool protocolPlusPending;

  /// Live REMOTE VIEW of a foreign WiFi session (started on the web or another
  /// phone). When true, no local SessionEngine is bootstrapped Ã¢â‚¬â€ timers/pads/
  /// status come from the org-wide live feed ([liveSessionsProvider]) and
  /// Pause/Resume/Stop go through [wifiRemoteControlProvider]. [backendSessionId]
  /// is the live-feed session id to display.
  final bool remoteView;
  final String? backendSessionId;

  const SessionScreen({
    super.key,
    this.sessionId,
    required this.protocolId,
    this.protocol,
    required this.deviceIds,
    this.protocolByDeviceId = const {},
    this.transport = 'ble',
    this.sessionClockAnchorMs,
    this.advancedSettings = const AdvancedSettings(),
    this.advancedSettingsByDevice = const {},
    this.delayedDeviceId,
    this.skipEngineBootstrap = false,
    this.wifiConfigAlreadyPublished = false,
    this.protocolPlusId,
    this.protocolPlusServerSessionId,
    this.protocolPlusMac,
    this.protocolPlusBindings = const [],
    this.protocolPlusPending = false,
    this.remoteView = false,
    this.backendSessionId,
  });

  @override
  ConsumerState<SessionScreen> createState() => _SessionScreenState();
}

/// Live-session chrome uses the UI handoff's palette (`RefPalette`), the same
/// tokens the Hub, More, pad map and AI report already use â€” this screen was the
/// last large surface still on `ThemeConstants`, which made it read as a
/// different product. The engine, BLE, Protocol Plus and server-sync code above
/// the widget builders is untouched; only colours changed.
///
/// One mapping worth knowing: `ThemeConstants.accent` became `copperInk` rather
/// than `copper`. `copper` (#C69E83) is the handoff's fill tone and is too light
/// for the text and icons this screen uses it for; `copperInk` (#8A5F42) stays
/// legible everywhere and still reads as copper on a stroke.
class _SessionScreenState extends ConsumerState<SessionScreen>
    with WidgetsBindingObserver {
  /// The handoff palette for the current theme. A getter rather than a local in
  /// every builder: this State has ~20 widget methods and threading a palette
  /// argument through all of them would be noise.
  RefPalette get pal => RefPalette.of(context);

  bool _bootstrapStarted = false;
  int _activeDevicePage = 0;

  /// The device pager — its position sizes the pager to the card on screen.
  final PageController _devicePager = PageController();

  /// Live view: Advanced (the full cards) or Simple (the calm full-screen
  /// lens, v6 `30-calm`). Not remembered — every visit starts Advanced.
  bool _calm = false;

  /// What each unit's card last showed, for the Simple view. Written as the
  /// cards build (no setState); the Simple view reads it every second.
  final Map<String, LiveCalmUnit> _calmFeed = {};

  /// When each [_calmFeed] entry was written: a card swiped off screen stops
  /// updating, and its time left must not be read as current.
  final Map<String, DateTime> _calmFeedAt = {};

  /// Devices with a "Restart this stage" request in flight — drives the
  /// button's own inline spinner and keeps it from being tapped twice.
  final Set<String> _restartingStageDeviceIds = {};
  ProviderSubscription<SessionEngineState>? _engineSub;

  /// Watches for an audio interruption ENDING (a call hanging up), which is
  /// when a missed Protocol Plus switch has to be reconciled.
  ProviderSubscription<SessionMusicState>? _musicInterruptSub;
  ProviderSubscription<AsyncValue<Map<String, BleConnectionStatus>>>?
      _bleConnectionSub;
  bool _startingSession = false;
  bool _terminalSessionCleanupInFlight = false;
  bool _navigatedToAfter = false;
  String? _activeSessionId;
  late final String _engineKey;

  Timer? _padPollTimer;

  /// Per-device grace timers for the "device is not in range" popup. Armed on a
  /// connectedÃ¢â€ â€™disconnected edge, cancelled if the unit comes back.
  ///
  /// These control ONLY when the popup is (re-)shown. The visible "Bluetooth
  /// lost" state is derived from the LIVE connection state instead (see
  /// [_isLinkLost]) so the banner cannot vanish while the unit is still gone.
  final Map<String, Timer> _outOfRangeTimers = {};

  /// Devices for which a manual SCAN (from the live card's pill) is in flight.
  /// Drives the `SCANNINGÃ¢â‚¬Â¦` label so a second tap can't stack reconnects.
  final Set<String> _rescanningDeviceIds = {};

  /// Remaining time frozen while a Protocol Plus device sits on a BREAK waiting
  /// for its next sub-protocol, keyed by device id. The backend countdown is
  /// pure wall-clock and keeps draining through a break the device is idle for,
  /// so without this the display reaches 00:00 while the unit still has
  /// protocols left to run. Cleared when the switch lands.
  final Map<String, Duration> _breakHeldRemainingByDevice = {};
  // Companion latch for the WHOLE-run total shown next to "elapsed" and fed
  // into the ring's arc-growth. `effectiveBreakHoldSeconds` (the break-hold
  // compensation) is added to both the backend total AND the backend
  // remaining, and keeps growing every second a Plus device sits on a break
  // disconnected â€” so without also freezing the total, `elapsed = total -
  // remaining` (and the ring's matching `elapsedSeconds`) kept climbing even
  // though the countdown itself looked frozen.
  final Map<String, Duration> _breakHeldTotalByDevice = {};

  /// Remaining time frozen at the moment a device was paused, keyed by device
  /// id. Cleared on resume/stop. See the pause branch in
  /// [_buildDeviceSessionCard].
  final Map<String, Duration> _pausedRemainingByDevice = {};

  /// Seconds left in the break a device was sitting on when it was paused, kept
  /// for the whole pause so the ring's break arc stops exactly where the pause
  /// caught it. Recorded every frame while the device is on break and running;
  /// dropped once the next protocol lands. See the pause branch in
  /// `buildDeviceCard`.
  final Map<String, int> _pausedBreakRemainingByDevice = {};

  /// The TOTAL frozen alongside [_pausedRemainingByDevice], for the same reason
  /// [_breakHeldTotalByDevice] exists: the ring's arc and the "elapsed" figure
  /// are both derived as `total - remaining`, so freezing only the remaining
  /// leaves the arc growing every second of a pause even though the digits sit
  /// still. Both have to be latched together or they drift apart.
  final Map<String, Duration> _pausedTotalByDevice = {};

  /// One out-of-range dialog at a time, and the device it is about (so it can be
  /// dismissed when that device reconnects).
  String? _outOfRangeDialogDeviceId;

  /// The out-of-range dialog route's own context, used to close it precisely.
  BuildContext? _outOfRangeDialogContext;

  /// How long a bound device must stay gone before we tell the user it's out of
  /// range. The connector auto-reconnects up to `maxReconnectAttempts` (5) with
  /// a `reconnectDelay * attempt` backoff (~9s of delay in total) and
  /// AutoConnectManager restarts a scan on the same edge, so waiting 12s means
  /// the popup only appears once that built-in recovery has genuinely failed.
  /// It also silently covers the connector's OWN disconnectÃ¢â€ â€™reconnect during
  /// write recovery (350ms + connect Ã¢â€°Â¤6s), which must never raise a popup.
  static const Duration _kOutOfRangeGrace = Duration(seconds: 12);

  /// How often the "not in range" popup comes BACK while the unit is still
  /// gone. The banner is permanent for the whole outage; this is only about
  /// re-nagging the user to walk closer after they dismissed the dialog, since
  /// the run keeps going and the device may be mid-treatment.
  static const Duration _kOutOfRangeRepeat = Duration(seconds: 60);

  /// How long the pill shows `SCANNINGÃ¢â‚¬Â¦` after a manual tap. The scan itself is
  /// owned by [AutoConnectManager]; this is just honest feedback that the tap
  /// registered, and the pill flips to `LINKED` on its own if the unit returns.
  static const Duration _kRescanFeedback = Duration(seconds: 6);

  final Map<String, String> _deviceLabelById = {};

  /// Captured in initState so it can be disposed without touching `ref` later.
  ProtocolPlusController? _protocolPlusController;

  /// Session "Atmosphere" music Ã¢â‚¬â€ captured in initState so play/pause can be
  /// driven from lifecycle/status callbacks and stopped on dispose.
  SessionMusicController? _musicController;

  /// Guards the one-time socket connect (bindings can arrive synchronously via
  /// the widget or late via [protocolPlusBindingsProvider] Ã¢â‚¬â€ connect only once).
  bool _plusSocketConnected = false;

  /// The bindings this screen actually wired its socket with. For the instant-UI
  /// launch they arrive AFTER navigation, so they're tracked here to (a) persist
  /// onto the active session and (b) gate the server pause/resume/stop sync.
  List<ProtocolPlusBinding> _resolvedPlusBindings = const [];

  /// Subscription to the late-binding delivery provider (instant-UI launch).
  ProviderSubscription<List<ProtocolPlusBinding>>? _plusBindingsSub;

  /// Backend sessionId for a NORMAL (non-Plus) run. Arrives after launch via
  /// [normalServerSessionIdProvider] (the `/sessions/start` POST is async), so
  /// it's tracked here to drive backend pause/resume/stop for parity with web.
  String? _normalBackendSessionId;

  /// Subscription to the normal-run backend sessionId delivery provider.
  ProviderSubscription<String?>? _normalServerIdSub;

  /// One-shot guard for the "backend session vanished from the feed ? stop the
  /// local engine too" reconcile. Ending the backend session itself is the
  /// ENGINE's job now ([SessionEngine._endBackendSessionOnce]), so it happens
  /// even when this screen isn't mounted.
  bool _normalServerStopped = false;

  /// One-shot guard so the session-setup reset (clears the guided-assessment
  /// area of focus so Start is disabled again) fires at most once per terminal.
  bool _setupResetAfterStop = false;

  /// One-shot guard for the pad-poll diagnostic log.
  bool _padDiagLogged = false;

  /// Whether this run's backend session has appeared in the live feed Ã¢â‚¬â€ lets us
  /// tell "not started yet" from "stopped remotely" (web/another device).
  bool _backendSessionSeen = false;

  /// Last backend status we reconciled, so remote pause/resume is applied only
  /// on an actual transition (edge-triggered) Ã¢â‚¬â€ never level-triggered off the
  /// 1s poll, which would fight a local pause during the backend round-trip.
  /// Keyed by device id: a multi-device run has one backend status PER DEVICE,
  /// and reconciling off a single value (device[0]'s) let one device's remote
  /// pause/resume drive every other device in the run.
  final Map<String, active_session.SessionStatus> _lastRemoteStatusByDevice =
      {};

  /// When the LOCAL user last drove a session pause/resume. During the backend
  /// round-trip the live feed flaps (per-device `dev.status` and session-level
  /// status disagree, and the device can briefly drop from a frame), so the
  /// reconciled `remote` oscillates between the old and new value. Without this
  /// guard each flap is treated as a fresh remote command and reverses the
  /// user's own button Ã¢â‚¬â€ pause, resume, pauseÃ¢â‚¬Â¦ for a few seconds until the
  /// backend settles. While this window is open we ignore any backend status
  /// that contradicts the local engine; genuine remote actions still apply once
  /// the backend agrees with us or the window elapses.
  DateTime? _localLifecycleActionAt;

  /// How long a local pause/resume "wins" over a contradicting backend echo.
  static const Duration _localLifecycleSettleWindow = Duration(seconds: 6);

  /// Last reconcile log signature, to log transitions without per-second spam.
  String? _lastReconcileSig;

  /// Devices we have already re-posted a stop for because the backend still
  /// reported them RUNNING after this phone had finished them locally. Without
  /// the re-post the device stays locked ("Running Ã¢â‚¬â€ controlled elsewhere") and
  /// keeps consuming a slot against the plan's concurrent-device limit; without
  /// this set the 1s poll would re-post it every second until the feed caught up.
  final Set<String> _reReleasedDevices = {};

  /// Listener that reconciles the local engine with remote stop/pause/resume
  /// for a normal run (Protocol Plus runs are reconciled by their controller).
  ProviderSubscription<List<active_session.ActiveSession>>? _liveSessionsSub;

  /// Human-readable label for a device. Prefers a LOCALLY-known name (paired
  /// BLE / org WiFi), then the backend live-feed's registered [fallbackName]
  /// (the only source for a FOREIGN BLE session Ã¢â‚¬â€ we aren't bonded to its
  /// devices, so they're not in the local paired map), and only shows the raw
  /// id as a last resort.
  String _deviceLabel(String id, {String? fallbackName}) {
    final key = _normalizeMac(id);
    final local = _deviceLabelById[key];
    if (local != null && local.isNotEmpty) return local;
    if (fallbackName != null && fallbackName.isNotEmpty) return fallbackName;
    return id;
  }

  @override
  void initState() {
    super.initState();
    // Observe app lifecycle so we can reconcile the timer + restart its ticker
    // when the app returns to the foreground (screen was off / app backgrounded).
    WidgetsBinding.instance.addObserver(this);
    _musicController = ref.read(sessionMusicControllerProvider.notifier);
    // A call ending is our earliest reliable signal that iOS may have
    // suspended us — it fires even if the user never brings the app back to
    // the foreground. Any START_PROTOCOL broadcast during the call is gone
    // (the server does not replay it), so reconcile against the server.
    _musicInterruptSub = ref.listenManual<SessionMusicState>(
      sessionMusicControllerProvider,
      (previous, next) {
        if (previous?.isInterrupted == true && !next.isInterrupted) {
          final engine =
              ref.read(sessionEngineFamilyProvider(_engineKey).notifier);
          engine.onAppResumed();
          unawaited(
            ref
                .read(protocolPlusControllerProvider)
                .resyncMissedSwitches(reason: 'interruption-ended'),
          );
        }
      },
    );
    _activeSessionId = _findMatchingActiveSessionId();
    _engineKey = _activeSessionId ?? _buildFallbackEngineKey();
    appLogger.i(
      '🩺 OUTCOME-DEBUG: SessionScreen.initState — _engineKey=$_engineKey '
      '(_activeSessionId=$_activeSessionId, widget.sessionId=${widget.sessionId}, '
      'protocolId=${widget.protocolId}, deviceIds=${widget.deviceIds}, '
      'remoteView=${widget.remoteView})',
    );

    // REMOTE VIEW: this screen mirrors a foreign WiFi session from the org-wide
    // live feed Ã¢â‚¬â€ there is no local engine to bootstrap, listen to, or sync.
    // Just make sure the feed is running and load device labels; build() reads
    // everything from [liveSessionsProvider] and routes controls to the remote
    // control service. Keep the screen awake while viewing a live run.
    if (widget.remoteView) {
      unawaited(WakelockPlus.enable());
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final orgId = ref.read(authStateProvider).selectedOrgId ??
            ref.read(authStateProvider).user?.organizationId;
        if (orgId != null && orgId.isNotEmpty) {
          ref.read(liveSessionsProvider.notifier).start(orgId);
        }
      });
      unawaited(_loadDeviceNames());
      return;
    }

    _engineSub = ref.listenManual<SessionEngineState>(
      sessionEngineFamilyProvider(_engineKey),
      (prev, next) {
        if (!mounted) return;
        final prevS = prev?.status;
        final nextS = next.status;
        _maybeSyncProtocolPlusServer(prevS, nextS);
        _maybeSyncNormalServer(prevS, nextS);
        final deviceStatusesChanged = prev == null
            ? next.deviceStatuses.isNotEmpty
            : !mapEquals(prev.deviceStatuses, next.deviceStatuses);
        final statusChanged = prevS != nextS;
        final nowActive =
            nextS == SessionStatus.running || nextS == SessionStatus.paused;
        final wasActive =
            prevS == SessionStatus.running || prevS == SessionStatus.paused;
        if (statusChanged) {
          _applyWakelockForStatus(nextS);
          // Music plays only while the session is actively running.
          _syncMusicToSession(nextS);
        }
        if (nowActive && !wasActive) {
          _startBackendPadPolling();
          unawaited(_ensureAndSyncFromEngineState(next));
        } else if (nowActive && (statusChanged || deviceStatusesChanged)) {
          unawaited(_ensureAndSyncFromEngineState(next));
        } else if (!nowActive && wasActive) {
          // Avoid setState while route is being popped/unmounted.
          _stopBackendPadPolling(fromDispose: true);
          unawaited(_handleTerminalSessionState(next));
        } else if (!nowActive &&
            (nextS == SessionStatus.stopped ||
                nextS == SessionStatus.completed)) {
          unawaited(_handleTerminalSessionState(next));
        }
      },
    );

    _bleConnectionSub =
        ref.listenManual<AsyncValue<Map<String, BleConnectionStatus>>>(
      bleConnectionStatesProvider,
      (prev, next) {
        if (!mounted || widget.transport != 'ble') return;
        final previousStates = prev?.valueOrNull;
        final nextStates = next.valueOrNull;
        if (previousStates == null || nextStates == null) return;

        for (final deviceId in widget.deviceIds) {
          final previousStatus = previousStates[deviceId];
          final currentStatus = nextStates[deviceId];

          // Back in range Ã¢â€ â€™ resume a frozen Plus device and drop the pending
          // warning / close one already up.
          if (currentStatus == BleConnectionStatus.connected &&
              previousStatus != BleConnectionStatus.connected) {
            ref
                .read(sessionEngineFamilyProvider(_engineKey).notifier)
                .handleBleReconnect(deviceId);
            _cancelOutOfRangeWarning(deviceId);
            continue;
          }

          if (!_isDisconnectTransition(previousStatus, currentStatus)) {
            continue;
          }
          unawaited(_handleBleDisconnect(deviceId));
          _notifyBriefDisconnect(deviceId);
          _armOutOfRangeWarning(deviceId);
        }
      },
    );

    // If the engine is already active before this screen finishes wiring up
    // listeners (common when coming from setup with skipEngineBootstrap=true),
    // ensure we still create + sync the active session so History can show it.
    unawaited(_ensureAndSyncFromEngineState(
      ref.read(sessionEngineFamilyProvider(_engineKey)),
    ));

    // Keep the screen awake if this screen opens onto an already-live session
    // (e.g. re-entering from setup with skipEngineBootstrap=true).
    _applyWakelockForStatus(
      ref.read(sessionEngineFamilyProvider(_engineKey)).status,
    );

    // Seed the music gate with the current session state (a track may already
    // be selected from a prior screen visit, and the session may be running).
    _syncMusicToSession(
      ref.read(sessionEngineFamilyProvider(_engineKey)).status,
    );

    Future<void> bootstrap() async {
      if (!mounted) return;
      if (_bootstrapStarted) return;
      _bootstrapStarted = true;
      if (widget.skipEngineBootstrap) return;

      final ctrl = ref.read(sessionEngineFamilyProvider(_engineKey).notifier);
      final currentEngineState =
          ref.read(sessionEngineFamilyProvider(_engineKey));

      try {
        if (!mounted) return;

        final allActiveSessions = ref.read(activeSessionsProvider);
        final hasConflictingSession = allActiveSessions.any(
          (session) =>
              session.id != _activeSessionId &&
              _isLiveSession(session.status) &&
              session.deviceIds.any(widget.deviceIds.contains),
        );
        final targetProtocolId = widget.protocol?.id ?? widget.protocolId;
        final engineMatchesTarget = _areDeviceListsEqual(
                currentEngineState.deviceIds, widget.deviceIds) &&
            currentEngineState.protocol?.id == targetProtocolId;

        // If the engine for this session is already live (e.g. re-opening a
        // running WiFi / Protocol-Plus session from the active-sessions card),
        // never try to reload it Ã¢â‚¬â€ for a Plus run the loaded sub-protocol id
        // never equals the stack protocolId, so engineMatchesTarget is always
        // false and the reload path below would otherwise tear down the live
        // controls. Fall through to the re-sync so the controls re-attach.
        final engineAlreadyLive =
            currentEngineState.status == SessionStatus.running ||
                currentEngineState.status == SessionStatus.paused;

        if (hasConflictingSession) {
          appLogger.w(
            'Skipping engine bootstrap for session=$_engineKey due to device overlap',
          );
          return;
        }

        if (!engineAlreadyLive &&
            (!engineMatchesTarget ||
                currentEngineState.status == SessionStatus.idle)) {
          appLogger.i(
              'Loading new session into engine - devices: ${widget.deviceIds}');
          ctrl.prepareSession(
            deviceIds: widget.deviceIds,
            transport: widget.transport == 'wifi'
                ? session_model.SessionTransport.wifi
                : session_model.SessionTransport.ble,
          );

          if (!mounted) return;

          // Resolve the selected protocol per device (no fallback: every device must have one).
          if (widget.protocolByDeviceId.isEmpty) {
            // Re-attach path (e.g. re-opening from the active-sessions card)
            // carries no per-device protocol map. Don't crash the setup Ã¢â‚¬â€ abort
            // the reload and leave the existing engine/session running.
            appLogger
                .w('Skipping engine reload no protocolByDeviceId (re-attach).');
            return;
          }

          final Protocol commonProtocol = widget.protocol ??
              await ref.read(
                protocolDetailProvider(widget.protocolId).future,
              );

          final Map<String, Protocol> protocolByDevice = {};
          await Future.wait(widget.deviceIds.map((id) async {
            final pid = widget.protocolByDeviceId[id];
            if (pid == null) {
              throw StateError('No protocol selected for device: $id');
            }
            final proto = pid == commonProtocol.id
                ? commonProtocol
                : await ref.read(protocolDetailProvider(pid).future);
            protocolByDevice[id] = proto;
          }));

          if (protocolByDevice.length != widget.deviceIds.length) {
            throw StateError('protocolByDevice resolution incomplete.');
          }

          ctrl.loadSession(
            commonProtocol,
            widget.deviceIds,
            transport: widget.transport == 'wifi'
                ? session_model.SessionTransport.wifi
                : session_model.SessionTransport.ble,
            advancedSettings: widget.advancedSettings,
            advancedSettingsByDevice: widget.advancedSettingsByDevice,
            delayedDeviceId: widget.delayedDeviceId,
            protocolByDevice: protocolByDevice,
            wifiConfigAlreadyPublished: widget.wifiConfigAlreadyPublished,
          );

          if (!mounted) return;
          if (widget.transport == 'wifi') {
            final ms = widget.sessionClockAnchorMs;
            if (widget.wifiConfigAlreadyPublished && ms != null) {
              ctrl.applySessionClockOffsetFromWallAnchor(
                DateTime.fromMillisecondsSinceEpoch(ms),
              );
            }
            await ctrl.start();
          }
        }

        // Always ensure active session is created and synced for this screen
        final updatedEngineState =
            ref.read(sessionEngineFamilyProvider(_engineKey));
        if (_areDeviceListsEqual(
            widget.deviceIds, updatedEngineState.deviceIds)) {
          final protocolName = updatedEngineState.protocol?.templateName ??
              widget.protocol?.templateName ??
              'Unknown Protocol';
          await _ensureActiveSessionCreated(
            protocolName: protocolName,
            totalDurationSeconds:
                updatedEngineState.timer.totalDuration.inSeconds,
          );
          await _syncCurrentSessionToActiveSessions();
        } else {
          appLogger
              .w('Skipping session sync - engine managing different devices');
        }
      } catch (e) {
        appLogger.e('SessionScreen error: $e');
      }
    }

    // Must run after the first frame: Riverpod [ref] and [mounted] are not safe
    // from a microtask scheduled at initState time; WiFi start() was never
    // reached, so the session stayed idle (no timer / no pause controls).
    WidgetsBinding.instance.addPostFrameCallback((_) => bootstrap());

    // Protocol Plus: open the socket and apply server-driven protocol switches.
    WidgetsBinding.instance.addPostFrameCallback((_) => _initProtocolPlus());

    // Normal runs: track the backend sessionId (published after the async
    // `/sessions/start` POST) so we can drive backend pause/resume/stop.
    _initNormalServerSync();

    // Reconcile the local engine with remote stop/pause/resume: when this run's
    // backend session is paused/resumed/stopped from the web or another device,
    // the org-wide feed reflects it (via the /sessions socket) Ã¢â‚¬â€ apply it here
    // so the timer screen mirrors everywhere (web parity).
    _liveSessionsSub = ref.listenManual<List<active_session.ActiveSession>>(
      liveSessionsProvider,
      (prev, next) => _reconcileNormalRunFromBackend(next),
    );

    // Ensure the org-wide live feed (source of backend sun/moon + timing) is
    // running, in case the app bootstrap hasn't started it yet.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final orgId = ref.read(authStateProvider).selectedOrgId ??
          ref.read(authStateProvider).user?.organizationId;
      if (orgId != null && orgId.isNotEmpty) {
        ref.read(liveSessionsProvider.notifier).start(orgId);
      }
    });

    // Load device names once so the session UI can show user-friendly labels.
    unawaited(_loadDeviceNames());
  }

  /// When this is a Protocol Plus run, connect the `/sessions` socket so each
  /// server `START_PROTOCOL` event switches the running engine to the next
  /// protocol. Protocol[0] was already started by the launching screen.
  void _initProtocolPlus() {
    if (!mounted) return;

    // Case 1: bindings already known Ã¢â‚¬â€ synchronous launch / history re-open /
    // the single-device legacy fields. Connect straight away.
    final immediate = _resolveImmediateBindings();
    if (immediate.isNotEmpty) {
      _connectProtocolPlus(immediate);
      return;
    }

    // Case 2: instant-UI launch Ã¢â‚¬â€ registration is still in flight. Watch the
    // delivery provider and connect the moment the server bindings arrive.
    if (widget.protocolPlusPending) {
      final sessionId = widget.sessionId ?? _engineKey;
      // They may have already arrived before this post-frame callback ran.
      final current = ref.read(protocolPlusBindingsProvider(sessionId));
      if (current.isNotEmpty) {
        _connectProtocolPlus(current);
        return;
      }
      _plusBindingsSub = ref.listenManual<List<ProtocolPlusBinding>>(
        protocolPlusBindingsProvider(sessionId),
        (prev, next) {
          if (next.isNotEmpty) _connectProtocolPlus(next);
        },
      );
    }
  }

  /// Bindings available up-front (not the pending instant-UI path): the
  /// multi-device list, or the single-device legacy fields.
  List<ProtocolPlusBinding> _resolveImmediateBindings() {
    if (widget.protocolPlusBindings.isNotEmpty) {
      return widget.protocolPlusBindings;
    }
    final serverSessionId = widget.protocolPlusServerSessionId;
    if (widget.protocolPlusId == null ||
        serverSessionId == null ||
        serverSessionId.isEmpty) {
      return const [];
    }
    final mac = widget.protocolPlusMac ??
        (widget.deviceIds.isNotEmpty ? widget.deviceIds.first : '');
    return [
      ProtocolPlusBinding(
        localMac: mac,
        serverDeviceId: mac,
        serverSessionId: serverSessionId,
        plusId: widget.protocolPlusId ?? '',
      ),
    ];
  }

  /// Wire the `/sessions` socket exactly once, persist the bindings onto the
  /// active session (so history re-open can re-attach / stop the schedule), and
  /// cover the rare case where the run already ended before registration
  /// completed (stop the server schedule immediately).
  void _connectProtocolPlus(List<ProtocolPlusBinding> bindings) {
    if (!mounted || _plusSocketConnected || bindings.isEmpty) return;
    _plusSocketConnected = true;
    _resolvedPlusBindings = bindings;

    final engineKey = widget.sessionId ?? _engineKey;
    final engine = ref.read(sessionEngineFamilyProvider(engineKey).notifier);

    _protocolPlusController = ref.read(protocolPlusControllerProvider);
    unawaited(
      _protocolPlusController!.connectAll(
        bindings: bindings,
        engine: engine,
        localSessionId: engineKey,
      ),
    );
    appLogger.i(
      'ProtocolPlus: SessionScreen connected socket '
      '(${bindings.length} device binding(s))',
    );

    unawaited(_persistPlusBindings(bindings));

    // The "run already ended before bindings arrived" race is handled inside
    // connectAll: its engine listener fires immediately and, if the engine is
    // already terminal, ends the run (stop server + free device + dispose).
  }

  /// Write the (possibly late-arriving) Plus bindings onto the tracked active
  /// session so re-opening from history can re-attach the socket / stop the
  /// server schedule. No-op until the active session exists.
  Future<void> _persistPlusBindings(List<ProtocolPlusBinding> bindings) async {
    final sessionId = _activeSessionId;
    if (sessionId == null || bindings.isEmpty) return;
    await ref.read(activeSessionsProvider.notifier).updateProtocolPlusBindings(
          sessionId,
          bindings.map((b) => b.toMap()).toList(),
        );
  }

  /// Keep the server-side Protocol Plus session in sync with the local engine
  /// on pause/resume/stop. No-op for normal (non Protocol Plus) sessions.
  void _maybeSyncProtocolPlusServer(
    SessionStatus? prevS,
    SessionStatus nextS,
  ) {
    final controller = _protocolPlusController;
    final hasPlus = widget.protocolPlusBindings.isNotEmpty ||
        (widget.protocolPlusServerSessionId?.isNotEmpty ?? false) ||
        widget.protocolPlusPending ||
        _resolvedPlusBindings.isNotEmpty;
    // `controller` is only set once the socket is wired (bindings in hand), so
    // before that there is nothing on the server to pause/resume/stop yet Ã¢â‚¬â€ the
    // terminal-before-connect case is handled in [_connectProtocolPlus].
    if (controller == null || !hasPlus || prevS == nextS) {
      return;
    }

    // If this transition was applied by a remote SESSION_PAUSED/SESSION_RESUMED
    // socket event (via engine.applyRemoteDeviceLifecycle), do NOT POST it back
    // to the server it just came from: the server would re-broadcast, this
    // listener would fire again, and pause/resume would flicker in an infinite
    // loop. Only locally-initiated pause/resume should sync to the server.
    final engine = ref.read(sessionEngineFamilyProvider(_engineKey).notifier);
    final remoteAt = engine.lastRemoteLifecycleAt;
    final fromRemote = remoteAt != null &&
        DateTime.now().difference(remoteAt) < const Duration(seconds: 2);
    if (fromRemote) return;

    if (prevS == SessionStatus.running && nextS == SessionStatus.paused) {
      // Open the settle window (same as _maybeSyncNormalServer): the backend
      // pause is a round-trip and its own SESSION_PAUSED echo + the 1s live
      // feed lag briefly report the device as still RUNNING. Without this
      // stamp the reconcilers apply that stale value back onto the engine,
      // which re-fires this sync as paused->running, and the state flickers.
      _localLifecycleActionAt = DateTime.now();
      unawaited(controller.pauseServerSession());
    } else if (prevS == SessionStatus.paused &&
        nextS == SessionStatus.running) {
      _localLifecycleActionAt = DateTime.now();
      unawaited(controller.resumeServerSession());
    }
    // Terminal (stopped/completed) is intentionally NOT handled here. The
    // app-scoped controller owns end-of-run via its own engine listener, so the
    // server stop + active-session removal + socket teardown happen even when
    // this screen is not mounted (e.g. a Plus run that finishes off-screen).
  }

  /// Track the backend sessionId for a normal (non-Plus) run. It's published to
  /// [normalServerSessionIdProvider] after the async `/sessions/start` POST, so
  /// it may already be present or arrive slightly later Ã¢â‚¬â€ handle both.
  void _initNormalServerSync() {
    final key = widget.sessionId ?? _engineKey;
    final current = ref.read(normalServerSessionIdProvider(key));
    if (current != null && current.isNotEmpty) {
      _normalBackendSessionId = current;
    }
    _normalServerIdSub = ref.listenManual<String?>(
      normalServerSessionIdProvider(key),
      (prev, next) {
        if (next != null && next.isNotEmpty) _normalBackendSessionId = next;
      },
    );
  }

  /// Keep the backend session for a NORMAL run in sync with the local engine on
  /// pause/resume (parity with web). Terminal stop is handled in
  /// [_handleTerminalSessionState]. No-op until the backend sessionId is known.
  void _maybeSyncNormalServer(SessionStatus? prevS, SessionStatus nextS) {
    final backendId = _normalBackendSessionId;
    if (backendId == null || backendId.isEmpty || prevS == nextS) return;
    final sync = ref.read(sessionSyncServiceProvider);
    if (prevS == SessionStatus.running && nextS == SessionStatus.paused) {
      // Local pause/resume wins over its own in-flight backend echo (see
      // [_localLifecycleActionAt]); stamp it so the reconciler doesn't flap.
      _localLifecycleActionAt = DateTime.now();
      unawaited(sync.pauseServerSession(backendId));
    } else if (prevS == SessionStatus.paused &&
        nextS == SessionStatus.running) {
      _localLifecycleActionAt = DateTime.now();
      unawaited(sync.resumeServerSession(backendId));
    }
  }

  /// Mirror a remote stop/pause/resume onto the local engine for a NORMAL run.
  /// Pause/resume reconcile the UI only (the remote client already commanded the
  /// device Ã¢â‚¬â€ Wi-Fi via MQTT); a remote stop ends the run locally too.
  void _reconcileNormalRunFromBackend(
    List<active_session.ActiveSession> sessions,
  ) {
    if (!mounted) return;
    final backendId = _normalBackendSessionId;
    if (backendId == null || backendId.isEmpty) return;

    active_session.ActiveSession? backendSession;
    for (final s in sessions) {
      if (s.id == backendId) {
        backendSession = s;
        break;
      }
    }

    final engineCtrl =
        ref.read(sessionEngineFamilyProvider(_engineKey).notifier);
    final engineState = ref.read(sessionEngineFamilyProvider(_engineKey));
    final localStatus = engineState.status;
    final localLive = localStatus == SessionStatus.running ||
        localStatus == SessionStatus.paused;

    if (backendSession == null) {
      // Backend session is gone Ã¢â‚¬â€ stopped/finished elsewhere. End locally too,
      // but only if we'd actually seen it (so we don't stop a run whose backend
      // session simply hasn't appeared in the feed yet).
      if (_backendSessionSeen && !_normalServerStopped && localLive) {
        final plusLocalIds = <String>{
          for (final binding in _resolvedPlusBindings.isNotEmpty
              ? _resolvedPlusBindings
              : widget.protocolPlusBindings)
            binding.localMac,
        };
        final hasMixedRun = plusLocalIds.isNotEmpty &&
            widget.deviceIds.any((id) => !plusLocalIds.contains(id));

        _normalServerStopped = true;
        if (hasMixedRun) {
          engineCtrl.markBackendSessionEnded();
          appLogger.i(
            'Session: backend $backendId removed ” stopping only normal '
            'devices, keeping Protocol Plus devices alive',
          );
          for (final deviceId in widget.deviceIds) {
            if (plusLocalIds.contains(deviceId)) continue;
            final deviceLocal = engineState.deviceStatuses[deviceId];
            if (deviceLocal == SessionStatus.running ||
                deviceLocal == SessionStatus.paused) {
              unawaited(engineCtrl.stopDevice(deviceId));
            }
          }
        } else {
          // The server side is already stopped, so the engine must not POST a
          // stop of its own when this local stop takes it terminal.
          engineCtrl.markBackendSessionEnded();
          appLogger
              .i('Session: backend $backendId removed ” applying remote stop');
          unawaited(engineCtrl.stop());
        }
      }
      return;
    }

    _backendSessionSeen = true;

    // Reconcile EVERY device, each against its own backend status.
    //
    // This used to read `widget.deviceIds.first` and then drive the SESSION-wide
    // pause()/resume(). In a multi-device run that is wrong twice over: device[0]'s
    // remote state moved every other device with it, and no other device's remote
    // state was ever reconciled at all.
    final localAction = _localLifecycleActionAt;
    final settling = localAction != null &&
        DateTime.now().difference(localAction) < _localLifecycleSettleWindow;
    var anySettleBlocked = false;

    for (final deviceId in widget.deviceIds) {
      final dev = _findBackendLiveDevice(sessions, deviceId);
      // Per-device status where the feed gives one; the session-level status is
      // only a fallback for a frame that carried no per-device breakdown.
      final remote = dev?.status ?? backendSession.status;
      final deviceLocal = engineState.deviceStatuses[deviceId];
      if (deviceLocal == null) continue;

      // We finished this device but the backend still has it RUNNING Ã¢â‚¬â€ its stop
      // never landed (offline, a failed POST, or a teardown that skipped it).
      // Re-post it once, or the device stays locked as "Running Ã¢â‚¬â€ controlled
      // elsewhere" and can't be used for the next session.
      final localTerminal = deviceLocal == SessionStatus.stopped ||
          deviceLocal == SessionStatus.completed;
      final remoteLive = remote == active_session.SessionStatus.running ||
          remote == active_session.SessionStatus.paused;
      if (localTerminal && remoteLive && dev != null) {
        if (_reReleasedDevices.add(deviceId)) {
          appLogger.w(
            'Reconcile[$backendId]: $deviceId is stopped locally but the '
            'backend still reports $remote re-posting the stop to release it',
          );
          unawaited(ref
              .read(sessionSyncServiceProvider)
              .stopServerSessionDeviceByIdentity(
                backendId,
                deviceId,
                deviceName: dev.deviceName,
                slotId: dev.slotId,
              ));
        }
        continue;
      }

      // Log transitions only, so this doesn't spam once a second.
      final sig = '$deviceId dev=${dev?.status} sess=${backendSession.status} '
          'local=$deviceLocal last=${_lastRemoteStatusByDevice[deviceId]}';
      if (sig != _lastReconcileSig) {
        _lastReconcileSig = sig;
        appLogger.i('Reconcile[$backendId]: $sig');
      }

      // Edge-triggered: act only when this device's backend status actually
      // changes, so a local pause isn't undone by the poll still reporting the
      // old status during the backend round-trip.
      if (_lastRemoteStatusByDevice[deviceId] == remote) continue;

      // Local action wins during its settle window: while a just-issued local
      // pause/resume propagates, the feed flaps between the old and new status
      // (per-device vs session-level disagree). Ignore a backend value that
      // contradicts the local engine Ã¢â‚¬â€ and crucially do NOT record it, so the
      // matching value keeps short-circuiting above and the contradicting one
      // never edge-triggers an engine action.
      final deviceLive = deviceLocal == SessionStatus.running ||
          deviceLocal == SessionStatus.paused;
      if (settling && deviceLive && remote != _toActiveStatus(deviceLocal)) {
        appLogger.i('Reconcile[$backendId]: ignoring backend echo $remote for '
            '$deviceId while local=$deviceLocal settles');
        anySettleBlocked = true;
        continue;
      }

      _lastRemoteStatusByDevice[deviceId] = remote;
      if (remote == active_session.SessionStatus.paused &&
          deviceLocal == SessionStatus.running) {
        appLogger.i('Reconcile[$backendId]: APPLY remote PAUSE to $deviceId');
        unawaited(engineCtrl.pauseDevice(deviceId));
      } else if (remote == active_session.SessionStatus.running &&
          deviceLocal == SessionStatus.paused) {
        appLogger.i('Reconcile[$backendId]: APPLY remote RESUME to $deviceId');
        unawaited(engineCtrl.resumeDevice(deviceId));
      } else if (remote == active_session.SessionStatus.stopped ||
          remote == active_session.SessionStatus.completed) {
        if (deviceLive) {
          appLogger.i('Reconcile[$backendId]: APPLY remote STOP to $deviceId');
          unawaited(engineCtrl.stopDevice(deviceId));
        }
      }
    }

    // Drop the guard once nothing is still being held back by it, so later
    // remote changes are honoured.
    if (localAction != null && !settling && !anySettleBlocked) {
      _localLifecycleActionAt = null;
    }
  }

  Future<void> _loadDeviceNames() async {
    try {
      final transport = widget.transport;
      final map = <String, String>{};

      if (transport == 'ble') {
        final paired = await ref.read(bleRepositoryProvider).getPairedDevices();
        for (final p in paired) {
          map[_normalizeMac(p.macAddress)] = p.name;
        }
      } else if (transport == 'wifi') {
        final wifiDevices = await ref.read(wifiDevicesByOrgProvider.future);
        for (final d in wifiDevices) {
          map[_normalizeMac(d.macAddress)] = d.name;
        }
      }

      if (!mounted) return;
      setState(() {
        _deviceLabelById
          ..clear()
          ..addAll(map);
      });
    } catch (_) {
      // If loading fails, we keep showing ids (fallback).
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState appState) {
    super.didChangeAppLifecycleState(appState);

    // The periodic UI ticker is frozen while the app is backgrounded / the
    // screen is off, and the monotonic clock skips deep-sleep time â€” so the
    // displayed timer can be stale or behind the device. Ask the engine to
    // reconcile from the wall clock and restart its ticker, then re-assert the
    // keep-screen-on flag (some OEMs drop it across a background transition).
    final engine = ref.read(sessionEngineFamilyProvider(_engineKey).notifier);
    engine.onAppResumed();
    _applyWakelockForStatus(
      ref.read(sessionEngineFamilyProvider(_engineKey)).status,
    );
    // While we were away iOS may have suspended us, and START_PROTOCOL is a
    // live broadcast the server never replays — so a switch can have come and
    // gone with nobody listening. Ask the server where we should be.
    unawaited(
      ref
          .read(protocolPlusControllerProvider)
          .resyncMissedSwitches(reason: 'app-resumed'),
    );
  }

  /// Drive the session music gate from the current session status.
  /// Best-effort â€” the controller swallows any audio error.
  void _syncMusicToSession(SessionStatus status) {
    final controller = _musicController;
    if (controller == null) return;
    if (status == SessionStatus.stopped || status == SessionStatus.completed) {
      unawaited(controller.stopAndReset());
      return;
    }
    unawaited(
      controller.applyConditions(
        sessionRunning: status == SessionStatus.running,
      ),
    );
  }

  /// Bottom sheet to pick the session "Atmosphere" track + mute, mirroring the
  /// web app. Music plays only while the session is running.
  void _showAtmosphereSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: pal.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetCtx) {
        return Consumer(
          builder: (ctx, sheetRef, _) {
            final music = sheetRef.watch(sessionMusicControllerProvider);
            final controller =
                sheetRef.read(sessionMusicControllerProvider.notifier);
            final tracksAsync = sheetRef.watch(musicListProvider);
            final maxHeight = MediaQuery.of(ctx).size.height * 0.6;

            return SafeArea(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: maxHeight),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 14, 20, 18),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.graphic_eq_rounded,
                              size: 20, color: pal.copperInk),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Session Atmosphere',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w800,
                                color: pal.ink,
                              ),
                            ),
                          ),
                          // Mute toggle (keeps the track running, silent).
                          IconButton(
                            tooltip: music.isMuted ? 'Unmute' : 'Mute',
                            onPressed: music.hasTrack
                                ? () => controller.toggleMute()
                                : null,
                            icon: Icon(
                              music.isMuted
                                  ? Icons.volume_off_rounded
                                  : Icons.volume_up_rounded,
                              color: music.hasTrack ? pal.ink2 : pal.ink3,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Looping music plays while the session is running.',
                        style: TextStyle(
                          fontSize: 12,
                          color: pal.ink2,
                        ),
                      ),
                      const SizedBox(height: 14),
                      // "None" Ã¢â‚¬â€ clear the current selection.
                      _atmosphereTile(
                        icon: Icons.not_interested_rounded,
                        name: 'None',
                        selected: !music.hasTrack,
                        onTap: () => controller.clear(),
                      ),
                      const SizedBox(height: 8),
                      Flexible(
                        child: tracksAsync.when(
                          loading: () => const Padding(
                            padding: EdgeInsets.symmetric(vertical: 28),
                            child: Center(
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          ),
                          error: (e, _) => Padding(
                            padding: const EdgeInsets.symmetric(vertical: 24),
                            child: Text(
                              'Couldn\'t load music.',
                              style: TextStyle(color: pal.ink2),
                            ),
                          ),
                          data: (tracks) {
                            if (tracks.isEmpty) {
                              return Padding(
                                padding:
                                    const EdgeInsets.symmetric(vertical: 24),
                                child: Text(
                                  'No music tracks available.',
                                  style: TextStyle(
                                    color: pal.ink2,
                                  ),
                                ),
                              );
                            }
                            return ListView.separated(
                              shrinkWrap: true,
                              physics: const ClampingScrollPhysics(),
                              itemCount: tracks.length,
                              separatorBuilder: (_, __) =>
                                  const SizedBox(height: 8),
                              itemBuilder: (_, i) {
                                final track = tracks[i];
                                final isActive =
                                    music.activeTrackId == track.id;
                                final isAudible = isActive &&
                                    music.isPlaying &&
                                    !music.isMuted;
                                return _atmosphereTile(
                                  icon: isActive
                                      ? Icons.graphic_eq_rounded
                                      : Icons.music_note_outlined,
                                  name: track.name,
                                  selected: isActive,
                                  trailing: isAudible
                                      ? Icon(Icons.equalizer_rounded,
                                          size: 18, color: pal.copperInk)
                                      : null,
                                  onTap: () => controller.selectTrack(track),
                                );
                              },
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  /// A selectable row in the Atmosphere sheet (track or the "None" option).
  Widget _atmosphereTile({
    required IconData icon,
    required String name,
    required bool selected,
    Widget? trailing,
    required VoidCallback onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: selected ? pal.copperInk.withValues(alpha: 0.12) : pal.card,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: selected ? pal.copperInk : pal.line,
          ),
        ),
        child: Row(
          children: [
            Icon(icon, size: 18, color: selected ? pal.copperInk : pal.ink3),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: pal.ink,
                ),
              ),
            ),
            if (trailing != null) ...[const SizedBox(width: 8), trailing],
          ],
        ),
      ),
    );
  }

  /// Keep the screen awake while a session is live so the device-synced timer
  /// stays visible and ticking; release it once nothing is live anymore.
  void _applyWakelockForStatus(SessionStatus status) {
    final live =
        status == SessionStatus.running || status == SessionStatus.paused;
    unawaited(_setWakelock(live));
  }

  Future<void> _setWakelock(bool enable, {bool fromDispose = false}) async {
    try {
      if (enable) {
        await WakelockPlus.enable();
      } else if (fromDispose) {
        // dispose() runs after the widget is unmounted, so `ref` is no longer
        // usable Ã¢â‚¬â€ disable unconditionally (best-effort) to avoid leaking the
        // wakelock. A still-live session's screen re-enables it on its own.
        await WakelockPlus.disable();
      } else {
        // Don't drop the wakelock if another tracked session is still live
        // (concurrent sessions share the single app-wide screen-on flag).
        final anyLive = ref
            .read(activeSessionsProvider)
            .any((s) => _isLiveSession(s.status));
        if (!anyLive) await WakelockPlus.disable();
      }
    } catch (e) {
      appLogger.w('Session: wakelock toggle failed (enable=$enable): $e');
    }
  }

  @override
  void dispose() {
    _devicePager.dispose();
    WidgetsBinding.instance.removeObserver(this);
    // Music is a session-screen feature Ã¢â‚¬â€ never let it outlive the screen.
    unawaited(_setWakelock(false, fromDispose: true));
    _stopBackendPadPolling(fromDispose: true);
    _engineSub?.close();
    _musicInterruptSub?.close();
    _bleConnectionSub?.close();
    for (final t in _outOfRangeTimers.values) {
      t.cancel();
    }
    _outOfRangeTimers.clear();
    _plusBindingsSub?.close();
    _normalServerIdSub?.close();
    _liveSessionsSub?.close();
    // NOTE: We intentionally do NOT dispose the Protocol Plus socket here.
    // The socket must outlive this screen: a Protocol Plus run keeps receiving
    // the server's START_PROTOCOL switches and applying them via the
    // app-scoped SessionEngine even after the user navigates away from the
    // session screen. The socket is instead torn down when the run actually
    // ends (stop/complete Ã¢â‚¬â€ see _maybeSyncProtocolPlusServer) or when the next
    // session's connectAll() replaces it. The controller is an app-scoped
    // provider, so it (and its socket) survive this widget being unmounted.
    // Session engine cleanup happens automatically
    super.dispose();
  }

  /// The Simple view's top line: "Guest", or the person's name. Null when
  /// this phone doesn't know who the run is for.
  String? _calmWho(SessionEngine engine) {
    if (!engine.clientContextKnown) return null;
    final id = engine.clientId;
    if (id == null || id.isEmpty) return 'Guest';
    final clients = ref.watch(clientListProvider).valueOrNull ?? const [];
    final c = clients.where((c) => c.id == id).firstOrNull;
    return c?.displayName;
  }

  /// Units of this phone's OTHER running sessions, for the Simple view: v7
  /// gives every client being treated a page, whichever card was opened.
  List<LiveCalmUnit> _otherCalmUnits() {
    if (!mounted || widget.remoteView) return const [];
    final clients = ref.read(clientListProvider).valueOrNull ?? const [];
    final out = <LiveCalmUnit>[];
    for (final s in ref.read(activeSessionsProvider)) {
      if (!s.isOwn || s.id == _engineKey || s.id == _activeSessionId) continue;
      final provider = sessionEngineFamilyProvider(s.id);
      final e = ref.read(provider);
      final ctrl = ref.read(provider.notifier);
      final clientId = ctrl.clientId;
      final String? who;
      if (!ctrl.clientContextKnown) {
        who = null;
      } else if (clientId == null || clientId.isEmpty) {
        who = 'Guest';
      } else {
        who = clients.where((c) => c.id == clientId).firstOrNull?.displayName;
      }
      for (final id in e.deviceStatuses.keys) {
        final st = e.deviceStatuses[id];
        if (st != SessionStatus.running && st != SessionStatus.paused) continue;
        final t = e.deviceTimers[id];
        final total = t?.totalDuration ?? Duration.zero;
        final elapsed = t?.elapsed ?? Duration.zero;
        final paused = st == SessionStatus.paused;
        final onBreak = e.protocolPlusOnBreakByDevice[id] ?? false;
        final seq = e.protocolPlusSequenceByDevice[id] ?? const <String>[];
        out.add(LiveCalmUnit(
          unit: _deviceLabel(id, fallbackName: s.deviceNames[id]),
          remaining: t?.remaining ?? Duration.zero,
          progress: total.inSeconds == 0
              ? 0
              : elapsed.inSeconds / total.inSeconds,
          paused: paused,
          stage: paused
              ? 'Paused'
              : onBreak
                  ? 'Resting between protocols'
                  : seq.length > 1
                      ? seq[(e.protocolPlusIndexByDevice[id] ?? 0)
                          .clamp(0, seq.length - 1)]
                      : 'In progress',
          treatment: e.protocolPlusNameByDevice[id] ??
              e.protocolByDevice[id]?.templateName ??
              s.protocolName,
          who: who,
          personKey: clientId ?? who ?? s.id,
        ));
      }
    }
    return out;
  }

  /// The units running or paused right now, for the Stop all question.
  List<StopAllUnit> _stopAllUnits(String? who) {
    if (!mounted) return const [];
    final engine = widget.remoteView
        ? _remoteEngineState(ref.read(liveSessionsProvider))
        : ref.read(sessionEngineFamilyProvider(_engineKey));
    final live = ref.read(liveSessionsProvider);
    final ownBle = !widget.remoteView && widget.transport == 'ble';
    return [
      for (final id in engine.deviceStatuses.keys)
        if (engine.deviceStatuses[id] == SessionStatus.running ||
            engine.deviceStatuses[id] == SessionStatus.paused)
          () {
            final paused = engine.deviceStatuses[id] == SessionStatus.paused;
            final at = _calmFeedAt[id];
            final fresh = at != null &&
                DateTime.now().difference(at) < const Duration(seconds: 3);
            final card = _calmFeed[id];
            final t = engine.deviceTimers[id];
            return StopAllUnit(
              unit: _deviceLabel(id,
                  fallbackName:
                      _findBackendLiveDevice(live, id)?.deviceName),
              who: who,
              // What the card shows; a card swiped away falls back to the
              // engine's own clock.
              remaining: card != null && (fresh || (paused && card.paused))
                  ? card.remaining
                  : (t?.remaining ?? Duration.zero),
              paused: paused,
              lost: ownBle &&
                  ref.read(bleDeviceStatusProvider(id)) !=
                      BleConnectionStatus.connected,
            );
          }(),
    ];
  }

  static String _normalizeMac(String raw) {
    return raw.toLowerCase().replaceAll(RegExp(r'[^0-9a-f]'), '');
  }

  void _startBackendPadPolling() {
    if (_padPollTimer != null) return;
    if (widget.deviceIds.isEmpty) return;
    final firstMac = _normalizeMac(widget.deviceIds.first);

    void tick() {
      if (!mounted) return;
      try {
        // Source pad state + timing from the org-wide backend feed (the single
        // source of truth) rather than a separate fetch Ã¢â‚¬â€ it already polls
        // /sessions/active every second and parses per-device sun/moon. Match
        // each local device to its backend device (WiFi exact mac, BLE Ã‚Â±1) and
        // feed the backend frame into the engine keyed by the LOCAL id so the
        // per-device card picks it up (and goes grey when the backend reports
        // the pad disabled Ã¢â‚¬â€ web parity).
        final sessions = ref.read(liveSessionsProvider);
        final engine = ref.read(
          sessionEngineFamilyProvider(_engineKey).notifier,
        );

        String? moon;
        String? sun;
        var matched = 0;
        for (final localId in widget.deviceIds) {
          final dev = _findBackendLiveDevice(sessions, localId);
          if (dev == null) continue;
          matched++;
          engine.updateDeviceTelemetry(localId, {
            'macAddress': localId,
            'moon': dev.moon,
            'sun': dev.sun,
            'remainingSeconds': dev.remainingSeconds,
            'elapsedSeconds': dev.elapsedSeconds,
            'totalDurationSeconds': dev.totalDurationSeconds,
          });
          if (_normalizeMac(localId) == firstMac) {
            moon = dev.moon;
            sun = dev.sun;
          }
        }
        if (!_padDiagLogged) {
          _padDiagLogged = true;
          appLogger.i(
            'PadPoll: liveSessions=${sessions.length}, '
            'localDevices=${widget.deviceIds}, matched=$matched, '
            'firstMoon=$moon firstSun=$sun',
          );
        }
      } catch (e, st) {
        appLogger.d('Session pad poll: $e\n$st');
      }
    }

    tick();
    _padPollTimer = Timer.periodic(const Duration(seconds: 1), (_) => tick());
  }

  /// Find the backend live-device for a local device id across all live
  /// sessions. Matches WiFi by exact (normalized) MAC and BLE by Ã‚Â±1 last byte
  /// (units advertise on a MAC Ã‚Â±1 from the registered/firmware id).
  ///
  /// An EXACT match always wins over a Ã‚Â±1 one. Two units from the same batch
  /// can have adjacent MACs, and taking the first Ã‚Â±1 hit let both cards in a
  /// two-device run resolve to the SAME backend device Ã¢â‚¬â€ so one device showed
  /// the other's timer, pads and status. The Ã‚Â±1 fallback also refuses any id
  /// that is the exact match of a DIFFERENT device in this run, for the same
  /// reason.
  active_session.LiveDeviceState? _findBackendLiveDevice(
    List<active_session.ActiveSession> sessions,
    String localId,
  ) {
    final exact = _normalizeMac(localId);
    // Exact ids of the OTHER devices in this run â€” never claim one of those.
    final otherExact = <String>{
      for (final id in widget.deviceIds)
        if (_normalizeMac(id) != exact) _normalizeMac(id),
    };

    active_session.LiveDeviceState? adjacent;
    final candidates = _normalizedMacVariants(localId);
    for (final s in sessions) {
      for (final d in s.liveDevices) {
        final devId = _normalizeMac(d.deviceId);
        if (devId == exact) return d;
        if (adjacent == null &&
            candidates.contains(devId) &&
            !otherExact.contains(devId)) {
          adjacent = d;
        }
      }
    }
    return adjacent;
  }

  /// The backend session containing [localId] that the feed flagged as a
  /// Protocol Plus run (has a parsed sub-protocol sequence). Used to render the
  /// sequence tracker from the feed when the local engine has no Plus state
  /// (web parity Ã¢â‚¬â€ any client shows a Plus run as Plus, not just the launcher).
  active_session.ActiveSession? _findBackendPlusSession(
    List<active_session.ActiveSession> sessions,
    String localId,
  ) {
    final candidates = _normalizedMacVariants(localId);
    for (final s in sessions) {
      if (s.protocolPlusSequence.isEmpty) continue;
      for (final d in s.liveDevices) {
        if (candidates.contains(_normalizeMac(d.deviceId))) return s;
      }
    }
    return null;
  }

  /// Per-sub-protocol durations (seconds, same order as [sequence]) for a
  /// Protocol Plus run this client didn't launch, so its ring can be drawn as
  /// a segmented arc instead of a plain circle.
  ///
  /// The live feed only ever sends the template name + ordered sub-protocol
  /// names, never their durations. So we look the template up by name in the
  /// (already cached) Plus template list to get its id, then fetch its detail
  /// — the same populated-protocols call the launch flow uses — to read each
  /// sub-protocol's own duration. Returns null while either fetch is still in
  /// flight, on a name miss, or if the resolved template's protocol count
  /// doesn't match [sequence] (stale/renamed template) — callers keep the
  /// existing (possibly empty) durations in that case.
  List<int>? _resolveForeignPlusDurations(
    String templateName,
    List<String> sequence,
  ) {
    if (templateName.isEmpty || sequence.isEmpty) return null;
    final templates = ref.watch(protocolPlusListProvider).asData?.value;
    if (templates == null) return null;
    String? templateId;
    for (final t in templates) {
      if (t.templateName == templateName) {
        templateId = t.id;
        break;
      }
    }
    if (templateId == null) return null;
    final detail =
        ref.watch(protocolPlusDetailProvider(templateId)).asData?.value;
    if (detail == null || detail.protocols.length != sequence.length) {
      return null;
    }
    return detail.protocols.map((p) => p.totalDurationSeconds).toList();
  }

  static Set<String> _normalizedMacVariants(String raw) {
    final norm = _normalizeMac(raw); // hex-only, lowercase
    final variants = <String>{norm};
    if (norm.length == 12) {
      final lastByte = int.tryParse(norm.substring(10), radix: 16);
      if (lastByte != null) {
        for (final delta in const [1, -1]) {
          final nb =
              ((lastByte + delta) & 0xFF).toRadixString(16).padLeft(2, '0');
          variants.add(norm.substring(0, 10) + nb);
        }
      }
    }
    return variants;
  }

  void _stopBackendPadPolling({bool fromDispose = false}) {
    _padPollTimer?.cancel();
    _padPollTimer = null;
  }

  Future<void> _ensureActiveSessionCreated({
    String? protocolName,
    int totalDurationSeconds = 0,
  }) async {
    final activeSessionsNotifier = ref.read(activeSessionsProvider.notifier);
    active_session.ActiveSession? existingSession;
    for (final session in ref.read(activeSessionsProvider)) {
      if (session.id == _engineKey) {
        existingSession = session;
        break;
      }
    }

    if (existingSession != null) {
      _activeSessionId = existingSession.id;
      appLogger.i('Reusing existing session by ID: $_activeSessionId');
      // Backfill the duration if an earlier creator (e.g. the launch-time
      // call) didn't have it yet — createSession() itself handles this.
      if (totalDurationSeconds > 0) {
        unawaited(activeSessionsNotifier.createSession(
          sessionId: _engineKey,
          protocolId: widget.protocolId,
          protocolName: protocolName ?? 'Unknown Protocol',
          deviceIds: widget.deviceIds,
          transport: widget.transport,
          totalDurationSeconds: totalDurationSeconds,
        ));
      }
      return;
    }

    _activeSessionId = await activeSessionsNotifier.createSession(
      sessionId: _engineKey,
      protocolId: widget.protocolId,
      protocolName: protocolName ?? 'Unknown Protocol',
      deviceIds: widget.deviceIds,
      transport: widget.transport,
      totalDurationSeconds: totalDurationSeconds,
      // Persist Plus bindings so re-opening from history can re-attach the
      // socket and stop the server-side schedule. Prefer bindings resolved at
      // runtime (instant-UI launch) over the up-front widget bindings.
      protocolPlusBindings: (_resolvedPlusBindings.isNotEmpty
              ? _resolvedPlusBindings
              : widget.protocolPlusBindings)
          .map((b) => b.toMap())
          .toList(),
    );
    appLogger.i(
        'Created new session: $_activeSessionId for devices: ${widget.deviceIds}');
  }

  bool _areDeviceListsEqual(List<String> list1, List<String> list2) {
    if (list1.length != list2.length) return false;
    final set1 = Set<String>.from(list1);
    final set2 = Set<String>.from(list2);
    return set1.containsAll(set2);
  }

  String? _findMatchingActiveSessionId() {
    final explicitSessionId = widget.sessionId;
    if (explicitSessionId != null && explicitSessionId.isNotEmpty) {
      return explicitSessionId;
    }

    final matchingSessions = ref
        .read(activeSessionsProvider)
        .where((session) =>
            _isLiveSession(session.status) &&
            session.protocolId == widget.protocolId &&
            _areDeviceListsEqual(session.deviceIds, widget.deviceIds))
        .toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return matchingSessions.isEmpty ? null : matchingSessions.first.id;
  }

  String _buildFallbackEngineKey() {
    final sortedDeviceIds = [...widget.deviceIds]..sort();
    return '${widget.transport}:${widget.protocolId}:${sortedDeviceIds.join(",")}';
  }

  bool _isLiveSession(active_session.SessionStatus status) {
    return status == active_session.SessionStatus.running ||
        status == active_session.SessionStatus.paused;
  }

  active_session.ActiveSession? _findTrackedSession(
    List<active_session.ActiveSession> sessions,
  ) {
    final activeSessionId = _activeSessionId;
    if (activeSessionId == null) return null;
    for (final session in sessions) {
      if (session.id == activeSessionId) {
        return session;
      }
    }
    return null;
  }

  active_session.SessionStatus _toActiveStatus(SessionStatus status) {
    return switch (status) {
      session_model.SessionStatus.idle => active_session.SessionStatus.idle,
      session_model.SessionStatus.running =>
        active_session.SessionStatus.running,
      session_model.SessionStatus.paused => active_session.SessionStatus.paused,
      session_model.SessionStatus.stopped =>
        active_session.SessionStatus.stopped,
      session_model.SessionStatus.completed =>
        active_session.SessionStatus.completed,
    };
  }

  SessionStatus _toSessionStatus(active_session.SessionStatus status) {
    return switch (status) {
      active_session.SessionStatus.idle => session_model.SessionStatus.idle,
      active_session.SessionStatus.running =>
        session_model.SessionStatus.running,
      active_session.SessionStatus.paused => session_model.SessionStatus.paused,
      active_session.SessionStatus.stopped =>
        session_model.SessionStatus.stopped,
      active_session.SessionStatus.completed =>
        session_model.SessionStatus.completed,
    };
  }

  /// REMOTE VIEW: build a read-only [SessionEngineState] from the matching
  /// foreign session in the live feed, so the existing build() renders it like
  /// a local run. Per-device timers/status come from the backend `liveDevices`;
  /// pads still come from the feed at the card call site. Protocol-Plus tracker
  /// data isn't carried by the feed, so those fields stay empty (the tracker is
  /// hidden in remote mode).
  SessionEngineState _remoteEngineState(
    List<active_session.ActiveSession> sessions,
  ) {
    final id = widget.backendSessionId;
    active_session.ActiveSession? s;
    for (final x in sessions) {
      if (x.id == id) {
        s = x;
        break;
      }
    }
    if (s == null) return const SessionEngineState();

    final deviceTimers = <String, TimerState>{};
    final deviceStatuses = <String, SessionStatus>{};
    var maxTotal = 0;
    var maxElapsed = 0;
    for (final d in s.liveDevices) {
      deviceStatuses[d.deviceId] = _toSessionStatus(d.status);
      deviceTimers[d.deviceId] = TimerState(
        elapsed: Duration(seconds: d.elapsedSeconds),
        totalDuration: Duration(seconds: d.totalDurationSeconds),
        isRunning: d.status == active_session.SessionStatus.running,
      );
      if (d.totalDurationSeconds > maxTotal) maxTotal = d.totalDurationSeconds;
      if (d.elapsedSeconds > maxElapsed) maxElapsed = d.elapsedSeconds;
    }

    return SessionEngineState(
      status: _toSessionStatus(s.status),
      transport: s.transport == 'wifi'
          ? session_model.SessionTransport.wifi
          : session_model.SessionTransport.ble,
      deviceIds: s.deviceIds,
      deviceTimers: deviceTimers,
      deviceStatuses: deviceStatuses,
      timer: TimerState(
        elapsed: Duration(seconds: maxElapsed),
        totalDuration: Duration(seconds: maxTotal),
      ),
    );
  }

  Future<void> _syncCurrentSessionToActiveSessions() async {
    if (_activeSessionId == null) return;
    final engine = ref.read(sessionEngineFamilyProvider(_engineKey));
    final activeSessionsNotifier = ref.read(activeSessionsProvider.notifier);

    // Only update if this session's devices match the engine's current devices.
    // The device statuses are intentionally synced even when the session header
    // is already terminal, because a single-device stop must immediately free
    // that device for the next session selection UI.
    if (_areDeviceListsEqual(widget.deviceIds, engine.deviceIds)) {
      await activeSessionsNotifier.updateSessionStatus(
        _activeSessionId!,
        _toActiveStatus(engine.status),
      );
      await activeSessionsNotifier.updateDeviceStatuses(
        _activeSessionId!,
        <String, active_session.SessionStatus>{
          for (final entry in engine.deviceStatuses.entries)
            entry.key: _toActiveStatus(entry.value),
        },
      );
      appLogger.i('Synced session $_activeSessionId with engine state');
    } else {
      appLogger.w('Skipping session sync - device lists do not match');
    }
  }

  Future<void> _removeTrackedSessionIfAny() async {
    if (_activeSessionId == null) return;

    // Only remove session if it's actually completed or stopped
    final engine = ref.read(sessionEngineFamilyProvider(_engineKey));
    final sessionStatus = engine.status;

    if (sessionStatus == SessionStatus.completed ||
        sessionStatus == SessionStatus.stopped) {
      await ref
          .read(activeSessionsProvider.notifier)
          .removeSession(_activeSessionId!);
      appLogger.i('Removed completed session: $_activeSessionId');
      _activeSessionId = null;
    } else {
      appLogger.w(
          'Not removing session $_activeSessionId - status is $sessionStatus');
    }
  }

  Future<void> _handleBleDisconnect(String deviceId) async {
    final engine = ref.read(sessionEngineFamilyProvider(_engineKey));
    final isLive = engine.status == SessionStatus.running ||
        engine.status == SessionStatus.paused;
    if (!isLive) return;

    await ref
        .read(sessionEngineFamilyProvider(_engineKey).notifier)
        .handleBleDisconnect(deviceId);
  }

  /// Immediate, lightweight signal that a device just dropped — fires on
  /// EVERY disconnect, however brief, unlike [_armOutOfRangeWarning]'s dialog
  /// which only shows after [_kOutOfRangeGrace] and gets silently cancelled
  /// the instant the device reconnects. A device that drops and reconnects
  /// within that grace window (e.g. a different device's reconnect handshake
  /// briefly disturbing this one's link, not a real walk-out-of-range) never
  /// triggered the dialog at all, so the user had no idea anything happened —
  /// right up until they noticed the device silently stopped treating. This
  /// doesn't replace that dialog for a genuinely prolonged drop; it just
  /// makes sure a short one is never completely silent.
  void _notifyBriefDisconnect(String deviceId) {
    if (!mounted || widget.transport != 'ble') return;
    final ble = ref.read(bleRepositoryProvider);
    if (ble.isReconnectSuppressed(deviceId)) return; // deliberate, not a fault
    if (ref.read(bleProvisioningIdsProvider).contains(deviceId)) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content:
            Text('${_deviceLabel(deviceId)} lost connection, reconnecting…'),
        duration: const Duration(seconds: 3),
      ),
    );
  }

  /// Start the countdown to telling the user this unit is out of range. The
  /// session itself is deliberately left alone Ã¢â‚¬â€ the firmware keeps running the
  /// loaded protocol after the link drops, so a walk out of range must not end
  /// a valid treatment (see `SessionEngine.handleBleDisconnect`).
  ///
  /// The first prompt waits out [_kOutOfRangeGrace] so the built-in recovery
  /// (connector retries + AutoConnectManager rescan) gets a chance first. After
  /// that it REPEATS every [_kOutOfRangeRepeat] for as long as the unit is
  /// still gone: dismissing the dialog used to be the end of it, which left the
  /// user with a running countdown and no indication anything was wrong.
  void _armOutOfRangeWarning(String deviceId) {
    // Protocol Plus devices are frozen (timer + ring) on disconnect instead of
    // "kept running" (see SessionEngine.handleBleDisconnect), and get their own
    // global, faster-repeating reminder from PlusReconnectWatchdog. This dialog
    // says "your session keeps running", which is only true for normal devices.
    final engine = ref.read(sessionEngineFamilyProvider(_engineKey));
    if (engine.protocolPlusSequenceByDevice.containsKey(deviceId)) return;
    _outOfRangeTimers[deviceId]?.cancel();
    _outOfRangeTimers[deviceId] = Timer(_kOutOfRangeGrace, () {
      unawaited(_showOutOfRangeWarning(deviceId));
      _scheduleOutOfRangeRepeat(deviceId);
    });
  }

  /// Keep re-prompting while the device is still missing. Self-cancels the
  /// moment it reconnects (or the run is no longer live), and is cleared
  /// wholesale by [_cancelOutOfRangeWarning] on the reconnect edge.
  void _scheduleOutOfRangeRepeat(String deviceId) {
    _outOfRangeTimers[deviceId]?.cancel();
    _outOfRangeTimers[deviceId] = Timer(_kOutOfRangeRepeat, () {
      if (!mounted) return;
      if (ref.read(bleRepositoryProvider).isConnected(deviceId)) {
        _outOfRangeTimers.remove(deviceId)?.cancel();
        return;
      }
      // The run ended (or was stopped) while the unit was away â€” stop nagging.
      final status = ref.read(sessionEngineFamilyProvider(_engineKey)).status;
      if (status != SessionStatus.running && status != SessionStatus.paused) {
        _outOfRangeTimers.remove(deviceId)?.cancel();
        return;
      }
      unawaited(_showOutOfRangeWarning(deviceId));
      _scheduleOutOfRangeRepeat(deviceId);
    });
  }

  /// The unit is back (or the screen is going away): drop the pending warning
  /// and close the dialog if it was about this device.
  void _cancelOutOfRangeWarning(String deviceId) {
    _outOfRangeTimers.remove(deviceId)?.cancel();
    if (_outOfRangeDialogDeviceId != deviceId) return;
    // Reconnected while the popup was up Ã¢â‚¬â€ take it away rather than making the
    // user dismiss a message that is no longer true. Popping through the
    // DIALOG's own context (not the screen's) means that once the user has
    // already dismissed it, `mounted` is false and we can't pop anything else.
    final dialogContext = _outOfRangeDialogContext;
    if (dialogContext != null && dialogContext.mounted) {
      Navigator.of(dialogContext).pop();
    }
  }

  Future<void> _showOutOfRangeWarning(String deviceId) async {
    if (!mounted || widget.transport != 'ble') return;
    // One at a time. With several units gone the first message already tells
    // the user what to do.
    if (_outOfRangeDialogDeviceId != null) return;

    // Only while the run is live Ã¢â‚¬â€ this screen can outlive the session.
    final engine = ref.read(sessionEngineFamilyProvider(_engineKey));
    if (engine.status != SessionStatus.running &&
        engine.status != SessionStatus.paused) {
      return;
    }

    final ble = ref.read(bleRepositoryProvider);
    // Came back during the grace window (the connection-state edge may not have
    // fired if it bounced quickly).
    if (ble.isConnected(deviceId)) return;
    // Deliberate drop: an in-app stop/disconnect, session-end reconnect
    // suppression, or the connector's own mid-write recovery. None of these
    // mean the device is out of range.
    if (ble.isReconnectSuppressed(deviceId)) return;
    // Wi-Fi provisioning always drops BLE Ã¢â‚¬â€ that's the flow working, not a fault.
    if (ref.read(bleProvisioningIdsProvider).contains(deviceId)) return;

    // A real system notification alongside the in-app dialog below — the
    // dialog is a `Navigator` push and only renders while this screen is
    // actually on-screen, so backgrounding the app (screen off, another app
    // in front) meant the user never found out a device dropped. This fires
    // either way.
    unawaited(ref
        .read(localNotificationServiceProvider)
        .notifyDeviceOutOfRange(deviceLabel: _deviceLabel(deviceId)));
    // F-47 "needs you" chime.
    unawaited(ChimeService.instance.play(Chime.attend, key: 'link'));

    _outOfRangeDialogDeviceId = deviceId;
    try {
      await showHwInfoDialog(
        context,
        icon: Icons.bluetooth_disabled_rounded,
        iconColor: pal.mid,
        title: 'Your Hydrawav3 unit is not in range',
        message:
            '${_deviceLabel(deviceId)} lost its Bluetooth connection. Please '
            'move closer to the unit or bring it nearer to your phone and '
            'it will reconnect automatically. Your session keeps running.',
        actionLabel: 'OK',
        onDialogContext: (ctx) => _outOfRangeDialogContext = ctx,
      );
    } finally {
      _outOfRangeDialogDeviceId = null;
      _outOfRangeDialogContext = null;
    }
  }

  Future<void> _syncEngineStateToActiveSessions(
      SessionEngineState engine) async {
    if (_activeSessionId == null) return;
    final activeSessionsNotifier = ref.read(activeSessionsProvider.notifier);

    // Only update if this session's devices match the engine's current devices
    if (_areDeviceListsEqual(widget.deviceIds, engine.deviceIds)) {
      await activeSessionsNotifier.updateSessionStatus(
        _activeSessionId!,
        _toActiveStatus(engine.status),
      );
      await activeSessionsNotifier.updateDeviceStatuses(
        _activeSessionId!,
        <String, active_session.SessionStatus>{
          for (final entry in engine.deviceStatuses.entries)
            entry.key: _toActiveStatus(entry.value),
        },
      );
      appLogger.i('Synced session $_activeSessionId with engine state');
    } else {
      appLogger.w('Skipping engine state sync - device lists do not match');
    }
  }

  Future<void> _ensureAndSyncFromEngineState(SessionEngineState engine) async {
    final isLive = engine.status == SessionStatus.running ||
        engine.status == SessionStatus.paused;
    if (!isLive) return;
    await _ensureActiveSessionCreated(
      protocolName:
          engine.protocol?.templateName ?? widget.protocol?.templateName,
      totalDurationSeconds: engine.timer.totalDuration.inSeconds,
    );
    // Session draft is captured once on start by [SessionEngine._captureSessionHistoryOnce]
    // â€” do NOT POST `/intake` here; finalize happens on the after-screen.
    await _syncEngineStateToActiveSessions(engine);
  }

  /// Queue the post-session snapshot. Opening `#scr-ready-after` is NOT done
  /// here â€” [SessionOutcomeGate] watches the queue app-wide and presents it, so
  /// a run that ends on this screen, on the devices list, or in remote view all
  /// land on the same screen. Doing it in both places would stack two of them.
  void _queuePostSessionReview() {
    if (_navigatedToAfter || widget.remoteView) return;
    _navigatedToAfter = true;
    appLogger.i(
      '🩺 OUTCOME-DEBUG: _queuePostSessionReview — using _engineKey=$_engineKey',
    );
    ref
        .read(sessionEngineFamilyProvider(_engineKey).notifier)
        .enqueuePendingOutcome();
  }

  Future<void> _handleTerminalSessionState(SessionEngineState engine) async {
    if (engine.status != SessionStatus.stopped &&
        engine.status != SessionStatus.completed) {
      return;
    }
    // Ending the backend session is NOT done here any more â€” [SessionEngine]
    // does it on the terminal transition itself, so it also happens when this
    // screen isn't mounted. Doing it here as well meant a run that finished
    // off-screen never cleared from the live feed, pinning its devices "In use".

    // Queue the post-session snapshot (idempotent). [SessionOutcomeGate] turns
    // that into the after-screen (`#scr-ready-after` handoff parity) from
    // wherever the user happens to be â€” this screen no longer navigates itself.
    if (!widget.remoteView) {
      _queuePostSessionReview();
      if (!_setupResetAfterStop) {
        _setupResetAfterStop = true;
        ref.read(guidedAssessmentProvider.notifier).reset();
      }
    }

    if (_terminalSessionCleanupInFlight) return;
    if (_activeSessionId == null) return;

    _terminalSessionCleanupInFlight = true;
    final trackedSessionId = _activeSessionId!;
    try {
      await _syncEngineStateToActiveSessions(engine);
      await ref
          .read(activeSessionsProvider.notifier)
          .removeSession(trackedSessionId);
      await ref
          .read(backgroundSessionRuntimeProvider.notifier)
          .stopService(sessionId: trackedSessionId);
      _activeSessionId = null;
      appLogger.i(
        'Removed terminal active session immediately: $trackedSessionId '
        '(status=${engine.status})',
      );
    } finally {
      _terminalSessionCleanupInFlight = false;
    }
  }

  bool _isDisconnectTransition(
    BleConnectionStatus? previous,
    BleConnectionStatus? current,
  ) {
    if (current != BleConnectionStatus.disconnected &&
        current != BleConnectionStatus.error) {
      return false;
    }
    return previous == BleConnectionStatus.connected ||
        previous == BleConnectionStatus.connecting ||
        previous == BleConnectionStatus.disconnecting;
  }

  @override
  Widget build(BuildContext context) {
    // The org-wide live feed: source of backend sun/moon + per-device timing,
    // and (in remote view) the entire display state.
    final liveSessions = ref.watch(liveSessionsProvider);

    // REMOTE VIEW mirrors a foreign WiFi session from the feed Ã¢â‚¬â€ synthesize a
    // read-only engine state from it so the existing UI renders unchanged.
    final engine = widget.remoteView
        ? _remoteEngineState(liveSessions)
        : ref.watch(sessionEngineFamilyProvider(_engineKey));

    // Get session-specific data instead of always using engine state
    final activeSessions = ref.watch(activeSessionsProvider);
    final currentSession = _findTrackedSession(activeSessions);

    final timer = engine.timer;
    // The local engine is authoritative for an own run in ANY non-idle state Ã¢â‚¬â€
    // running, paused, AND a just-reached terminal (stopped/completed). Only
    // fall back to the tracked/backend session status when the engine hasn't
    // taken over yet (idle), e.g. right after re-entering a live (WiFi) session.
    //
    // Including the terminal case is what fixes the device-pressed-stop glitch:
    // a firmware `rs:stop` flips the engine to stopped immediately, but the
    // org-wide feed still reports the device "running" for up to a minute Ã¢â‚¬â€ so
    // without this the Stop/Pause controls would snap back to enabled until the
    // feed caught up. Trusting the engine's terminal state keeps them disabled.
    final engineAuthoritative = engine.status != SessionStatus.idle;
    final status = engineAuthoritative
        ? engine.status
        : (currentSession == null
            ? engine.status
            : _toSessionStatus(currentSession.status));
    final ctrl = ref.read(sessionEngineFamilyProvider(_engineKey).notifier);
    // The session-wide control card (Pause All / Stop All) shows while a run is
    // live. For a remote/foreign view it also stays after the run has
    // completed/stopped, so the user can still send Stop All to the backend and
    // clear the session from the live feed (it can't be auto-cleared).
    final showTopControl = status == SessionStatus.running ||
        status == SessionStatus.paused ||
        (widget.remoteView &&
            (status == SessionStatus.completed ||
                status == SessionStatus.stopped));
    final protocol = engine.protocol;
    // During timed pause gaps the engine sets currentCycleIndex to -1, but
    // the pads still reflect the active protocol cycle Ã¢â‚¬â€ use lastVisualCycleIndex.
    final int padCycleIdx;
    if (protocol != null && protocol.cycles.isNotEmpty) {
      if (timer.currentCycleIndex >= 0 &&
          timer.currentCycleIndex < protocol.cycles.length) {
        padCycleIdx = timer.currentCycleIndex;
      } else if (timer.lastVisualCycleIndex >= 0 &&
          timer.lastVisualCycleIndex < protocol.cycles.length) {
        padCycleIdx = timer.lastVisualCycleIndex;
      } else {
        padCycleIdx = 0;
      }
    } else {
      padCycleIdx = -1;
    }
    // Web parity: pad colors come straight from the backend per-device sun/moon
    // (the org-wide live feed). No local cycle fallback Ã¢â‚¬â€ when the backend
    // reports the pad off/neutral the mapping returns grey, exactly like the web.
    // Colors are resolved PER DEVICE at the card call site below.
    final orderedDeviceIds = widget.deviceIds
        .where((id) => engine.deviceTimers.containsKey(id))
        .toList();
    if (orderedDeviceIds.isEmpty && engine.deviceTimers.isNotEmpty) {
      orderedDeviceIds.addAll(engine.deviceTimers.keys);
    }
    if (_activeDevicePage >= orderedDeviceIds.length &&
        orderedDeviceIds.isNotEmpty) {
      _activeDevicePage = 0;
    }

    final verticalLayout = ref.watch(sessionDevicesVerticalProvider);

    // Builds one device card, shared by the vertical list and the horizontal
    // pager so the (large) argument wiring isn't duplicated.
    Widget buildDeviceCard(String id, {required bool scrollable}) {
      final deviceTimer = engine.deviceTimers[id]!;
      final deviceStatus = engine.deviceStatuses[id] ?? SessionStatus.idle;
      final backendDev = _findBackendLiveDevice(liveSessions, id);
      // Fall back to the backend feed's own protocol name when the local
      // engine has none (remote view: a session this client didn't launch has
      // no local Protocol object to read a template name from).
      final perDeviceProtocolName = engine.protocolByDevice[id]?.templateName ??
          protocol?.templateName ??
          backendDev?.protocol ??
          '';

      // Prefer the local engine's Plus state (it also drives the live break
      // countdown). Fall back to the BACKEND FEED's Protocol Plus info when the
      // engine has none Ã¢â‚¬â€ so a Plus run this client didn't launch (remote view /
      // re-opened / feed-only) still renders the sequence tracker (web parity).
      var deviceSequence =
          engine.protocolPlusSequenceByDevice[id] ?? const <String>[];
      var plusName = engine.protocolPlusNameByDevice[id] ?? '';
      var plusIndex = engine.protocolPlusIndexByDevice[id] ?? 0;
      var plusDelay = engine.protocolPlusDelayByDevice[id] ?? 0;
      var plusOnBreak = engine.protocolPlusOnBreakByDevice[id] ?? false;
      var plusBreakRemaining =
          engine.protocolPlusBreakRemainingByDevice[id] ?? 0;
      var plusDurations =
          engine.protocolPlusDurationsByDevice[id] ?? const <int>[];

      // A PAUSE HOLDS THE BREAK WHERE IT STANDS â€” no more colour goes onto the
      // ring's break arc until the run resumes. The engine reports a break only
      // for a RUNNING device, so the moment we pause it stops reporting one:
      // without this the arc would drop off the break connector and start
      // filling the protocol segment instead, which reads as progress while
      // nothing is running. So the last live break is remembered each frame and
      // replayed, unchanged, for the whole pause.
      if (deviceStatus == SessionStatus.paused) {
        final heldBreak = _pausedBreakRemainingByDevice[id];
        if (heldBreak != null) {
          plusOnBreak = true;
          plusBreakRemaining = heldBreak;
        }
      } else if (plusOnBreak) {
        _pausedBreakRemainingByDevice[id] = plusBreakRemaining;
      } else {
        _pausedBreakRemainingByDevice.remove(id);
      }
      if (deviceSequence.isEmpty) {
        final ppSession = _findBackendPlusSession(liveSessions, id);
        if (ppSession != null) {
          deviceSequence = ppSession.protocolPlusSequence;
          plusName = ppSession.protocolPlusName;
          plusDelay = ppSession.protocolPlusDelaySeconds;
          // Active sub-protocol = the device's current backend `protocol` name
          // matched against the sequence (web parity); break state isn't derived
          // from the feed (no live break countdown without the local engine).
          final active = backendDev?.protocol;
          final idx = active == null ? -1 : deviceSequence.indexOf(active);
          plusIndex = idx >= 0 ? idx : 0;
          plusOnBreak = false;
          plusBreakRemaining = 0;
          // The feed carries no per-stage durations, so the segmented ring
          // this client draws for its OWN Plus runs has nothing to size arcs
          // from. Resolve them ourselves: find the Plus template by name and
          // read each sub-protocol's own duration from its detail (the exact
          // same source the launch flow uses), so a foreign Plus run gets the
          // same ring, not just the flat stage chips.
          final resolved =
              _resolveForeignPlusDurations(plusName, deviceSequence);
          if (resolved != null) plusDurations = resolved;
        }
      }
      return _buildDeviceSessionCard(
        id: id,
        // Foreign BLE devices aren't in the local paired map Ã¢â‚¬â€ fall back to the
        // backend feed's registered name instead of the raw bluetooth id.
        label: _deviceLabel(id, fallbackName: backendDev?.deviceName),
        protocolName: perDeviceProtocolName,
        timer: deviceTimer,
        status: deviceStatus,
        totalCycles: timer.totalCycles,
        padCycleIdx: padCycleIdx,
        moonColor: _webMoonPadColor(backendDev?.moon),
        sunColor: _webSunPadColor(backendDev?.sun),
        // Timer comes from the backend (single source of truth) so the app
        // matches the web exactly instead of drifting from the local engine.
        backendRemainingSeconds: backendDev?.remainingSeconds,
        backendTotalSeconds: backendDev?.totalDurationSeconds,
        // Correct whole-sequence remaining reconstructed from a restart
        // event's own per-stage numbers — see
        // SessionEngineState.protocolPlusRestartRemainingByDevice for why the
        // backend feed's remainingSeconds is briefly wrong right after one.
        restartRemainingSeconds:
            engine.protocolPlusRestartRemainingByDevice[id],
        telemetry: engine.telemetryByDevice[id],
        ctrl: ctrl,
        isProtocolPlusDevice: deviceSequence.isNotEmpty,
        plusSequence: deviceSequence,
        plusDurations: plusDurations,
        plusName: plusName,
        plusIndex: plusIndex,
        plusDelaySeconds: plusDelay,
        plusOnBreak: plusOnBreak,
        plusBreakRemaining: plusBreakRemaining,
        plusBreakHoldSeconds: engine.protocolPlusBreakHoldByDevice[id] ?? 0,
        scrollable: scrollable,
      );
    }

    final liveCount =
        widget.remoteView ? engine.deviceIds.length : widget.deviceIds.length;
    final tablet = HwTablet.of(context);

    Future<void> goBack() async {
      // Save or update session to active sessions before going back.
      // Remote view owns no local session, so there's nothing to sync.
      if (!widget.remoteView && status != SessionStatus.idle) {
        await _syncCurrentSessionToActiveSessions();
      }

      if (!mounted) return;
      context.pop();
    }

    // The v6 live header (`.ry-ses-lvhead`): round back button, "Live: N
    // devices" with its reassurance line, and round buttons for the layout,
    // mute and session music. Same actions the app bar carried before.
    final header = Padding(
      padding: const EdgeInsets.only(top: 12, bottom: 14),
      child: Row(
        children: [
          LiveHeaderButton(
            tooltip: 'Back, sessions keep running',
            onTap: goBack,
            icon: const Icon(Icons.chevron_left_rounded, size: 24),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Live: $liveCount unit${liveCount == 1 ? '' : 's'}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: pal.ink,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  'sessions keep running if you leave',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: pal.ink3),
                ),
              ],
            ),
          ),
          // Toggle between the vertical list (all cards in one scroll) and the
          // horizontal pager (swipe + dots). Only useful with >1 device.
          if (orderedDeviceIds.length > 1 && !tablet)
            LiveHeaderButton(
              tooltip: verticalLayout
                  ? 'Switch to swipe view'
                  : 'Switch to list view',
              onTap: () =>
                  ref.read(sessionDevicesVerticalProvider.notifier).toggle(),
              icon: Icon(verticalLayout
                  ? Icons.view_carousel_outlined
                  : Icons.view_agenda_outlined),
            ),
          Consumer(
            builder: (context, musicRef, _) {
              final music = musicRef.watch(sessionMusicControllerProvider);
              final controller =
                  musicRef.read(sessionMusicControllerProvider.notifier);
              return Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Mute toggle — visible while a track is active (mirrors the
                  // web's Mute button).
                  if (music.hasTrack)
                    LiveHeaderButton(
                      tooltip: music.isMuted ? 'Unmute' : 'Mute',
                      onTap: () => controller.toggleMute(),
                      icon: Icon(music.isMuted
                          ? Icons.volume_off_rounded
                          : Icons.volume_up_rounded),
                    ),
                  // Session "Atmosphere" music — lit while a track is active.
                  LiveHeaderButton(
                    tooltip: 'Session music',
                    onTap: _showAtmosphereSheet,
                    on: music.hasTrack,
                    icon: const Icon(Icons.music_note_outlined),
                  ),
                ],
              );
            },
          ),
        ],
      ),
    );

    // Units the Simple view can show: the ones live right now.
    final calmIds = [
      for (final id in orderedDeviceIds)
        if (engine.deviceStatuses[id] == SessionStatus.running ||
            engine.deviceStatuses[id] == SessionStatus.paused)
          id,
    ];
    final calmWho = _calmWho(ctrl);
    final calmKey = ctrl.clientId ?? calmWho;
    List<LiveCalmUnit> calmUnits() => [
          for (final id in calmIds)
            (_calmFeed[id] ??
                // a card the pager hasn't built yet: the engine's own clock
                () {
                  final t = engine.deviceTimers[id];
                  final total = t?.totalDuration ?? Duration.zero;
                  final elapsed = t?.elapsed ?? Duration.zero;
                  final paused =
                      engine.deviceStatuses[id] == SessionStatus.paused;
                  return LiveCalmUnit(
                    unit: _deviceLabel(id),
                    remaining: total - elapsed,
                    progress: total.inSeconds == 0
                        ? 0
                        : elapsed.inSeconds / total.inSeconds,
                    paused: paused,
                    stage: paused ? 'Paused' : 'In progress',
                    treatment: engine.protocolPlusNameByDevice[id] ??
                        engine.protocolByDevice[id]?.templateName ??
                        '',
                  );
                }())
                .withPerson(calmWho, calmKey),
          ..._otherCalmUnits(),
        ];

    return Scaffold(
      backgroundColor: pal.bg,
      body: Stack(
        children: [
          SafeArea(
        child: ListView(
          // 18px on a phone; the centred 786px "wide" column on a tablet.
          padding:
              EdgeInsets.symmetric(horizontal: HwTablet.sidePadding(context)),
          children: [
            header,
            // `.v6cv-seg`: Advanced | Simple, under the live header
            if (calmIds.isNotEmpty)
              _LiveModeSeg(
                calm: _calm,
                onChanged: (calm) => setState(() => _calm = calm),
              ),
            if (status == SessionStatus.idle) ...[
              _buildControls(status, ctrl),
              const SizedBox(height: 24),
            ] else if (orderedDeviceIds.isNotEmpty || showTopControl) ...[
              // Session-wide control card (device summary + Pause/Resume All +
              // Stop All) pinned above the per-device cards. Shown while the run
              // is live, and (for a remote/foreign view) also once it has
              // completed/stopped so the user can still Stop All to clear it.
              if (showTopControl)
                _buildTopControlCard(
                    status, ctrl, liveSessions, orderedDeviceIds.length),
              if (tablet) ...[
                // Tablet: all the units at once, side by side — as many
                // columns as fit at 340px each.
                HwAutoGrid(
                  // tighter than the default 16 between live cards
                  gap: 10,
                  children: [
                    for (final id in orderedDeviceIds)
                      buildDeviceCard(id, scrollable: false),
                  ],
                ),
                const SizedBox(height: 24),
              ] else if (verticalLayout) ...[
                // Vertical: every device card stacked in one scroll (the body
                // ListView scrolls), so all devices are visible without swiping.
                for (final id in orderedDeviceIds) ...[
                  buildDeviceCard(id, scrollable: false),
                  const SizedBox(height: 8),
                ],
                const SizedBox(height: 8),
              ] else ...[
                // Each card is as tall as its own content needs: a Protocol
                // Plus unit's card (stage strip + legend) is taller than a
                // normal protocol's, and telemetry blocks add more — so a
                // normal card next to a Plus one isn't stretched with empty
                // space. While swiping, the height moves between the two
                // cards' heights.
                () {
                  // Telemetry adds optional blocks (fault card / warning
                  // banner / sensor row); give that card extra room so its
                  // controls (incl. Stop) stay on-screen.
                  bool extras(String id) {
                    final t = engine.telemetryByDevice[id];
                    return t != null &&
                        (t.isFault ||
                            t.isWarning ||
                            t.sensorReadouts.isNotEmpty);
                  }

                  final heights = [
                    for (final id in orderedDeviceIds)
                      ((engine.protocolPlusSequenceByDevice[id]?.length ?? 0) >
                                  1
                              ? 860.0
                              : 680.0) +
                          (extras(id) ? 130 : 0),
                  ];
                  return AnimatedBuilder(
                    animation: _devicePager,
                    builder: (context, pager) {
                      final page = _devicePager.hasClients &&
                              _devicePager.position.haveDimensions
                          ? (_devicePager.page ?? _activeDevicePage.toDouble())
                          : _activeDevicePage.toDouble();
                      final at = page.clamp(0.0, heights.length - 1.0);
                      final lo = at.floor(), hi = at.ceil();
                      final h =
                          heights[lo] + (heights[hi] - heights[lo]) * (at - lo);
                      return SizedBox(height: h, child: pager);
                    },
                    child: PageView.builder(
                      controller: _devicePager,
                      itemCount: orderedDeviceIds.length,
                      onPageChanged: (idx) =>
                          setState(() => _activeDevicePage = idx),
                      itemBuilder: (context, index) => buildDeviceCard(
                        orderedDeviceIds[index],
                        scrollable: true,
                      ),
                    ),
                  );
                }(),
                if (orderedDeviceIds.length > 1) ...[
                  const SizedBox(height: 12),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: List.generate(orderedDeviceIds.length, (idx) {
                      final active = idx == _activeDevicePage;
                      return AnimatedContainer(
                        duration: const Duration(milliseconds: 200),
                        margin: const EdgeInsets.symmetric(horizontal: 4),
                        width: active ? 16 : 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: active
                              ? pal.copperInk
                              : pal.ink3.withValues(alpha: 0.35),
                          borderRadius: BorderRadius.circular(8),
                        ),
                      );
                    }),
                  ),
                ],
                const SizedBox(height: 18),
                const SizedBox(height: 24),
              ],
            ] else ...[
              const SizedBox(height: 24),
            ],

            // (Session-wide Pause/Resume/Stop All now live in the top control
            // card above the device cards Ã¢â‚¬â€ see _buildTopControlCard.)

            const SizedBox(height: 16),
          ],
        ),
      ),
          // Simple: the calm lens over everything; the live screen keeps
          // running underneath.
          if (_calm && calmIds.isNotEmpty)
            Positioned.fill(
              child: LiveCalmView(
                read: calmUnits,
                onExit: () {
                  if (mounted) setState(() => _calm = false);
                },
              ),
            ),
        ],
      ),
    );
  }

  /// Protocol Plus tracker Ã¢â‚¬â€ a horizontal route map: the sequence title on top,
  /// then stops (stations) laid out leftÃ¢â€ â€™right and joined by a track whose
  /// traveled portion is filled. The active stop pulses; passed stops show Ã¢Å“â€œ.
  /// Advances on each START_PROTOCOL.
  /// SUPERSEDED by `_lcStackHeader` + `_lcSteps`, which present the same
  /// sequence the way the UI handoff does (stack name and cycle line above the
  /// ring, stage chips below it). Kept because it renders `breakRemaining` as a
  /// live countdown, which the chip strip does not yet do â€” if that turns out
  /// not to be missed, delete this and `_routeStop`/`_routeTrack`/
  /// `_buildBreakBanner` with it.
  // ignore: unused_element
  Widget _buildProtocolPlusSequence(
    List<String> names, {
    required String name,
    required int index,
    List<int> durations = const [],
    int delaySeconds = 0,
    bool onBreak = false,
    int breakRemaining = 0,
  }) {
    var currentIndex = index;
    if (currentIndex < 0) currentIndex = 0;
    if (currentIndex > names.length - 1) currentIndex = names.length - 1;
    // While on break the current protocol has finished and the next is "up
    // next" Ã¢â‚¬â€ there's always a next when on break (the engine never flags a
    // break on the final protocol).
    final hasNext = currentIndex < names.length - 1;
    final breaking = onBreak && hasNext;
    final nextIndex = breaking ? currentIndex + 1 : -1;

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
      decoration: BoxDecoration(
        color: pal.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: pal.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Title row: Protocol Plus name + step counter.
          Row(
            children: [
              Icon(Icons.route_rounded, size: 18, color: pal.copperInk),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  name.isNotEmpty ? name : 'Protocol Plus',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    color: pal.ink,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: pal.copperInk.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '${currentIndex + 1}/${names.length}',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: pal.copperInk,
                  ),
                ),
              ),
            ],
          ),
          // Break banner: the current protocol has finished and the next one
          // starts after the device's break gap. Shows a live countdown.
          if (breaking) ...[
            const SizedBox(height: 12),
            _buildBreakBanner(
              nextName: names[nextIndex],
              remaining: breakRemaining,
            ),
          ],
          const SizedBox(height: 14),
          // Horizontal route: stations + connecting track.
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var i = 0; i < names.length; i++) ...[
                Expanded(
                  child: _routeStop(
                    index: i,
                    name: names[i],
                    durationSeconds: i < durations.length ? durations[i] : 0,
                    // During a break the finished protocol reads as "past" and
                    // the next one is highlighted as "up next".
                    isActive: !breaking && i == currentIndex,
                    isPast: i < currentIndex || (breaking && i == currentIndex),
                    isNext: breaking && i == nextIndex,
                  ),
                ),
                if (i < names.length - 1)
                  _routeTrack(
                    done: i < currentIndex,
                    delaySeconds: delaySeconds,
                    // The connector being "traversed" right now is the break gap
                    // between the finished protocol and the next one.
                    active: breaking && i == currentIndex,
                    countdown:
                        breaking && i == currentIndex ? breakRemaining : null,
                  ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  /// A single station on the horizontal route: the dot on top, name below.
  Widget _routeStop({
    required int index,
    required String name,
    required bool isActive,
    required bool isPast,
    bool isNext = false,
    int durationSeconds = 0,
  }) {
    final Color dotBg;
    final Color dotFg;
    if (isActive) {
      dotBg = pal.copperInk;
      dotFg = Colors.white;
    } else if (isNext) {
      // "Up next" during a break Ã¢â‚¬â€ a hollow accent ring that pulses.
      dotBg = pal.copperInk.withValues(alpha: 0.14);
      dotFg = pal.copperInk;
    } else if (isPast) {
      dotBg = pal.copperInk.withValues(alpha: 0.20);
      dotFg = pal.copperInk;
    } else {
      dotBg = pal.card2;
      dotFg = pal.ink3;
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        AnimatedContainer(
          duration: const Duration(milliseconds: 250),
          width: (isActive || isNext) ? 30 : 26,
          height: (isActive || isNext) ? 30 : 26,
          decoration: BoxDecoration(
            color: dotBg,
            shape: BoxShape.circle,
            border: Border.all(
              color: isActive || isNext
                  ? pal.copperInk
                  : isPast
                      ? pal.copperInk.withValues(alpha: 0.35)
                      : pal.line,
              width: 2,
            ),
            boxShadow: isActive || isNext
                ? [
                    BoxShadow(
                      color: pal.copperInk
                          .withValues(alpha: isActive ? 0.40 : 0.22),
                      blurRadius: 10,
                      spreadRadius: 1,
                    ),
                  ]
                : null,
          ),
          alignment: Alignment.center,
          child: isPast
              ? Icon(Icons.check_rounded, size: 15, color: dotFg)
              : isNext
                  ? Icon(Icons.hourglass_top_rounded, size: 15, color: dotFg)
                  : Text(
                      '${index + 1}',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        color: dotFg,
                      ),
                    ),
        ),
        const SizedBox(height: 6),
        Text(
          name,
          maxLines: 2,
          textAlign: TextAlign.center,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 11,
            height: 1.15,
            fontWeight: isActive || isNext ? FontWeight.w700 : FontWeight.w500,
            color: isActive || isNext
                ? pal.ink
                : isPast
                    ? pal.ink3
                    : pal.ink2,
          ),
        ),
        if (durationSeconds > 0) ...[
          const SizedBox(height: 2),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.timer_outlined, size: 9, color: pal.ink3),
              const SizedBox(width: 2),
              Text(
                _fmtStopDuration(durationSeconds),
                style: TextStyle(
                  fontSize: 9,
                  fontWeight: FontWeight.w600,
                  color: pal.ink3,
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: 3),
        if (isActive)
          Text(
            'RUNNING',
            style: TextStyle(
              fontSize: 8,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.6,
              color: pal.copperInk,
            ),
          )
        else if (isNext)
          Text(
            'UP NEXT',
            style: TextStyle(
              fontSize: 8,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.6,
              color: pal.copperInk.withValues(alpha: 0.85),
            ),
          ),
      ],
    );
  }

  /// Compact per-protocol duration label for a route stop: "45s", "5m", "5m 30s".
  String _fmtStopDuration(int seconds) {
    final m = seconds ~/ 60;
    final s = seconds % 60;
    if (m == 0) return '${s}s';
    return s == 0 ? '${m}m' : '${m}m ${s}s';
  }

  /// The connecting track segment between two stations. Sits at dot height.
  /// When [delaySeconds] > 0 (a Protocol Plus break), shows the break time as
  /// minutes and seconds above the line, e.g. "1m 30s". When [active] is true the
  /// break on THIS segment is happening right now, so [countdown] (the live
  /// remaining time) is shown instead and the line is accented.
  Widget _routeTrack({
    required bool done,
    int delaySeconds = 0,
    bool active = false,
    int? countdown,
  }) {
    final line = AnimatedContainer(
      duration: const Duration(milliseconds: 250),
      width: 26,
      height: active ? 4 : 3,
      decoration: BoxDecoration(
        color: done
            ? pal.copperInk.withValues(alpha: 0.55)
            : active
                ? pal.copperInk
                : pal.line,
        borderRadius: BorderRadius.circular(3),
      ),
    );

    // Live break on this segment Ã¢â€ â€™ show the counting-down remaining time.
    if (active) {
      final secs = (countdown ?? 0) > 0 ? _formatBreak(countdown!) : '';
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            secs,
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w900,
              color: pal.copperInk,
            ),
          ),
          const SizedBox(height: 2),
          line,
        ],
      );
    }

    // No break time Ã¢â€ â€™ keep the bare line vertically centered on the ~26-30px dot.
    if (delaySeconds <= 0) {
      return Padding(
        padding: const EdgeInsets.only(top: 13),
        child: line,
      );
    }

    // Break time label sits on the connector, aligned to the dot's center.
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          _formatBreak(delaySeconds),
          style: TextStyle(
            fontSize: 9,
            fontWeight: FontWeight.w700,
            color: pal.ink3,
          ),
        ),
        const SizedBox(height: 2),
        line,
      ],
    );
  }

  /// A prominent banner shown while a Plus device is between protocols: the
  /// break is counting down and the next protocol is named. Replaces the old
  /// "value only" hint (B-32) with the live countdown UI requested in B-24.
  Widget _buildBreakBanner({
    required String nextName,
    required int remaining,
  }) {
    final counting = remaining > 0;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: pal.copperInk.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: pal.copperInk.withValues(alpha: 0.35),
        ),
      ),
      child: Row(
        children: [
          Icon(
            counting ? Icons.pause_circle_filled_rounded : Icons.sync_rounded,
            size: 18,
            color: pal.copperInk,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  counting ? 'BREAK' : 'SWITCHING',
                  style: TextStyle(
                    fontSize: 9,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 0.8,
                    color: pal.copperInk,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  counting ? 'Next: $nextName' : 'Starting $nextName',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: pal.ink,
                  ),
                ),
              ],
            ),
          ),
          if (counting) ...[
            const SizedBox(width: 8),
            Text(
              _formatBreak(remaining),
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w900,
                fontFeatures: const [FontFeature.tabularFigures()],
                color: pal.copperInk,
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// Format a Protocol Plus break as an informative "1m 30s" (or "45s" / "5m"),
  /// matching the per-protocol station duration labels.
  String _formatBreak(int seconds) => _fmtStopDuration(seconds);

  /// Red fault card Ã¢â‚¬â€ blocking firmware error (overcurrent / device fault).
  /// Mirrors the web live-session fault card (label + fault value + reason).
  Widget _buildFaultCard(DeviceTelemetry t) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.red.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.red, width: 1.5),
      ),
      child: Row(
        children: [
          const Icon(Icons.warning_amber_rounded, color: Colors.red, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  (t.faultLabel ?? 'Unit fault').toUpperCase(),
                  style: const TextStyle(
                    color: Colors.red,
                    fontWeight: FontWeight.w800,
                    fontSize: 12,
                    letterSpacing: 0.5,
                  ),
                ),
                if (t.faultValue != null)
                  Text(
                    'fv: ${t.faultValue}',
                    style: TextStyle(
                      color: Colors.red.shade700,
                      fontSize: 11,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                if (t.faultReason != null && t.faultReason!.isNotEmpty)
                  Text(
                    'fr: ${t.faultReason}',
                    style: TextStyle(
                      color: Colors.red.shade400,
                      fontSize: 10,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Orange warning banner Ã¢â‚¬â€ non-blocking (firmware keeps running). Mirrors the
  /// web warning copy for pad-disconnect / NTC-overheat.
  Widget _buildWarningBanner(DeviceTelemetry t) {
    final isPadDisconnect = t.isPadDisconnect;
    final label = isPadDisconnect ? 'Pad Not Connected' : 'Unit overheated';
    final icon =
        isPadDisconnect ? Icons.power_off_rounded : Icons.warning_amber_rounded;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.orange.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.orange.shade300),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, color: Colors.orange.shade800, size: 18),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              label,
              style: TextStyle(
                color: Colors.orange.shade800,
                fontWeight: FontWeight.w600,
                fontSize: 12,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Friendly labels for the firmware's short telemetry keys.
  ///
  /// Ã¢Å¡Â Ã¯Â¸Â BEST-EFFORT Ã¢â‚¬â€ these short keys are firmware-defined and are NOT
  /// documented in the app/web codebase. Confirm each meaning (and unit) with
  /// the firmware team and correct the mapping below; unknown keys fall back to
  /// the raw key so nothing is hidden.
  static const Map<String, ({String label, String? unit})> _telemetryLabels = {
    // Confirmed against a real frame; units still BEST-EFFORT (verify w/ firmware).
    'tp': (label: 'Temp', unit: '°C'),
    'c': (label: 'Current', unit: 'A'),
    'av': (label: 'Voltage', unit: 'V'),
    // `td` / `tl` meanings are NOT yet identified (both read 0 mid-session) Ã¢â‚¬â€
    // intentionally left unmapped so they render as raw keys, not mislabeled.
  };

  /// Generic live sensor readouts (temperature/voltage/current/Ã¢â‚¬Â¦). Field names
  /// are firmware-defined; known short keys are mapped to readable labels via
  /// [_telemetryLabels], unknown keys render as-is.
  Widget _buildSensorReadouts(Map<String, num> readouts) {
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      alignment: WrapAlignment.center,
      children: readouts.entries.map((e) {
        final mapped = _telemetryLabels[e.key.toLowerCase()];
        final label = mapped?.label ?? e.key;
        final unit = mapped?.unit;
        final valueText = unit != null ? '${e.value}$unit' : '${e.value}';
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: pal.copperInk.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            '$label: $valueText',
            style: TextStyle(
              color: pal.ink2,
              fontSize: 11,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        );
      }).toList(),
    );
  }

  /// Wrap [child] in a [SingleChildScrollView] only when [scrollable]; otherwise
  /// return it as-is (so it sizes to its content in the vertical list).
  Widget _maybeScroll({required bool scrollable, required Widget child}) {
    return scrollable ? SingleChildScrollView(child: child) : child;
  }

  /// Builds the ring's arcs for a Protocol Plus run: one per sub-protocol, with
  /// a break arc between consecutive stages.
  ///
  /// Returns empty for a plain protocol (and when the engine hasn't reported
  /// per-stage durations yet), which makes the ring fall back to its single
  /// continuous arc. Durations are the ENGINE's, so the ring can't disagree with
  /// what the device is actually doing.
  List<_RingSegment> _plusRingSegments({
    required List<String> plusSequence,
    required List<int> plusDurations,
    required int breakSeconds,
  }) {
    if (plusSequence.length < 2) return const [];
    // Without real per-stage durations the arcs would be a guess Ã¢â‚¬â€ better one
    // honest arc than a sequence drawn to the wrong proportions.
    if (plusDurations.length != plusSequence.length) return const [];

    final out = <_RingSegment>[];
    for (var i = 0; i < plusSequence.length; i++) {
      out.add(_RingSegment(plusDurations[i].toDouble()));
      if (i < plusSequence.length - 1 && breakSeconds > 0) {
        out.add(_RingSegment(breakSeconds.toDouble(), isBreak: true));
      }
    }
    return out;
  }

  /// Maps the engine's sub-protocol index onto the segment list, which has a
  /// break interleaved after every stage but the last.
  int _plusRingActiveIndex({
    required int sequenceLength,
    required int plusIndex,
    required bool onBreak,
  }) {
    if (sequenceLength < 2) return -1;
    final stage = plusIndex.clamp(0, sequenceLength - 1);
    // Stage k sits at segment 2k; the break that follows it at 2k + 1.
    return onBreak ? stage * 2 + 1 : stage * 2;
  }

  /// Whether this device's link is currently considered lost.
  ///
  /// Drives BOTH the red `SCAN` pill ([_lcLinkPill]) and the "Bluetooth link
  /// lost" strip ([_lcBleWarn]) — so anything that makes this return false
  /// hides both at once.
  ///
  /// Derived from the LIVE connection-state provider, not from
  /// `_armOutOfRangeWarning`'s grace timer or the dialog's device id: both of
  /// those clear themselves ~12s into an outage that is still ongoing, which
  /// used to make the warning vanish while the countdown kept running. Reading
  /// the provider also keeps this in agreement with the per-device buttons.
  ///
  /// Note the `isReconnectSuppressed` gate below only works because
  /// `SessionEngine.loadSession` now lifts that flag for the run's devices.
  /// Suppression is app-scoped and set for every device at every session end,
  /// so without that it stayed true forever and silently disabled this warning
  /// for every session after the first.
  bool _isLinkLost(String deviceId, SessionStatus status) {
    final live =
        status == SessionStatus.running || status == SessionStatus.paused;
    if (!live) return false;
    if (widget.remoteView || widget.transport != 'ble') return false;

    // LIVE connection state, not the popup's grace timer. The timer removes
    // itself the moment it fires, and the dialog clears its device id as soon
    // as it is dismissed Ã¢â‚¬â€ deriving the banner from either made the warning
    // disappear ~12s into an outage that was still ongoing, leaving a silently
    // running countdown. This also puts the pill in agreement with the
    // per-device buttons, which already read this provider.
    final connected = ref.watch(bleDeviceStatusProvider(deviceId)) ==
        BleConnectionStatus.connected;
    if (connected) return false;

    // Deliberate drops are not faults: an in-app stop/disconnect, the
    // connector's own mid-write recovery, or Wi-Fi provisioning (the firmware
    // ALWAYS drops BLE when it accepts credentials Ã¢â‚¬â€ that's the flow working).
    if (ref.read(bleRepositoryProvider).isReconnectSuppressed(deviceId)) {
      return false;
    }
    if (ref.watch(bleProvisioningIdsProvider).contains(deviceId)) return false;

    return true;
  }

  /// The spec's `liveCard` header: `{device}` with the protocol as a quiet
  /// suffix, and the `LINKED` / `SCAN` link pill on the right.
  Widget _lcHeader({
    required String deviceId,
    required String deviceLabel,
    required String protocolName,
    required SessionStatus status,
    String? who,
  }) {
    // Keyed by ID, not the display label â€” `_outOfRangeTimers` is keyed by the
    // device id, and a label lookup would silently never match.
    final lost = _isLinkLost(deviceId, status);
    // Remote/WiFi sessions have no BLE link to lose, so the pill would be
    // meaningless there â€” show it only where it means something.
    final showPill = !widget.remoteView && widget.transport != 'wifi';
    return Row(
      children: [
        Expanded(
          // v7 leads with the person, then what's running. The unit's name
          // stays on a second line; with no person known here (a run started
          // on another device) it leads instead.
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text.rich(
                TextSpan(children: [
                  TextSpan(
                    text: who ?? deviceLabel,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                      color: pal.ink,
                    ),
                  ),
                  if (protocolName.trim().isNotEmpty)
                    TextSpan(
                      text: '  $protocolName',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w400,
                        color: pal.ink3,
                      ),
                    ),
                ]),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              if (who != null)
                Text(
                  deviceLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: pal.ink3),
                ),
            ],
          ),
        ),
        if (showPill) ...[
          const SizedBox(width: 8),
          _lcLinkPill(deviceId: deviceId, lost: lost),
        ],
      ],
    );
  }

  /// The link pill: `LINKED` when connected, and while the unit is gone a
  /// tappable `SCAN` (? `SCANNINGâ€¦` while an attempt is in flight) that kicks
  /// off a targeted rescan for THIS device on top of the automatic background
  /// reconnect.
  Widget _lcLinkPill({required String deviceId, required bool lost}) {
    final scanning = _rescanningDeviceIds.contains(deviceId);
    final label = !lost
        ? 'LINKED'
        : scanning
            ? 'SCANNING'
            : 'SCAN';
    final pill = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: lost ? pal.lowSoft : pal.goodSoft,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (lost) ...[
            scanning
                ? SizedBox(
                    width: 9,
                    height: 9,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.6,
                      valueColor: AlwaysStoppedAnimation<Color>(pal.low),
                    ),
                  )
                : Icon(Icons.bluetooth_searching_rounded,
                    size: 11, color: pal.low),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w800,
              color: lost ? pal.low : pal.good,
            ),
          ),
        ],
      ),
    );

    if (!lost) return pill;
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: scanning ? null : () => unawaited(_rescanDevice(deviceId)),
        child: pill,
      ),
    );
  }

  /// Manual reconnect for one device, triggered from the live card's `SCAN`
  /// pill. Delegates to [AutoConnectManager], which is scan-then-connect Ã¢â‚¬â€ the
  /// only form that works on iOS, where `remoteId` is an opaque per-install
  /// UUID rather than a MAC and you can only connect to a peripheral the scan
  /// actually discovered.
  ///
  /// The `SCANNINGÃ¢â‚¬Â¦` label is held for a bounded window rather than until the
  /// connect resolves: the manager owns the actual attempt, and the pill flips
  /// back to `LINKED` on its own the moment the connection state says so.
  Future<void> _rescanDevice(String deviceId) async {
    if (_rescanningDeviceIds.contains(deviceId)) return;
    setState(() => _rescanningDeviceIds.add(deviceId));
    try {
      // A device that was ever force-stopped is barred from the connector's own
      // reconnect loop (`suppressReconnect` pins attempts at the max and is
      // otherwise cleared only by an explicit connect). Lift that first, or the
      // tap does nothing for exactly the devices that most need it.
      ref.read(bleRepositoryProvider).clearReconnectSuppression(deviceId);
      ref.read(autoConnectManagerProvider).requestReconnect(deviceId);
      await Future<void>.delayed(_kRescanFeedback);
    } catch (e) {
      appLogger.w('Session: manual rescan of $deviceId failed: $e');
    } finally {
      if (mounted) {
        setState(() => _rescanningDeviceIds.remove(deviceId));
      } else {
        _rescanningDeviceIds.remove(deviceId);
      }
    }
  }

  /// `.blewarn` â€” the spec's warning strip (app.js:1327).
  Widget _lcBleWarn() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
      decoration: BoxDecoration(
        color: pal.lowSoft,
        borderRadius: BorderRadius.circular(HwRadius.sm),
      ),
      child: Text(
        '"Bluetooth link lost” the unit may keep running its current cycle '
        'on its own until it finishes or is powered off.',
        style: TextStyle(fontSize: 11, height: 1.45, color: pal.low),
      ),
    );
  }

  // -- UI handoff `liveCard` parts (app.js:1342-1352) ------------------------

  static String _mmss(Duration d) {
    final s = d.inSeconds < 0 ? 0 : d.inSeconds;
    return '${(s ~/ 60).toString().padLeft(2, '0')}:'
        '${(s % 60).toString().padLeft(2, '0')}';
  }

  /// `.lc-stackname` + `.lc-cyclesub` â€” the stack's name and where you are in
  /// it. These sit ABOVE the ring in the spec (app.js:1329), which is where the
  /// sequence context belongs; only the current stage name goes below.
  Widget _lcStackHeader({
    required String plusName,
    required String protocolName,
    required List<String> plusSequence,
    required int plusIndex,
    required bool plusOnBreak,
    required bool paused,
  }) {
    final isPlus = plusSequence.length >= 2;
    final title =
        isPlus && plusName.trim().isNotEmpty ? plusName : protocolName;
    String? sub;
    if (isPlus) {
      final next =
          plusSequence[(plusIndex + 1).clamp(0, plusSequence.length - 1)];
      sub = paused
          ? 'paused'
          : plusOnBreak
              ? 'Break next: $next'
              : 'Stage ${plusIndex + 1} of ${plusSequence.length}';
    } else if (paused) {
      sub = 'paused';
    }
    if (title.trim().isEmpty && sub == null) return const SizedBox.shrink();

    return Column(
      children: [
        if (title.trim().isNotEmpty)
          Text(
            title,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w700,
              height: 1.2,
              color: pal.ink,
            ),
          ),
        if (sub != null) ...[
          const SizedBox(height: 2),
          Text(
            sub,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12, color: pal.ink2),
          ),
        ],
      ],
    );
  }

  /// Trigger a "Restart this stage" request for [deviceId]/[stageLabel],
  /// with toast feedback at every step and a brief inline-spinner lock
  /// (via [_restartingStageDeviceIds]) so a slow request can't be tapped
  /// twice. The actual device write happens asynchronously off the
  /// START_PROTOCOL socket event this triggers (see
  /// [ProtocolPlusController.restartCurrentProtocol]) — this toast only
  /// confirms the server accepted the request, not that the firmware has
  /// finished restarting.
  /// Devices with a Locate chime in flight, so the pill can't be spammed.
  final Set<String> _locatingDeviceIds = {};

  /// Plays the unit's chime so the practitioner can find it — the same
  /// command the Devices screens send: over Bluetooth for a BLE run (the
  /// firmware handles it alongside a running protocol), over the server's
  /// MQTT bridge for a WiFi unit.
  Future<void> _locateDevice(String deviceId, String label) async {
    if (_locatingDeviceIds.contains(deviceId)) return;
    setState(() => _locatingDeviceIds.add(deviceId));
    final messenger = ScaffoldMessenger.of(context);
    messenger
      ..clearSnackBars()
      ..showSnackBar(SnackBar(
        content: Text('Locating $label: listen for the chime'),
        duration: const Duration(seconds: 2),
      ));
    try {
      final repo = ref.read(deviceRepositoryProvider);
      if (widget.transport == 'wifi') {
        await repo.locateDeviceViaMqtt(deviceId, beeping: true);
      } else {
        await repo.locateDeviceViaBle(deviceId, beeping: true);
      }
    } catch (e) {
      if (mounted) {
        messenger
          ..clearSnackBars()
          ..showSnackBar(SnackBar(content: Text('Locate failed: $e')));
      }
    } finally {
      // Hold the pill briefly so one tap reads as one chime.
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      if (mounted) {
        setState(() => _locatingDeviceIds.remove(deviceId));
      } else {
        _locatingDeviceIds.remove(deviceId);
      }
    }
  }

  Future<void> _restartStage(String deviceId, String stageLabel) async {
    if (_restartingStageDeviceIds.contains(deviceId)) return;
    setState(() => _restartingStageDeviceIds.add(deviceId));
    final messenger = ScaffoldMessenger.of(context);
    messenger
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Row(
            children: [
              const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: Colors.white,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(child: Text('Restarting $stageLabel…')),
            ],
          ),
          duration: const Duration(seconds: 6),
        ),
      );
    bool ok = false;
    try {
      ok = await ref
          .read(protocolPlusControllerProvider)
          .restartCurrentProtocol(deviceId);
    } finally {
      if (mounted) setState(() => _restartingStageDeviceIds.remove(deviceId));
    }
    if (!mounted) return;
    messenger
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Row(
            children: [
              Icon(
                ok ? Icons.check_circle_rounded : Icons.error_outline_rounded,
                color: Colors.white,
                size: 18,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  ok
                      ? '$stageLabel restarted'
                      : 'Could not restart $stageLabel — try again',
                ),
              ),
            ],
          ),
          backgroundColor: ok ? null : Colors.red.shade700,
          duration: const Duration(seconds: 3),
        ),
      );
  }

  /// `.lc-active` â€” 22px/800 copper, the running stage's name only. For a
  /// Protocol Plus device, carries the "Restart this stage" affordance right
  /// under the name it belongs to (not up in the stack header, not down by
  /// the elapsed/progress row) — see [onRestart].
  Widget _lcActiveName({
    required List<String> plusSequence,
    required int plusIndex,
    required bool plusOnBreak,
    required String protocolName,
    required Color gc,
    // Restart only ever applies to the ACTIVE sub-protocol of a real Plus
    // sequence (plusSequence.length > 1) — never during a break (nothing is
    // running to restart) and never for a plain, non-Plus protocol.
    VoidCallback? onRestart,
    bool restartEnabled = false,
    bool restarting = false,
    // Locate sits right after Restart, on every device card.
    VoidCallback? onLocate,
    String locateLabel = 'Locate',
    bool locating = false,
  }) {
    final isPlus = plusSequence.length > 1;
    final name = !isPlus
        ? protocolName
        : plusOnBreak
            ? 'Break'
            : plusSequence[plusIndex.clamp(0, plusSequence.length - 1)];

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final nameText = Text(
      name,
      textAlign: TextAlign.center,
      style: TextStyle(
        fontSize: 18,
        fontWeight: FontWeight.w700,
        height: 1.2,
        color: plusOnBreak
            ? (isDark ? const Color(0xFF8FB4C2) : _kBreakColor)
            : pal.ink,
      ),
    );

    final showRestart = isPlus && !plusOnBreak && onRestart != null;
    final fg = isDark ? const Color(0xFFE7D3C0) : pal.ink2;

    // `.v5l-restart` — an outlined pill, quiet next to the round controls.
    Widget pill({
      required Widget icon,
      required String label,
      required bool enabled,
      required VoidCallback? onTap,
    }) {
      return Opacity(
        opacity: enabled ? 1 : .5,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: enabled ? onTap : null,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Center(
              widthFactor: 1,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: isDark
                        ? const Color.fromRGBO(192, 157, 132, .3)
                        : pal.line,
                    width: 1.5,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    icon,
                    const SizedBox(width: 6),
                    // Never cut short: a label too long for its half of
                    // the row wraps onto a second line inside the pill.
                    Flexible(
                      child: Text(
                        label,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          height: 1.25,
                          color: fg,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    Widget spinner() => SizedBox(
          width: 14,
          height: 14,
          child: CircularProgressIndicator(strokeWidth: 2, color: fg),
        );

    final actions = <Widget>[
      if (showRestart)
        pill(
          icon: restarting
              ? spinner()
              : Icon(Icons.replay_rounded, size: 16, color: fg),
          label: restarting ? 'Restarting…' : 'Restart this stage',
          enabled: restartEnabled && !restarting,
          onTap: onRestart,
        ),
      if (onLocate != null)
        pill(
          icon: locating
              ? spinner()
              : Icon(Icons.my_location_rounded, size: 16, color: fg),
          label: locateLabel,
          enabled: !locating,
          onTap: onLocate,
        ),
    ];

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (name.trim().isNotEmpty) nameText,
        if (actions.isNotEmpty) ...[
          const SizedBox(height: 8),
          // Side by side, always: each pill may narrow, and a long label
          // (e.g. a long device name on Locate) wraps inside its pill.
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              for (var i = 0; i < actions.length; i++) ...[
                if (i > 0) const SizedBox(width: 8),
                Flexible(child: actions[i]),
              ],
            ],
          ),
        ],
      ],
    );
  }

  /// `.lc-steps` â€” every stage and break as a chip with its duration, the
  /// current one highlighted and completed ones dimmed.
  Widget _lcSteps({
    required List<String> plusSequence,
    required List<int> plusDurations,
    required int breakSeconds,
    required int plusIndex,
    required bool plusOnBreak,
    required Color gc,
  }) {
    final segments = _plusRingSegments(
      plusSequence: plusSequence,
      plusDurations: plusDurations,
      breakSeconds: breakSeconds,
    );
    // Without real durations the ring falls back to one arc; the strip does the
    // same rather than inventing per-stage times.
    if (segments.isEmpty) return const SizedBox.shrink();
    final activeIdx = _plusRingActiveIndex(
      sequenceLength: plusSequence.length,
      plusIndex: plusIndex,
      onBreak: plusOnBreak,
    );
    final isDark = Theme.of(context).brightness == Brightness.dark;

    // `.v5l-chips`: every stage and break as a chip (name over duration),
    // joined by arrows that turn copper once passed. The current chip is
    // filled; breaks carry their own blue.
    Widget chip(int i) {
      final seg = segments[i];
      final active = i == activeIdx;
      final label = seg.isBreak ? 'Break' : plusSequence[i ~/ 2];
      final dur = Duration(seconds: seg.seconds.round());

      final Color fg;
      final Color bg;
      final Color border;
      if (seg.isBreak) {
        if (active) {
          fg = Colors.white;
          bg = _kBreakColor;
          border = _kBreakColor;
        } else {
          fg = isDark ? const Color(0xFF8FB4C2) : _kBreakColor;
          bg = _kBreakColor.withValues(alpha: isDark ? .18 : .1);
          border = _kBreakColor.withValues(alpha: .3);
        }
      } else if (active) {
        fg = Colors.white;
        bg = gc;
        border = gc;
      } else {
        fg = isDark ? const Color(0xFFE2E8F0) : const Color(0xFF475569);
        bg = isDark ? const Color(0xFF2A1F16) : Colors.white;
        border = isDark
            ? const Color.fromRGBO(192, 157, 132, .25)
            : const Color(0xFFE2E8F0);
      }

      return AnimatedOpacity(
        duration: const Duration(milliseconds: 280),
        opacity: i < activeIdx ? .5 : 1,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 280),
          padding: HwTablet.of(context)
              ? const EdgeInsets.symmetric(horizontal: 9, vertical: 5)
              : const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: border),
            boxShadow: active && !seg.isBreak
                ? const [
                    BoxShadow(
                      color: Color.fromRGBO(198, 158, 131, .35),
                      spreadRadius: 2,
                    ),
                  ]
                : null,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  height: 1.2,
                  fontWeight: FontWeight.w700,
                  color: fg,
                ),
              ),
              const SizedBox(height: 1),
              Text(
                seg.isBreak ? '${dur.inSeconds}s' : _mmss(dur),
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: fg.withValues(alpha: .8),
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
      );
    }

    Widget arrow(bool done) => Icon(
          Icons.arrow_forward_rounded,
          size: 14,
          color: done
              ? (isDark ? LiveTones.copper : const Color(0xFFB27D5C))
              : (isDark ? const Color(0xFF4B5563) : const Color(0xFFC9B8A6)),
        );

    return Wrap(
      spacing: HwTablet.of(context) ? 3 : 4,
      runSpacing: HwTablet.of(context) ? 5 : 7,
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (var i = 0; i < segments.length; i++) ...[
          if (i > 0) arrow(i <= activeIdx),
          chip(i),
        ],
      ],
    );
  }

  /// `.ry-ses-legend` — 12×4 swatches, protocol copper and break blue.
  Widget _lcLegend(Color gc) {
    Widget item(Color c, String label) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 12,
              height: 4,
              decoration: BoxDecoration(
                color: c,
                borderRadius: BorderRadius.circular(99),
              ),
            ),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                color: pal.ink2,
              ),
            ),
          ],
        );
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        item(gc, 'Protocol'),
        const SizedBox(width: 16),
        item(_kBreakColor, 'Break'),
      ],
    );
  }

  /// `.ry-ses-lbar` — 6px, slate track, copper fill.
  Widget _lcBar(double progress, Color gc) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      height: 6,
      decoration: BoxDecoration(
        color: isDark
            ? const Color.fromRGBO(0, 0, 0, .4)
            : const Color(0xFFE2E8F0),
        borderRadius: BorderRadius.circular(99),
      ),
      clipBehavior: Clip.antiAlias,
      child: Align(
        alignment: Alignment.centerLeft,
        child: FractionallySizedBox(
          widthFactor: progress.clamp(0.0, 1.0),
          heightFactor: 1,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: gc,
              borderRadius: BorderRadius.circular(99),
            ),
          ),
        ),
      ),
    );
  }

  /// `m:ss` — the elapsed line reads "0:07 elapsed of 9:00 total".
  static String _mss(Duration d) {
    final s = d.inSeconds < 0 ? 0 : d.inSeconds;
    return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
  }

  /// `.ry-ses-lel` — 12px/600 in ink2.
  Widget _lcElapsed({required Duration elapsed, required Duration total}) {
    return Text(
      '${_mss(elapsed)} elapsed of ${_mss(total)} total',
      textAlign: TextAlign.center,
      style: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w600,
        color: pal.ink2,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
  }

  /// Pad state → how its mark in the dial is tinted. The colours themselves
  /// are resolved exactly as before (backend feed / live telemetry): red is
  /// the heating tone, blue the cooling one, and a neutral pad rests copper.
  PadTone _padTone(Color c) {
    if (c == Colors.red) return PadTone.sun;
    if (c == Colors.blue) return PadTone.moon;
    return PadTone.rest;
  }

  Widget _buildDeviceSessionCard({
    required String id,
    required String label,
    required String protocolName,
    required TimerState timer,
    required SessionStatus status,
    required int totalCycles,
    required int padCycleIdx,
    required Color moonColor,
    required Color sunColor,
    required SessionEngine ctrl,
    int? backendRemainingSeconds,
    int? backendTotalSeconds,
    // Correct whole-sequence remaining right after a restart — see
    // SessionEngineState.protocolPlusRestartRemainingByDevice. Null except
    // for the brief window until the backend feed's own remainingSeconds
    // reflects the restart correctly.
    int? restartRemainingSeconds,
    DeviceTelemetry? telemetry,
    bool isProtocolPlusDevice = false,
    List<String> plusSequence = const [],
    List<int> plusDurations = const [],
    String plusName = '',
    int plusIndex = 0,
    int plusDelaySeconds = 0,
    bool plusOnBreak = false,
    int plusBreakRemaining = 0,

    /// Seconds this device has spent idle on breaks between stacked protocols.
    /// Added back onto the backend countdown, which is pure wall-clock and
    /// would otherwise deduct that dead time from the treatment.
    int plusBreakHoldSeconds = 0,
    // Horizontal pager gives each card a fixed height, so its content scrolls
    // within (true). In the vertical list the outer ListView scrolls, so the
    // card must size to its content instead (false).
    bool scrollable = true,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cardColor = isDark ? pal.card : Colors.white;

    // Live telemetry (deviceÃ¢â€ â€™app) takes precedence over the cycle-derived pad
    // colors when present Ã¢â‚¬â€ the firmware's actual thermode state is authoritative.
    final effectiveMoonColor = (telemetry?.moon != null)
        ? _webMoonPadColor(telemetry!.moon)
        : moonColor;
    final effectiveSunColor =
        (telemetry?.sun != null) ? _webSunPadColor(telemetry!.sun) : sunColor;
    final isFault = telemetry?.isFault ?? false;
    final isWarning = telemetry?.isWarning ?? false;

    // Backend timer is the single source of truth (matches the web): the web
    // renders the feed's per-device remainingSeconds/totalSeconds verbatim and
    // has no special Protocol Plus path. The backend now runs ONE continuous
    // whole-sequence clock for Plus too Ã¢â‚¬â€ deviceStartTime is set once at session
    // start and is no longer reset on a sub-protocol switch Ã¢â‚¬â€ so its
    // `remainingSeconds` is already a smooth, monotonic countdown over the entire
    // sequence (the old "timer restarts on each switch" bug is fixed server-side).
    // So trust the backend for Plus devices as well; fall back to the local
    // engine timer only until the first backend value arrives. The break banner /
    // sequence tracker continue to use the local engine state.
    //
    // EXCEPT once this device is terminal locally. The feed is polled once a
    // second and the server takes a moment to close the run, so a device the
    // user just stopped on the hardware would otherwise keep counting down for
    // another beat or two after the app already knows it stopped.
    final deviceTerminal =
        status == SessionStatus.stopped || status == SessionStatus.completed;
    final useBackendTimer = !deviceTerminal &&
        backendRemainingSeconds != null &&
        backendRemainingSeconds >= 0;
    // Give back the time this device spent idle BETWEEN stacked protocols. The
    // backend countdown runs off a single wall-clock start time and cannot know
    // the unit was waiting for its next sub-protocol, so every break â€” and above
    // all one stretched by a BLE outage, where the switch can't be delivered
    // until the unit is back â€” was silently deducted from the treatment. That is
    // what drove the display to 00:00 while the device kept running for minutes.
    // The local engine timer already discounts breaks, so this applies only to
    // the backend value.
    // Only disconnected BLE devices need break-hold compensation. When the
    // device stays connected, the user expects the countdown to keep moving
    // through the planned break instead of being held/fluctuating around a
    // latched value.
    final bleConnected = widget.remoteView || widget.transport != 'ble'
        ? true
        : ref.watch(bleDeviceStatusProvider(id)) ==
            BleConnectionStatus.connected;
    // Freeze/tint ONLY applies once this Plus device is ACTUALLY on a break,
    // disconnected, AND that break has fully counted down to its own end â€”
    // a mid-protocol drop, or a disconnect that lands mid-break, must NOT
    // freeze anything yet: the break countdown keeps running/visible all the
    // way to 00:00 exactly as it would if the device were connected, since
    // the firmware keeps running its current sub-protocol on its own
    // regardless of the app's BLE link. Only once the break itself is
    // exhausted â€” the moment the next protocol would be sent but can't be
    // while the device is out of range â€” does everything freeze/pause
    // (mirrors SessionEngine.protocolPlusAwaitingReconnectByDevice, which the
    // same way only flips true once a device is on break, disconnected, AND
    // its break-remaining has hit zero).
    final plusBreakExhausted = plusBreakRemaining <= 0;
    final plusDisconnectedNotTerminal =
        plusOnBreak && plusBreakExhausted && !deviceTerminal && !bleConnected;
    // Drives only the VISUAL treatment (ring/label color + segment highlight);
    // identical to plusOnBreak in practice now, kept as a separate name so the
    // freeze-specific call sites below read clearly.
    final visualOnBreak = plusDisconnectedNotTerminal || plusOnBreak;
    final effectiveBreakHoldSeconds =
        plusDisconnectedNotTerminal ? plusBreakHoldSeconds : 0;
    var displayRemaining = useBackendTimer
        ? Duration(seconds: backendRemainingSeconds + effectiveBreakHoldSeconds)
        : timer.remaining;

    // Just-restarted device: the backend feed's remainingSeconds is briefly
    // WRONG right after a restart (it zeroes the whole-sequence wall clock
    // instead of rewinding it to just this stage, so it over-reports —
    // looking like the countdown jumped back to the very start). Prefer the
    // correct, reconstructed value for as long as the feed is still reporting
    // MORE time than that — the moment the feed drops to/below it, the feed
    // has caught up (or genuinely moved past it) and is trusted again as
    // normal. See SessionEngineState.protocolPlusRestartRemainingByDevice.
    if (restartRemainingSeconds != null &&
        restartRemainingSeconds < displayRemaining.inSeconds) {
      displayRemaining = Duration(seconds: restartRemainingSeconds);
    }

    // Freeze the visible countdown only for a break-time disconnect. When the
    // unit stays connected, or it's mid-protocol, the backend timer + break-
    // hold compensation continue to render live without latching. Captures
    // ONCE at the moment the freeze starts and holds that exact value â€” not a
    // high-water mark â€” so it stays perfectly in lockstep with the matching
    // `displayTotal` freeze below (both must move together, or "elapsed" =
    // total - remaining drifts).
    if (plusDisconnectedNotTerminal) {
      final held = _breakHeldRemainingByDevice[id];
      if (held == null) {
        _breakHeldRemainingByDevice[id] = displayRemaining;
      } else {
        displayRemaining = held;
      }
    } else {
      _breakHeldRemainingByDevice.remove(id);
    }

    // PAUSED holds the clock. The feed only freezes once the backend has
    // applied the pause, so between the button press and the server's
    // acknowledgement (and permanently, if that POST fails) the countdown kept
    // running while the device was already stopped. Latch the last value shown
    // before the pause and display that until the run resumes.
    if (status == SessionStatus.paused) {
      final held = _pausedRemainingByDevice[id];
      if (held == null) {
        _pausedRemainingByDevice[id] = displayRemaining;
      } else if (held < displayRemaining) {
        // The feed caught up and reports MORE time left than we froze at
        // (it rewinds to the elapsed-at-pause value) â€” trust the backend.
        _pausedRemainingByDevice[id] = displayRemaining;
      } else {
        displayRemaining = held;
      }
    } else {
      _pausedRemainingByDevice.remove(id);
    }
    final double displayProgress;
    if (useBackendTimer &&
        backendTotalSeconds != null &&
        backendTotalSeconds > 0) {
      // Derived from the (possibly pause- or break-held) remaining, so the ring
      // and bar stop exactly where the digits do. The break hold is added to the
      // TOTAL as well: it extends the run rather than rewinding it, and without
      // it a remaining greater than the total would clamp the ring to empty.
      final effectiveTotal = backendTotalSeconds + effectiveBreakHoldSeconds;
      displayProgress =
          (1 - displayRemaining.inSeconds / effectiveTotal).clamp(0.0, 1.0);
    } else {
      displayProgress = timer.progress;
    }
    // `--gc` â€” the spec drives the ring, bar, active-stage name and chips from
    // the protocol's GOAL colour, not a fixed accent (`goalColor(s.goal)`,
    // app.js:1314). So a Recovery run rings slate-blue, Calm teal, Vitality
    // green, Performance copper. Everything here was hardcoded copper before,
    // which is why every protocol looked identical.
    //
    // The goal is read off the protocol name: `GoalColor.of` matches on the goal
    // words ("Recovery", "Comfort", "Calm", "Vitality") that protocol names
    // already carry, and falls back to Performance copper.
    //
    // Via [_protocolAccentColor], which keeps the accent out of the break's blue
    // â€” a Plus stack re-resolves this per sub-protocol, so a Calm/Recovery stage
    // used to repaint the whole ring in the break colour mid-run.
    final gc = _protocolAccentColor(
      protocolName.isNotEmpty ? protocolName : plusName,
      pal,
    );

    // Whole-run total, for the spec's "MM:SS elapsed of MM:SS total" line. The
    // backend total wins when we're following its clock; otherwise read the
    // local timer's own total.
    //
    // This used to back-compute the total as
    // `remaining / (1 - progress)`. `progress` is clamped to [0, 1], so the
    // moment a local-timer run reached its end the divisor became 0 â€” giving
    // Infinity (or NaN once `remaining` had also hit 0) and throwing
    // "Unsupported operation: Infinity or NaN toInt" out of `round()`, mid-build
    // of the device card. [TimerState] already carries `totalDuration`, which is
    // exactly what that expression was trying to reconstruct.
    var displayTotal = (useBackendTimer &&
            backendTotalSeconds != null &&
            backendTotalSeconds > 0)
        ? Duration(seconds: backendTotalSeconds + effectiveBreakHoldSeconds)
        : (timer.totalDuration > Duration.zero
            ? timer.totalDuration
            : timer.remaining);

    // Freeze the total in lockstep with `displayRemaining` above â€” otherwise
    // the ever-growing break-hold compensation keeps inflating this value
    // while disconnected, and "elapsed" (= total - remaining) and the ring's
    // arc both keep climbing even though the countdown itself is frozen.
    if (plusDisconnectedNotTerminal) {
      final held = _breakHeldTotalByDevice[id];
      if (held == null) {
        _breakHeldTotalByDevice[id] = displayTotal;
      } else {
        displayTotal = held;
      }
    } else {
      _breakHeldTotalByDevice.remove(id);
    }

    // Same latch for a PAUSE, in lockstep with `_pausedRemainingByDevice` above.
    // Without it the ring kept filling for the whole pause: the countdown digits
    // were frozen but the total was not, so `elapsed = total - remaining` (and
    // the arc drawn from it) climbed a second per second while nothing was
    // running. Under server-side pause a break can be held indefinitely, so this
    // was unbounded.
    if (status == SessionStatus.paused) {
      final held = _pausedTotalByDevice[id];
      if (held == null) {
        _pausedTotalByDevice[id] = displayTotal;
      } else if (held > displayTotal) {
        // The feed caught up and reports a SMALLER total than we latched â€” trust
        // it, exactly as the remaining latch does in the mirror-image case.
        _pausedTotalByDevice[id] = displayTotal;
      } else {
        displayTotal = held;
      }
    } else {
      _pausedTotalByDevice.remove(id);
    }

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 4),
      padding: const EdgeInsets.fromLTRB(18, 20, 18, 18),
      // Clips the dial's ripples at the card edge, as the prototype's
      // `overflow: hidden` does.
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: isDark ? LiveTones.cardBg(true) : cardColor,
        borderRadius: BorderRadius.circular(28),
        // Web parity: red border on fault, orange on warning, default otherwise.
        border: Border.all(
          color: isFault
              ? Colors.red
              : isWarning
                  ? Colors.orange
                  : LiveTones.cardBorder,
          width: 2,
        ),
        boxShadow: [
          isDark
              ? const BoxShadow(
                  color: Color.fromRGBO(192, 157, 132, .45),
                  blurRadius: 32,
                  spreadRadius: -6,
                )
              : const BoxShadow(
                  color: Color.fromRGBO(192, 157, 132, .4),
                  blurRadius: 28,
                  spreadRadius: -8,
                  offset: Offset(0, 8),
                ),
        ],
      ),
      // In the pager each card has a fixed height, so make its content scroll
      // within (Plus devices add a progress card, and small screens may not fit
      // the ring + status + controls). In the vertical list the page scrolls, so
      // the card sizes to its content instead.
      child: _maybeScroll(
        scrollable: scrollable,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // The spec's `liveCard` header (app.js:1324): device on the left
            // with the protocol as a quiet suffix, link state as a pill on the
            // right â€” replacing the bare centred label this card used to show.
            _lcHeader(
              deviceId: id,
              deviceLabel: label,
              protocolName: protocolName,
              who: _calmWho(ctrl),
              status: status,
            ),
            // `.blewarn` â€” the spec's explicit warning that the unit may keep
            // running its own cycle after the link drops (app.js:1327). This is
            // a real hardware behaviour, not a cosmetic banner.
            if (_isLinkLost(id, status)) ...[
              const SizedBox(height: 8),
              _lcBleWarn(),
            ],
            // FAULT card (red) / WARNING banner (orange) Ã¢â‚¬â€ deviceÃ¢â€ â€™app telemetry,
            // mirroring the web live-session card. Fault supersedes warning.
            if (isFault) ...[
              const SizedBox(height: 10),
              _buildFaultCard(telemetry!),
            ] else if (isWarning) ...[
              const SizedBox(height: 10),
              _buildWarningBanner(telemetry!),
            ],
            // `.lc-stackname` + `.lc-cyclesub` above the ring. This replaces the
            // old `_buildProtocolPlusSequence` progress card: the spec shows the
            // sequence as the chip strip BELOW the ring, so keeping both would
            // state the same thing twice in two different visual languages.
            const SizedBox(height: 8),
            _lcStackHeader(
              plusName: plusName,
              protocolName: protocolName,
              plusSequence: plusSequence,
              plusIndex: plusIndex,
              plusOnBreak: visualOnBreak,
              paused: status == SessionStatus.paused,
            ),
            // The protocol name is no longer repeated here â€” `_lcHeader` shows
            // it beside the device, and `.lc-active` shows the running stage.
            // 40px clears the dial's ripples (`.v5l .ry-ses-ltitle`).
            const SizedBox(height: 40),
            // No halo behind the ring either â€” this was a 26px blurred circle
            // shadow while running (the spec's `.lc-halo`). Removed together
            // with the arc glow so the ring reads as a clean, flat arc.
            //
            // Wrapped in [SmoothedCountdown] so the ring + digits tick a
            // steady 1s/s between backend polls instead of jumping by
            // whatever the poll's own timing happens to land on. `frozen`
            // covers every case where `displayRemaining` is ALREADY the
            // right value to show as-is (paused, Plus break-hold, terminal,
            // or the local-engine path, which is already smooth on its own)
            // â€” none of those freeze mechanisms are touched here, this only
            // decides whether to extrapolate BETWEEN the values they produce.
            SmoothedCountdown(
              remaining: displayRemaining,
              frozen: deviceTerminal ||
                  status == SessionStatus.paused ||
                  plusDisconnectedNotTerminal ||
                  !useBackendTimer,
              builder: (context, liveRemaining) {
                final liveProgress = (useBackendTimer &&
                        backendTotalSeconds != null &&
                        backendTotalSeconds > 0)
                    ? (1 -
                            liveRemaining.inSeconds /
                                (backendTotalSeconds +
                                    effectiveBreakHoldSeconds))
                        .clamp(0.0, 1.0)
                    : displayProgress;
                final liveElapsed = displayTotal - liveRemaining;
                _calmFeedAt[id] = DateTime.now();
                _calmFeed[id] = LiveCalmUnit(
                  unit: label,
                  remaining: liveRemaining,
                  progress: liveProgress,
                  paused: status == SessionStatus.paused,
                  stage: status == SessionStatus.paused
                      ? 'Paused'
                      : visualOnBreak
                          ? 'Resting between protocols'
                          : (plusSequence.length > 1
                              ? plusSequence[
                                  plusIndex.clamp(0, plusSequence.length - 1)]
                              : 'In progress'),
                  treatment:
                      plusName.isNotEmpty ? plusName : protocolName,
                );
                // No explicit crossAxisAlignment — Column defaults to center,
                // matching the OUTER card Column this content used to sit
                // directly inside (also unspecified/center). An earlier pass
                // wrapped this block in its own Column and left it at
                // `start`, which is what put the ring/bar/elapsed flush left
                // instead of centered in the card.
                return Column(
                  children: [
                    // The v6 dial: ripples, glow, the segmented ring with its
                    // continuous progress arc, the time and both pad marks.
                    LiveDial(
                      diameter: HwTablet.of(context) ? 196 : LiveDial.size,
                      timeSize: HwTablet.of(context) ? 34 : 46,
                      // The segmented ring, unchanged: every stage and break
                      // as its own arc in the protocol's goal colour / the
                      // break blue, completed stages filled, the active one
                      // filling as it runs.
                      ring: _TimerRing(
                        progress: liveProgress,
                        active: status == SessionStatus.running,
                        trackColor: pal.ringTrack,
                        accentColor: gc,
                        // Drives the active arc's growth.
                        elapsedSeconds:
                            (displayTotal - liveRemaining).inSeconds.toDouble(),
                        // A break knows its own progress exactly, from the
                        // engine's countdown.
                        activeFill: (plusOnBreak &&
                                plusDelaySeconds > 0 &&
                                plusBreakRemaining >= 0)
                            ? (1 - plusBreakRemaining / plusDelaySeconds)
                                .clamp(0.0, 1.0)
                            : null,
                        segments: _plusRingSegments(
                          plusSequence: plusSequence,
                          plusDurations: plusDurations,
                          breakSeconds: plusDelaySeconds,
                        ),
                        activeIndex: _plusRingActiveIndex(
                          sequenceLength: plusSequence.length,
                          plusIndex: plusIndex,
                          onBreak: visualOnBreak,
                        ),
                      ),
                      progress: liveProgress,
                      arcs: [
                        for (final seg in _plusRingSegments(
                          plusSequence: plusSequence,
                          plusDurations: plusDurations,
                          breakSeconds: plusDelaySeconds,
                        ))
                          (seconds: seg.seconds, isBreak: seg.isBreak),
                      ],
                      running: status == SessionStatus.running &&
                          !plusDisconnectedNotTerminal,
                      padsWorking: status == SessionStatus.running &&
                          !plusDisconnectedNotTerminal &&
                          !visualOnBreak,
                      onBreak: visualOnBreak,
                      // Paused drops the time to half strength (app.js:1336);
                      // a disconnected Plus device gets the same fade while
                      // it's frozen.
                      dimmed: status == SessionStatus.paused ||
                          plusDisconnectedNotTerminal,
                      time: liveRemaining.formatted,
                      moon: _padTone(effectiveMoonColor),
                      sun: _padTone(effectiveSunColor),
                    ),
                    // -- The UI handoff's `liveCard` block (app.js:1342-1352) --
                    // Active stage name, stage strip, progress bar,
                    // elapsed/total â€” all inside the same smoothed-value
                    // scope as the ring/digits above, so the bar and the
                    // "elapsed of total" text tick in lockstep with them
                    // instead of only refreshing on the next backend poll.
                    const SizedBox(height: 44),
                    _lcActiveName(
                      plusSequence: plusSequence,
                      plusIndex: plusIndex,
                      plusOnBreak: visualOnBreak,
                      protocolName: protocolName,
                      gc: gc,
                      restartEnabled: !widget.remoteView &&
                          status == SessionStatus.running &&
                          !visualOnBreak,
                      restarting: _restartingStageDeviceIds.contains(id),
                      onRestart: widget.remoteView
                          ? null
                          : () => unawaited(_restartStage(
                                id,
                                plusSequence.length > 1
                                    ? plusSequence[plusIndex.clamp(
                                        0, plusSequence.length - 1)]
                                    : protocolName,
                              )),
                      onLocate: () => unawaited(_locateDevice(id, label)),
                      locateLabel: 'Locate $label',
                      locating: _locatingDeviceIds.contains(id),
                    ),
                    if (plusSequence.length > 1) ...[
                      const SizedBox(height: 12),
                      _lcSteps(
                        plusSequence: plusSequence,
                        plusDurations: plusDurations,
                        breakSeconds: plusDelaySeconds,
                        plusIndex: plusIndex,
                        plusOnBreak: visualOnBreak,
                        gc: gc,
                      ),
                      const SizedBox(height: 10),
                      _lcLegend(gc),
                    ],
                    const SizedBox(height: 14),
                    _lcBar(liveProgress, gc),
                    const SizedBox(height: 8),
                    _lcElapsed(
                      elapsed: liveElapsed,
                      total: displayTotal,
                    ),
                  ],
                );
              },
            ),
            if (totalCycles > 0 && padCycleIdx >= 0) ...[
              const SizedBox(height: 4),
              Text(
                'Cycle ${padCycleIdx + 1}/$totalCycles',
                style: TextStyle(
                  color: pal.ink3,
                  fontSize: 12,
                ),
              ),
            ],
            // Live sensor readouts (temperature/voltage/current/Ã¢â‚¬Â¦) when the
            // firmware/backend includes them in the telemetry frame.
            // Commented out per request — diagnostic values not shown on the
            // session screen.
            // if (telemetry != null && telemetry.sensorReadouts.isNotEmpty) ...[
            //   const SizedBox(height: 10),
            //   _buildSensorReadouts(telemetry.sensorReadouts),
            // ],
            _buildPerDeviceControls(id, status, ctrl,
                isProtocolPlusDevice: isProtocolPlusDevice,
                plusOnBreak: plusOnBreak),
          ],
        ),
      ),
    );
  }

  Widget _buildPerDeviceControls(
    String deviceId,
    SessionStatus status,
    SessionEngine ctrl, {
    bool isProtocolPlusDevice = false,
    bool plusOnBreak = false,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    // REMOTE VIEW: drive the device over the cloud broker + backend instead of
    // the local engine. Resolve the live session for this run; if it's gone from
    // the feed there's nothing to control.
    final bool remote = widget.remoteView;
    active_session.ActiveSession? remoteSession;
    if (remote) {
      for (final x in ref.read(liveSessionsProvider)) {
        if (x.id == widget.backendSessionId) {
          remoteSession = x;
          break;
        }
      }
      if (remoteSession == null) return const SizedBox.shrink();
    }
    // A foreign BLE device can't be reached over the WiFi broker (no server-side
    // macAddress, no local bond), so per-device control routes through the
    // backend BY REGISTERED NAME Ã¢â‚¬â€ taken from the live feed, NOT the raw
    // bluetooth id. WiFi remote keeps using the broker.
    final isBleRemote = remote && widget.transport != 'wifi';
    active_session.LiveDeviceState? feedDev;
    if (remote) {
      for (final d in remoteSession!.liveDevices) {
        if (d.deviceId == deviceId) {
          feedDev = d;
          break;
        }
      }
    }
    final wifiRemote =
        (remote && !isBleRemote) ? ref.read(wifiRemoteControlProvider) : null;
    final sync = ref.read(sessionSyncServiceProvider);
    final backendId = widget.backendSessionId ?? '';

    void pauseFn() {
      if (!remote) {
        ctrl.pauseDevice(deviceId);
      } else if (isBleRemote) {
        unawaited(sync.pauseServerSessionDeviceByIdentity(backendId, deviceId,
            deviceName: feedDev?.deviceName, slotId: feedDev?.slotId));
      } else {
        wifiRemote!.pauseDevice(remoteSession!, deviceId);
      }
    }

    void resumeFn() {
      if (!remote) {
        ctrl.resumeDevice(deviceId);
      } else if (isBleRemote) {
        unawaited(sync.resumeServerSessionDeviceByIdentity(backendId, deviceId,
            deviceName: feedDev?.deviceName, slotId: feedDev?.slotId));
      } else {
        wifiRemote!.resumeDevice(remoteSession!, deviceId);
      }
    }

    void stopFn() {
      if (!remote) {
        ctrl.stopDevice(deviceId);
      } else if (isBleRemote) {
        unawaited(sync.stopServerSessionDeviceByIdentity(backendId, deviceId,
            deviceName: feedDev?.deviceName, slotId: feedDev?.slotId));
      } else {
        wifiRemote!.stopDevice(remoteSession!, deviceId);
      }
    }

    // While an OWN BLE device's link is down during a live run, its commands
    // can't reach it Ã¢â‚¬â€ keep the buttons visible but DISABLED (greyed); reconnect
    // happens silently. This gate is irrelevant for a REMOTE/foreign view (we
    // drive the backend, not a local BLE link) and for WiFi (commands go over
    // MQTT), so it applies only to an own BLE run.
    final isLive =
        status == SessionStatus.running || status == SessionStatus.paused;
    final disconnected = !remote &&
        widget.transport == 'ble' &&
        isLive &&
        ref.watch(bleDeviceStatusProvider(deviceId)) !=
            BleConnectionStatus.connected;

    // Stop, Pause and Resume are all disabled together while the link is
    // down Ã¢â‚¬â€ same gate as blockPauseResume below. (stopDevice() itself still
    // has a disconnected-safe fallback that ends the run locally and frees
    // the device on the backend even without BLE, so this is a UI choice, not
    // a functional requirement.)
    final blockStop = disconnected;

    // Pause/resume DO need a live link (they are a BLE write to the unit), so
    // they stay gated on the connection.
    final blockPauseResume = disconnected;

    // `.ry-ses-lctl.v5s-lctl`: a hairline, then round Pause / Resume and Stop
    // with their captions. Same handlers and gates as before.
    final Widget controls;
    if (status == SessionStatus.running) {
      controls = Row(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LiveRoundButton(
            kind: RoundKind.pause,
            caption: 'Pause',
            semanticLabel: 'Pause',
            onTap: blockPauseResume ? null : pauseFn,
          ),
          const SizedBox(width: 34),
          LiveRoundButton(
            kind: RoundKind.stop,
            caption: 'Stop',
            semanticLabel: 'Stop',
            onTap: blockStop ? null : stopFn,
          ),
        ],
      );
    } else if (status == SessionStatus.paused) {
      controls = Row(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LiveRoundButton(
            kind: RoundKind.resume,
            caption: 'Resume',
            semanticLabel: 'Resume',
            onTap: blockPauseResume ? null : resumeFn,
          ),
          const SizedBox(width: 34),
          LiveRoundButton(
            kind: RoundKind.stop,
            caption: 'Stop',
            semanticLabel: 'Stop',
            onTap: blockStop ? null : stopFn,
          ),
        ],
      );
    } else {
      // Ready / stopped / completed: a quiet status line, nothing to press.
      controls = Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            color: _statusColor(status).withValues(alpha: .12),
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(
            _statusLabel(status),
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w800,
              color: _statusColor(status),
            ),
          ),
        ),
      );
    }

    return Container(
      margin: const EdgeInsets.only(top: 16),
      padding: const EdgeInsets.only(top: 16),
      decoration: BoxDecoration(
        border: Border(
          top: BorderSide(
            color: isDark
                ? const Color.fromRGBO(192, 157, 132, .2)
                : const Color.fromRGBO(220, 210, 196, .7),
          ),
        ),
      ),
      child: controls,
    );
  }

  /// REMOTE VIEW: session-wide Pause All / Resume All / Stop All for a foreign
  /// WiFi run, routed through the cloud broker + backend.
  /// Session-wide control card shown at the TOP of a live session: a device
  /// summary + Pause All / Resume All (toggles on status) + Stop All. Works for
  /// both local runs (drives the engine, whose state listener syncs pause/
  /// resume/stop to the backend so the web + other devices reflect it) and the
  /// web-synced remote view (routes through the cloud broker). [deviceCount] is
  /// the number of devices currently shown.
  Widget _buildTopControlCard(
    SessionStatus status,
    SessionEngine ctrl,
    List<active_session.ActiveSession> liveSessions,
    int deviceCount,
  ) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cardColor = isDark ? pal.card : Colors.white;
    final paused = status == SessionStatus.paused;
    final isWifi = widget.transport == 'wifi';
    // Pause/Resume only makes sense while the run is still live; once it has
    // completed/stopped the session can only be cleared via Stop All.
    final canPause =
        status == SessionStatus.running || status == SessionStatus.paused;

    // Remote (web-started) sessions route through the cloud broker; resolve the
    // live session to act on. If it's gone from the feed, hide the controls.
    active_session.ActiveSession? remoteSession;
    if (widget.remoteView) {
      for (final x in liveSessions) {
        if (x.id == widget.backendSessionId) {
          remoteSession = x;
          break;
        }
      }
      if (remoteSession == null) return const SizedBox.shrink();
    }
    // A foreign BLE session can't be reached over the WiFi broker (we aren't
    // bonded to its pads), so drive the backend session state directly: the
    // web + other clients reconcile, and on Stop All the backend drops the
    // session from the live feed (clearing the card). WiFi remote keeps using
    // the broker, which also writes the backend state.
    final isBleRemote = widget.remoteView && !isWifi;
    final wifiRemote = (widget.remoteView && isWifi)
        ? ref.read(wifiRemoteControlProvider)
        : null;
    final sync = ref.read(sessionSyncServiceProvider);
    final backendId = widget.backendSessionId;

    void onPauseResume() {
      if (!widget.remoteView) {
        if (paused) {
          ctrl.resume();
        } else {
          ctrl.pause();
        }
        return;
      }
      if (isBleRemote) {
        if (backendId == null) return;
        unawaited(paused
            ? sync.resumeServerSession(backendId)
            : sync.pauseServerSession(backendId));
      } else if (paused) {
        wifiRemote!.resume(remoteSession!);
      } else {
        wifiRemote!.pause(remoteSession!);
      }
    }

    final who = _calmWho(ctrl);
    Future<void> onStopAll() async {
      // v7 asks first when several units would stop. Nothing running (clearing
      // a finished web session) or one linked unit: straight through.
      if (stopAllNeedsConfirm(_stopAllUnits(who))) {
        final stop = await showStopAllSheet(
          context,
          read: () => _stopAllUnits(who),
        );
        // Kept running, or the session ended while the question was open.
        if (!stop || !mounted || _stopAllUnits(who).isEmpty) return;
      }
      if (!widget.remoteView) {
        ctrl.stop();
        return;
      }
      if (isBleRemote) {
        if (backendId != null) unawaited(sync.stopServerSession(backendId));
      } else {
        wifiRemote!.stop(remoteSession!);
      }
    }

    // The v6 "All devices" bar (`.ry-ses-allbar`): a copper badge, the device
    // count, and round Pause/Resume all + Stop all.
    final statusNote =
        status == SessionStatus.running ? '' : ' · ${_statusLabel(status)}';
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: isDark ? LiveTones.cardBg(true) : cardColor,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: LiveTones.cardBorder, width: 2),
        boxShadow: pal.shadow,
      ),
      child: Row(
        children: [
          Container(
            width: 32,
            height: 32,
            decoration: const BoxDecoration(
              shape: BoxShape.circle,
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Color(0xFFC9A788), Color(0xFFA9825F)],
              ),
            ),
            child: Icon(
              isWifi ? Icons.wifi_rounded : Icons.track_changes_rounded,
              size: 16,
              color: Colors.white,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              'All $deviceCount unit${deviceCount == 1 ? '' : 's'}'
                      '$statusNote'
                  .toUpperCase(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w800,
                letterSpacing: .88,
                color: pal.ink3,
              ),
            ),
          ),
          const SizedBox(width: 8),
          LiveRoundButton(
            kind: paused ? RoundKind.resume : RoundKind.pause,
            size: 48,
            semanticLabel: paused ? 'Resume all' : 'Pause all',
            onTap: canPause ? onPauseResume : null,
          ),
          const SizedBox(width: 10),
          LiveRoundButton(
            kind: RoundKind.stop,
            size: 48,
            semanticLabel: 'Stop all',
            onTap: onStopAll,
          ),
        ],
      ),
    );
  }

  Widget _buildControls(SessionStatus status, SessionEngine ctrl) {
    return switch (status) {
      SessionStatus.idle => SizedBox(
          height: 52,
          width: double.infinity,
          child: ElevatedButton(
            // WiFi sessions auto-start once protocol loads; don't allow manual start.
            onPressed: widget.transport == 'wifi' || _startingSession
                ? null
                : () async {
                    setState(() => _startingSession = true);
                    try {
                      await ctrl.start();
                      final startedEngineState =
                          ref.read(sessionEngineFamilyProvider(_engineKey));
                      final currentProtocol = startedEngineState.protocol;
                      await _ensureActiveSessionCreated(
                        protocolName:
                            currentProtocol?.templateName ?? 'Unknown Protocol',
                        totalDurationSeconds:
                            startedEngineState.timer.totalDuration.inSeconds,
                      );
                      await _syncCurrentSessionToActiveSessions();
                    } finally {
                      if (mounted) {
                        setState(() => _startingSession = false);
                      }
                    }
                  },
            child: _startingSession
                ? const SizedBox(
                    height: 18,
                    width: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(
                    widget.transport == 'wifi' ? 'Starting' : 'Start Session'),
          ),
        ),
      SessionStatus.running => const SizedBox.shrink(),
      SessionStatus.paused => const SizedBox.shrink(),
      SessionStatus.stopped || SessionStatus.completed => SizedBox(
          height: 52,
          width: double.infinity,
          child: ElevatedButton(
              onPressed: () async {
                // The after-screen is presented by [SessionOutcomeGate] the
                // moment the run goes terminal, so this is only ever the way
                // back from a live card the user returned to â€” same behaviour
                // for an own run and a remote view.
                if (!widget.remoteView) {
                  _queuePostSessionReview();
                }
                await _removeTrackedSessionIfAny();
                ctrl.reset();
                if (!mounted) return;
                context.pop();
              },
              style: ElevatedButton.styleFrom(backgroundColor: pal.good),
              child: Text('Done'))),
    };
  }

  Color _statusColor(SessionStatus s) => switch (s) {
        SessionStatus.idle => pal.ink3,
        SessionStatus.running => pal.good,
        SessionStatus.paused => pal.mid,
        SessionStatus.stopped => pal.low,
        SessionStatus.completed => pal.good,
      };

  String _statusLabel(SessionStatus s) => switch (s) {
        SessionStatus.idle => 'Ready',
        SessionStatus.running => 'Running',
        SessionStatus.paused => 'Paused',
        SessionStatus.stopped => 'Stopped',
        SessionStatus.completed => 'Completed',
      };

  static bool _strEqIc(String a, String b) =>
      a.toLowerCase().trim() == b.toLowerCase().trim();

  /// Same rules as web `DeviceTimer` Moon icon (left pad = p1). Accepts both the
  /// backend vocabulary ('hot'/'cold'/'leftHotRed'/'leftColdBlue') and the BLE
  /// frame's LED color ('red'/'blue', from p1.l) so live telemetry colors match.
  Color _webMoonPadColor(String? moon) {
    if (moon == null || moon.isEmpty) return Colors.grey;
    final m = moon.trim();
    if (_strEqIc(m, 'leftHotRed') || _strEqIc(m, 'hot') || _strEqIc(m, 'red')) {
      return Colors.red;
    }
    if (_strEqIc(m, 'leftColdBlue') ||
        _strEqIc(m, 'cold') ||
        _strEqIc(m, 'blue')) {
      return Colors.blue;
    }
    return Colors.grey;
  }

  /// Same rules as web `DeviceTimer` Sun icon (right pad = p2). Accepts
  /// 'red'/'blue' (from p2.l) in addition to the backend 'hot'/'cold' vocabulary.
  Color _webSunPadColor(String? sun) {
    if (sun == null || sun.isEmpty) return Colors.grey;
    final s = sun.trim();
    if (_strEqIc(s, 'rightHotRed') ||
        _strEqIc(s, 'hot') ||
        _strEqIc(s, 'red')) {
      return Colors.red;
    }
    if (_strEqIc(s, 'rightColdBlue') ||
        _strEqIc(s, 'cold') ||
        _strEqIc(s, 'blue')) {
      return Colors.blue;
    }
    return Colors.grey;
  }
}

/// One arc of the session ring Ã¢â‚¬â€ a protocol stage or the break between two.
class _RingSegment {
  final double seconds;
  final bool isBreak;
  const _RingSegment(this.seconds, {this.isBreak = false});
}

/// Break colour, matching the UI handoff's `BREAK_COL` (app.js:1274). The break
/// stays blue; it's the PROTOCOL colour that has to keep clear of it â€” see
/// [_protocolAccentColor].
const Color _kBreakColor = Color(0xFF4E7A8A);

/// How close (in degrees of hue) a protocol accent may come to [_kBreakColor]
/// before it stops reading as "protocol" and starts reading as "break".
const double _kBreakHueGuard = 25;

/// The `--gc` accent for a running protocol â€” its goal colour, EXCEPT when that
/// colour would be mistaken for the break.
///
/// `goalColor()` returns `#4E7A8A` for **Calm** â€” byte-for-byte the handoff's
/// own `BREAK_COL` (app.js:3722 vs app.js:1274) â€” and `#2F4A5A` for **Recovery**,
/// which is the same blue a shade darker. So the moment a stack switched to a
/// Calm or Recovery sub-protocol, the ring arcs, progress bar, stage chips and
/// legend all turned the break colour and the whole ring read as one long break.
/// The first stage looked right only because it happened to be a copper goal.
///
/// Blue belongs to the break. A protocol whose goal colour lands in that hue
/// window falls back to the default Performance copper, so protocol arcs stay
/// copperish and the break stays the only blue on the ring. The other goals
/// (Comfort brown, Vitality green) are nowhere near it and keep their colour.
Color _protocolAccentColor(String goalSource, RefPalette p) {
  final goalColor = GoalColor.of(goalSource, p).text;
  final breakHue = HSLColor.fromColor(_kBreakColor).hue;
  var delta = (HSLColor.fromColor(goalColor).hue - breakHue).abs();
  if (delta > 180) delta = 360 - delta; // hue is a circle
  if (delta > _kBreakHueGuard) return goalColor;
  return GoalColor.of('', p).text; // Performance / default copper
}

/// The session progress ring.
///
/// Plain protocols get a single arc, as before. A Protocol Plus run gets the UI
/// handoff's SEGMENTED ring (`liveRingSVG`, app.js:1290): one arc per
/// sub-protocol AND one per break, sized by their real durations, so the shape
/// of the whole sequence is visible at a glance.
///
/// Segment durations come from the engine's own `plusDurations` /
/// `plusDelaySeconds` Ã¢â‚¬â€ never from a locally recomputed timeline like the spec's
/// `stackTimeline()`. The spec invents durations because it has no engine; we
/// have one, and a ring that disagreed with the device would be worse than no
/// ring.
///
/// Completed stages render filled, the current stage at full strength, and
/// upcoming stages as track only. The active arc is deliberately NOT partially
/// filled: per-stage elapsed time isn't exposed here, and the continuous
/// countdown plus the bar beneath the ring already carry that. Faking it would
/// mean drawing a position the device never reported.
class _TimerRing extends CustomPainter {
  final double progress;
  final bool active;

  /// Empty for a plain protocol Ã¢â€ â€™ a single continuous arc.
  final List<_RingSegment> segments;

  /// Index into [segments] of the stage running now; -1 when unknown.
  final int activeIndex;

  /// Passed in rather than read from a palette: a `CustomPainter` has no
  /// `BuildContext`, so it can't resolve the theme itself.
  final Color trackColor;
  final Color accentColor;

  /// Seconds elapsed in the whole run, used to fill the ACTIVE arc â€” the spec's
  /// `sp = (el - seg.startFrac * total) / seg.dur` (app.js:1307).
  final double elapsedSeconds;

  /// 0â€“1 fill for the active arc when the caller knows it exactly â€” a break,
  /// from the engine's own countdown. Overrides [elapsedSeconds] when set.
  final double? activeFill;

  _TimerRing({
    required this.progress,
    required this.active,
    required this.trackColor,
    required this.accentColor,
    this.segments = const [],
    this.activeIndex = -1,
    this.elapsedSeconds = 0,
    this.activeFill,
  });

  /// `liveRingSVG` geometry, verbatim: a 190px box with a 13px stroke, and the
  /// radius the spec derives as `(size - stroke - 8) / 2`. The stroke width is
  /// the single most visible number here â€” this was 4px, which read as a hairline
  /// next to the spec's heavy ring.
  static const double _stroke = 13;

  /// How far the ring dims while paused â€” the same rest the spec gives the
  /// paused timer digits (`opacity:.45`, app.js:1336).
  static const double _pausedFade = 0.45;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = (size.shortestSide - _stroke - 8) / 2;
    final rect = Rect.fromCircle(center: center, radius: radius);

    // `.livecard.paused` (styles.css:483/502) drops the ring to a resting
    // state. The `active` flag was accepted and then never used, so a paused
    // ring was indistinguishable from a running one â€” and `shouldRepaint`
    // ignored the colours too, so even a colour change wouldn't have painted.
    Paint stroke(Color c, {StrokeCap cap = StrokeCap.round}) => Paint()
      ..color = active ? c : c.withValues(alpha: c.a * _pausedFade)
      ..style = PaintingStyle.stroke
      ..strokeWidth = _stroke
      ..strokeCap = cap;

    // No glow on the arc. The spec's `.lc-arc` has a
    // `drop-shadow(0 0 4px gc)`, but at a 13px stroke on a phone screen it read
    // as a smear around the ring rather than the subtle bloom it is in the
    // browser â€” removed at the user's request.
    if (segments.length < 2) {
      canvas.drawCircle(center, radius, stroke(trackColor));
      final sweep = 2 * pi * progress.clamp(0.0, 1.0);
      canvas.drawArc(rect, -pi / 2, sweep, false, stroke(accentColor));
      return;
    }

    final total = segments.fold<double>(0, (a, s) => a + s.seconds);
    if (total <= 0) return;

    // Segment arcs are cut SQUARE, not rounded, so protocol ? break ? protocol
    // reads as one unbroken ring divided by straight edges. A round cap bulges
    // half the stroke past the arc's own sweep at each end (Ëœ0.012 of a turn at
    // this stroke and radius), which is what the old gap was compensating for.
    // Arcs butt hard against each other â€” no gap. The colour change at each
    // straight edge is the divider, so the ring stays a solid unbroken circle.
    // The track is one continuous ring: sections butt straight against each
    // other with no gap. Only the FILLS are rounded — each filled section
    // starts and ends on a curve, and because they're drawn in order the next
    // section's round start overlaps the previous one's end, so every joint in
    // the filled progress reads as a curve while the ring stays unbroken.
    const trackCap = StrokeCap.butt;
    const fillCap = StrokeCap.round;

    // PASS 1 — every segment's empty track, drawn first so a partly-filled
    // section still shows the rest of its own stage waiting behind it.
    var startFraction = 0.0;
    final starts = <double>[];
    final sweeps = <double>[];
    for (var i = 0; i < segments.length; i++) {
      final seg = segments[i];
      final span = seg.seconds / total;
      final sweep = span.clamp(0.002, 1.0) * 2 * pi;
      final from = -pi / 2 + startFraction * 2 * pi;
      starts.add(from);
      sweeps.add(sweep);
      canvas.drawArc(
        rect,
        from,
        sweep,
        false,
        stroke(
          seg.isBreak ? _kBreakColor.withValues(alpha: 0.28) : trackColor,
          cap: trackCap,
        ),
      );
      startFraction += span;
    }

    // PASS 2 — the fills. Completed stages are fully filled but dimmed; the
    // ACTIVE stage fills proportionally to how far into it we are, which is
    // what makes the ring grow through the run instead of snapping stage to
    // stage. Breaks fill exactly the same way, in the break colour.
    var elapsedBefore = 0.0;
    for (var i = 0; i < segments.length; i++) {
      final seg = segments[i];
      final fill = seg.isBreak ? _kBreakColor : accentColor;

      if (activeIndex >= 0 && i < activeIndex) {
        // Solid, not see-through: the same shade .55 of the colour gives over
        // the track, but opaque, so where two rounded ends overlap the colour
        // doesn't double up into a dark spot.
        canvas.drawArc(
            rect,
            starts[i],
            sweeps[i],
            false,
            stroke(Color.alphaBlend(fill.withValues(alpha: 0.55), trackColor),
                cap: fillCap));
      } else if (i == activeIndex) {
        // `sp` — the spec's per-segment progress. Prefer the caller's exact
        // value (breaks report their own countdown); otherwise derive it from
        // elapsed time against this segment's own start and duration.
        final sp = (activeFill ??
                (seg.seconds > 0
                    ? (elapsedSeconds - elapsedBefore) / seg.seconds
                    : 0.0))
            .clamp(0.0, 1.0);
        if (sp > 0) {
          canvas.drawArc(rect, starts[i], sweeps[i] * sp, false,
              stroke(fill, cap: fillCap));
        }
      }
      elapsedBefore += seg.seconds;
    }
  }

  @override
  bool shouldRepaint(covariant _TimerRing old) =>
      progress != old.progress ||
      elapsedSeconds != old.elapsedSeconds ||
      activeFill != old.activeFill ||
      activeIndex != old.activeIndex ||
      segments.length != old.segments.length ||
      // Pause/resume changes only these. Leaving them out meant the ring kept
      // its running appearance until some OTHER value happened to change â€”
      // and while paused nothing else changes, so it never repainted at all.
      active != old.active ||
      accentColor != old.accentColor ||
      trackColor != old.trackColor;
}

/// `.v6cv-seg`: the live view's Advanced | Simple pill — copper gradient on
/// the chosen one.
class _LiveModeSeg extends StatelessWidget {
  final bool calm;
  final ValueChanged<bool> onChanged;
  const _LiveModeSeg({required this.calm, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    Widget seg(String label, bool value) {
      final on = calm == value;
      return Expanded(
        child: Semantics(
          button: true,
          selected: on,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => onChanged(value),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              height: 40,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                gradient: on
                    ? const LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [Color(0xFFDEB393), Color(0xFFB27D5C)],
                      )
                    : null,
                boxShadow: on
                    ? const [
                        BoxShadow(
                          color: Color.fromRGBO(169, 130, 95, .55),
                          blurRadius: 8,
                          spreadRadius: -4,
                          offset: Offset(0, 2),
                        ),
                      ]
                    : null,
              ),
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w800,
                  color: on
                      ? const Color(0xFF2B1D12)
                      : (dark
                          ? const Color(0xFF9AA4AD)
                          : const Color(0xFF9A918A)),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Container(
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: dark
              ? const Color.fromRGBO(255, 255, 255, .05)
              : const Color(0xFFFBF8F5),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: dark
                ? const Color.fromRGBO(222, 179, 147, .16)
                : const Color.fromRGBO(26, 26, 26, .09),
          ),
        ),
        child: Row(
          children: [
            seg('Advanced', false),
            const SizedBox(width: 3),
            seg('Simple', true),
          ],
        ),
      ),
    );
  }
}
