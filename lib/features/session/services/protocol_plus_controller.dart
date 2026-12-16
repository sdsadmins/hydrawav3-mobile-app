import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:socket_io_client/socket_io_client.dart' as io;
import 'package:uuid/uuid.dart';

import '../../../core/services/local_notification_service.dart';
import '../../../core/constants/api_endpoints.dart';
import '../../../core/network/dio_client.dart';
import '../../../core/router/route_names.dart';
import '../../../core/storage/secure_storage.dart';
import '../../../core/utils/logger.dart';
import '../../advanced_settings/domain/advanced_settings_model.dart';
import '../../intake/domain/intake_models.dart';
import '../../ble/data/ble_repository.dart';
import '../../ble/domain/ble_device_model.dart';
import '../../ble/services/ble_connector.dart';
import '../../devices/presentation/providers/wifi_devices_provider.dart';
import '../../protocols/domain/protocol_model.dart';
import '../../protocols/domain/protocol_plus_model.dart';
import '../../protocols/presentation/providers/protocol_provider.dart';
import '../../session_coach/domain/session_coach_models.dart';
import '../domain/session_model.dart';
import '../presentation/providers/active_sessions_provider.dart';
import '../presentation/providers/live_sessions_provider.dart';
import 'background_session_runtime.dart';
import 'session_engine.dart';
import 'session_sync_service.dart';
import 'sessions_socket.dart';

/// Result of starting a Protocol Plus run on the backend.
class ProtocolPlusStartResult {
  final String sessionId;
  final int protocolCount;

  const ProtocolPlusStartResult({
    required this.sessionId,
    required this.protocolCount,
  });
}

/// One device's wiring for a server-driven Protocol Plus run. A single session
/// can contain several of these — one per selected device, each with its own
/// server session and (possibly different) Protocol Plus template.
class ProtocolPlusBinding {
  /// Local write target — BLE remoteId / Wi-Fi macAddress (what [SessionEngine]
  /// and the BLE connector use to address the device).
  final String localMac;

  /// The id registered with the server (firmware bluetoothId for BLE,
  /// macAddress for Wi-Fi). The server echoes this in `START_PROTOCOL`.
  final String serverDeviceId;

  /// The server-generated sessionId for THIS device's run.
  final String serverSessionId;

  /// The Protocol Plus template id running on this device.
  final String plusId;

  /// The name this device was REGISTERED under (`deviceName` in the
  /// `/protocol-plus/start` body). It is the only identity the backend's
  /// pause/resume DTOs can match for a BLE device: those DTOs accept
  /// `macAddress` / `deviceName` / `slotId`, and a BLE device is stored with
  /// `bluetoothId` set and `macAddress` UNSET — so a macAddress-keyed pause
  /// silently matches nothing and the server keeps the device RUNNING (which is
  /// what left the on-screen countdown ticking through a pause).
  final String deviceName;

  const ProtocolPlusBinding({
    required this.localMac,
    required this.serverDeviceId,
    required this.serverSessionId,
    required this.plusId,
    this.deviceName = '',
  });

  Map<String, String> toMap() => {
        'localMac': localMac,
        'serverDeviceId': serverDeviceId,
        'serverSessionId': serverSessionId,
        'plusId': plusId,
        'deviceName': deviceName,
      };

  static ProtocolPlusBinding? fromMap(Map map) {
    final localMac = map['localMac']?.toString() ?? '';
    final serverSessionId = map['serverSessionId']?.toString() ?? '';
    if (localMac.isEmpty || serverSessionId.isEmpty) return null;
    return ProtocolPlusBinding(
      localMac: localMac,
      serverDeviceId: map['serverDeviceId']?.toString() ?? localMac,
      serverSessionId: serverSessionId,
      plusId: map['plusId']?.toString() ?? '',
      deviceName: map['deviceName']?.toString() ?? '',
    );
  }

  /// Identity body for the backend session lifecycle endpoints. Prefers the
  /// registered name (BLE-safe); falls back to the mac for a Wi-Fi device
  /// registered before the name was tracked.
  Map<String, dynamic> get identityBody => deviceName.isNotEmpty
      ? {'deviceName': deviceName}
      : {'macAddress': localMac};
}

final protocolPlusControllerProvider = Provider<ProtocolPlusController>((ref) {
  final controller = ProtocolPlusController(ref);
  ref.onDispose(controller.dispose);
  return controller;
});

/// Lists all Protocol Plus templates for the selection screen.
final protocolPlusListProvider = FutureProvider<List<ProtocolPlus>>((ref) {
  return ref.read(protocolPlusControllerProvider).getProtocolPlusList();
});

/// Delivery channel for the server-generated Protocol Plus socket bindings,
/// keyed by the local sessionId (the engine key). The session screen now opens
/// IMMEDIATELY when devices start — before the (network) server registration
/// finishes — so the bindings can't travel in the route arguments. Background
/// registration publishes them here, and the session screen watches this
/// provider and wires its `/sessions` socket the moment they arrive.
///
/// Not auto-disposed on purpose: the writer (background registration) and the
/// reader (session screen) may subscribe in either order, so the value must
/// survive until the screen has read it regardless of timing.
final protocolPlusBindingsProvider =
    StateProvider.family<List<ProtocolPlusBinding>, String>(
        (ref, sessionId) => const <ProtocolPlusBinding>[]);

/// One device's registration request — what the background registration needs
/// to register a Plus run with the server. The server device id (BLE firmware
/// bluetoothId vs Wi-Fi mac) is resolved during registration.
class ProtocolPlusRegistration {
  /// Local write target — BLE remoteId / Wi-Fi macAddress.
  final String deviceId;

  /// The Protocol Plus template id to run.
  final String plusId;

  /// Advanced settings to register with the server (derived from protocol[0]).
  final AdvancedSettings advanced;

  const ProtocolPlusRegistration({
    required this.deviceId,
    required this.plusId,
    required this.advanced,
  });
}

/// Server-driven Protocol Plus orchestration (parity with the web app):
///   1. POST /protocol-plus/start  → server starts protocol[0] + schedules the
///      remaining protocol switches as delayed jobs.
///   2. Connect the `/sessions` socket and, on each `START_PROTOCOL` broadcast
///      for THIS session/device, re-send that protocol to the device via the
///      existing [SessionEngine] senders (BLE config+PLAY or WiFi MQTT).
///
/// This never touches the normal single-protocol run — protocol[0] is started
/// by the usual flow; only the auto-switches flow through here.
class ProtocolPlusController {
  final Ref _ref;
  io.Socket? _socket;

  /// All devices wired into the current Protocol Plus session. The `/sessions`
  /// socket is a global broadcast, so each inbound `START_PROTOCOL` is matched
  /// against these bindings to find the right device + server session.
  final List<ProtocolPlusBinding> _bindings = <ProtocolPlusBinding>[];

  /// The LOCAL engine/session id (Uuid) for the current run — used to remove the
  /// active session when the run ends, independent of any screen.
  String? _localSessionId;

  /// Org id, captured to (re)join the org room so the server's room-scoped
  /// `session-event` (SESSION_STOPPED) broadcasts reach this client.
  String? _organizationId;

  /// Removes the engine state listener wired in [connectAll]. Lets the
  /// app-scoped controller detect run completion even with no screen mounted.
  void Function()? _removeEngineListener;

  /// Guards the one-time end-of-run teardown ([_finishRun]).
  bool _terminalHandled = false;

  /// Devices already finished by [_finishDevice], so ending one unit of a
  /// multi-device run is idempotent per device rather than per run. The whole-run
  /// teardown fires only once every binding is in here.
  final Set<String> _finishedDevices = <String>{};

  /// Best-effort unique backend slot for each Plus device. When the live feed
  /// exposes a slotId we cache it here so stop/pause/resume can target the
  /// exact device instead of falling back to a broad name match.
  final Map<String, String> _slotIdByDevice = <String, String>{};

  /// The engine for the current run (set in [connectAll]) — used to replay a
  /// held protocol switch once a device reconnects.
  SessionEngine? _engine;

  /// Protocol switches that arrived while a (BLE) device was disconnected,
  /// keyed by localMac. Only the LATEST is kept; applied on reconnect.
  /// `advanced` is set only for a restart's START_PROTOCOL event (`restarted:
  /// true`, carrying the server's confirmed advancedSettings) — null for a
  /// normal switch, matching [SessionEngine.applyProtocolPlusSwitch]'s
  /// `advancedOverride`.
  final Map<String,
          ({Protocol protocol, int index, AdvancedSettings? advanced})>
      _pendingSwitches = {};

  /// Devices whose OWN server session has already been stopped because the user
  /// stopped that unit on the hardware. [stopServerSession] and [_finishRun]
  /// skip them so the end-of-run teardown doesn't re-post a stop for a session
  /// the server already closed.
  final Set<String> _serverStoppedDevices = <String>{};

  /// Watches per-device BLE connection so a held switch can be applied the
  /// moment the device reconnects.
  StreamSubscription<Map<String, BleConnectionStatus>>? _connStatesSub;
  Map<String, BleConnectionStatus> _lastConnStates = {};

  /// Periodic safety net that drains [_pendingSwitches]. The connection-state
  /// stream ([_applyPendingSwitchesOn]) only fires on the exact disconnected→
  /// connected transition — if that edge is missed, or a switch lands here after
  /// a failed/timed-out write (see the START_PROTOCOL handler), the held switch
  /// would otherwise strand the device on "SWITCHING" forever. This timer keeps
  /// retrying every connected device's pending switch until it succeeds, which
  /// is what makes the run converge instead of freezing on a flaky stack.
  Timer? _pendingSwitchReconciler;

  /// iOS-only: serializes the BLE write for each device's protocol switch.
  /// CoreBluetooth queues central-role operations across peripherals more
  /// strictly than Android — when two devices' breaks end close together,
  /// concurrent START_PROTOCOL writes to both can head-of-line-block each
  /// other and hit the write timeout, which then makes a device that never
  /// actually lost its link look like it "went out of range." Android's BLE
  /// stack tolerates the concurrent writes fine, so this is iOS-only.
  Future<void> _iosSwitchQueue = Future.value();

  /// Apply one device's protocol switch — on iOS, queued behind any switch
  /// already in flight for another device (see [_iosSwitchQueue]); on other
  /// platforms, applied immediately as before.
  Future<bool> _applyDeviceSwitch(
    SessionEngine engine,
    String localMac,
    Protocol protocol,
    int index, {
    AdvancedSettings? advancedOverride,
  }) {
    if (!Platform.isIOS) {
      return engine.applyProtocolPlusSwitch(
        localMac,
        protocol,
        index,
        advancedOverride: advancedOverride,
      );
    }
    final completer = Completer<bool>();
    _iosSwitchQueue = _iosSwitchQueue.then((_) async {
      try {
        final ok = await engine.applyProtocolPlusSwitch(
          localMac,
          protocol,
          index,
          advancedOverride: advancedOverride,
        );
        completer.complete(ok);
      } catch (e) {
        completer.completeError(e);
      }
    });
    return completer.future;
  }

  ProtocolPlusController(this._ref);

  /// Pretty-print any JSON-ish payload for debugging (falls back to toString).
  String _pretty(dynamic data) {
    try {
      return const JsonEncoder.withIndent('  ').convert(data);
    } catch (_) {
      return data.toString();
    }
  }

  /// One-line read of the pause/resume switch list, e.g. `— held #1 in 84s, #2 in
  /// 420s`. This is the part worth seeing at a glance in the log: it says the
  /// sequence really did stop, and with how much left on each remaining switch.
  String _switchSummary(dynamic data, String key, String verb) {
    if (data is! Map) return '';
    final list = data[key];
    if (list is! List || list.isEmpty) return '— no switches $verb';
    final parts = list
        .whereType<Map>()
        .map((s) => '#${s['protocolIndex']} in ${s['remainingSeconds']}s')
        .join(', ');
    return '— $verb ${list.length}: $parts';
  }

  /// GET /protocol-plus — list all Protocol Plus templates.
  Future<List<ProtocolPlus>> getProtocolPlusList() async {
    final dio = _ref.read(nodeDioProvider);
    final res = await dio.get(ApiEndpoints.protocolPlus);
    final data = res.data;
    appLogger
        .i('ProtocolPlus: ⇐ GET /protocol-plus payload:\n${_pretty(data)}');
    final List list = data is List
        ? data
        : (data is Map ? (data['data'] as List? ?? const []) : const []);
    return list
        .whereType<Map>()
        .map((e) => ProtocolPlus.fromJson(e.cast<String, dynamic>()))
        .toList();
  }

  /// Fetch a Protocol Plus by id with its sub-protocols FULLY POPULATED
  /// (each protocol's cycles inline). Prefer `GET /protocols/:id` — for a plus
  /// id the backend returns the protocol-plus with `.populate('protocolIds')`.
  /// Fall back to `GET /protocol-plus/:id` (ids only) if that endpoint 404s on
  /// an older server build.
  Future<ProtocolPlus> getProtocolPlusDetail(String id) async {
    final dio = _ref.read(nodeDioProvider);
    try {
      final res = await dio.get(ApiEndpoints.protocolById(id));
      final raw = res.data;
      appLogger
          .i('ProtocolPlus: ⇐ GET /protocols/$id payload:\n${_pretty(raw)}');
      final data = (raw is Map && raw['data'] is Map) ? raw['data'] : raw;
      return ProtocolPlus.fromJson((data as Map).cast<String, dynamic>());
    } on DioException catch (e) {
      appLogger.w(
        'ProtocolPlus: /protocols/$id failed (${e.response?.statusCode}); '
        'falling back to /protocol-plus/$id',
      );
      final res = await dio.get('${ApiEndpoints.protocolPlus}/$id');
      final raw = res.data;
      appLogger.i(
          'ProtocolPlus: ⇐ GET /protocol-plus/$id payload:\n${_pretty(raw)}');
      final data = (raw is Map && raw['data'] is Map) ? raw['data'] : raw;
      return ProtocolPlus.fromJson((data as Map).cast<String, dynamic>());
    }
  }

  /// POST /protocol-plus/start. Returns the server-generated sessionId.
  Future<ProtocolPlusStartResult> startProtocolPlus({
    required String protocolPlusId,
    required String deviceName,
    required String macAddress,
    required String transport,
    String? clientId,
    bool isGuestMode = true,
    bool isMobile = true,
    String? slotId,
    String? bodyPart,
    Map<String, dynamic>? advancedSettings,
  }) async {
    final storage = _ref.read(secureStorageProvider);
    final token = await storage.getAccessToken();
    final userId = await storage.getUserId();
    final orgId = await storage.getSelectedOrgId();

    final dio = _ref.read(nodeDioProvider);
    // Build the payload as a value first so we can log EXACTLY what we sent if
    // the server rejects it (the device-identity 400 we're chasing).
    final payload = <String, dynamic>{
      'protocolPlusId': protocolPlusId,
      if (orgId != null) 'organizationId': int.tryParse(orgId),
      'clientId': clientId,
      'isGuestMode': isGuestMode,
      'isMobile': isMobile,
      'deviceName': deviceName,
      // BLE devices are identified by bluetoothId; Wi-Fi devices by macAddress.
      if (transport == 'ble')
        'bluetoothId': macAddress
      else
        'macAddress': macAddress,
      if (slotId != null) 'slotId': slotId,
      if (bodyPart != null) 'bodyPart': bodyPart,
      'advancedSettings': advancedSettings ?? const {},
    };

    try {
      final res = await dio.post(
        ApiEndpoints.protocolPlusStart,
        data: payload,
        options: Options(
          headers: {
            if (userId != null) 'x-user-id': userId,
            if (token != null) 'Authorization': token,
          },
        ),
      );

      appLogger.i(
        'ProtocolPlus: ⇐ POST /protocol-plus/start payload:\n${_pretty(res.data)}',
      );
      final data = (res.data as Map).cast<String, dynamic>();
      return ProtocolPlusStartResult(
        sessionId: data['sessionId']?.toString() ?? '',
        protocolCount: (data['protocolCount'] as num?)?.toInt() ?? 0,
      );
    } on DioException catch (e) {
      // This is the line that was previously invisible: log the server's reason
      // AND the exact request, so the backend rejection (e.g. unregistered/
      // mismatched device id, BLE MAC ±1) is diagnosable from a shared log.
      appLogger.e(
        'ProtocolPlus: ❌ POST /protocol-plus/start FAILED '
        '(status=${e.response?.statusCode})\n'
        'SERVER BODY: ${e.response?.data}\n'
        'SENT PAYLOAD: $payload\n'
        'orgId(raw)=$orgId  transport=$transport  '
        'sentDeviceId=$macAddress  deviceName="$deviceName"',
      );
      rethrow;
    }
  }

  /// Build the auth headers + organizationId used by the session lifecycle
  /// endpoints. Returns null when no org is known so callers can no-op safely.
  Future<({String orgId, Options options})?> _sessionRequestContext() async {
    final storage = _ref.read(secureStorageProvider);
    final token = await storage.getAccessToken();
    final userId = await storage.getUserId();
    final orgId = await storage.getSelectedOrgId();
    if (orgId == null || orgId.isEmpty) {
      appLogger
          .w('ProtocolPlus: no organizationId — cannot sync session state');
      return null;
    }

    return (
      orgId: orgId,
      options: Options(
        headers: {
          if (userId != null) 'x-user-id': userId,
          if (token != null) 'Authorization': token,
        },
      ),
    );
  }

  /// POST /protocol-plus/:sessionId/pause/:organizationId for every bound device.
  ///
  /// The Protocol Plus route, not the plain session one: besides stopping the
  /// device timers it HOLDS the server's queued protocol switches. Those switches
  /// are delayed jobs that otherwise keep counting down while the run is paused,
  /// so a long pause would fire the rest of the sequence back to back on resume.
  /// The response reports what is being held (`protocolPlusHeldSwitches`).
  Future<void> pauseServerSession() async {
    if (_bindings.isEmpty) return;
    final ctx = await _sessionRequestContext();
    if (ctx == null) return;
    final dio = _ref.read(nodeDioProvider);
    for (final b in _bindings) {
      try {
        final res = await dio.post(
          ApiEndpoints.protocolPlusPause(b.serverSessionId, ctx.orgId),
          data: b.identityBody,
          options: ctx.options,
        );
        appLogger.i(
          'ProtocolPlus: ⇐ POST pause '
          '${_switchSummary(res.data, 'protocolPlusHeldSwitches', 'held')}'
          '\n${_pretty(res.data)}',
        );
      } on DioException catch (e) {
        appLogger.e(
          'ProtocolPlus: pause failed (status=${e.response?.statusCode}) '
          '${e.response?.data}',
        );
      } catch (e) {
        appLogger.e('ProtocolPlus: pause failed: $e');
      }
    }
  }

  /// POST /protocol-plus/:sessionId/resume/:organizationId for every bound
  /// device. Each held switch goes back on the queue with the wait it had left
  /// when the pause landed, so the sequence continues from where it stopped.
  Future<void> resumeServerSession() async {
    if (_bindings.isEmpty) return;
    final ctx = await _sessionRequestContext();
    if (ctx == null) return;
    final dio = _ref.read(nodeDioProvider);
    for (final b in _bindings) {
      try {
        final res = await dio.post(
          ApiEndpoints.protocolPlusResume(b.serverSessionId, ctx.orgId),
          data: b.identityBody,
          options: ctx.options,
        );
        appLogger.i(
          'ProtocolPlus: ⇐ POST resume '
          '${_switchSummary(res.data, 'protocolPlusResumedSwitches', 're-queued')}'
          '\n${_pretty(res.data)}',
        );
      } on DioException catch (e) {
        appLogger.e(
          'ProtocolPlus: resume failed (status=${e.response?.statusCode}) '
          '${e.response?.data}',
        );
      } catch (e) {
        appLogger.e('ProtocolPlus: resume failed: $e');
      }
    }
  }

  /// POST /protocol-plus/:sessionId/restart for [localMac]'s binding —
  /// restarts the sub-protocol CURRENTLY RUNNING on that device from the
  /// beginning. Unlike pause/resume this route is NOT nested under
  /// `:organizationId`.
  ///
  /// This call only TRIGGERS the restart and reports whether the server
  /// accepted it — it does NOT itself write to the device. The server
  /// broadcasts the same `START_PROTOCOL` socket event a normal sequence
  /// switch uses (now carrying `restarted: true` plus authoritative timing:
  /// `startedAt`/`elapsedSeconds`/`remainingSeconds`), and THAT event is what
  /// drives the actual STOP -> fresh config -> PLAY device write, through the
  /// exact same handler as every other switch (see the `START_PROTOCOL`
  /// listener in [connectAll]). Applying the device write here too, from this
  /// REST response, would double-fire it — the device would get two
  /// STOP+config+PLAY cycles for one restart. Because it's the same
  /// protocol/index — not a new sub-protocol — this is a clean restart of the
  /// running stage: the whole-sequence total, the backend session, and
  /// token/session lifecycle are all untouched. This must NEVER be confused
  /// with a stop: we are only resetting the currently-running firmware, not
  /// ending anything.
  Future<bool> restartCurrentProtocol(String localMac) async {
    final binding = _bindingForDevice(localMac);
    if (binding == null) return false;
    final ctx = await _sessionRequestContext();
    // ctx is used only for auth headers here — the restart route has no
    // :organizationId segment, so ctx.orgId is intentionally NOT appended to
    // the path (unlike pause/resume above). A missing org context still
    // allows the call to proceed with no extra headers rather than no-op.
    final dio = _ref.read(nodeDioProvider);
    try {
      final res = await dio.post(
        ApiEndpoints.protocolPlusRestart(binding.serverSessionId),
        data: binding.identityBody,
        options: ctx?.options,
      );
      appLogger.i(
        'ProtocolPlus: ⇐ POST restart for $localMac\n${_pretty(res.data)}',
      );
      final data = res.data;
      if (data is! Map || data['success'] != true) {
        appLogger.w('ProtocolPlus: restart rejected for $localMac');
        return false;
      }
      // The device write + timer resync arrive via the START_PROTOCOL socket
      // event this triggers — nothing further to do here on success.
      return true;
    } on DioException catch (e) {
      appLogger.e(
        'ProtocolPlus: restart failed (status=${e.response?.statusCode}) '
        '${e.response?.data}',
      );
      return false;
    } catch (e) {
      appLogger.e('ProtocolPlus: restart failed: $e');
      return false;
    }
  }

  /// Guards against overlapping resyncs — the triggers (foreground, audio
  /// interruption end, socket reconnect) can fire within milliseconds of each
  /// other after a call ends.
  bool _resyncInFlight = false;

  /// Devices with a locally-dispatched switch in flight, so the engine
  /// listener (which fires on every state change) can't start a second one.
  final Set<String> _localSwitchInFlight = <String>{};

  /// How long to let the SERVER's `START_PROTOCOL` win before dispatching the
  /// switch ourselves.
  ///
  /// Both mechanisms are correct, but without a delay they race: the two
  /// clocks were measured landing within ~55ms of each other, so which one
  /// drives any given switch is effectively arbitrary. That is poor ground to
  /// support a therapy device from — and it opens a window where the device is
  /// a protocol ahead of the server's record (see the restart guard in the
  /// START_PROTOCOL handler). A short wait makes the server authoritative
  /// whenever it can reach us, and leaves local dispatch for the case it
  /// genuinely cannot: an app suspended by a phone call. It costs a second
  /// against a 90s break, and the BLE write itself takes ~5s regardless.
  static const Duration _localSwitchGrace = Duration(seconds: 1);

  /// When each device's break was first observed fully elapsed, so the grace
  /// period above can be measured from it.
  final Map<String, DateTime> _breakElapsedAt = <String, DateTime>{};

  /// The highest sequence index we've already sent to each device, local or
  /// server-driven. Makes switching idempotent: whichever path gets there
  /// first wins and the other becomes a no-op, instead of restarting the
  /// protocol the client is already receiving.
  final Map<String, int> _highestAppliedIndex = <String, int>{};

  /// Fire a Protocol Plus switch ourselves, the moment the break runs out,
  /// without waiting for the server's `START_PROTOCOL` broadcast.
  ///
  /// This is what makes a switch land ON TIME during a phone call. The server
  /// owns the schedule and broadcasts each switch over the socket, but that
  /// broadcast is live-only: while iOS has us suspended (a call takes the
  /// audio route and with it the keep-alive) the event fires with nobody
  /// listening and is gone forever.
  ///
  /// We don't need it. The engine already knows every sub-protocol's duration
  /// and the inter-protocol delay, and computes the break countdown locally —
  /// `onBreak && breakRemaining <= 0` is exactly the instant the next protocol
  /// is due. That computation runs inside `SessionEngine._advanceSchedule()`,
  /// which is driven by inbound BLE telemetry frames as well as the foreground
  /// ticker, and CoreBluetooth keeps delivering those frames under the
  /// `bluetooth-central` background mode throughout a call. So we get woken,
  /// we do the arithmetic, and we write to the device — on schedule.
  ///
  /// The server's event still arrives later; [_highestAppliedIndex] makes that
  /// a no-op rather than a second, duplicate switch.
  void _maybeDispatchLocalSwitch(SessionEngineState state) {
    if (_engine == null || state.status != SessionStatus.running) return;
    for (final binding in _bindings) {
      final mac = binding.localMac;
      if (_localSwitchInFlight.contains(mac)) continue;
      // A held switch is already the reconciler's job.
      if (_pendingSwitches.containsKey(mac)) continue;
      // Only once the break has fully counted down.
      if (state.protocolPlusOnBreakByDevice[mac] != true) {
        _breakElapsedAt.remove(mac);
        continue;
      }
      if ((state.protocolPlusBreakRemainingByDevice[mac] ?? 0) > 0) {
        _breakElapsedAt.remove(mac);
        continue;
      }
      // Give the server's broadcast [_localSwitchGrace] to arrive first.
      final elapsedAt = _breakElapsedAt[mac];
      if (elapsedAt == null) {
        _breakElapsedAt[mac] = DateTime.now();
        continue;
      }
      if (DateTime.now().difference(elapsedAt) < _localSwitchGrace) continue;

      final sequence =
          state.protocolPlusSequenceByDevice[mac] ?? const <String>[];
      final applied = state.protocolPlusIndexByDevice[mac] ?? 0;
      final next = applied + 1;
      if (next >= sequence.length) continue; // last protocol — run is ending
      if ((_highestAppliedIndex[mac] ?? -1) >= next) continue;

      unawaited(_dispatchLocalSwitch(binding, next));
    }
  }

  Future<void> _dispatchLocalSwitch(
    ProtocolPlusBinding binding,
    int index,
  ) async {
    final engine = _engine;
    if (engine == null) return;
    final mac = binding.localMac;
    if (!_localSwitchInFlight.add(mac)) return;
    try {
      // Claim the index up front so the server's event for the same switch
      // (and the next engine state change) can't race us into a duplicate.
      _highestAppliedIndex[mac] = index;

      appLogger.i(
        'ProtocolPlus: LOCAL SWITCH — break elapsed on $mac, sending '
        'index=$index without waiting for the server broadcast',
      );

      final protocol = await _protocolAtIndex(binding.plusId, index);
      if (protocol == null || protocol.cycles.isEmpty) {
        appLogger.e(
          'ProtocolPlus: local switch could not resolve protocol index=$index '
          'for $mac — falling back to the server broadcast',
        );
        // Un-claim so the server's event (or a resync) can still do it.
        if (_highestAppliedIndex[mac] == index) {
          _highestAppliedIndex.remove(mac);
        }
        return;
      }

      final isBle = engine.transport == SessionTransport.ble;
      if (isBle && !_ref.read(bleConnectorProvider).isConnected(mac)) {
        _pendingSwitches[mac] =
            (protocol: protocol, index: index, advanced: null);
        engine.setPlusSwitchPending(mac, true);
        appLogger.w(
          'ProtocolPlus: local switch held — $mac offline, index=$index '
          'queued for reconnect',
        );
        return;
      }

      final ok = await _applyDeviceSwitch(engine, mac, protocol, index);
      if (ok) {
        appLogger.i(
          'ProtocolPlus: LOCAL SWITCH applied on $mac → index=$index '
          '(${protocol.templateName})',
        );
      } else {
        _pendingSwitches[mac] =
            (protocol: protocol, index: index, advanced: null);
        engine.setPlusSwitchPending(mac, true);
        appLogger.w(
          'ProtocolPlus: local switch write failed on $mac — index=$index '
          'queued for retry',
        );
      }
    } catch (e) {
      appLogger.e('ProtocolPlus: local switch failed on $mac: $e');
      if (_highestAppliedIndex[mac] == index) {
        _highestAppliedIndex.remove(mac);
      }
    } finally {
      _localSwitchInFlight.remove(mac);
    }
  }

  /// Recover a Protocol Plus switch the app never received.
  ///
  /// `START_PROTOCOL` is a live socket broadcast with no replay. When iOS
  /// suspends us — a phone call takes the audio route, and with it the
  /// keep-alive that was holding the process awake — the event fires
  /// server-side with nobody listening and is simply gone. The run then sits
  /// at the end of a break forever: the countdown keeps ticking (the engine
  /// reconciles it from the wall clock) but the device never starts the next
  /// protocol.
  ///
  /// So at every moment we know we might have missed one, ask the server what
  /// each device should be running and apply it if it isn't what we last sent.
  ///
  /// Identifying the target index prefers the server's `protocolId`, matched
  /// against the template's ordered ids. If the deployed backend doesn't
  /// expose it (today's does not — `getActiveSessions` returns only the
  /// display name), fall back to matching the name against the sequence, and
  /// refuse to guess when that name is ambiguous.
  Future<void> resyncMissedSwitches({String reason = 'unspecified'}) async {
    final engine = _engine;
    if (engine == null || _bindings.isEmpty) return;
    if (engine.status != SessionStatus.running) return;
    if (_resyncInFlight) return;
    _resyncInFlight = true;
    try {
      final orgId = _organizationId;
      if (orgId == null || orgId.isEmpty) return;

      final dio = _ref.read(nodeDioProvider);
      final resp = await dio
          .get<Map<String, dynamic>>(ApiEndpoints.sessionsActive(orgId));
      final sessions = resp.data?['sessions'] as List<dynamic>? ?? const [];

      for (final binding in _bindings) {
        // A switch already held for this device will be applied by
        // [_applyPendingSwitchesOn] / the reconciler — don't race it.
        if (_pendingSwitches.containsKey(binding.localMac)) continue;

        final device = _serverDeviceFor(sessions, binding);
        if (device == null) continue;

        final target = await _targetIndexFor(engine, binding, device);
        if (target == null) continue;

        final applied = engine.protocolPlusIndexByDevice[binding.localMac] ?? 0;
        if (target == applied) continue;
        // Already sent by the local dispatcher or the socket event.
        if ((_highestAppliedIndex[binding.localMac] ?? -1) >= target) continue;

        // Only ever move FORWARD. A stale/racing read that looks like it went
        // backwards must never rewind a client's treatment.
        if (target < applied) {
          appLogger.w(
            'ProtocolPlus: resync($reason) server index $target is BEHIND '
            'applied $applied for ${binding.localMac} — ignoring',
          );
          continue;
        }

        appLogger.w(
          'ProtocolPlus: resync($reason) MISSED SWITCH on ${binding.localMac} '
          '— applied=$applied server=$target; recovering',
        );
        _highestAppliedIndex[binding.localMac] = target;

        final protocol = await _protocolAtIndex(binding.plusId, target);
        if (protocol == null || protocol.cycles.isEmpty) {
          appLogger.e(
            'ProtocolPlus: resync($reason) could not resolve protocol '
            'index=$target for ${binding.localMac} — switch NOT recovered',
          );
          continue;
        }

        final connected =
            _ref.read(bleConnectorProvider).isConnected(binding.localMac);
        if (engine.transport == SessionTransport.ble && !connected) {
          // Same path a normally-received switch takes when the link is down.
          _pendingSwitches[binding.localMac] =
              (protocol: protocol, index: target, advanced: null);
          engine.setPlusSwitchPending(binding.localMac, true);
          appLogger.w(
            'ProtocolPlus: resync($reason) ${binding.localMac} offline — '
            'holding recovered switch index=$target until reconnect',
          );
          continue;
        }

        final ok = await _applyDeviceSwitch(
          engine,
          binding.localMac,
          protocol,
          target,
        );
        if (!ok) {
          _pendingSwitches[binding.localMac] =
              (protocol: protocol, index: target, advanced: null);
          engine.setPlusSwitchPending(binding.localMac, true);
          appLogger.w(
            'ProtocolPlus: resync($reason) write failed for '
            '${binding.localMac} — queued index=$target for retry',
          );
        } else {
          appLogger.i(
            'ProtocolPlus: resync($reason) RECOVERED ${binding.localMac} '
            'to index=$target (${protocol.templateName})',
          );
        }
      }
    } catch (e) {
      // Never let a resync failure disturb a live run.
      appLogger.w('ProtocolPlus: resync($reason) failed (ignored): $e');
    } finally {
      _resyncInFlight = false;
    }
  }

  /// Our device's entry in the active-sessions payload, or null if the run
  /// isn't in the feed (already finished, or not ours).
  Map<String, dynamic>? _serverDeviceFor(
    List<dynamic> sessions,
    ProtocolPlusBinding binding,
  ) {
    for (final raw in sessions) {
      if (raw is! Map) continue;
      if (raw['sessionId']?.toString() != binding.serverSessionId) continue;
      final devices = raw['devices'];
      if (devices is! List) continue;
      for (final d in devices) {
        if (d is! Map) continue;
        final dev = d.cast<String, dynamic>();
        bool matches(String? v) =>
            v != null &&
            v.isNotEmpty &&
            (v == binding.localMac || v == binding.serverDeviceId);
        if (matches(dev['bluetoothId']?.toString()) ||
            matches(dev['macAddress']?.toString())) {
          return dev;
        }
      }
    }
    return null;
  }

  /// Which sequence index the server says this device should be on.
  ///
  /// Returns null when it cannot be determined confidently — the caller then
  /// does nothing, which is the right outcome: a wrong index would start the
  /// wrong treatment.
  Future<int?> _targetIndexFor(
    SessionEngine engine,
    ProtocolPlusBinding binding,
    Map<String, dynamic> device,
  ) async {
    // Preferred: the server's protocol id against the template's ordered ids.
    final serverProtocolId = device['protocolId']?.toString();
    if (serverProtocolId != null && serverProtocolId.isNotEmpty) {
      final ids = await _orderedProtocolIds(binding.plusId);
      final idx = ids.indexOf(serverProtocolId);
      if (idx >= 0) return idx;
    }
    // Some deployments send an explicit index.
    final explicit = (device['protocolIndex'] as num?)?.toInt();
    if (explicit != null) return explicit;

    // Fallback: match the display name against the ordered sequence. Ambiguous
    // if the same protocol appears twice, so refuse rather than guess.
    final name = device['protocol']?.toString().trim();
    if (name == null || name.isEmpty) return null;
    final sequence = engine.protocolPlusSequenceByDevice[binding.localMac] ??
        const <String>[];
    final hits = <int>[
      for (var i = 0; i < sequence.length; i++)
        if (sequence[i].trim() == name) i,
    ];
    if (hits.length == 1) return hits.first;
    if (hits.length > 1) {
      appLogger.w(
        'ProtocolPlus: resync cannot place "$name" — it appears ${hits.length} '
        'times in the sequence and the server sent no protocolId. Add '
        '`protocolId: d.protocolId` to getActiveSessions to make this exact.',
      );
    }
    return null;
  }

  /// Ordered protocol ids of a Plus template, fetched once per run.
  final Map<String, List<String>> _orderedIdsCache = {};

  Future<List<String>> _orderedProtocolIds(String plusId) async {
    if (plusId.isEmpty) return const [];
    final cached = _orderedIdsCache[plusId];
    if (cached != null) return cached;
    try {
      final detail = await getProtocolPlusDetail(plusId);
      final ids = detail.protocolIds;
      if (ids.isNotEmpty) _orderedIdsCache[plusId] = ids;
      return ids;
    } catch (e) {
      appLogger.w('ProtocolPlus: could not load template $plusId: $e');
      return const [];
    }
  }

  Future<Protocol?> _protocolAtIndex(String plusId, int index) async {
    final ids = await _orderedProtocolIds(plusId);
    if (index < 0 || index >= ids.length) return null;
    try {
      return await _ref.read(protocolDetailProvider(ids[index]).future);
    } catch (e) {
      appLogger.e('ProtocolPlus: failed to fetch protocol ${ids[index]}: $e');
      return null;
    }
  }

  /// POST /sessions/:sessionId/stop/:organizationId with `stopAll` for every
  /// bound device — ends the Protocol Plus session(s) and cancels the server's
  /// remaining switch jobs.
  Future<void> stopServerSession() async {
    if (_bindings.isEmpty) return;
    // Each device owns its own server session; the shared helper skips any
    // already closed by a device-initiated stop so nothing is double-posted.
    for (final b in _bindings) {
      await _stopServerSessionForBinding(b);
    }
  }

  /// The user stopped [localMac] ON THE DEVICE mid-sequence (the engine's
  /// firmware run-state detector confirmed it). Stop just that device's server
  /// session so the backend stops scheduling its remaining `START_PROTOCOL`
  /// switches and it drops out of the org live feed — which is also what stops
  /// the on-screen countdown, since the session card reads the feed's
  /// `remainingSeconds` in preference to the local engine timer.
  ///
  /// Devices are registered one server session each ([_registerPlusDevices]), so
  /// this affects only the stopped unit; the rest of a multi-device Plus run
  /// carries on. When it was the last live device the engine goes terminal
  /// anyway and the existing engine listener runs [_finishRun].
  Future<void> _handlePlusDeviceStopped(String localMac) async {
    final binding = _bindingForDevice(localMac);
    if (binding == null) return;

    // Drop any held switch for this device — it is never being applied now.
    _pendingSwitches.remove(localMac);
    _engine?.setPlusSwitchPending(localMac, false);

    await _stopServerSessionForBinding(binding);
  }

  /// Close ONE device's own server session (`stopAll` scopes to that session,
  /// which holds a single device). Releases its locked tokens and drops it from
  /// the org-wide live feed — which is also what stops the on-screen countdown,
  /// since the card reads the feed's `remainingSeconds` in preference to the
  /// local engine timer.
  ///
  /// Guarded by [_serverStoppedDevices] so the several paths that can end a
  /// device (user stop, firmware-reported stop, SESSION_STOPPED echo, end-of-run
  /// teardown) never double-post and double-charge it.
  Future<void> _stopServerSessionForBinding(ProtocolPlusBinding binding) async {
    if (!_serverStoppedDevices.add(binding.localMac)) return;

    try {
      await _ref
          .read(sessionSyncServiceProvider)
          .stopServerSessionDeviceByIdentity(
            binding.serverSessionId,
            binding.localMac,
            slotId: _slotIdByDevice[binding.localMac],
            deviceName: binding.deviceName,
          );
      appLogger.i(
        'ProtocolPlus: server device ${binding.localMac} '
        '(${binding.serverSessionId}) stopped',
      );
    } catch (e) {
      appLogger.e(
        'ProtocolPlus: server stop failed for ${binding.localMac}: $e',
      );
    }
  }

  /// Backward-compatible single-device entry point. Wraps [connectAll] with a
  /// one-device binding (used by the single-device launch flow).
  Future<void> connect({
    required String sessionId,
    required String macAddress,
    required SessionEngine engine,
    String? serverDeviceId,
    String plusId = '',
    String? localSessionId,
  }) {
    return connectAll(
      bindings: [
        ProtocolPlusBinding(
          localMac: macAddress,
          serverDeviceId: serverDeviceId ?? macAddress,
          serverSessionId: sessionId,
          plusId: plusId,
        ),
      ],
      engine: engine,
      localSessionId: localSessionId,
    );
  }

  /// Register every Plus device with the server (POST /protocol-plus/start) and
  /// publish the resulting socket bindings to [protocolPlusBindingsProvider] so
  /// the already-open session screen can wire its socket when they arrive.
  ///
  /// Runs in the BACKGROUND after navigation — this is what lets the session
  /// screen open the instant the devices start instead of waiting on these
  /// network calls. The POSTs run concurrently; per-device failures are logged
  /// and skipped (the others still register). Returns the bindings it produced.
  Future<List<ProtocolPlusBinding>> registerAndPublishBindings({
    required String sessionId,
    required List<ProtocolPlusRegistration> plans,
    required String transport,
    String? clientId,
  }) async {
    if (plans.isEmpty) return const [];

    // Resolve registered (display) names once for all devices — best-effort.
    final nameByDevice =
        await _resolveRegisteredNames(plans.map((p) => p.deviceId).toList());

    // If any device hits a token/subscription rejection we must abort the whole
    // launch (block the run, web parity). We don't throw mid-flight, though:
    // other devices may already have registered + locked tokens server-side, so
    // we let all POSTs settle, PUBLISH the succeeded bindings (so the launch
    // catch can roll them back / stop them), then throw.
    var tokenErrorSeen = false;

    final results = await Future.wait(plans.map((plan) async {
      // BLE registers by the firmware-reported bluetoothId (captured over BLE
      // after connect), not the phone-local id; Wi-Fi uses the macAddress.
      var serverDeviceId = plan.deviceId;
      String? connectedName;
      if (transport == 'ble') {
        final connector = _ref.read(bleConnectorProvider);
        final fwId = connector.getFirmwareSessionId(plan.deviceId);
        if (fwId != null && fwId.isNotEmpty) {
          serverDeviceId = fwId;
        } else {
          appLogger.w(
            'ProtocolPlus: no firmware bluetoothId for ${plan.deviceId}; '
            'using local id',
          );
        }
        // Live "Connected to <name>" advertised name — used when neither the
        // org registry nor the paired list resolved a name.
        connectedName = connector.getConnectedDeviceName(plan.deviceId);
      }
      // Send the device's NAME (never the raw mac/bluetoothId): registered name
      // → live connected name → mac as last resort.
      final deviceName = nameByDevice[plan.deviceId.trim().toUpperCase()] ??
          connectedName ??
          plan.deviceId;
      try {
        final result = await startProtocolPlus(
          protocolPlusId: plan.plusId,
          deviceName: deviceName,
          macAddress: serverDeviceId,
          transport: transport,
          // Register under the client in Client mode so the backend ties the
          // run to the client (live feed name, history). Guest → null + guest.
          clientId: clientId,
          isGuestMode: clientId == null || clientId.isEmpty,
          advancedSettings: plan.advanced.toJson(),
        );
        if (result.sessionId.isEmpty) {
          appLogger
              .e('ProtocolPlus: empty server sessionId for ${plan.deviceId}');
          return null;
        }
        appLogger.i(
          'ProtocolPlus: registered ${plan.deviceId} '
          '(serverSessionId=${result.sessionId}, count=${result.protocolCount})',
        );
        return ProtocolPlusBinding(
          localMac: plan.deviceId,
          serverDeviceId: serverDeviceId,
          serverSessionId: result.sessionId,
          plusId: plan.plusId,
          // Same name we just registered with — the identity pause/resume must
          // use (see [ProtocolPlusBinding.deviceName]).
          deviceName: deviceName,
        );
      } on DioException catch (e) {
        // Flag token/subscription rejections; we throw after publishing (below)
        // so already-registered devices can be rolled back by the launch catch.
        if (isTokenOrSubscriptionError(e)) {
          tokenErrorSeen = true;
        }
        appLogger.e('ProtocolPlus: failed to register ${plan.deviceId}: $e');
        return null;
      } catch (e) {
        appLogger.e('ProtocolPlus: failed to register ${plan.deviceId}: $e');
        return null;
      }
    }));

    final bindings = results.whereType<ProtocolPlusBinding>().toList();
    // Publish — the session screen is (or will be) watching this key. Setting
    // the value is safe whether the screen subscribed before or after us.
    _ref.read(protocolPlusBindingsProvider(sessionId).notifier).state =
        bindings;
    appLogger.i(
      'ProtocolPlus: published ${bindings.length} binding(s) for session '
      '$sessionId',
    );
    // Bindings are now published, so launchSession's catch can stop any that
    // succeeded before this throw aborts the run.
    if (tokenErrorSeen) {
      throw const InsufficientTokensException();
    }
    return bindings;
  }

  /// Best-effort map of (normalized device id) → registered org device name.
  /// BLE units advertise on a MAC ±1 (last byte) from the registered hardware
  /// MAC, so each id and its ±1 variants are matched. Display-only — falls back
  /// to the device id when no match is found, so failures here never block a run.
  Future<Map<String, String>> _resolveRegisteredNames(
    List<String> deviceIds,
  ) async {
    final nameByDevice = <String, String>{};
    if (deviceIds.isEmpty) return nameByDevice;
    String norm(String s) => s.trim().toUpperCase();
    String? adjacentMac(String mac, int delta) {
      final parts = norm(mac).split(':');
      if (parts.length != 6) return null;
      final last = int.tryParse(parts.last, radix: 16);
      if (last == null) return null;
      parts[5] = ((last + delta) & 0xFF)
          .toRadixString(16)
          .padLeft(2, '0')
          .toUpperCase();
      return parts.join(':');
    }

    // Friendly names are the name the device was CONNECTED/registered with, from
    // BOTH sources (one per transport): the org WiFi/cloud registry AND this
    // phone's locally-paired BLE devices. The WiFi org provider deliberately
    // excludes BLE, so without the paired list a BLE device's name would wrongly
    // fall back to its raw mac/bluetoothId.
    final nameByMac = <String, String>{};
    try {
      final registered = await _ref.read(wifiDevicesByOrgProvider.future);
      for (final d in registered) {
        if (d.name.trim().isNotEmpty) nameByMac[norm(d.macAddress)] = d.name;
      }
    } catch (e) {
      appLogger.w('ProtocolPlus: could not load WiFi device names: $e');
    }
    try {
      final paired = await _ref.read(bleRepositoryProvider).getPairedDevices();
      for (final p in paired) {
        if (p.name.trim().isNotEmpty) {
          nameByMac.putIfAbsent(norm(p.macAddress), () => p.name);
        }
      }
    } catch (e) {
      appLogger.w('ProtocolPlus: could not load paired BLE device names: $e');
    }

    for (final deviceId in deviceIds) {
      final id = norm(deviceId);
      final candidates = <String>[id];
      final plusOne = adjacentMac(id, 1);
      if (plusOne != null) candidates.add(plusOne);
      final minusOne = adjacentMac(id, -1);
      if (minusOne != null) candidates.add(minusOne);
      for (final c in candidates) {
        final name = nameByMac[c];
        if (name != null) {
          nameByDevice[id] = name;
          break;
        }
      }
    }
    return nameByDevice;
  }

  /// Open ONE `/sessions` socket and route each server `START_PROTOCOL` to the
  /// matching device in [bindings]. Supports multiple devices, each with its
  /// own server session and (possibly different) Protocol Plus template.
  Future<void> connectAll({
    required List<ProtocolPlusBinding> bindings,
    required SessionEngine engine,
    String? localSessionId,
  }) async {
    final incoming =
        bindings.where((b) => b.serverSessionId.isNotEmpty).toList();
    if (incoming.isEmpty) {
      appLogger.w('ProtocolPlus: connectAll called with no valid bindings');
      return;
    }

    // If a live socket is already wired to these exact bindings (e.g. the user
    // navigated away and back into the session screen mid-run), keep it instead
    // of recycling. This removes the brief reconnect gap during which a server
    // START_PROTOCOL switch could be missed. The SessionEngine for a given
    // sessionId is the same cached instance across re-entry, so the existing
    // socket's handler still targets the right engine.
    if (_socket != null &&
        (_socket?.connected ?? false) &&
        _sameBindings(_bindings, incoming)) {
      appLogger.i(
        'ProtocolPlus: reusing existing live socket '
        '(${incoming.length} binding(s)) — skipping reconnect',
      );
      return;
    }

    // Tear down any previous connection before opening a new one.
    dispose();

    _bindings
      ..clear()
      ..addAll(incoming);
    _localSessionId = localSessionId;
    _terminalHandled = false;
    _engine = engine;
    _pendingSwitches.clear();
    _serverStoppedDevices.clear();
    _slotIdByDevice.clear();
    _highestAppliedIndex.clear();
    _localSwitchInFlight.clear();
    _breakElapsedAt.clear();
    _orderedIdsCache.clear();

    // Apply any protocol switch that was held while a device was disconnected,
    // the moment that device reconnects (BLE). Survives screen changes.
    _connStatesSub?.cancel();
    _lastConnStates = {};
    _connStatesSub = _ref
        .read(bleConnectorProvider)
        .connectionStates
        .listen(_applyPendingSwitchesOn);

    // Safety net for the above: re-attempt held switches on a fixed cadence too,
    // not only on the connection-state edge. Covers missed transitions and
    // switches re-queued after a failed/timed-out write.
    _pendingSwitchReconciler?.cancel();
    _pendingSwitchReconciler = Timer.periodic(
      const Duration(seconds: 4),
      (_) => _reconcilePendingSwitches(),
    );

    final storage = _ref.read(secureStorageProvider);
    final token = await storage.getAccessToken();
    _organizationId = await storage.getSelectedOrgId();

    // Detect run completion app-scoped (not tied to the screen): when the engine
    // reaches a terminal state, end the run everywhere — even if no SessionScreen
    // is mounted. This is what frees the device after an off-screen Plus finish.
    // fireImmediately:true also covers the race where the run already ended
    // before registration produced these bindings (engine already terminal).
    // A device stopped ON THE DEVICE mid-sequence. Each Plus device owns its own
    // server session, so stop exactly that one — the others keep running and
    // keep receiving their switches.
    engine.onPlusDeviceStoppedByUser =
        (mac) => unawaited(_handlePlusDeviceStopped(mac));

    // Tell the engine which backend session each of OUR devices lives in, so a
    // per-device pause/resume/stop is addressed to the session that actually
    // holds it. A Plus device owns its own; anything not bound here is a normal
    // device and the engine falls back to the shared normal session.
    engine.backendSessionIdForDevice =
        (mac) => _bindingForDevice(mac)?.serverSessionId;

    _removeEngineListener?.call();
    _removeEngineListener = engine.addListener(
      (state) {
        if (state.status == SessionStatus.completed ||
            state.status == SessionStatus.stopped) {
          unawaited(_finishRun(stopServer: true));
          return;
        }
        // Fire a due switch ourselves rather than waiting for the server's
        // socket broadcast — this listener runs on engine state changes, and
        // those keep happening off BLE telemetry while iOS has us suspended
        // during a call. See [_maybeDispatchLocalSwitch].
        _maybeDispatchLocalSwitch(state);
      },
      fireImmediately: true,
    );

    // Derive the socket endpoint from the REST base so it tracks config changes.
    // Shared with the org-wide live-session + credits feeds via [SessionsSocket]
    // so all consumers dial the identical host/proxy path.
    appLogger.i(
      'ProtocolPlus: connecting socket → ${SessionsSocket.urlFor('/sessions')} '
      '(path=${SessionsSocket.path})',
    );

    final socket = SessionsSocket.buildSocket(
      token: token,
      namespace: '/sessions',
    );
    _socket = socket;

    socket.onConnect((_) {
      appLogger.i('ProtocolPlus: ✅ socket connected (id=${socket.id})');
      // Join the org room so the server's room-scoped `session-event`
      // (SESSION_STOPPED) broadcasts reach us — mirrors the web app. Re-emitted
      // on every (re)connect so it survives reconnects.
      final orgId = int.tryParse(_organizationId ?? '');
      if (orgId != null) {
        socket.emit('subscribe-organization', {'organizationId': orgId});
        appLogger.i('ProtocolPlus: subscribed to organization-$orgId');
      } else {
        appLogger.w(
          'ProtocolPlus: no organizationId — cannot subscribe to stop events',
        );
      }
      // Anything broadcast while we were disconnected is gone — the server
      // does not replay START_PROTOCOL. Ask it where we should be.
      unawaited(resyncMissedSwitches(reason: 'socket-reconnect'));
    });
    socket.onDisconnect(
        (r) => appLogger.w('ProtocolPlus: socket disconnected ($r)'));
    socket.onConnectError(
      (e) => appLogger.e('ProtocolPlus: ❌ socket connect error: $e'),
    );
    socket.onError((e) => appLogger.e('ProtocolPlus: socket error: $e'));

    // DEBUG: log EVERY inbound event so we can see whether START_PROTOCOL
    // (or anything) is actually arriving from the server.
    socket.onAny(
      (event, data) => appLogger.i('ProtocolPlus: ⇐ event "$event": $data'),
    );

    // `START_PROTOCOL` is a GLOBAL broadcast from the server, so we match it to
    // one of our bindings (session + device) before acting.
    socket.on('START_PROTOCOL', (data) async {
      try {
        if (data is! Map) return;
        final evSession = data['sessionId']?.toString();
        final evMac = data['macAddress']?.toString();
        final evBt = data['bluetoothId']?.toString();

        // Find the binding whose server session matches AND whose device id
        // (local write target OR the id we registered with the server) matches
        // the event. The device may be addressed by macAddress (Wi-Fi) or
        // bluetoothId (BLE, the firmware-reported id).
        bool matchesId(ProtocolPlusBinding b, String? v) =>
            v != null &&
            v.isNotEmpty &&
            (v == b.localMac || v == b.serverDeviceId);
        ProtocolPlusBinding? binding;
        for (final b in _bindings) {
          if (b.serverSessionId != evSession) continue;
          if (matchesId(b, evMac) || matchesId(b, evBt)) {
            binding = b;
            break;
          }
        }
        if (binding == null) return;

        final index = (data['protocolIndex'] as num?)?.toInt() ?? 0;
        // Set only on a restart's event (see restartCurrentProtocol) — the
        // server's confirmed advancedSettings for the (unchanged) protocol
        // that's re-starting, and authoritative timing for the instant jump.
        // A normal switch carries neither.
        final restarted = data['restarted'] == true;

        // We may have already sent this switch ourselves when the break ran
        // out (see [_maybeDispatchLocalSwitch]) — the server's broadcast then
        // arrives as a duplicate and must NOT restart the protocol the client
        // is already receiving. A restart deliberately re-sends the same
        // index, so it is exempt.
        final highestApplied = _highestAppliedIndex[binding.localMac] ?? -1;
        if (!restarted && highestApplied >= index) {
          appLogger.i(
            'ProtocolPlus: START_PROTOCOL index=$index already applied on '
            '${binding.localMac} — ignoring duplicate',
          );
          return;
        }
        // A restart legitimately re-sends the SAME index, so it is exempt from
        // the duplicate check above. But one that is BEHIND what we have
        // already applied means the SERVER's record is stale — most likely we
        // dispatched a switch locally in the moments before its own scheduled
        // job ran. Applying it would move the device BACK a protocol
        // mid-treatment, so refuse.
        if (restarted && index < highestApplied) {
          appLogger.w(
            'ProtocolPlus: restart for index=$index REJECTED on '
            '${binding.localMac} — already on index=$highestApplied, the '
            "server's record is behind",
          );
          return;
        }
        _highestAppliedIndex[binding.localMac] = index;
        final advancedJson = data['advancedSettings'];
        final advancedOverride = (restarted && advancedJson is Map)
            ? AdvancedSettings.fromJson(Map<String, dynamic>.from(advancedJson))
            : null;

        // The event's `protocol` may arrive as a full populated object, a
        // partial object (no cycles), or just an id from the protocolIds array.
        // Resolve to a full Protocol (with cycles) before sending to the device.
        final protocol = await _resolveEventProtocol(data, index);
        if (protocol == null || protocol.cycles.isEmpty) {
          appLogger.e(
            'ProtocolPlus: no usable protocol for index $index — switch skipped',
          );
          return;
        }

        appLogger.i(
          'ProtocolPlus: START_PROTOCOL (session=$evSession, index=$index, '
          'device=${binding.localMac}, protocol=${protocol.templateName}, '
          'cycles=${protocol.cycles.length}, restarted=$restarted)',
        );

        // If this is a BLE run and the device's link is currently down, the
        // config+PLAY write can't reach it — HOLD the latest switch and apply it
        // the moment the device reconnects (see _applyPendingSwitchesOn).
        final isBle = engine.transport == SessionTransport.ble;
        if (isBle &&
            !_ref.read(bleConnectorProvider).isConnected(binding.localMac)) {
          _pendingSwitches[binding.localMac] = (
            protocol: protocol,
            index: index,
            advanced: advancedOverride,
          );
          // Tell the engine a switch is outstanding: while it is, the device's
          // `rs:stop` is the expected idle waiting for this protocol, not the
          // user pressing STOP on the unit.
          engine.setPlusSwitchPending(binding.localMac, true);
          appLogger.w(
            'ProtocolPlus: ${binding.localMac} not connected — holding switch '
            'index=$index until reconnect',
          );
          return;
        }

        // Write to the device using our LOCAL id (BLE remoteId / Wi-Fi mac).
        // The event's `bluetoothId` is the firmware id, which is NOT what the
        // BLE connector uses to address the device — so we must not write to it.
        final ok = await _applyDeviceSwitch(
          engine,
          binding.localMac,
          protocol,
          index,
          advancedOverride: advancedOverride,
        );
        // If the write failed/timed out (e.g. the device dropped between the
        // connection check and the write), DON'T lose the switch — queue it so
        // the reconciler retries once the link is healthy again. Otherwise the
        // device would strand on "SWITCHING".
        if (!ok) {
          _pendingSwitches[binding.localMac] = (
            protocol: protocol,
            index: index,
            advanced: advancedOverride,
          );
          engine.setPlusSwitchPending(binding.localMac, true);
          appLogger.w(
            'ProtocolPlus: switch apply failed for ${binding.localMac} '
            '(index=$index) — queued for retry',
          );
        } else {
          engine.setPlusSwitchPending(binding.localMac, false);
          if (restarted) {
            _applyRestartTimingOverride(
              engine,
              binding.localMac,
              index,
              data,
            );
          }
        }
      } catch (e) {
        appLogger.e('ProtocolPlus: failed to handle START_PROTOCOL: $e');
      }
    });

    // Server lifecycle events (room-scoped). When the server reports this run
    // STOPPED — whether from our own completion stop, a manual stop, or another
    // client/device — free the device locally so it leaves the live/busy list,
    // even if no SessionScreen is mounted.
    socket.on('session-event', (data) {
      try {
        if (data is! Map) return;
        final type = data['type']?.toString();

        // SESSION_UPDATED carries per-device telemetry (pad state, warnings,
        // faults, sensors) — the device→app channel the web card renders. Feed
        // it to the engine, which matches each device by MAC against this
        // session and ignores devices that aren't ours, so no binding gate is
        // needed here.
        if (type == 'SESSION_UPDATED') {
          final devices = data['devices'];
          final engine = _engine;
          if (devices is List && engine != null) {
            for (final dev in devices) {
              if (dev is! Map) continue;
              final m = dev.cast<String, dynamic>();
              final id = (m['macAddress'] ?? m['slotId'] ?? m['deviceName'])
                  ?.toString();
              if (id == null || id.isEmpty) continue;
              engine.updateDeviceTelemetry(id, m);
              final slotId = m['slotId']?.toString();
              if (slotId != null && slotId.isNotEmpty) {
                final binding = _bindingForDevice(id) ??
                    _bindingForServerDevice(id) ??
                    _bindingForDeviceByName(id);
                if (binding != null) {
                  _slotIdByDevice[binding.localMac] = slotId;
                }
              }
            }
          }
          return;
        }

        // SESSION_PAUSED / SESSION_RESUMED — another client or the backend
        // changed this run's lifecycle. Reconcile the local UI without
        // re-issuing device commands (mirrors the web's socket handlers).
        //
        // Scoped to the ONE device whose own server session the event names.
        // Every Plus device is registered separately and owns its own
        // `serverSessionId`, so applying this session-wide paused every other
        // device in a multi-device run along with it.
        if (type == 'SESSION_PAUSED' || type == 'SESSION_RESUMED') {
          final evSession = data['sessionId']?.toString();
          if (evSession == null || evSession.isEmpty) return;
          final binding = _bindingForSession(evSession);
          if (binding == null) return;
          _engine?.applyRemoteDeviceLifecycle(
            binding.localMac,
            type == 'SESSION_PAUSED'
                ? SessionStatus.paused
                : SessionStatus.running,
          );
          return;
        }

        if (type != 'SESSION_STOPPED') return;
        final evSession = data['sessionId']?.toString();
        if (evSession == null || evSession.isEmpty) return;
        final binding = _bindingForSession(evSession);
        if (binding == null) return;
        appLogger.i(
          'ProtocolPlus: ⇐ SESSION_STOPPED for $evSession — ending device '
          '${binding.localMac} (other devices in this run keep going)',
        );
        // Server already ended THIS device's session; free it locally without
        // re-calling stop. The whole-run teardown happens in [_finishDevice]
        // once every binding is done.
        unawaited(_finishDevice(binding.localMac, stopServer: false));
      } catch (e) {
        appLogger.e('ProtocolPlus: failed to handle session-event: $e');
      }
    });

    socket.connect();
  }

  /// Compute the correct WHOLE-SEQUENCE remaining seconds from a restart
  /// event's authoritative PER-STAGE numbers (`elapsedSeconds`,
  /// `protocolDurationSeconds` — the sample restart response's `protocolIndex:
  /// 1, elapsedSeconds: 0, remainingSeconds: 252` for a 252s stage 2), and
  /// hand it to the engine as a short-lived display override.
  ///
  /// This exists because the backend sets `deviceStartTime = restartedAt` on
  /// restart, which zeroes the WHOLE-SEQUENCE wall clock the live-feed poll's
  /// own `remainingSeconds` is computed from — not just this stage's. Left
  /// uncompensated, the on-screen countdown briefly shows close to the full
  /// session duration remaining right after a restart (looks like the timer
  /// jumped back to the very start, and — since it then barely moves for a
  /// long stretch — like the UI is stuck) until/unless the backend is fixed
  /// to rewind `deviceStartTime` by the stage's own start offset instead.
  ///
  /// `stageStartElapsed` (how far into the WHOLE sequence this stage began)
  /// is reconstructed from data already tracked locally: the sum of every
  /// earlier stage's own duration plus the break seconds between stages
  /// (`protocolPlusDurationsByDevice` / `protocolPlusDelayByDevice`, both
  /// populated at launch from the same Plus detail the durations come from).
  void _applyRestartTimingOverride(
    SessionEngine engine,
    String localMac,
    int index,
    Map data,
  ) {
    final durations = engine.protocolPlusDurationsByDevice[localMac];
    final total = engine.deviceTimers[localMac]?.totalDuration;
    if (durations == null || total == null || index >= durations.length) {
      return;
    }
    final delay = engine.protocolPlusDelayByDevice[localMac] ?? 0;
    var stageStartElapsed = delay * index;
    for (var i = 0; i < index && i < durations.length; i++) {
      stageStartElapsed += durations[i];
    }
    // Prefer the event's own elapsed/remaining for THIS stage when present
    // (right after a restart that's `elapsedSeconds: 0`); fall back to the
    // stage's full duration if the event omitted them.
    final stageElapsed = (data['elapsedSeconds'] as num?)?.toInt() ?? 0;
    final stageRemaining = (data['remainingSeconds'] as num?)?.toInt() ??
        (data['protocolDurationSeconds'] as num?)?.toInt();
    if (stageRemaining == null) return;
    final wholeSequenceRemaining =
        total.inSeconds - stageStartElapsed - stageElapsed;
    if (wholeSequenceRemaining <= 0) return;
    appLogger.i(
      'ProtocolPlus: restart timing override for $localMac — '
      'stageStartElapsed=${stageStartElapsed}s, stageRemaining=${stageRemaining}s, '
      'wholeSequenceRemaining=${wholeSequenceRemaining}s (was reporting the '
      'full ${total.inSeconds}s per the backend feed)',
    );
    engine.setPlusRestartTimingOverride(localMac, wholeSequenceRemaining);
  }

  /// Resolve the `START_PROTOCOL` payload into a full [Protocol] with cycles.
  /// Handles every shape the server may send:
  ///  - a full populated protocol object (has `cycles`)
  ///  - a partial object (only `_id`/`template_name`)
  ///  - just an id string (an element of the `protocolIds` array)
  /// When cycles are missing, the full protocol is fetched by id.
  Future<Protocol?> _resolveEventProtocol(Map data, int index) async {
    final protoJson = data['protocol'];
    String? protoId;
    Protocol? protocol;

    if (protoJson is Map) {
      final map = protoJson.cast<String, dynamic>();
      protoId = map['_id']?.toString() ?? map['id']?.toString();
      final cycles = map['cycles'];
      if (cycles is List && cycles.isNotEmpty) {
        protocol = Protocol.fromJson(map);
      }
    } else if (protoJson is String) {
      protoId = protoJson;
    }

    // Fallbacks for an id sent alongside the (possibly absent) protocol object.
    protoId ??=
        data['protocolId']?.toString() ?? data['protocol_id']?.toString();

    if ((protocol == null || protocol.cycles.isEmpty) &&
        protoId != null &&
        protoId.isNotEmpty) {
      try {
        protocol = await _ref.read(protocolDetailProvider(protoId).future);
      } catch (e) {
        appLogger.e(
          'ProtocolPlus: failed to fetch protocol id=$protoId (index=$index): $e',
        );
      }
    }

    return protocol;
  }

  /// True when two binding lists describe the same run — same set of
  /// (localMac, serverSessionId) pairs — so a live socket can be reused instead
  /// of being torn down and reconnected.
  bool _sameBindings(
    List<ProtocolPlusBinding> a,
    List<ProtocolPlusBinding> b,
  ) {
    if (a.length != b.length) return false;
    String key(ProtocolPlusBinding x) => '${x.localMac}|${x.serverSessionId}';
    final sa = a.map(key).toSet();
    final sb = b.map(key).toSet();
    return sa.length == sb.length && sa.containsAll(sb);
  }

  /// The binding whose OWN server session is [serverSessionId], or null when the
  /// event belongs to a run that isn't ours. Every Plus device registers
  /// separately, so this is what makes a socket event device-scoped instead of
  /// run-scoped.
  ProtocolPlusBinding? _bindingForSession(String serverSessionId) {
    for (final b in _bindings) {
      if (b.serverSessionId == serverSessionId) return b;
    }
    return null;
  }

  /// End ONE device of a multi-device run, leaving the others alone.
  ///
  /// This is the per-device half of [_finishRun]. Stopping one unit used to run
  /// the whole-run teardown — which STOPped every bound device and disposed the
  /// controller — so stopping device 1 also killed device 2, and device 2's own
  /// server session was never closed, leaving it locked as "Running —
  /// controlled elsewhere" until the backend timed it out.
  ///
  /// Idempotent per device via [_finishedDevices]. Once every binding has been
  /// finished it hands over to [_finishRun] for the shared teardown (socket,
  /// background service, local active session).
  Future<void> _finishDevice(
    String localMac, {
    required bool stopServer,
  }) async {
    if (_terminalHandled) return; // whole run already torn down
    if (!_finishedDevices.add(localMac)) return;

    final engine = _engine;
    final binding = _bindingForDevice(localMac);

    appLogger.i(
      'ProtocolPlus: finishing device $localMac '
      '(${_finishedDevices.length}/${_bindings.length} done)',
    );

    // Drop any held switch — it is never being applied to a finished device.
    _pendingSwitches.remove(localMac);
    engine?.setPlusSwitchPending(localMac, false);

    // Terminal STOP for THIS device only. The server can't reach a BLE unit, and
    // the firmware self-stop is the only other thing that ends a Plus run, so an
    // explicit stop is what guarantees the hardware halts. Idempotent.
    if (engine != null) {
      try {
        await engine.stopDevice(localMac);
      } catch (e) {
        appLogger.w('ProtocolPlus: stopDevice($localMac) failed: $e');
      }
    }

    // Close this device's own server session so its tokens are released and it
    // stops occupying a slot in the org-wide live feed. Skipped when the server
    // already closed it (a device-initiated stop, or a SESSION_STOPPED echo).
    if (stopServer && binding != null) {
      await _stopServerSessionForBinding(binding);
    }

    if (_bindings.isNotEmpty &&
        _bindings.every((b) => _finishedDevices.contains(b.localMac))) {
      appLogger.i('ProtocolPlus: every device finished — tearing down the run');
      await _finishRun(stopServer: false);
    }
  }

  /// The binding driving [localMac], or null if that device isn't ours.
  ProtocolPlusBinding? _bindingForDevice(String localMac) {
    for (final b in _bindings) {
      if (b.localMac == localMac) return b;
    }
    return null;
  }

  ProtocolPlusBinding? _bindingForServerDevice(String serverDeviceId) {
    for (final b in _bindings) {
      if (b.serverDeviceId == serverDeviceId) return b;
    }
    return null;
  }

  ProtocolPlusBinding? _bindingForDeviceByName(String deviceName) {
    for (final b in _bindings) {
      if (b.deviceName == deviceName) return b;
    }
    return null;
  }

  /// End-of-run teardown, app-scoped so it works even with no screen mounted:
  ///   1. (optionally) tell the server to stop — it deletes the session, cancels
  ///      the remaining Plus jobs, and broadcasts SESSION_STOPPED to other clients.
  ///   2. remove the LOCAL active session so the device leaves the busy list.
  ///   3. stop the background service and tear down the socket.
  /// Idempotent — runs once per run via [_terminalHandled].
  Future<void> _finishRun({required bool stopServer}) async {
    if (_terminalHandled) return;
    _terminalHandled = true;
    final localId = _localSessionId;
    final engine = _engine;

    // Snapshot the completed run for post-session review BEFORE tearing down
    // (removeSession/stopService), so the "needs review" card survives the live
    // card being dropped. Idempotent — the engine tick may have queued it too.
    engine?.enqueuePendingOutcome();

    // Belt-and-suspenders terminal STOP. Nothing else guarantees the physical
    // device halts at end-of-run: the server's stop can't reach a BLE unit at
    // all, and the firmware self-stop (per-protocol totalDuration) is the only
    // thing ending a Plus run — if it misfires (a late/half-applied switch, a
    // wrong duration) the device keeps running long after the app shows
    // "completed". Explicitly STOP every bound device here. stopDevice() is
    // idempotent and already handles WiFi (playCmd=2) vs BLE and the
    // disconnected/idle-between-protocols Plus case, so a redundant stop on an
    // already-stopped device is harmless.
    if (engine != null) {
      for (final b in _bindings) {
        try {
          await engine.stopDevice(b.localMac);
        } catch (e) {
          appLogger.w(
            'ProtocolPlus: terminal stopDevice(${b.localMac}) failed: $e',
          );
        }
      }
    }

    if (stopServer) {
      try {
        await stopServerSession();
      } catch (e) {
        appLogger.e('ProtocolPlus: stopServerSession during finish failed: $e');
      }
    }

    if (localId != null && localId.isNotEmpty) {
      try {
        await _ref.read(activeSessionsProvider.notifier).removeSession(localId);
      } catch (e) {
        appLogger.e('ProtocolPlus: removeSession($localId) failed: $e');
      }
      try {
        await _ref
            .read(backgroundSessionRuntimeProvider.notifier)
            .stopService(sessionId: localId);
      } catch (e) {
        appLogger.e('ProtocolPlus: stopService($localId) failed: $e');
      }
    }

    dispose();
  }

  /// On each BLE connection-state change, replay a held protocol switch for any
  /// bound device that JUST transitioned to `connected`.
  void _applyPendingSwitchesOn(Map<String, BleConnectionStatus> states) {
    final engine = _engine;
    if (engine == null) {
      _lastConnStates = Map.of(states);
      return;
    }
    for (final b in _bindings) {
      final prev = _lastConnStates[b.localMac];
      final now = states[b.localMac];
      final justConnected = now == BleConnectionStatus.connected &&
          prev != BleConnectionStatus.connected;
      if (!justConnected) continue;
      _applyPendingSwitch(engine, b.localMac, reason: 'reconnected');
    }
    _lastConnStates = Map.of(states);
  }

  /// Fixed-cadence safety net: re-apply any held switch for a device that is
  /// CURRENTLY connected, regardless of whether we observed the reconnect edge.
  /// This is what converges a run that would otherwise sit on "SWITCHING"
  /// because a connection-state transition was missed or a write timed out.
  void _reconcilePendingSwitches() {
    final engine = _engine;
    if (engine == null || _pendingSwitches.isEmpty) return;
    final connector = _ref.read(bleConnectorProvider);
    for (final b in _bindings) {
      if (!_pendingSwitches.containsKey(b.localMac)) continue;
      if (!connector.isConnected(b.localMac)) continue;
      _applyPendingSwitch(engine, b.localMac, reason: 'reconciler');
    }
  }

  /// Remove and apply the held switch for [mac] (no-op if none). The synchronous
  /// `remove` before any await makes this safe against the connection-state
  /// listener and the reconciler racing for the same entry — whoever removes it
  /// first applies it; the other sees null and skips.
  void _applyPendingSwitch(SessionEngine engine, String mac,
      {required String reason}) {
    if (!_pendingSwitches.containsKey(mac)) return;

    // THE BREAK IS PART OF THE PROTOCOL, not dead air to be skipped. A unit that
    // comes back in range partway through its break must serve the rest of that
    // break and only then take the next protocol — pushing the switch the instant
    // the link returns cuts the gap short and starts the next sub-protocol early.
    // Nothing is scheduled here: the switch stays held and the 4s reconciler
    // applies it as soon as the break is spent, so a second outage in the
    // meantime is handled by the same path.
    final breakLeft = engine.remainingPlusBreak(mac);
    if (breakLeft > Duration.zero) {
      // Keep the engine's "switch outstanding" flag set: it is what stops the
      // device's idle `rs:stop` from being read as the user stopping the unit.
      engine.setPlusSwitchPending(mac, true);
      appLogger.i(
        'ProtocolPlus: $mac back in range mid-break — serving the remaining '
        '${breakLeft.inSeconds}s of break before the next protocol (via=$reason)',
      );
      return;
    }

    final pending = _pendingSwitches.remove(mac);
    if (pending == null) return;
    appLogger.i(
      'ProtocolPlus: applying held switch for $mac (index=${pending.index}, '
      'via=$reason)',
    );
    // No longer HELD, but the write below still keeps the device idle for a few
    // seconds — applyProtocolPlusSwitch marks itself in-flight for that, so the
    // stop detector stays suppressed across the handover.
    engine.setPlusSwitchPending(mac, false);
    unawaited(
      engine
          .applyProtocolPlusSwitch(
        mac,
        pending.protocol,
        pending.index,
        advancedOverride: pending.advanced,
      )
          .then((ok) {
        // Re-queue on failure so the next reconciler tick retries — keep trying
        // until the device actually accepts the switch.
        if (!ok && _engine != null) {
          _pendingSwitches[mac] = pending;
          engine.setPlusSwitchPending(mac, true);
          appLogger.w(
            'ProtocolPlus: held switch for $mac (index=${pending.index}) '
            'still failing — will retry',
          );
        }
      }),
    );
  }

  void dispose() {
    _removeEngineListener?.call();
    _removeEngineListener = null;
    _connStatesSub?.cancel();
    _connStatesSub = null;
    _pendingSwitchReconciler?.cancel();
    _pendingSwitchReconciler = null;
    _pendingSwitches.clear();
    _serverStoppedDevices.clear();
    _finishedDevices.clear();
    _highestAppliedIndex.clear();
    _localSwitchInFlight.clear();
    _breakElapsedAt.clear();
    _orderedIdsCache.clear();
    _lastConnStates = {};
    // Detach before dropping the reference, or a late confirmation from an
    // engine that outlives this run would call back into a torn-down controller.
    _engine?.onPlusDeviceStoppedByUser = null;
    _engine?.backendSessionIdForDevice = null;
    _engine = null;
    try {
      _socket?.dispose();
    } catch (_) {}
    _socket = null;
    _bindings.clear();
    _localSessionId = null;
    _organizationId = null;
  }
}

/// Ordered display names for the Protocol Plus sequence chips. Prefers the
/// populated sub-protocol template names; falls back to the raw ids when the
/// server only returned ids.
List<String> _protocolPlusSequenceNames(
  List<Protocol> populated,
  List<String> orderedIds,
) {
  if (populated.isNotEmpty) {
    return populated.map((p) => p.templateName).toList();
  }
  return List<String>.from(orderedIds);
}

/// Advanced settings derived from a protocol's own fields. Keeps the
/// edge-cycle flags (cycle1/cycle5) and vibration range in sync with the
/// protocol so the firmware doesn't run an unexpected hot initiation cycle.
AdvancedSettings _advancedFromProtocol(Protocol p) => AdvancedSettings(
      cycle1Initiation: p.cycle1,
      cycle5Completion: p.cycle5,
      vibrationSweepMin: p.vibmin,
      vibrationSweepMax: p.vibmax,
      vibMin: p.vibmin,
      vibMax: p.vibmax,
      hotDrop: p.hotdrop,
      coldDrop: p.colddrop,
    );

/// One device's selection for a session launch. [protocol] is the user's pick;
/// when it's a Protocol Plus template, the run is server-driven (protocol[0]
/// starts locally, the rest arrive via the `/sessions` socket).
class SessionDeviceSelection {
  final String deviceId;
  final String? macAddress;
  final Protocol protocol;
  final AdvancedSettings advanced;

  const SessionDeviceSelection({
    required this.deviceId,
    this.macAddress,
    required this.protocol,
    required this.advanced,
  });
}

String _macAddressForSelection(
  String deviceId,
  List<SessionDeviceSelection> selections,
) {
  final macAddress = selections
      .firstWhere((selection) => selection.deviceId == deviceId)
      .macAddress
      ?.trim();
  return macAddress == null || macAddress.isEmpty ? deviceId : macAddress;
}

/// Single-device Protocol Plus entry point (auto-detect from the protocol list).
/// Kept for callers that only know a plusId + deviceId; delegates to
/// [launchSession].
Future<void> launchProtocolPlusSession(
  WidgetRef ref,
  BuildContext context, {
  required Protocol plusProtocol,
  required String deviceId,
  required String transport,
}) {
  return launchSession(
    ref,
    context,
    selections: [
      SessionDeviceSelection(
        deviceId: deviceId,
        protocol: plusProtocol,
        advanced: _advancedFromProtocol(plusProtocol),
      ),
    ],
    transport: transport,
  );
}

/// Unified session launcher. Handles any mix of normal protocols and Protocol
/// Plus templates across multiple devices in ONE session/engine:
///   - normal device  → its protocol runs and auto-completes as usual.
///   - Plus device     → protocol[0] starts locally, the server schedules the
///                        switches, and one socket routes each `START_PROTOCOL`
///                        to the right device.
/// Every selected device is started; Plus devices are each registered with the
/// server and wired into the live session screen via per-device bindings.
Future<void> launchSession(
  WidgetRef ref,
  BuildContext context, {
  required List<SessionDeviceSelection> selections,
  required String transport,
  String? delayedDeviceId,
  String? clientId,
  GuidedAssessmentData? intake,
  SessionCoachRun? sessionCoach,
}) async {
  if (selections.isEmpty) return;
  // First moment a notification may be needed (unit out of range).
  unawaited(LocalNotificationService.instance.askPermissionOnce());
  final controller = ref.read(protocolPlusControllerProvider);
  final transportEnum =
      transport == 'wifi' ? SessionTransport.wifi : SessionTransport.ble;
  final deviceIds = selections.map((s) => s.deviceId).toList();
  String? sessionId;
  try {
    final protocolByDevice = <String, Protocol>{};
    final advancedByDevice = <String, AdvancedSettings>{};
    final plusDeviceIds = <String>{};
    final durationsByDevice = <String, int>{};
    final plusPlans = <ProtocolPlusRegistration>[];
    // Per-device tracker data so each Plus device gets its own progress card.
    final plusNameByDevice = <String, String>{};
    final plusSequenceByDevice = <String, List<String>>{};
    final plusDurationsByDevice = <String, List<int>>{};
    final plusDelayByDevice = <String, int>{};

    // Admin-defined post-session questions per protocol (incl. each Plus
    // sub-protocol), for the post-session outcomes sheet.
    final questionsByProtocolName = <String, List<ProtocolQuestion>>{};
    void recordQuestions(Protocol p) {
      if (p.questions.isNotEmpty) {
        questionsByProtocolName[p.templateName] = p.questions;
      }
    }

    for (final sel in selections) {
      if (sel.protocol.isProtocolPlus) {
        final detail = await controller.getProtocolPlusDetail(sel.protocol.id);
        final orderedIds = detail.protocolIds;
        final populated = detail.protocols;
        if (orderedIds.isEmpty && populated.isEmpty) {
          throw StateError(
              'Protocol Plus "${sel.protocol.templateName}" has no protocols');
        }
        // protocol[0] full object (cycles). Prefer populated; never fetch plus id.
        Protocol first;
        if (populated.isNotEmpty && populated.first.cycles.isNotEmpty) {
          first = populated.first;
        } else {
          final fid = orderedIds.first;
          if (fid == sel.protocol.id) {
            throw StateError('protocolIds[0] equals the plus id ($fid)');
          }
          first = await ref.read(protocolDetailProvider(fid).future);
        }
        if (first.cycles.isEmpty) {
          throw StateError('protocol[0] (${first.templateName}) has no cycles');
        }
        // _advancedFromProtocol derives protocol[0]'s OWN fields
        // (cycle1/cycle5, vibration range, hot/cold drop) — but it must not
        // discard what the user actually chose in the Protocol Plus
        // Advanced Settings panel (vibration on/off, lights, flip,
        // hot/cold %). Layer those 4 user-facing fields from sel.advanced
        // on top, so they reach both the device write below and the
        // POST /protocol-plus/start body via plusPlans.
        final advanced = _advancedFromProtocol(first).copyWith(
          vibrationMode: sel.advanced.vibrationMode,
          lights: sel.advanced.lights,
          flipSettings: sel.advanced.flipSettings,
          hotPercent: sel.advanced.hotPercent,
          coldPercent: sel.advanced.coldPercent,
          // Start Delay applies to the FIRST sub-protocol only (this is
          // protocol[0]). It reaches the device as `sDelay` in the BLE
          // config write, and the backend as `advancedSettings.startDelay`
          // in POST /protocol-plus/start — the backend must add it to when
          // it schedules the protocol[1] switch, or protocol[0] gets cut
          // short by that many seconds. Later sub-protocols carry no
          // startDelay (see _advancedFromProtocol / the switch handler).
          startDelay: sel.advanced.startDelay,
        );
        protocolByDevice[sel.deviceId] = first;
        advancedByDevice[sel.deviceId] = advanced;
        plusDeviceIds.add(sel.deviceId);
        if (detail.totalDuration > 0) {
          durationsByDevice[sel.deviceId] = detail.totalDuration;
        }
        plusPlans.add(ProtocolPlusRegistration(
          deviceId: sel.deviceId,
          plusId: sel.protocol.id,
          advanced: advanced,
        ));
        plusNameByDevice[sel.deviceId] = detail.templateName;
        plusSequenceByDevice[sel.deviceId] =
            _protocolPlusSequenceNames(populated, orderedIds);
        // Questions for each sub-protocol (populated docs carry them; `first`
        // covers the ids-only case where only protocol[0] was fetched).
        recordQuestions(first);
        for (final p in populated) {
          recordQuestions(p);
        }
        // Per-sub-protocol durations in the SAME order as the sequence names,
        // so the live tracker can show each protocol's time under its name.
        plusDurationsByDevice[sel.deviceId] =
            populated.map((p) => p.totalDurationSeconds).toList();
        plusDelayByDevice[sel.deviceId] = detail.delay;
      } else {
        protocolByDevice[sel.deviceId] = sel.protocol;
        advancedByDevice[sel.deviceId] = sel.advanced;
        recordQuestions(sel.protocol);
      }
    }

    sessionId = const Uuid().v4();
    final engine = ref.read(sessionEngineFamilyProvider(sessionId).notifier);
    // Thread the Client/Guest + Guided Assessment context so the intake POSTed
    // on session capture carries clientType/clientId and the guided fields.
    final protocolMetadataByDeviceId = <String, Map<String, dynamic>>{
      for (final id in deviceIds)
        id: {
          'protocolId': protocolByDevice[id]!.id,
          'macAddress': _macAddressForSelection(id, selections),
          'advancedSettings': advancedByDevice[id]!.toJson(),
        },
    };
    if (sessionCoach != null && !sessionCoach.isValid) {
      throw StateError('The Session Coach plan is incomplete.');
    }
    engine.setClientContext(
      clientId: clientId,
      intake: intake,
      sessionCoach: sessionCoach,
      protocolMetadataByDeviceId: protocolMetadataByDeviceId,
    );
    final commonProtocol = protocolByDevice[deviceIds.first]!;
    final commonAdvanced = advancedByDevice[deviceIds.first]!;
    final effectiveDelayedDeviceId =
        delayedDeviceId != null && deviceIds.contains(delayedDeviceId)
            ? delayedDeviceId
            : null;

    // Register the ActiveSession record SYNCHRONOUSLY, right here at launch —
    // not later, from the session screen's own bootstrap once it happens to
    // notice the engine went "running". That later path depends on this
    // exact screen instance watching the exact right engine key, which has
    // proven fragile (a re-entered/backgrounded screen can miss it
    // entirely, silently leaving no ActiveSession record at all). Doing it
    // here means EVERY session launched through this function is guaranteed
    // a record — with its real total duration — the moment it starts,
    // independent of any screen's lifecycle. This is what makes the
    // app-wide outcome watchdog (SessionOutcomeGate) actually able to
    // guarantee "every session ends up in history, no matter how or where
    // it ends": it reads ActiveSession.totalDurationSeconds, which was
    // previously never set anywhere and always silently defaulted to 0.
    final maxTotalDurationSeconds = deviceIds.map((id) {
      // Protocol Plus: protocolByDevice[id] is only protocol[0] of the
      // sequence (see above), so computing the firmware duration off it
      // would give protocol[0]'s own runtime, not the whole sequence's.
      // durationsByDevice[id] already holds the correct whole-sequence
      // total (detail.totalDuration from the Plus detail API) — using
      // protocol[0]'s duration here previously made ActiveSession.
      // totalDurationSeconds too short, which made SessionOutcomeGate's
      // watchdog force the post-session screen the moment sub-protocol[0]
      // finished, even though the sequence was still meant to continue.
      if (plusDeviceIds.contains(id)) {
        final plusTotal = durationsByDevice[id];
        if (plusTotal != null && plusTotal > 0) {
          // A Plus Start Delay lengthens the whole run by that much (it
          // sits before protocol[0]) — the backend adds it to when the
          // protocol[1] switch fires, so the sequence total the
          // watchdog checks must include it too.
          final plusStartDelay = advancedByDevice[id]?.startDelay ?? 0;
          return plusTotal + plusStartDelay;
        }
      }
      final proto = protocolByDevice[id];
      final settings = advancedByDevice[id];
      if (proto == null || settings == null) return 0;
      final applyStartDelay = settings.startDelay > 0 &&
          (effectiveDelayedDeviceId == null || effectiveDelayedDeviceId == id);
      return SessionEngine.computeEffectiveTotalDurationSeconds(
        proto,
        settings,
        applyStartDelay: applyStartDelay,
      );
    }).fold<int>(0, (a, b) => a > b ? a : b);
    await ref.read(activeSessionsProvider.notifier).createSession(
          sessionId: sessionId,
          protocolId: commonProtocol.id,
          protocolName: commonProtocol.templateName,
          deviceIds: deviceIds,
          transport: transport,
          totalDurationSeconds: maxTotalDurationSeconds,
        );

    engine.prepareSession(deviceIds: deviceIds, transport: transportEnum);
    engine.loadSession(
      commonProtocol,
      deviceIds,
      transport: transportEnum,
      advancedSettings: commonAdvanced,
      advancedSettingsByDevice: advancedByDevice,
      delayedDeviceId: effectiveDelayedDeviceId,
      protocolByDevice: protocolByDevice,
      wifiConfigAlreadyPublished: false,
    );
    // AFTER loadSession (which rebuilds the engine state) so the questions
    // aren't wiped — this was why the outcomes sheet showed none.
    engine.setSessionQuestions(questionsByProtocolName);
    if (plusDeviceIds.isNotEmpty) {
      engine.setProtocolPlusDevices(plusDeviceIds);
      if (durationsByDevice.isNotEmpty) {
        engine.setDeviceTotalDurations(durationsByDevice);
      }
      if (plusSequenceByDevice.isNotEmpty) {
        engine.setProtocolPlusSequencesByDevice(
          plusNameByDevice,
          plusSequenceByDevice,
          delayByDevice: plusDelayByDevice,
          durationsByDevice: plusDurationsByDevice,
        );
      }
    }
    engine.applySessionClockOffsetFromWallAnchor(DateTime.now());

    final sid = sessionId;

    // Register the run with the BACKEND *before* starting the device — and AWAIT
    // it. The backend locks/deducts tokens on /sessions/start (and
    // /protocol-plus/start), so an insufficient-tokens / no-subscription
    // rejection must BLOCK the run (web parity). A token rejection throws
    // [InsufficientTokensException], caught below: the engine never starts and
    // any already-registered side is rolled back. (Transient network failures
    // stay tolerant — they return null/fewer bindings, so an affordable run
    // still proceeds offline.)
    final normalSelections =
        selections.where((s) => !s.protocol.isProtocolPlus).toList();

    if (plusPlans.isNotEmpty) {
      final bindings = await controller.registerAndPublishBindings(
        sessionId: sid,
        plans: plusPlans,
        transport: transport,
        clientId: clientId,
      );
      // Flag these backend sessions as owned by this phone so the live feed
      // treats them as controllable own-runs (not foreign), and map each back
      // to the local engine for safe re-open from the History live tab.
      final live = ref.read(liveSessionsProvider.notifier);
      final mapNotifier = ref.read(ownBackendToLocalSessionProvider.notifier);
      for (final b in bindings) {
        live.markOwned(b.serverSessionId);
        mapNotifier.update((m) => {...m, b.serverSessionId: sid});
      }
    }

    // Create a BACKEND session for the NORMAL (non-Plus) device subset so the
    // run shows up in the org-wide live-session feed (parity with the web app)
    // and so the backend locks tokens. The backend sessionId is published to
    // [normalServerSessionIdProvider] so the live session screen can drive
    // pause/resume/stop (and so the terminal stop reliably deducts tokens).
    if (normalSelections.isNotEmpty) {
      final specs = normalSelections.map((s) {
        // Same delay-gating rule as SessionEngine's own: a start delay
        // only applies to every device when no specific device was
        // singled out, or to just that one device when it was.
        final applyStartDelay = s.advanced.startDelay > 0 &&
            (effectiveDelayedDeviceId == null ||
                effectiveDelayedDeviceId == s.deviceId);
        return NormalDeviceSpec(
          localMac: s.deviceId,
          protocolId: s.protocol.id,
          protocolName: s.protocol.templateName,
          advancedSettings: s.advanced.toJson(),
          // The delay/cycle1/cycle5-ADJUSTED duration — not the
          // protocol's plain totalDurationSeconds — so the backend
          // session record (the live screen's timer source of truth)
          // matches what was actually sent to the device over BLE.
          totalDurationSeconds:
              SessionEngine.computeEffectiveTotalDurationSeconds(
            s.protocol,
            s.advanced,
            applyStartDelay: applyStartDelay,
          ),
        );
      }).toList();
      final backendId =
          await ref.read(sessionSyncServiceProvider).startServerSession(
                devices: specs,
                transport: transport,
                clientId: clientId,
              );
      if (backendId != null) {
        ref.read(normalServerSessionIdProvider(sid).notifier).state = backendId;
        ref.read(liveSessionsProvider.notifier).markOwned(backendId);
        ref.read(ownBackendToLocalSessionProvider.notifier).update(
              (m) => {...m, backendId: sid},
            );
      }
    }

    // Backend accepted the run (tokens are locked) — NOW start the device.
    await engine.start();

    // Open the session screen. The devices are running and the backend bindings
    // are already published, so the screen wires its socket immediately.
    if (!context.mounted) return;
    context.push(
      RoutePaths.session,
      extra: {
        'sessionId': sid,
        'protocolId': commonProtocol.id,
        'protocol': commonProtocol,
        'deviceIds': deviceIds,
        'transport': transport,
        'advancedSettings': commonAdvanced,
        'advancedSettingsByDevice': advancedByDevice,
        'protocolByDeviceId': {
          for (final id in deviceIds) id: protocolByDevice[id]!.id,
        },
        'delayedDeviceId': effectiveDelayedDeviceId,
        'skipEngineBootstrap': true,
        // Bindings are resolved up front now — hand them straight to the screen
        // (it prefers this over the provider) so the socket wires on first frame.
        if (plusPlans.isNotEmpty)
          'protocolPlusBindings': ref.read(protocolPlusBindingsProvider(sid)),
      },
    );
  } catch (e) {
    if (sessionId != null) {
      ref.read(sessionEngineFamilyProvider(sessionId).notifier).reset();
      // Stop any backend session that DID register before the failure, so no
      // phantom RUNNING session / stuck token lock lingers (mixed normal+Plus
      // and multi-device Plus runs can register one side before another 400s).
      await _rollbackPartialRegistration(ref, sessionId);
    }
    if (e is InsufficientTokensException) {
      appLogger.e('Session launch blocked — ${e.message}');
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.message)),
        );
      }
      return;
    }
    if (e is DioException) {
      appLogger.e(
        'Session launch failed → ${e.requestOptions.method} '
        '${e.requestOptions.uri} (status=${e.response?.statusCode})\n'
        'REQUEST BODY: ${e.requestOptions.data}\n'
        'RESPONSE BODY: ${e.response?.data}',
      );
    } else {
      appLogger.e('Session launch failed: $e');
    }
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to start session: $e')),
      );
    }
  }
}

/// Stop any backend session that registered for [localSessionId] before a launch
/// failure, so a phantom RUNNING session / stuck token lock doesn't linger.
///
/// Reads the published Plus bindings and the normal backend sessionId for this
/// local session and best-effort stops each via `/sessions/:id/stop/:org`
/// (`stopAll`), which also releases the backend's token lock. Never throws.
Future<void> _rollbackPartialRegistration(
  WidgetRef ref,
  String localSessionId,
) async {
  final sync = ref.read(sessionSyncServiceProvider);
  final plusBindings = ref.read(protocolPlusBindingsProvider(localSessionId));
  for (final b in plusBindings) {
    if (b.serverSessionId.isNotEmpty) {
      await sync.stopServerSession(b.serverSessionId);
    }
  }
  final normalId = ref.read(normalServerSessionIdProvider(localSessionId));
  if (normalId != null && normalId.isNotEmpty) {
    await sync.stopServerSession(normalId);
  }
}
