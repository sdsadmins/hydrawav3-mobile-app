import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../../core/constants/ble_constants.dart';
import '../../../core/utils/logger.dart';

final bleScannerProvider = Provider<BleScanner>((ref) {
  final scanner = BleScanner();
  // Prevent scanner re-creation across screen/provider lifecycles, and ensure
  // we dispose correctly if the provider scope is torn down.
  ref.keepAlive();
  ref.onDispose(() {
    scanner.dispose();
  });
  return scanner;
});

class BleScanner {
  // Global guard to prevent parallel scan attempts from multiple scanner
  // instances (e.g. due to Riverpod lifecycle / multiple ProviderScopes).
  static bool _globalScanActive = false;
  static bool _locationPermissionPrompted = false;
  static const MethodChannel _permissionChannel =
      MethodChannel('hydrawav3/background_session/methods');

  StreamSubscription<List<ScanResult>>? _scanSubscription;
  StreamSubscription<BluetoothAdapterState>? _adapterSub;
  StreamSubscription<bool>? _isScanningSub;
  Timer? _autoRestartTimer;
  final _resultsController = StreamController<List<ScanResult>>.broadcast();
  final Map<String, ScanResult> _knownResultsById = {};
  final Map<String, DateTime> _lastSeenAtById = {};
  final List<String> _orderedDeviceIds = [];
  List<ScanResult> _lastEmittedResults = const <ScanResult>[];
  bool _isScanning = false;
  bool _autoScanEnabled = true;
  bool _suppressNextAutoRestart = false;
  Function(ScanResult result)? onDeviceFound;
  static const Duration _staleDeviceThreshold = Duration(seconds: 14);

  Stream<List<ScanResult>> get scanResults => _resultsController.stream;
  bool get isScanning => _isScanning;

  /// The most recently emitted (non-stale) scan results. Used to seed new stream
  /// subscribers, since [scanResults] is a broadcast stream that won't replay
  /// its last value to a listener that subscribes after the emission — which is
  /// why a device already discovered by the background scan could be missing
  /// from the list until the next scan tick (or a manual "Scan").
  List<ScanResult> get currentResults => _lastEmittedResults;

  void _emitKnownResults() {
    final now = DateTime.now();
    final staleIds = _orderedDeviceIds.where((id) {
      final lastSeen = _lastSeenAtById[id];
      return lastSeen == null ||
          now.difference(lastSeen) > _staleDeviceThreshold;
    }).toList();

    for (final id in staleIds) {
      _knownResultsById.remove(id);
      _lastSeenAtById.remove(id);
      _orderedDeviceIds.remove(id);
    }

    final stableList = _orderedDeviceIds
        .map((id) => _knownResultsById[id])
        .whereType<ScanResult>()
        .toList(growable: false);

    _lastEmittedResults = stableList;
    _resultsController.add(stableList);
  }

  void _mergeScanResults(List<ScanResult> results) {
    final now = DateTime.now();

    for (final result in results) {
      final id = result.device.remoteId.str;
      final isNewDevice = !_knownResultsById.containsKey(id);

      _knownResultsById[id] = result;
      _lastSeenAtById[id] = now;

      if (isNewDevice) {
        _orderedDeviceIds.remove(id);
        _orderedDeviceIds.insert(0, id);
      } else if (!_orderedDeviceIds.contains(id)) {
        _orderedDeviceIds.add(id);
      }
    }

    _emitKnownResults();
  }

  void _scheduleAutoRestart() {
    if (!_autoScanEnabled || _suppressNextAutoRestart) return;

    _autoRestartTimer?.cancel();
    _autoRestartTimer = Timer(const Duration(milliseconds: 900), () async {
      _autoRestartTimer = null;
      if (_isScanning || _globalScanActive) return;

      try {
        final state = await FlutterBluePlus.adapterState
            .where((s) => s != BluetoothAdapterState.unknown)
            .first;
        if (state == BluetoothAdapterState.on) {
          appLogger.i('BLE: Auto-restarting scan after completion');
          await startScan();
        }
      } catch (e) {
        appLogger.w('BLE: Failed to auto-restart scan: $e');
      }
    });
  }

  /// Initialize Bluetooth state monitoring for auto-scan
  void initializeAutoScan() {
    if (_autoScanEnabled && _adapterSub == null) {
      _adapterSub = FlutterBluePlus.adapterState.listen((state) {
        appLogger.i('BLE: Bluetooth adapter state changed to: $state');
        if (state == BluetoothAdapterState.on && !_isScanning) {
          // Auto-start scan when Bluetooth turns on
          appLogger.i('BLE: Bluetooth turned on, auto-starting scan');
          Future.delayed(const Duration(milliseconds: 500), () {
            startScan();
          });
        } else if (state == BluetoothAdapterState.off) {
          // Stop scan when Bluetooth turns off
          appLogger.i('BLE: Bluetooth turned off, stopping scan');
          stopScan();
        }
      });

      // Also check the current adapter state once on initialization so the
      // first visit to the Devices screen can auto-scan without needing an
      // app restart or a later adapter-state change event.
      Future.microtask(() async {
        try {
          final state = await FlutterBluePlus.adapterState
              .where((s) => s != BluetoothAdapterState.unknown)
              .first;
          if (state == BluetoothAdapterState.on &&
              !_isScanning &&
              !_globalScanActive) {
            appLogger.i('BLE: Adapter already on, starting initial auto-scan');
            await startScan();
          }
        } catch (e) {
          appLogger.w('BLE: Failed initial adapter state check: $e');
        }
      });
    }
  }

  /// Start a single scan to discover new devices
  Future<void> quickScanForNewDevices({Duration? timeout}) async {
    if (_isScanning) return;

    appLogger.i('BLE: Starting quick scan for new devices');

    _knownResultsById.clear();
    _lastSeenAtById.clear();
    _orderedDeviceIds.clear();
    _lastEmittedResults = const <ScanResult>[];
    _resultsController.add(const <ScanResult>[]);

    await _scanSubscription?.cancel();
    _scanSubscription = null;

    await FlutterBluePlus.startScan(
      timeout: timeout ?? const Duration(seconds: 10),
      androidUsesFineLocation: true,
    );

    // Listen for results and stop when we get any
    StreamSubscription<List<ScanResult>>? scanSub;
    scanSub = FlutterBluePlus.onScanResults.listen((results) {
      if (results.isNotEmpty) {
        appLogger.i('BLE: Quick scan found ${results.length} devices');
        scanSub?.cancel();
        _scanSubscription = null;
        _isScanning = false;
        _globalScanActive = false;
      }
    }, onError: (error) {
      appLogger.e('BLE: Quick scan error: $error');
      scanSub?.cancel();
      _scanSubscription = null;
      _isScanning = false;
      _globalScanActive = false;
    });

    _scanSubscription = scanSub;
  }

  /// Start scanning for Hydrawav3 devices.
  Future<void> startScan({Duration? timeout}) async {
    _autoRestartTimer?.cancel();
    _autoRestartTimer = null;
    _suppressNextAutoRestart = false;

    if (_isScanning) return;
    if (_globalScanActive) {
      appLogger
          .w('BLE: Scan already active (global guard). Ignoring startScan().');
      return;
    }
    _globalScanActive = true;

    _isScanning = true;
    appLogger.i('BLE: Starting scan...');

    try {
      // Keep a lightweight adapter state log running (helps debug "empty scan").
      _adapterSub ??= FlutterBluePlus.adapterState.listen((s) {
        appLogger.d('BLE: Adapter state: $s');
      });

      if (Platform.isAndroid) {
        final scan = await Permission.bluetoothScan.request();
        final connect = await Permission.bluetoothConnect.request();
        if (!scan.isGranted || !connect.isGranted) {
          appLogger.w('BLE: Missing bluetooth permissions (scan/connect)');
          _isScanning = false;
          _globalScanActive = false;
          return;
        }
        final sdkInt = await _androidSdkInt();
        if (sdkInt != null && sdkInt <= 30) {
          final locationStatus = await Permission.location.status;
          if (locationStatus.isDenied && !_locationPermissionPrompted) {
            _locationPermissionPrompted = true;
            final location = await Permission.location.request();
            if (!location.isGranted) {
              appLogger.w(
                  'BLE: Location permission not granted (scan may be empty)');
            }
          }
        }
      } else if (Platform.isIOS) {
        // On iOS, CoreBluetooth itself presents the permission prompt the first
        // time a scan starts (when flutter_blue_plus initializes its
        // CBCentralManager just below). permission_handler's Permission.bluetooth
        // is unreliable here: while authorization is still `notDetermined` it
        // often reports `denied` WITHOUT showing a prompt. Hard-gating on it
        // therefore deadlocks — we abort before CoreBluetooth ever starts, so
        // the prompt never appears and the permission is never granted.
        //
        // So we don't hard-gate. We only bail when the user has explicitly
        // turned Bluetooth OFF for the app in iOS Settings (permanentlyDenied);
        // otherwise we let CoreBluetooth drive the prompt.
        final status = await Permission.bluetooth.status;
        if (status.isPermanentlyDenied) {
          appLogger.w(
              'BLE: iOS Bluetooth permission disabled in Settings — enable it under Settings > Hydrawav3 > Bluetooth.');
          _isScanning = false;
          _globalScanActive = false;
          return;
        }
      }

      // Check if Bluetooth is on. On iOS the adapter state is `unknown` until
      // CoreBluetooth finishes initializing (this first access is also what
      // surfaces the one-time permission prompt), so wait for the first
      // definitive state instead of reading a possibly-`unknown` first value.
      // The timeout covers the case where the user is still deciding on the
      // prompt — the next scan attempt will then proceed normally.
      var adapterState = await FlutterBluePlus.adapterState
          .firstWhere((s) => s != BluetoothAdapterState.unknown)
          .timeout(
            const Duration(seconds: 12),
            onTimeout: () => BluetoothAdapterState.unknown,
          );
      if (adapterState != BluetoothAdapterState.on) {
        appLogger.w('BLE: Bluetooth is not enabled');

        // On Android, trigger the system prompt to enable Bluetooth.
        if (Platform.isAndroid) {
          try {
            await FlutterBluePlus.turnOn();
            adapterState = await FlutterBluePlus.adapterState
                .where((s) => s != BluetoothAdapterState.unknown)
                .first;
          } catch (e) {
            appLogger.w('BLE: Failed to request Bluetooth enable: $e');
          }
        }

        if (adapterState != BluetoothAdapterState.on) {
          _isScanning = false;
          _globalScanActive = false;
          return;
        }
      }

      // Start scan WITHOUT name filters.
      // Many BLE bridges advertise with an empty name; filtering by name makes
      // scan results look "empty" even when scan works.
      // Safety: if something left an old subscription hanging, cancel it.
      await _scanSubscription?.cancel();
      _scanSubscription = null;

      await FlutterBluePlus.startScan(
        timeout: timeout ?? BleConstants.scanTimeout,
        androidUsesFineLocation: false,
      );

      _scanSubscription = FlutterBluePlus.onScanResults.listen(
        (results) {
          appLogger.d('BLE: Scan tick — results: ${results.length}');
          if (results.isNotEmpty) {
            // Log a small sample to quickly see if names are empty.
            final sample = results.take(5).map((r) {
              final n = r.device.platformName;
              return "('${n.isEmpty ? '(no name)' : n}', ${r.device.remoteId.str}, rssi=${r.rssi})";
            }).join(', ');
            appLogger.d('BLE: Sample: $sample');
          }

          _mergeScanResults(results);
          for (final result in results) {
            onDeviceFound?.call(result);
          }
        },
        onError: (error) {
          appLogger.e('BLE: Scan error: $error');
          _isScanning = false;
          _globalScanActive = false;
        },
      );

      // Track scanning state (and avoid leaving dangling listeners).
      await _isScanningSub?.cancel();
      _isScanningSub = FlutterBluePlus.isScanning.listen((scanning) {
        _isScanning = scanning;
        if (!scanning) {
          _globalScanActive = false;
          _emitKnownResults();
          appLogger.i('BLE: Scan completed');
          final shouldAutoRestart = !_suppressNextAutoRestart;
          _suppressNextAutoRestart = false;
          if (shouldAutoRestart) {
            _scheduleAutoRestart();
          }
        }
      });
    } catch (e) {
      appLogger.e('BLE: Failed to start scan: $e');
      _isScanning = false;
      _globalScanActive = false;
    }
  }

  Future<int?> _androidSdkInt() async {
    try {
      return await _permissionChannel.invokeMethod<int>('getAndroidSdkInt');
    } on PlatformException catch (e) {
      appLogger.w('BLE: Could not read Android SDK level: ${e.message}');
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// Stop scanning.
  Future<void> stopScan() async {
    _autoRestartTimer?.cancel();
    _autoRestartTimer = null;
    _suppressNextAutoRestart = true;

    if (!_isScanning && !_globalScanActive) return;

    // Stop our log/stream listeners first, so we don't keep receiving "scan tick"
    // events from a lingering subscription.
    await _scanSubscription?.cancel();
    _scanSubscription = null;

    await FlutterBluePlus.stopScan();
    await _isScanningSub?.cancel();
    _isScanningSub = null;
    _isScanning = false;
    _globalScanActive = false;
    appLogger.i('BLE: Scan stopped');
  }

  /// Get all currently discovered devices (one-shot).
  Future<List<ScanResult>> quickScan({Duration? timeout}) async {
    final completer = Completer<List<ScanResult>>();
    final results = <ScanResult>[];

    await FlutterBluePlus.startScan(
      timeout: timeout ?? BleConstants.scanTimeout,
    );

    final sub = FlutterBluePlus.onScanResults.listen((scanResults) {
      for (final r in scanResults) {
        final name = r.device.platformName;
        if (name.isEmpty ||
            !name.toLowerCase().startsWith(
                  BleConstants.deviceNamePrefix.toLowerCase(),
                )) {
          continue;
        }

        // Avoid duplicates
        if (!results
            .any((existing) => existing.device.remoteId == r.device.remoteId)) {
          results.add(r);
        }
      }
    });

    // Wait for scan to complete
    await FlutterBluePlus.isScanning.where((scanning) => !scanning).first;
    await sub.cancel();

    if (!completer.isCompleted) {
      completer.complete(results);
    }

    return completer.future;
  }

  void dispose() {
    _autoRestartTimer?.cancel();
    _scanSubscription?.cancel();
    _adapterSub?.cancel();
    _isScanningSub?.cancel();
    _resultsController.close();
  }
}
