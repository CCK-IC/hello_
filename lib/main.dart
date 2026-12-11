import "dart:async";
import "dart:convert";

import "package:file_saver/file_saver.dart";
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:universal_ble/universal_ble.dart';

import "models/raw_imu_history.dart";
import "models/adc_history.dart";
import "models/protocol.dart";
import "models/ble_stream_diagnostics.dart";
import "models/ble_batch_assembler.dart";
import "models/sample_timeline.dart";
import "models/subscription_operation_gate.dart";
import "models/raw_stream_watchdog.dart";
import "widgets/raw_imu_chart.dart";
import "widgets/adc_chart.dart";
import 'widgets/app_bar_version_title.dart';
import "widgets/device_status_top_bar.dart";
import "widgets/imu_analysis_page.dart";
import 'widgets/control_panel.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const BleImuMonitor());
}

class BleImuMonitor extends StatelessWidget {
  const BleImuMonitor({super.key});

  static const title = 'BLE IMU Monitor';

  ThemeData _theme(Brightness brightness) {
    final colors = ColorScheme.fromSeed(
      seedColor: const Color(0xFF0D6F73),
      brightness: brightness,
    );
    return ThemeData(
      useMaterial3: true,
      colorScheme: colors,
      scaffoldBackgroundColor: colors.surface,
      cardTheme: CardThemeData(
        margin: EdgeInsets.zero,
        elevation: 0,
        color: colors.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: colors.outlineVariant),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: title,
        debugShowCheckedModeBanner: false,
        theme: _theme(Brightness.light),
        darkTheme: _theme(Brightness.dark),
        home: const BleImuApp(),
      );
}

class BleOperationException implements Exception {
  final String operation;
  final Object cause;

  const BleOperationException(this.operation, this.cause);

  @override
  String toString() => "$operation failed: $cause";
}

class BleImuApp extends StatefulWidget {
  const BleImuApp({super.key, this.saveCsv});

  /// Override the platform file picker in tests or embedded dashboards.
  final Future<void> Function(String csv, DateTime startedAt, String prefix)?
      saveCsv;

  @override
  State<BleImuApp> createState() => _BleImuAppState();
}

class _GloveStreams {
  _GloveStreams(this.slot, this.label) : adc = AdcHistory(gloveId: slot);

  final int slot;
  final String label;
  final rawHistory = <RawImuHistoryPoint>[];
  final retainedAdcPoints = <AdcHistoryPoint>[];
  final rawTimeline = SampleTimeline();
  final rawWatchdog = RawStreamWatchdog();
  final analysisSettings = ImuAnalysisSettings();
  final analysisRaw =
      StreamController<RawImuHistoryPoint?>.broadcast(sync: true);
  final analysisAdc = StreamController<AdcHistoryPoint?>.broadcast(sync: true);
  DeviceStatusSnapshot status = disconnectedDeviceStatus;

  AdcHistory adc;
  int sessionId = 0;
  RawImuSample? latestRaw;
  DeviceStatus? latestStatus;
  DateTime? latestStatusAt;
  DateTime? lastSensorAt;

  bool get discovered => latestStatus != null || lastSensorAt != null;

  void clearStatus() {
    latestStatus = null;
    latestStatusAt = null;
  }

  void resetRaw(int nextSessionId) {
    sessionId = nextSessionId;
    rawTimeline.reset();
    latestRaw = null;
    analysisRaw.add(null);
  }

  void resetAdc({required bool retainHistory}) {
    analysisAdc.add(null);
    if (retainHistory) {
      retainedAdcPoints.addAll(adc.points);
    } else {
      retainedAdcPoints.clear();
    }
    adc = AdcHistory(gloveId: slot, maxSamples: adc.maxSamples);
    trimRetainedAdcPoints();
  }

  void trimRetainedAdcPoints() {
    final excess = retainedAdcPoints.length + adc.sampleCount - adc.maxSamples;
    if (excess > 0) retainedAdcPoints.removeRange(0, excess);
  }

  void dispose() {
    analysisRaw.close();
    analysisAdc.close();
  }
}

class _BleImuAppState extends State<BleImuApp> {
  static const bool _bleDiagnosticsEnabled =
      bool.fromEnvironment('BLE_DIAGNOSTICS');
  final _streamDiagnostics = BleStreamDiagnostics();
  final _rawAssembler = BleBatchAssembler(expectedKind: 1);
  final _adcAssembler = BleBatchAssembler(expectedKind: 3);
  final _statusAssembler = BleBatchAssembler(expectedKind: 4);
  final _gloves = [
    _GloveStreams(0, 'Main glove'),
    _GloveStreams(1, 'Second glove'),
  ];
  final _deviceStatuses = ValueNotifier<GloveStatusSnapshot>((
    host: disconnectedDeviceStatus,
    slave: null,
  ));
  bool _peerSeen = false;
  bool _rssiRequested = false;
  int _selectedSlot = 0;
  _GloveStreams get _selectedGlove => _gloves[_selectedSlot];
  _GloveStreams get _secondGlove => _gloves[1];
  int _lastSessionId = 0;
  int _connectionEpoch = 0;
  bool _supportsSlaveActions = false;
  int _relayActionId = 0;
  Timer? _diagnosticsTimer;
  Timer? _uiRefreshTimer;
  Timer? _scanTimer;
  Timer? _rawWatchdogTimer;
  static const _unreportedPeerTimeout = Duration(seconds: 10);

  void _updateDeviceStatus(VoidCallback update) {
    setState(update);
    final device = _connectedDevice;
    final isRelay = device != null &&
        (_peerSeen || _deviceName(device).toUpperCase().contains('-H-'));
    for (final glove in _gloves) {
      final isMain = glove.slot == 0;
      final connected =
          device != null && _linkConnected && (isMain || glove.discovered);
      final statusEnabled = connected && _enabledStreams['status']!;
      final rawEnabled = connected && _enabledStreams['rawImu']!;
      final adcEnabled = connected && _enabledStreams['auxiliary']!;
      glove.status = (
        connection: connected
            ? DeviceStatusConnection.connected
            : !isMain && isRelay && !_peerSeen
                ? DeviceStatusConnection.waiting
                : _connecting && isMain
                    ? DeviceStatusConnection.connecting
                    : DeviceStatusConnection.disconnected,
        deviceName: connected
            ? isMain
                ? _deviceName(device)
                : '${glove.label} via ${_deviceName(device)}'
            : null,
        telemetry: statusEnabled ? glove.latestStatus : null,
        statusUpdatedAt: statusEnabled ? glove.latestStatusAt : null,
        imuSampleRateHz: rawEnabled ? glove.latestRaw?.measuredRateHz : null,
        adcSampleRateHz:
            adcEnabled ? glove.adc.latest?.sample.measuredRateHz : null,
        statusEnabled: statusEnabled,
        rawEnabled: rawEnabled,
        adcEnabled: adcEnabled,
        rawStalled: rawEnabled && glove.rawWatchdog.isStalled(DateTime.now()),
      );
    }
    _deviceStatuses.value = (
      host: _gloves.first.status,
      slave: isRelay ? _secondGlove.status : null,
    );
  }

  void _startRawWatchdog() {
    final now = DateTime.now();
    for (final glove in _gloves) {
      if (glove.slot == 0 || glove.discovered) glove.rawWatchdog.start(now);
    }
  }

  void _stopRawWatchdog() {
    for (final glove in _gloves) {
      glove.rawWatchdog.stop();
    }
  }

  bool _uiRefreshPending = false;

  void _scheduleUiRefresh() {
    if (_uiRefreshPending || !mounted) return;

    _uiRefreshPending = true;
    _uiRefreshTimer = Timer(const Duration(milliseconds: 40), () {
      _uiRefreshPending = false;
      if (mounted) _updateDeviceStatus(() {});
    });
  }

  static const Duration _windowsGattDelay = Duration(milliseconds: 350);
  static const Duration _normalGattDelay = Duration(milliseconds: 80);

  void _handleRawValue(Uint8List value, DateTime receivedAt, String deviceId) {
    _streamDiagnostics.recordNotification(receivedAt);
    final assembly = _rawAssembler.add(value, now: receivedAt);
    if (assembly.invalid) {
      _streamDiagnostics.recordMalformed();
      _invalidRawPacketCount++;
      _scheduleUiRefresh();
      return;
    }
    final frame = assembly.frame;
    if (frame == null) return;
    final samples = RawImuSample.decodeAll(frame);
    if (samples == null) {
      _streamDiagnostics.recordMalformed();
      _invalidRawPacketCount++;
      _scheduleUiRefresh();
      return;
    }
    _streamDiagnostics.recordFrame(samples);

    for (final glove in _gloves) {
      _addRawSamples(glove, samples, receivedAt, deviceId);
    }
    _pruneRawHistory(receivedAt);
    _scheduleUiRefresh();
  }

  void _addRawSamples(
    _GloveStreams glove,
    List<RawImuSample> samples,
    DateTime receivedAt,
    String deviceId,
  ) {
    final accepted = <RawImuSample>[];
    var previous = glove.latestRaw;
    for (final sample in samples) {
      if (sample.gloveId != glove.slot) continue;
      if (previous != null &&
          previous.version == sample.version &&
          !sample.isNewerThan(previous)) {
        continue;
      }
      accepted.add(sample);
      previous = sample;
    }
    if (accepted.isEmpty) return;

    _markSensorActivity(glove, receivedAt);
    glove.rawWatchdog.recordActivity(receivedAt);
    final times = glove.rawTimeline.mapBatch(
      accepted.map((sample) => sample.timestampMs).toList(),
      receivedAt,
    );
    final points = List.generate(
      accepted.length,
      (i) => RawImuHistoryPoint(
        receivedAt: receivedAt,
        sampleTime: times[i],
        sample: accepted[i],
        deviceId: deviceId,
        sessionId: glove.sessionId,
      ),
    );
    glove.latestRaw = accepted.last;
    glove.rawHistory.addAll(points);
    if (_recordingRawCsv && _rawRecordingSlot == glove.slot) {
      _rawRecording.addAll(points);
    }
    for (final point in points) {
      glove.analysisRaw.add(point);
    }
  }

  void _markSensorActivity(_GloveStreams glove, DateTime at) {
    if (glove.slot == 1 && !glove.discovered && _enabledStreams['rawImu']!) {
      glove.rawWatchdog.start(at);
    }
    if (glove.slot == 1) _peerSeen = true;
    glove.lastSensorAt = at;
  }

  void _handleAdcValue(Uint8List value, DateTime receivedAt) {
    final assembly = _adcAssembler.add(value, now: receivedAt);
    final frame = assembly.frame;
    if (assembly.invalid) {
      _invalidAdcPacketCount++;
    } else if (frame != null) {
      final samples = AdcSample.decodeAll(frame);
      if (samples == null) {
        _invalidAdcPacketCount++;
      } else {
        for (final glove in _gloves) {
          glove.adc.addSamples(samples, receivedAt: receivedAt,
              onPoint: (point) {
            _markSensorActivity(glove, receivedAt);
            glove.analysisAdc.add(point);
          });
          glove.trimRetainedAdcPoints();
        }
      }
    } else {
      return;
    }
    _scheduleUiRefresh();
  }

  void _handleStatusValue(Uint8List value, DateTime receivedAt) {
    final frame = _statusAssembler.add(value, now: receivedAt).frame;
    if (frame == null) return;
    final statuses = DeviceStatus.decodeAll(frame);
    if (statuses == null) return;

    // A local-only v3 snapshot following a paired snapshot reports peer loss.
    // Sensor traffic can establish presence before the first paired snapshot.
    if (frame[0] == 3 && frame[2] == 1 && _secondGlove.latestStatus != null) {
      _resetSecondGlove();
    }
    for (final status in statuses) {
      final glove = _gloves[status.gloveId];
      if (glove.slot == 1) {
        _peerSeen = true;
        final previousUptime = glove.latestStatus?.uptimeMs;
        if (previousUptime != null &&
            ((status.uptimeMs - previousUptime) & 0xffffffff) >= 0x80000000) {
          _resetSecondGlove(keepSelection: true);
        }
        if (!glove.discovered && _enabledStreams['rawImu']!) {
          glove.rawWatchdog.start(receivedAt);
        }
      }
      glove.latestStatus = status;
      glove.latestStatusAt = receivedAt;
    }
    _scheduleUiRefresh();
  }

  void _resetRawIngress() {
    _rawAssembler.reset();
    _streamDiagnostics.reset();
    for (final glove in _gloves) {
      glove.resetRaw(++_lastSessionId);
    }
  }

  void _resetIngress() {
    _connectionEpoch++;
    _supportsSlaveActions = false;
    _peerSeen = false;
    _rssiRequested = false;
    _resetRawIngress();
    _resetAdcIngress(retainPeer: false);
    _statusAssembler.reset();
    _gloves[0].clearStatus();
    _gloves[0].lastSensorAt = null;
    _clearSecondGlovePresence();
    _secondGlove.rawHistory.clear();
  }

  void _resetAdcIngress({bool retainPeer = true}) {
    _adcAssembler.reset();
    for (final glove in _gloves) {
      glove.resetAdc(retainHistory: glove.slot == 0 || retainPeer);
    }
  }

  void _resetSecondGlove({bool keepSelection = false}) {
    final second = _secondGlove;
    second.resetRaw(++_lastSessionId);
    second.resetAdc(retainHistory: false);
    second.rawHistory.clear();
    _streamDiagnostics.resetSlot(second.slot);
    _clearSecondGlovePresence(keepSelection: keepSelection);
  }

  void _clearSecondGlovePresence({bool keepSelection = false}) {
    final second = _secondGlove;
    second.clearStatus();
    second.lastSensorAt = null;
    second.rawWatchdog.stop();
    if (!keepSelection) _selectedSlot = 0;
  }

  DateTime _lastHistoryPrune = DateTime.fromMillisecondsSinceEpoch(0);

  void _pruneRawHistory(DateTime now, {bool force = false}) {
    if (!force &&
        now.difference(_lastHistoryPrune) < const Duration(seconds: 1)) {
      return;
    }

    _lastHistoryPrune = now;
    final cutoff = now.subtract(_rawHistoryRetention);

    for (final glove in _gloves) {
      glove.rawHistory.removeWhere((point) => point.sampledAt.isBefore(cutoff));
    }
  }

  String? _pendingDeviceId;
  bool _linkConnected = false;
  bool _connectionLostDuringSetup = false;
  bool _disconnecting = false;
  final _subscriptionGate = SubscriptionOperationGate();

  void _ensureSetupConnected() {
    if (!mounted || !_linkConnected || _connectionLostDuringSetup) {
      throw StateError("Device disconnected during BLE setup");
    }
  }

  bool _sameDevice(String? first, String? second) {
    if (first == null || second == null) return false;
    return kIsWeb
        ? first == second
        : first.toLowerCase() == second.toLowerCase();
  }

  BleDevice? _connectedDevice;
  bool _isScanning = false;
  final List<BleDevice> _scannedDevices = [];
  final Set<String> _scanPeerIds = {};
  static const _imuNamePrefix = "XIAO-IMU-RAW";
  static const _relayPeerNamePrefix = "$_imuNamePrefix-S-";
  static const _imuServices = [
    BleUuids.deviceStatusService,
    BleUuids.imuService,
    BleUuids.auxiliaryService,
  ];

  bool _isImuSensor(BleDevice device) {
    final name = device.name?.toLowerCase() ?? "";
    return name.startsWith(_imuNamePrefix.toLowerCase()) ||
        _imuServices.any(device.services.contains) ||
        _imuServices.any(device.serviceData.containsKey);
  }

  bool _isRelayPeerAdvertisement(BleDevice device) {
    if (kIsWeb) return false;
    final id = _deviceSettingsKey(device.deviceId);
    final name = device.name?.trim().toUpperCase();
    if (name == null || name.isEmpty) return _scanPeerIds.contains(id);
    if (name.startsWith(_relayPeerNamePrefix)) {
      _scanPeerIds.add(id);
      return true;
    }
    _scanPeerIds.remove(id);
    return false;
  }

  bool _connecting = false;
  String? _connectionError;

  final Map<String, bool> _enabledStreams = {
    "rawImu": true,
    "auxiliary": true,
    "status": true,
  };

  Duration _rawHistoryRetention = const Duration(minutes: 10);
  int _invalidAdcPacketCount = 0;
  late final ControlPanelController _controlPanelController;
  final Map<String, int> _confirmedAdcRates = {};

  final Set<RawSensorType> _selectedRawSensors = {
    RawSensorType.accelerometer,
  };
  Duration _rawChartPeriod = const Duration(seconds: 10);

  bool _recordingRawCsv = false;
  Duration _rawRecordingPeriod = const Duration(seconds: 10);
  DateTime? _rawRecordingStartedAt;
  int _rawRecordingSlot = 0;
  Timer? _rawRecordingTimer;
  final List<RawImuHistoryPoint> _rawRecording = [];

  int _invalidRawPacketCount = 0;

  final List<String> _commandHistory = [];

  @override
  void initState() {
    super.initState();
    _rawWatchdogTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || _connectedDevice == null) return;
      final now = DateTime.now();
      final peerActivity = _secondGlove.lastSensorAt;
      if (_secondGlove.latestStatus == null &&
          peerActivity != null &&
          now.difference(peerActivity) >= _unreportedPeerTimeout) {
        _updateDeviceStatus(_resetSecondGlove);
      } else if (_gloves.any((glove) =>
          glove.rawWatchdog.isStalled(now) != glove.status.rawStalled)) {
        _updateDeviceStatus(() {});
      }
    });
    _controlPanelController = ControlPanelController();
    // Windows peers have stalled while enabling the status CCC. Keep the
    // connection usable and let the user opt in to status notifications.
    if (_isWindows) _enabledStreams["status"] = false;
    _initBle();
    if (_bleDiagnosticsEnabled) {
      _diagnosticsTimer = Timer.periodic(const Duration(seconds: 10), (_) {
        debugPrint('BLE diagnostics: connected=$_linkConnected '
            '${_streamDiagnostics.describe(DateTime.now())}');
      });
    }
  }

  late final StreamController<BleCharacteristicValue> _bleDataController;
  StreamSubscription<BleCharacteristicValue>? _bleDataSubscription;
  void _initBle() {
    UniversalBle.queueType = QueueType.global;
    UniversalBle.onScanResult = (device) {
      if (!mounted || !_isScanning) return;
      final index = _scannedDevices.indexWhere(
        (result) => _sameDevice(result.deviceId, device.deviceId),
      );
      if (_isRelayPeerAdvertisement(device)) {
        if (index >= 0) setState(() => _scannedDevices.removeAt(index));
        return;
      }
      if (index < 0) {
        if (!kIsWeb && !_isImuSensor(device)) return;
        setState(() => _scannedDevices.add(device));
      } else if (!kIsWeb &&
          (_scannedDevices[index].name?.isEmpty ?? true) &&
          (device.name?.isNotEmpty ?? false)) {
        // A service may identify a sensor before its name arrives.
        setState(() => _scannedDevices[index] = device);
      }
    };

    _bleDataController =
        StreamController<BleCharacteristicValue>.broadcast(sync: true);

    UniversalBle.onValueChange = (BleCharacteristicValue update) {
      if (!_bleDataController.isClosed) {
        _bleDataController.add(update);
      }
    };

    void handleCharacteristicValue(BleCharacteristicValue data) {
      if (!_linkConnected || _disconnecting) return;
      if (!_sameDevice(data.deviceId, _connectedDevice?.deviceId) &&
          !_sameDevice(data.deviceId, _pendingDeviceId)) {
        return;
      }

      final characteristic = data.characteristicId.toLowerCase();
      final now = DateTime.now();

      if (characteristic == BleUuids.rawImuChar.toLowerCase() &&
          _enabledStreams["rawImu"] == true) {
        _handleRawValue(data.value, now, data.deviceId);
      } else if (characteristic == BleUuids.auxiliaryChar.toLowerCase() &&
          _enabledStreams["auxiliary"] == true) {
        _handleAdcValue(data.value, now);
      } else if (characteristic == BleUuids.statusChar.toLowerCase() &&
          _enabledStreams["status"] == true) {
        _handleStatusValue(data.value, now);
      }
    }

    _bleDataSubscription =
        _bleDataController.stream.listen(handleCharacteristicValue);

    UniversalBle.onConnectionChange = (BleConnectionChange change) {
      if (!_sameDevice(_pendingDeviceId, change.deviceId) &&
          !_sameDevice(_connectedDevice?.deviceId, change.deviceId)) {
        return;
      }

      debugPrint(
        "BLE: connection changed connected=${change.isConnected} "
        "error=${change.error}",
      );

      if (change.isConnected) {
        _linkConnected = true;
        return;
      }

      final wasConnected = _linkConnected;
      _linkConnected = false;
      _resetIngress();
      _stopRawWatchdog();
      if (wasConnected) _subscriptionGate.reset();
      if (_sameDevice(_pendingDeviceId, change.deviceId) &&
          (wasConnected || change.error != null)) {
        _connectionLostDuringSetup = true;
      }

      if (wasConnected && mounted) {
        _rawRecordingTimer?.cancel();
        _updateDeviceStatus(() {
          _connectedDevice = null;
          _recordingRawCsv = false;
          if (_pendingDeviceId == null) _connecting = false;
          _connectionError = _disconnecting
              ? null
              : change.error?.toString() ?? "Device disconnected";
        });
      }
    };
  }

  Future<void> _startScan() async {
    if (_isScanning || _connecting) return;
    _scanTimer?.cancel();
    setState(() {
      _scannedDevices.clear();
      _scanPeerIds.clear();
      _isScanning = true;
      _connectionError = null;
    });

    // On Web, all services you intend to access MUST be declared in the scan filter,
    // otherwise Web Bluetooth throws a SecurityError.
    // Native scans stay broad because the name and service UUID may arrive
    // separately. Filter the results before adding them to the page.
    final ScanFilter? scanFilter = kIsWeb
        ? ScanFilter(
            withServices: _imuServices,
            // The firmware puts its name in the primary advertisement and the
            // service UUID in the scan response. macOS Chrome may see only one.
            withNamePrefix: [_imuNamePrefix],
          )
        : null;

    try {
      await UniversalBle.startScan(scanFilter: scanFilter);
    } catch (e) {
      debugPrint("Scan failed: $e");
      if (mounted) {
        setState(() {
          _isScanning = false;
          _connectionError = "Scan failed: $e";
        });
      }
      return;
    }

    if (!mounted || !_isScanning) return;
    // Web Bluetooth's chooser returns one selected device; it is not an
    // ongoing scan. Do not leave the UI in scanning state after it closes.
    if (kIsWeb) {
      setState(() => _isScanning = false);
      return;
    }
    _scanTimer = Timer(const Duration(seconds: 6), _stopScan);
  }

  Future<void> _stopScan() async {
    _scanTimer?.cancel();
    try {
      await UniversalBle.stopScan();
    } catch (error) {
      debugPrint("Stop scan failed: $error");
    } finally {
      if (mounted) setState(() => _isScanning = false);
    }
  }

  Future<void> _connect(BleDevice device) async {
    if (_connecting || _disconnecting || _connectedDevice != null) return;
    final deviceId = device.deviceId;
    final savedAdcRate = _confirmedAdcRates[_deviceSettingsKey(deviceId)];
    _controlPanelController.restorePendingSelections();
    _controlPanelController.clearLastRateSet();
    _controlPanelController.requestedAdcRate =
        savedAdcRate?.toDouble() ?? defaultRequestedAdcRateHz;
    _updateDeviceStatus(() {
      _isScanning = false;
      _connecting = true;
      _connectionError = null;
    });
    _scanTimer?.cancel();

    try {
      await UniversalBle.stopScan();
    } catch (_) {
      // Scanning may already have stopped.
    }

    if (!mounted) return;
    _pendingDeviceId = deviceId;
    _resetIngress();
    _invalidAdcPacketCount = 0;
    _linkConnected = false;
    _connectionLostDuringSetup = false;

    try {
      debugPrint("BLE: connecting to $deviceId");

      await UniversalBle.connect(
        deviceId,
        timeout: _isWindows
            ? const Duration(seconds: 30)
            : const Duration(seconds: 15),
      );
      // universal_ble 3.1.1 invokes onConnectionChange synchronously from
      // updateConnection before connect's event-stream future can resume.
      _ensureSetupConnected();

      debugPrint("BLE: physical connection established");

      await Future<void>.delayed(_gattDelay);
      _ensureSetupConnected();

      final services = await UniversalBle.discoverServices(
        deviceId,
        timeout: _isWindows
            ? const Duration(seconds: 20)
            : const Duration(seconds: 12),
      );
      _ensureSetupConnected();
      _supportsSlaveActions = services.any(
        (service) =>
            service.uuid == BleUuids.deviceStatusService &&
            service.characteristics.any(
              (characteristic) =>
                  characteristic.uuid == BleUuids.relayActionChar &&
                  characteristic.properties.contains(
                    CharacteristicProperty.read,
                  ) &&
                  characteristic.properties.contains(
                    CharacteristicProperty.write,
                  ),
            ),
      );

      debugPrint("BLE: service discovery completed");

      await Future<void>.delayed(_gattDelay);
      _ensureSetupConnected();
      final setupCommands = <BleControlCommand>[
        if (_controlPanelController.slowMode) SetSlowModeCommand(true),
        SetRateCommand(_controlPanelController.requestedRate.toInt()),
        SetStatusPeriodCommand(_controlPanelController.statusPeriodMs.toInt()),
      ];
      for (final command in setupCommands) {
        await _writeControlCommand(deviceId, command);
        _ensureSetupConnected();
        if (command is SetRateCommand) {
          _controlPanelController.markRateRestored(command.rateHz);
        }
        await Future<void>.delayed(_gattDelay);
        _ensureSetupConnected();
      }
      if (savedAdcRate != null) {
        // Only restore a rate previously accepted by this peripheral. A device
        // that was reflashed with older firmware can still connect and stream.
        try {
          await _writeControlCommand(deviceId, SetAdcRateCommand(savedAdcRate));
          _ensureSetupConnected();
          _controlPanelController.markAdcRateRestored(savedAdcRate);
        } catch (error) {
          _ensureSetupConnected();
          debugPrint('BLE: ADC rate was not restored: $error');
        }
        await Future<void>.delayed(_gattDelay);
        _ensureSetupConnected();
      }
      await _applyEnabledSubscriptions(deviceId);
      _ensureSetupConnected();

      if (!mounted) return;

      _updateDeviceStatus(() {
        _connectedDevice = device;
        _connecting = false;
        _connectionError = null;
        if (_enabledStreams["rawImu"] == true) _startRawWatchdog();
      });

      debugPrint("BLE: connection initialization completed");
    } catch (error, stackTrace) {
      debugPrint("BLE initialization failed: $error\n$stackTrace");

      try {
        await UniversalBle.disconnect(deviceId,
            timeout: const Duration(seconds: 15));
      } catch (_) {
        // Preserve the original failure.
      }

      if (mounted) {
        _updateDeviceStatus(() {
          _connectedDevice = null;
          _connecting = false;
          _connectionError = "BLE setup failed: $error";
        });
      }
    } finally {
      _pendingDeviceId = null;
    }
  }

  String _deviceSettingsKey(String deviceId) =>
      kIsWeb ? deviceId : deviceId.toLowerCase();

  bool get _isWindows => defaultTargetPlatform == TargetPlatform.windows;

  bool get _isMacChrome =>
      kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;

  Duration get _gattDelay => _isWindows
      ? _windowsGattDelay
      : _isMacChrome
          ? const Duration(milliseconds: 800)
          : _normalGattDelay;

  Future<void> _applyEnabledSubscriptions(String deviceId) async {
    if (_enabledStreams["rawImu"] == true ||
        _enabledStreams["auxiliary"] == true) {
      await _prepareSensorMtu(deviceId);
      _ensureSetupConnected();
    }
    // Establish status while the device is not yet sending raw samples.
    if (_enabledStreams["status"] == true) {
      await _requestRssiStatus(deviceId);
      _ensureSetupConnected();
      await _subscribe(
        deviceId,
        BleUuids.deviceStatusService,
        BleUuids.statusChar,
      );
      _ensureSetupConnected();
    }

    if (_enabledStreams["auxiliary"] == true) {
      await _subscribe(
        deviceId,
        BleUuids.auxiliaryService,
        BleUuids.auxiliaryChar,
      );
      _ensureSetupConnected();
    }

    if (_enabledStreams["rawImu"] == true) {
      await _subscribe(
        deviceId,
        BleUuids.imuService,
        BleUuids.rawImuChar,
      );
    }
  }

  Future<void> _prepareSensorMtu(String deviceId) async {
    // Android can request an MTU; other platforms negotiate it themselves.
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      try {
        await UniversalBle.requestMtu(deviceId, 247,
            timeout: const Duration(seconds: 15));
      } catch (error) {
        // Negotiation is an optimization: application fragments also support
        // peers which retain the default MTU or cannot expose an MTU request.
        debugPrint("BLE: MTU request failed; using negotiated MTU: $error");
      }
    }
  }

  Future<void> _requestRssiStatus(String deviceId) async {
    if (_rssiRequested) return;
    // Negotiate once per physical connection, even if a timed-out write
    // eventually reaches the peripheral after our caller has resumed.
    _rssiRequested = true;
    try {
      await _writeControlCommand(deviceId, EnableRssiStatusCommand());
    } catch (error) {
      debugPrint('BLE: continuing with the available status format: $error');
    }
    await Future<void>.delayed(_gattDelay);
  }

  Future<void> _setSubscription(
    String deviceId,
    String serviceUuid,
    String characteristicUuid,
    bool enabled,
  ) async {
    // A timed-out WinRT CCC write can still be active. Do not launch a second
    // write to the same characteristic while the first one is unresolved.
    const timeout = Duration(seconds: 30);
    if (enabled) {
      await UniversalBle.subscribeNotifications(
        deviceId,
        serviceUuid,
        characteristicUuid,
        timeout: timeout,
      );
    } else {
      await UniversalBle.unsubscribe(
        deviceId,
        serviceUuid,
        characteristicUuid,
        timeout: timeout,
      );
    }
  }

  Future<void> _subscribe(
    String deviceId,
    String serviceUuid,
    String characteristicUuid,
  ) async {
    debugPrint("BLE: enabling notifications $serviceUuid/$characteristicUuid");
    await _setSubscription(deviceId, serviceUuid, characteristicUuid, true);
    debugPrint("BLE: notifications enabled $serviceUuid/$characteristicUuid");

    await Future<void>.delayed(_gattDelay);
  }

  Future<void> _toggleStream(String key, bool enabled) async {
    final token = _subscriptionGate.begin(key);
    if (token == null) return;
    final previous = _enabledStreams[key]!;
    switch (key) {
      case "rawImu":
        _resetRawIngress();
        break;
      case "auxiliary":
        _resetAdcIngress();
        break;
      case "status":
        _statusAssembler.reset();
        break;
    }

    _updateDeviceStatus(() {
      _enabledStreams[key] = enabled;
      if (key == "rawImu" && !enabled) _stopRawWatchdog();
    });

    final device = _connectedDevice;
    final connectionEpoch = _connectionEpoch;
    if (device == null) {
      _subscriptionGate.finish(key, token);
      return;
    }

    late final String serviceUuid;
    late final String characteristicUuid;

    switch (key) {
      case "rawImu":
        serviceUuid = BleUuids.imuService;
        characteristicUuid = BleUuids.rawImuChar;
        break;
      case "auxiliary":
        serviceUuid = BleUuids.auxiliaryService;
        characteristicUuid = BleUuids.auxiliaryChar;
        break;
      case "status":
        serviceUuid = BleUuids.deviceStatusService;
        characteristicUuid = BleUuids.statusChar;
        break;
      default:
        _subscriptionGate.finish(key, token);
        return;
    }

    try {
      if ((key == "auxiliary" || key == "rawImu") && enabled) {
        await _prepareSensorMtu(device.deviceId);
      } else if (key == "status" && enabled) {
        await _requestRssiStatus(device.deviceId);
      }
      if (!mounted ||
          _connectionEpoch != connectionEpoch ||
          !_linkConnected ||
          !_sameDevice(device.deviceId, _connectedDevice?.deviceId)) {
        return;
      }
      await _setSubscription(
          device.deviceId, serviceUuid, characteristicUuid, enabled);

      if (!_subscriptionGate.finish(key, token) || !mounted) return;

      _updateDeviceStatus(() {
        if (enabled && key == "rawImu") _startRawWatchdog();
        if (!enabled && key == "status") {
          for (final glove in _gloves) {
            glove.clearStatus();
          }
          if (!_secondGlove.discovered) {
            _clearSecondGlovePresence();
          }
        }
      });
    } catch (error) {
      final timedOut = error is TimeoutException;
      if (!_subscriptionGate.finish(key, token, timedOut: timedOut) ||
          !mounted) {
        return;
      }

      _updateDeviceStatus(() {
        _enabledStreams[key] = previous;
        if (key == "rawImu" && previous) _startRawWatchdog();
        _connectionError = timedOut
            ? "The $key subscription timed out and may still be changing. "
                "Disconnect and reconnect before changing it again."
            : enabled
                ? "Could not subscribe to $key: $error"
                : "Could not unsubscribe from $key: $error";
      });
    }
  }

  Future<void> _disconnect() async {
    if (_disconnecting) return;
    final device = _connectedDevice;
    if (device == null) return;
    _disconnecting = true;
    _stopRawWatchdog();
    _rawRecordingTimer?.cancel();
    try {
      await UniversalBle.disconnect(device.deviceId,
          timeout: const Duration(seconds: 15));
      final state = await UniversalBle.getConnectionState(device.deviceId,
          timeout: const Duration(seconds: 5));
      if (state != BleConnectionState.disconnected) {
        throw StateError("Device is still connected ($state)");
      }
      if (!mounted) return;
      _updateDeviceStatus(() {
        _connectedDevice = null;
        _linkConnected = false;
        _resetIngress();
        _subscriptionGate.reset();
        _recordingRawCsv = false;
      });
    } catch (error) {
      if (mounted) {
        _updateDeviceStatus(() {
          if (_connectedDevice != null && _enabledStreams["rawImu"] == true) {
            _startRawWatchdog();
          }
          _connectionError = "Disconnect failed: $error";
        });
      }
    } finally {
      _disconnecting = false;
    }
  }

  @override
  void dispose() {
    _rawWatchdogTimer?.cancel();
    _diagnosticsTimer?.cancel();
    _rawRecordingTimer?.cancel();
    _scanTimer?.cancel();
    _uiRefreshTimer?.cancel();
    _bleDataSubscription?.cancel();
    _bleDataController.close();
    for (final glove in _gloves) {
      glove.dispose();
    }

    _deviceStatuses.dispose();
    UniversalBle.onScanResult = null;
    UniversalBle.onValueChange = null;
    UniversalBle.onConnectionChange = null;
    _controlPanelController.dispose();

    final deviceId = _connectedDevice?.deviceId ?? _pendingDeviceId;
    if (deviceId != null && !_disconnecting) {
      unawaited(UniversalBle.disconnect(deviceId,
          timeout: const Duration(seconds: 15)));
    }
    super.dispose();
  }

  Future<void> _writeControlCommand(
          String deviceId, BleControlCommand command) =>
      UniversalBle.write(
        deviceId,
        BleUuids.deviceStatusService,
        BleUuids.controlChar,
        command.serialize(),
        timeout: const Duration(seconds: 15),
      );

  Future<void> _sendCommand(BleControlCommand cmd) async {
    final deviceId = _connectedDevice?.deviceId;
    if (deviceId == null || !_linkConnected) {
      throw StateError('Device not connected');
    }
    final connectionEpoch = _connectionEpoch;
    try {
      await _writeControlCommand(deviceId, cmd);
    } catch (error) {
      if (cmd is SetAdcRateCommand) {
        throw StateError('Could not set ADC rate. This control requires '
            'firmware 1.4.1 or later with AUX ADC enabled. $error');
      }
      rethrow;
    }
    if (cmd is SetAdcRateCommand) {
      if (!mounted || _connectionEpoch != connectionEpoch || !_linkConnected) {
        throw StateError('Device disconnected while setting ADC rate');
      }
      _confirmedAdcRates[_deviceSettingsKey(deviceId)] = cmd.rateHz;
    }
    // Firmware changes the rate when slow mode is toggled. Restore the chosen
    // rate so the slider and device continue to agree.
    if (cmd is SetSlowModeCommand) {
      try {
        await _writeControlCommand(
          deviceId,
          SetRateCommand(_controlPanelController.requestedRate.toInt()),
        );
      } catch (error) {
        throw SlowModeRateWriteException(error);
      }
    }

    _logCommand(cmd is GloveActionCommand ? '${cmd.name} · Host' : cmd.name);
  }

  Future<void> _sendSlaveAction(GloveActionCommand command) async {
    final deviceId = _connectedDevice?.deviceId;
    if (deviceId == null || !_linkConnected || !_secondGlove.discovered) {
      throw StateError('Slave glove disconnected');
    }
    if (!_supportsSlaveActions) {
      throw StateError('Slave actions require compatible Host firmware');
    }

    final connectionEpoch = _connectionEpoch;
    final requestId = _relayActionId = _relayActionId % 0xffff + 1;
    final payload = command.serialize();
    final request = Uint8List(payload.length + 2)..setAll(2, payload);
    ByteData.sublistView(request).setUint16(0, requestId, Endian.little);
    await UniversalBle.write(
      deviceId,
      BleUuids.deviceStatusService,
      BleUuids.relayActionChar,
      request,
      withoutResponse: false,
      timeout: const Duration(seconds: 5),
    );
    for (var attempt = 0; attempt < 25; attempt++) {
      if (attempt != 0) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      if (!mounted || !_linkConnected || _connectionEpoch != connectionEpoch) {
        throw StateError('Host disconnected before the Slave responded');
      }
      final response = await UniversalBle.read(
        deviceId,
        BleUuids.deviceStatusService,
        BleUuids.relayActionChar,
        timeout: const Duration(seconds: 2),
      );
      if (!mounted || !_linkConnected || _connectionEpoch != connectionEpoch) {
        throw StateError('Host disconnected before the Slave responded');
      }
      if (response.length != 3) {
        throw StateError('Invalid response from the Host relay');
      }
      if (ByteData.sublistView(response).getUint16(0, Endian.little) !=
          requestId) {
        continue;
      }
      switch (response[2]) {
        case 0:
          continue;
        case 1:
          _logCommand('${command.name} · Slave');
          return;
        case 2:
          throw StateError('Slave did not accept the action');
        case 3:
          throw StateError(
              'Slave disconnected before confirming the action. Check the glove.');
        default:
          throw StateError('Invalid status from the Host relay');
      }
    }
    throw TimeoutException('No acknowledgement from the Slave glove');
  }

  void _logCommand(String name) {
    if (!mounted) return;
    final time = DateTime.now().toIso8601String().substring(11, 19);
    setState(() => _commandHistory.add('[$time] $name'));
  }

  @override
  Widget build(BuildContext context) {
    final device = _connectedDevice;
    final mainGlove = _gloves.first;
    final textScaler = MediaQuery.textScalerOf(context);
    return Scaffold(
      appBar: AppBar(
        title: const AppBarVersionTitle(title: BleImuMonitor.title),
        bottom: device != null || _connecting
            ? DeviceStatusTopBar(
                listenable: _deviceStatuses,
                textScaler: textScaler,
              )
            : null,
        actions: [
          if (device == null)
            IconButton(
              tooltip: _isScanning
                  ? (kIsWeb ? "Waiting for Bluetooth chooser" : "Stop scan")
                  : "Search for Bluetooth devices",
              icon: Icon(_isScanning && !kIsWeb ? Icons.stop : Icons.search),
              // The browser owns the chooser and only the user can dismiss it.
              onPressed: _connecting || (_isScanning && kIsWeb)
                  ? null
                  : _isScanning
                      ? _stopScan
                      : _startScan,
            )
          else ...[
            IconButton(
              tooltip: "Analyze IMU data",
              icon: const Icon(Icons.analytics_outlined),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => ImuAnalysisPage(
                    samples: mainGlove.analysisRaw.stream,
                    adcSamples: mainGlove.analysisAdc.stream,
                    settings: mainGlove.analysisSettings,
                    peer: ImuAnalysisPeer(
                      samples: _secondGlove.analysisRaw.stream,
                      adcSamples: _secondGlove.analysisAdc.stream,
                      settings: _secondGlove.analysisSettings,
                    ),
                    deviceStatus: _deviceStatuses,
                    gloveSlot: mainGlove.slot,
                    deviceId: device.deviceId,
                    saveCsv: widget.saveCsv,
                  ),
                ),
              ),
            ),
            IconButton(
              tooltip: "Disconnect sensor",
              icon: const Icon(Icons.link_off),
              onPressed: _disconnect,
            ),
          ],
        ],
      ),
      body: SafeArea(
        top: false,
        child: _connecting
            ? const _PageContent(
                key: ValueKey('connecting'),
                maxWidth: 720,
                children: [
                  _SectionCard(children: [
                    LinearProgressIndicator(
                        semanticsLabel: "Connecting to sensor"),
                    SizedBox(height: 12),
                    Text("Connecting and discovering services..."),
                  ]),
                ],
              )
            : device == null
                ? _buildScannerList()
                : _buildDashboard(),
      ),
    );
  }

  Widget _buildScannerList() {
    final colors = Theme.of(context).colorScheme;
    return _PageContent(
      key: const ValueKey('scanner'),
      maxWidth: 720,
      children: [
        _SectionCard(children: [
          Icon(Icons.bluetooth_searching, color: colors.primary, size: 32),
          const SizedBox(height: 12),
          const _SectionHeading("Find a sensor"),
          const SizedBox(height: 4),
          const Text(
              "Connect to a Bluetooth sensor to view live motion data and record it to CSV."),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: _isScanning ? null : _startScan,
            child: const Text("Find devices"),
          ),
        ]),
        if (_connectionError case final error?) _StatusNotice(error),
        if (_isScanning)
          const LinearProgressIndicator(
              semanticsLabel: "Searching for Bluetooth devices"),
        const _SectionHeading(
            kIsWeb ? "Available BLE Devices" : "Available IMU sensors"),
        if (_scannedDevices.isEmpty && !_isScanning)
          const Text(kIsWeb
              ? "No devices found. Make sure your sensor is powered on and nearby."
              : "No IMU sensors found. Make sure your sensor is powered on and nearby."),
        for (final device in _scannedDevices)
          _SectionCard(children: [
            _SectionHeading(_deviceName(device)),
            const SizedBox(height: 4),
            Text(device.deviceId,
                style: const TextStyle(fontFamily: 'monospace')),
            const SizedBox(height: 12),
            OutlinedButton(
              onPressed: () => _connect(device),
              child: const Text("CONNECT"),
            ),
          ]),
      ],
    );
  }

  String _deviceName(BleDevice device) {
    final name = device.name;
    return name == null || name.isEmpty ? "Unnamed Sensor" : name;
  }

  Widget _buildDashboard() {
    final bothGloves = _secondGlove.discovered;
    return _PageContent(
      key: const ValueKey('dashboard'),
      children: [
        if (bothGloves)
          _SectionCard(children: [
            const _SectionHeading('Glove'),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final glove in _gloves)
                  ChoiceChip(
                    label: Text(glove.label),
                    selected: _selectedSlot == glove.slot,
                    onSelected: (selected) {
                      if (selected) setState(() => _selectedSlot = glove.slot);
                    },
                  ),
              ],
            ),
          ]),
        if (_selectedGlove.status.rawStalled)
          _StatusNotice(
            _subscriptionGate.isUncertain("rawImu")
                ? "Raw notifications have stopped. The subscription state is uncertain after a timeout; disconnect and reconnect to retry."
                : _selectedSlot == 1
                    ? "Raw notifications have stopped for the second glove."
                    : "Raw notifications have stopped. The device may be disconnected; disconnect and reconnect to retry.",
          ),
        if (_connectionError case final error?) _StatusNotice(error),
        _buildRawReadings(),
        _buildSubscriptions(),
        _buildRawVisualization(),
        _buildAdcHistory(),
        ControlPanel(
          onSendCommand: _sendCommand,
          commandHistory: _commandHistory,
          controller: _controlPanelController,
          slaveConnected: bothGloves,
          onSendSlaveAction: _supportsSlaveActions ? _sendSlaveAction : null,
        ),
      ],
    );
  }

  Widget _buildRawReadings() {
    final raw = _selectedGlove.latestRaw;
    final colors = Theme.of(context).colorScheme;
    return _SectionCard(children: [
      const _SectionHeading("Raw ICM-20948 Data"),
      const SizedBox(height: 8),
      if (raw == null)
        const Text("Waiting for raw IMU notifications...")
      else ...[
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            Chip(label: Text("Raw v${raw.version}")),
            _rawCounterChip("Sequence ${raw.sequence}", "Sequence 0000000000"),
            _rawCounterChip("${raw.timestampMs} ms", "0000000000 ms"),
            if (raw.flags.dmpActive)
              const Chip(
                avatar: Icon(Icons.sync, size: 16),
                label: Text("DMP concurrently active"),
              ),
          ],
        ),
        if (!raw.flags.sampleValid)
          const _StatusNotice("Raw sample is marked invalid", announce: false),
        if (raw.flags.magnetometerOverflow)
          const _StatusNotice("Magnetometer overflow", announce: false),
        const SizedBox(height: 8),
        Text(
          "Accelerometer ${raw.accelerometerRange}",
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
        Text(
          raw.flags.accelerometerValid
              ? "X ${raw.accelerometerXG.toStringAsFixed(4)} g   "
                  "Y ${raw.accelerometerYG.toStringAsFixed(4)} g   "
                  "Z ${raw.accelerometerZG.toStringAsFixed(4)} g"
              : "Accelerometer data marked invalid",
          style: TextStyle(
            fontFamily: "monospace",
            color:
                raw.flags.accelerometerValid ? colors.onSurface : colors.error,
          ),
        ),
        Text(
          "Counts: ${raw.accelerometerX}, "
          "${raw.accelerometerY}, ${raw.accelerometerZ}",
          style: const TextStyle(
            fontFamily: "monospace",
            fontSize: 11,
          ),
        ),
        const SizedBox(height: 10),
        Text(
          "Gyroscope ${raw.gyroscopeRange}",
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
        Text(
          raw.flags.gyroscopeValid
              ? "X ${raw.gyroscopeXDps.toStringAsFixed(3)} °/s   "
                  "Y ${raw.gyroscopeYDps.toStringAsFixed(3)} °/s   "
                  "Z ${raw.gyroscopeZDps.toStringAsFixed(3)} °/s"
              : "Gyroscope data marked invalid",
          style: TextStyle(
            fontFamily: "monospace",
            color: raw.flags.gyroscopeValid ? colors.onSurface : colors.error,
          ),
        ),
        Text(
          "Counts: ${raw.gyroscopeX}, "
          "${raw.gyroscopeY}, ${raw.gyroscopeZ}",
          style: const TextStyle(
            fontFamily: "monospace",
            fontSize: 11,
          ),
        ),
        if (raw.version != 2) ...[
          const SizedBox(height: 10),
          const Text(
            "Magnetometer",
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
          Text(
            raw.flags.magnetometerValid
                ? "X ${raw.magnetometerX}   "
                    "Y ${raw.magnetometerY}   "
                    "Z ${raw.magnetometerZ} counts"
                : "Magnetometer data marked invalid",
            style: TextStyle(
              fontFamily: "monospace",
              color:
                  raw.flags.magnetometerValid ? colors.onSurface : colors.error,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            raw.flags.temperatureValid
                ? "Internal temperature: ${raw.temperature} counts"
                : "Internal temperature data marked invalid",
            style: TextStyle(
              fontFamily: "monospace",
              color:
                  raw.flags.temperatureValid ? colors.onSurface : colors.error,
            ),
          ),
        ],
      ],
      if (_invalidRawPacketCount > 0) ...[
        const SizedBox(height: 8),
        Text(
          "Rejected raw packets: $_invalidRawPacketCount",
          style: TextStyle(color: colors.error),
        ),
      ],
    ]);
  }

  Widget _rawCounterChip(String text, String widestLabel) {
    final style = Theme.of(context).textTheme.labelLarge?.copyWith(
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final sizer = TextPainter(
      text: TextSpan(text: widestLabel, style: style),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final size = sizer.size;
    sizer.dispose();
    return Chip(
      label: SizedBox(
        width: size.width.ceilToDouble(),
        height: size.height.ceilToDouble(),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: AlignmentDirectional.centerStart,
          child: Text(text, style: style),
        ),
      ),
    );
  }

  Widget _buildSubscriptions() {
    return _SectionCard(children: [
      const _SectionHeading("BLE subscriptions"),
      const SizedBox(height: 4),
      const Text(
          "Disable unused streams to reduce Bluetooth traffic and power use."),
      if (_secondGlove.discovered)
        const Text('These subscriptions apply to both gloves.'),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text("IMU raw"),
        subtitle: const Text(BleUuids.rawImuChar),
        value: _enabledStreams["rawImu"]!,
        onChanged: _subscriptionGate.canStart("rawImu")
            ? (value) => _toggleStream("rawImu", value)
            : null,
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text("Auxiliary sensor"),
        subtitle: const Text(BleUuids.auxiliaryChar),
        value: _enabledStreams["auxiliary"]!,
        onChanged: _subscriptionGate.canStart("auxiliary")
            ? (value) => _toggleStream("auxiliary", value)
            : null,
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text("Device status"),
        subtitle: const Text(BleUuids.statusChar),
        value: _enabledStreams["status"]!,
        onChanged: _subscriptionGate.canStart("status")
            ? (value) => _toggleStream("status", value)
            : null,
      ),
    ]);
  }

  Widget _buildRawVisualization() {
    final axisColors = RawImuChart.axisColors(Theme.of(context).brightness);
    final history = _selectedGlove.rawHistory;
    return _SectionCard(children: [
      const _SectionHeading("Raw data visualization"),
      const SizedBox(height: 8),
      Wrap(
        spacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          _LabeledDropdown(
            label: "IMU history buffer",
            value: _rawHistoryRetention.inMinutes,
            items: const [
              DropdownMenuItem(value: 1, child: Text("1 minute")),
              DropdownMenuItem(value: 5, child: Text("5 minutes")),
              DropdownMenuItem(value: 10, child: Text("10 minutes")),
              DropdownMenuItem(value: 30, child: Text("30 minutes")),
              DropdownMenuItem(value: 60, child: Text("60 minutes")),
            ],
            onChanged: (minutes) {
              if (minutes == null) return;
              setState(() {
                _rawHistoryRetention = Duration(minutes: minutes);
                _pruneRawHistory(DateTime.now(), force: true);
              });
            },
          ),
        ],
      ),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          for (final sensor in RawSensorType.values)
            FilterChip(
              label: Text(sensor.chartLabel),
              selected: _selectedRawSensors.contains(sensor),
              onSelected: (selected) {
                if (!selected && _selectedRawSensors.length == 1) return;
                setState(() {
                  if (selected) {
                    _selectedRawSensors.add(sensor);
                  } else {
                    _selectedRawSensors.remove(sensor);
                  }
                });
              },
            ),
          _LabeledDropdown(
            label: "Chart time window",
            value: const [5, 10, 30].contains(_rawChartPeriod.inSeconds)
                ? _rawChartPeriod.inSeconds
                : -1,
            items: const [
              DropdownMenuItem(value: 5, child: Text("Last 5 s")),
              DropdownMenuItem(value: 10, child: Text("Last 10 s")),
              DropdownMenuItem(value: 30, child: Text("Last 30 s")),
              DropdownMenuItem(value: -1, child: Text("Custom")),
            ],
            onChanged: (value) {
              if (value == null) return;

              if (value == -1) {
                _selectCustomPeriod(
                  current: _rawChartPeriod,
                  onSelected: (period) {
                    setState(() => _rawChartPeriod = period);
                  },
                );
              } else {
                setState(
                  () => _rawChartPeriod = Duration(seconds: value),
                );
              }
            },
          ),
        ],
      ),
      const SizedBox(height: 8),
      Wrap(
        spacing: 12,
        children: [
          _AxisLegend(color: axisColors[0], label: "X"),
          _AxisLegend(color: axisColors[1], label: "Y"),
          _AxisLegend(color: axisColors[2], label: "Z"),
        ],
      ),
      for (final sensor in RawSensorType.values)
        if (_selectedRawSensors.contains(sensor)) ...[
          Text(sensor.chartLabel),
          RawImuChart(
            history: history,
            sensor: sensor,
            visiblePeriod: _rawChartPeriod,
          ),
        ],
      SizedBox(
        width: double.infinity,
        child: OutlinedButton.icon(
          onPressed: history.isEmpty ? null : _saveRawBufferCsv,
          icon: const Icon(Icons.download),
          label: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text("Save buffer CSV (${history.length} samples)"),
          ),
        ),
      ),
      const Divider(),
      const Text(
        "CSV recording",
        style: TextStyle(fontWeight: FontWeight.bold),
      ),
      const SizedBox(height: 6),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          _LabeledDropdown(
            label: "Recording duration",
            value: const [5, 10, 30].contains(_rawRecordingPeriod.inSeconds)
                ? _rawRecordingPeriod.inSeconds
                : -1,
            items: const [
              DropdownMenuItem(value: 5, child: Text("5 seconds")),
              DropdownMenuItem(value: 10, child: Text("10 seconds")),
              DropdownMenuItem(value: 30, child: Text("30 seconds")),
              DropdownMenuItem(value: -1, child: Text("Custom")),
            ],
            onChanged: _recordingRawCsv
                ? null
                : (value) {
                    if (value == null) return;

                    if (value == -1) {
                      _selectCustomPeriod(
                        current: _rawRecordingPeriod,
                        onSelected: (period) {
                          setState(
                            () => _rawRecordingPeriod = period,
                          );
                        },
                      );
                    } else {
                      setState(
                        () => _rawRecordingPeriod = Duration(seconds: value),
                      );
                    }
                  },
          ),
          FilledButton.icon(
            onPressed: _recordingRawCsv ||
                    _connectedDevice == null ||
                    !_enabledStreams["rawImu"]!
                ? null
                : _startRawCsvRecording,
            icon: const Icon(Icons.fiber_manual_record),
            label: const Text("Record CSV"),
          ),
          if (_recordingRawCsv)
            OutlinedButton.icon(
              onPressed: _cancelRawCsvRecording,
              icon: const Icon(Icons.stop),
              label: const Text("Cancel"),
            ),
        ],
      ),
      if (_recordingRawCsv) ...[
        const SizedBox(height: 8),
        LinearProgressIndicator(
          semanticsLabel: "CSV recording progress",
          value: _rawRecordingStartedAt == null
              ? null
              : (DateTime.now()
                          .difference(_rawRecordingStartedAt!)
                          .inMilliseconds /
                      _rawRecordingPeriod.inMilliseconds)
                  .clamp(0.0, 1.0),
        ),
        const SizedBox(height: 4),
        Text(
          (_secondGlove.discovered || _rawRecordingSlot == 1)
              ? "Recording ${_gloves[_rawRecordingSlot].label.toLowerCase()} · "
                  "${_rawRecording.length} samples..."
              : "Recording ${_rawRecording.length} samples...",
        ),
      ],
    ]);
  }

  Widget _buildAdcHistory() {
    final glove = _selectedGlove;
    return _SectionCard(children: [
      if (!_enabledStreams["auxiliary"]!)
        const Text("Enable Auxiliary sensor above to receive ADC data."),
      Wrap(
        spacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          _LabeledDropdown(
            label: "ADC history buffer",
            value: glove.adc.maxSamples,
            items: const [
              DropdownMenuItem(value: 1000, child: Text("1,000 samples")),
              DropdownMenuItem(value: 6000, child: Text("6,000 samples")),
              DropdownMenuItem(value: 30000, child: Text("30,000 samples")),
              DropdownMenuItem(value: 120000, child: Text("120,000 samples")),
            ],
            onChanged: (value) {
              if (value == null) return;
              setState(() {
                glove.adc.maxSamples = value;
                glove.trimRetainedAdcPoints();
              });
            },
          ),
        ],
      ),
      AdcChart(
        history: [...glove.retainedAdcPoints, ...glove.adc.points],
        visiblePeriod: _rawChartPeriod,
      ),
      if (_invalidAdcPacketCount > 0)
        Text("Rejected ADC packets: $_invalidAdcPacketCount"),
    ]);
  }

  void _startRawCsvRecording() {
    if (_recordingRawCsv || !_enabledStreams["rawImu"]!) return;

    _rawRecordingTimer?.cancel();

    setState(() {
      _recordingRawCsv = true;
      _rawRecordingStartedAt = DateTime.now();
      _rawRecordingSlot = _selectedSlot;
      _rawRecording.clear();
    });

    _rawRecordingTimer = Timer(
      _rawRecordingPeriod,
      _finishRawCsvRecording,
    );
  }

  Future<void> _finishRawCsvRecording() async {
    _rawRecordingTimer?.cancel();

    final samples = List<RawImuHistoryPoint>.from(_rawRecording);
    final startedAt = _rawRecordingStartedAt ?? DateTime.now();

    if (mounted) {
      setState(() {
        _recordingRawCsv = false;
        _rawRecordingStartedAt = null;
        _rawRecording.clear();
      });
    }

    if (samples.isEmpty) return;
    await _saveRawCsv(samples, startedAt, "raw_imu");
  }

  Future<void> _saveRawBufferCsv() async {
    _pruneRawHistory(DateTime.now(), force: true);
    if (mounted) setState(() {});
    final samples = List<RawImuHistoryPoint>.from(_selectedGlove.rawHistory);
    if (samples.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text("No IMU samples in the selected buffer period.")),
        );
      }
      return;
    }
    await _saveRawCsv(samples, samples.first.receivedAt, "raw_imu_buffer");
  }

  Future<void> _saveRawCsv(
    List<RawImuHistoryPoint> samples,
    DateTime startedAt,
    String prefix,
  ) async {
    final csv = StringBuffer()
      ..writeln(
        "received_iso8601,elapsed_ms,packet_version,sequence,"
        "sensor_timestamp_ms,flags,accel_range_code,gyro_range_code,"
        "accel_x_count,accel_y_count,accel_z_count,"
        "accel_x_g,accel_y_g,accel_z_g,"
        "gyro_x_count,gyro_y_count,gyro_z_count,"
        "gyro_x_dps,gyro_y_dps,gyro_z_dps,"
        "mag_x_count,mag_y_count,mag_z_count,"
        "temperature_count,measured_rate_hz,"
        "device_id,session_id,glove_slot,sample_iso8601",
      );

    for (final entry in samples) {
      final sample = entry.sample;
      final elapsedMs =
          entry.receivedAt.difference(startedAt).inMicroseconds / 1000.0;

      csv.writeln([
        entry.receivedAt.toUtc().toIso8601String(),
        elapsedMs.toStringAsFixed(3),
        sample.version,
        sample.sequence,
        sample.timestampMs,
        sample.flags.raw,
        sample.accelerometerRangeCode,
        sample.gyroscopeRangeCode,
        sample.accelerometerX,
        sample.accelerometerY,
        sample.accelerometerZ,
        sample.accelerometerXG,
        sample.accelerometerYG,
        sample.accelerometerZG,
        sample.gyroscopeX,
        sample.gyroscopeY,
        sample.gyroscopeZ,
        sample.gyroscopeXDps,
        sample.gyroscopeYDps,
        sample.gyroscopeZDps,
        sample.magnetometerX ?? "",
        sample.magnetometerY ?? "",
        sample.magnetometerZ ?? "",
        sample.temperature ?? "",
        sample.measuredRateHz ?? "",
        entry.deviceId ?? "",
        entry.sessionId,
        sample.gloveId,
        entry.sampledAt.toUtc().toIso8601String(),
      ].map(_csvCell).join(","));
    }

    final timestamp = startedAt
        .toUtc()
        .toIso8601String()
        .replaceAll(":", "-")
        .replaceAll(".", "-");

    try {
      final save = widget.saveCsv;
      if (save != null) {
        await save(csv.toString(), startedAt, prefix);
        return;
      }
      final bytes = Uint8List.fromList(utf8.encode(csv.toString()));
      if (kIsWeb) {
        await FileSaver.instance.saveFile(
          name: "${prefix}_$timestamp",
          bytes: bytes,
          fileExtension: "csv",
          mimeType: MimeType.csv,
        );
      } else {
        await FileSaver.instance.saveAs(
          name: "${prefix}_$timestamp",
          bytes: bytes,
          fileExtension: "csv",
          mimeType: MimeType.csv,
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text("CSV save failed: $error")),
        );
      }
    }
  }

  String _csvCell(Object value) {
    final text = value.toString();
    return text.contains(',') ||
            text.contains('"') ||
            text.contains('\r') ||
            text.contains('\n')
        ? '"${text.replaceAll('"', '""')}"'
        : text;
  }

  void _cancelRawCsvRecording() {
    _rawRecordingTimer?.cancel();

    setState(() {
      _recordingRawCsv = false;
      _rawRecordingStartedAt = null;
      _rawRecording.clear();
    });
  }

  Future<void> _selectCustomPeriod({
    required Duration current,
    required ValueChanged<Duration> onSelected,
  }) async {
    final form = GlobalKey<FormState>();
    var input = current.inSeconds.toString();
    final seconds = await showDialog<int>(
      context: context,
      builder: (context) {
        void submit() {
          if (form.currentState!.validate()) {
            Navigator.pop(context, int.parse(input.trim()));
          }
        }

        return AlertDialog(
          title: const Text("Custom period"),
          content: Form(
            key: form,
            child: TextFormField(
              initialValue: input,
              autofocus: true,
              keyboardType: TextInputType.number,
              textInputAction: TextInputAction.done,
              onChanged: (value) => input = value,
              onFieldSubmitted: (_) => submit(),
              validator: (value) {
                final seconds = int.tryParse(value?.trim() ?? "");
                return seconds == null || seconds < 1 || seconds > 600
                    ? "Enter a whole number from 1 to 600."
                    : null;
              },
              decoration: const InputDecoration(
                labelText: "Seconds",
                helperText: "1–600 seconds",
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text("Cancel"),
            ),
            FilledButton(onPressed: submit, child: const Text("Apply")),
          ],
        );
      },
    );

    if (mounted && seconds != null) onSelected(Duration(seconds: seconds));
  }
}

class _AxisLegend extends StatelessWidget {
  final Color color;
  final String label;

  const _AxisLegend({
    required this.color,
    required this.label,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 12,
          height: 3,
          color: color,
        ),
        const SizedBox(width: 4),
        Text(label),
      ],
    );
  }
}

class _PageContent extends StatelessWidget {
  const _PageContent({super.key, required this.children, this.maxWidth = 1120});

  final List<Widget> children;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: ListView.separated(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
          itemCount: children.length,
          itemBuilder: (_, index) => children[index],
          separatorBuilder: (context, index) => const SizedBox(height: 12),
        ),
      ),
    );
  }
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: children,
        ),
      ),
    );
  }
}

class _SectionHeading extends StatelessWidget {
  const _SectionHeading(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      header: true,
      child: Text(text, style: Theme.of(context).textTheme.titleLarge),
    );
  }
}

class _StatusNotice extends StatelessWidget {
  const _StatusNotice(this.text, {this.announce = true});

  final String text;
  final bool announce;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      liveRegion: announce,
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: colors.errorContainer,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            Icon(Icons.warning_amber, color: colors.onErrorContainer),
            const SizedBox(width: 12),
            Expanded(
              child:
                  Text(text, style: TextStyle(color: colors.onErrorContainer)),
            ),
          ],
        ),
      ),
    );
  }
}

class _LabeledDropdown extends StatelessWidget {
  const _LabeledDropdown({
    required this.label,
    required this.value,
    required this.items,
    required this.onChanged,
  });

  final String label;
  final int value;
  final List<DropdownMenuItem<int>> items;
  final ValueChanged<int?>? onChanged;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 232),
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          border: const OutlineInputBorder(),
          enabled: onChanged != null,
          contentPadding: const EdgeInsets.symmetric(horizontal: 12),
        ),
        child: Semantics(
          label: label,
          child: DropdownButtonHideUnderline(
            child: DropdownButton<int>(
              value: value,
              items: items,
              onChanged: onChanged,
              isExpanded: true,
            ),
          ),
        ),
      ),
    );
  }
}
