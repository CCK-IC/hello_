import 'dart:typed_data';
import 'dart:math' as math;
import 'dart:convert';

import 'package:ble_imu_visualizer/main.dart';
import 'package:ble_imu_visualizer/models/protocol.dart';
import 'package:ble_imu_visualizer/widgets/adc_chart.dart';
import 'package:ble_imu_visualizer/widgets/adc_glove_heat_map.dart';
import 'package:ble_imu_visualizer/widgets/device_status_top_bar.dart';
import 'package:ble_imu_visualizer/widgets/frequency_history_chart.dart';
import 'package:ble_imu_visualizer/widgets/raw_imu_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:universal_ble/universal_ble.dart';

import 'batch_test_fixtures.dart' show statusFrame;

const _deviceId = 'aa:bb:cc:dd:ee:ff';
const _deviceName = 'XIAO-IMU-RAW Test';

class _FakeBlePlatform extends UniversalBlePlatform {
  _FakeBlePlatform({this.scanResult});

  final BleDevice? scanResult;
  bool connected = false;
  bool rejectAdcRate = false;
  bool rejectImuStallRecovery = false;
  bool rejectRssiStatus = false;
  bool supportsSlaveActions = false;
  final relayStatuses = <int>[];
  final subscriptions = <String>[];
  final writes = <Uint8List>[];
  (String, String, String, BleOutputProperty)? lastWriteDestination;
  final requestedMtus = <int>[];
  int? negotiatedMtu;

  @override
  Future<void> startScan(
      {ScanFilter? scanFilter, PlatformConfig? platformConfig}) async {
    if (scanResult case final device?) updateScanResult(device);
  }

  @override
  Future<void> stopScan() async {}

  @override
  Future<void> connect(String deviceId,
      {bool autoConnect = false,
      Duration? connectionTimeout,
      ConnectionPlatformConfig? platformConfig}) async {
    connected = true;
    updateConnection(deviceId, true);
  }

  @override
  Future<void> disconnect(String deviceId) async {
    connected = false;
    updateConnection(deviceId, false);
  }

  @override
  Future<BleConnectionState> getConnectionState(String deviceId) async =>
      connected
          ? BleConnectionState.connected
          : BleConnectionState.disconnected;

  @override
  Future<List<BleService>> discoverServices(
    String deviceId,
    bool withDescriptors, {
    DiscoverServicesPlatformConfig? platformConfig,
  }) async =>
      [
        if (supportsSlaveActions)
          BleService(BleUuids.deviceStatusService, [
            BleCharacteristic(BleUuids.relayActionChar, [
              CharacteristicProperty.read,
              CharacteristicProperty.write,
            ], []),
          ]),
      ];

  @override
  Future<Uint8List> readValue(
    String deviceId,
    String service,
    String characteristic, {
    Duration? timeout,
  }) async {
    expect(deviceId, _deviceId);
    expect(service, BleUuids.deviceStatusService);
    expect(characteristic, BleUuids.relayActionChar);
    final last = writes.last;
    final status = relayStatuses.isEmpty ? 1 : relayStatuses.removeAt(0);
    return Uint8List.fromList([last[0], last[1], status]);
  }

  @override
  Future<void> writeValue(
      String deviceId,
      String service,
      String characteristic,
      Uint8List value,
      BleOutputProperty bleOutputProperty) async {
    writes.add(Uint8List.fromList(value));
    lastWriteDestination =
        (deviceId, service, characteristic, bleOutputProperty);
    if ((rejectAdcRate && value.first == 0x08) ||
        (rejectImuStallRecovery && value.first == 0x09) ||
        (rejectRssiStatus && value.first == 0x0a)) {
      throw StateError('Unsupported command');
    }
  }

  @override
  Future<void> setNotifiable(String deviceId, String service,
      String characteristic, BleInputProperty bleInputProperty) async {
    subscriptions.add('$service/$characteristic/$bleInputProperty');
  }

  @override
  Future<int> requestMtu(String deviceId, int expectedMtu) async {
    requestedMtus.add(expectedMtu);
    return negotiatedMtu ?? expectedMtu;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Uint8List _auxPacket(int sequence, List<int> channels) {
  final data = ByteData(22)
    ..setUint8(0, 1)
    ..setUint8(1, sequence)
    ..setUint32(2, 1234, Endian.little);
  for (var i = 0; i < channels.length; i++) {
    data.setInt16(6 + 2 * i, channels[i], Endian.little);
  }
  return data.buffer.asUint8List();
}

Uint8List _batch(int kind, List<int> deltas,
    {int sequence = 100,
    int timestamp = 1000,
    int measuredRate = 25,
    int mask = 1}) {
  final slotSize = kind == 1 ? 24 : 20;
  final data = ByteData(28 + deltas.length * slotSize * 2)
    ..setUint8(0, 3)
    ..setUint8(1, kind)
    ..setUint8(2, mask)
    ..setUint8(3, deltas.length);
  for (var glove = 0; glove < 2; glove++) {
    if (mask & (1 << glove) == 0) continue;
    final metadata = 4 + glove * 12;
    data
      ..setUint32(metadata, sequence, Endian.little)
      ..setUint32(metadata + 4, timestamp, Endian.little)
      ..setUint16(metadata + 8, measuredRate, Endian.little)
      ..setUint8(metadata + 10, kind == 3 ? 8 : 0);
    for (var i = 0; i < deltas.length; i++) {
      final offset = 28 + (i * 2 + glove) * slotSize;
      data
        ..setUint8(offset, i)
        ..setUint16(offset + 1, deltas[i], Endian.little)
        ..setUint8(offset + 3, kind == 1 ? 0x1f : 1);
      for (var j = 0; j < (kind == 1 ? 10 : 8); j++) {
        data.setInt16(
            offset + 4 + j * 2, glove * 1000 + i * 100 + j, Endian.little);
      }
    }
  }
  return data.buffer.asUint8List();
}

List<Uint8List> _fragments(Uint8List frame, int frameId) {
  final payloadSize = (frame.length + 1) ~/ 2;
  return List.generate(2, (index) {
    final payload = frame.sublist(
        index * payloadSize, math.min(frame.length, (index + 1) * payloadSize));
    final data = ByteData(8 + payload.length)
      ..setUint8(0, 0xf3)
      ..setUint8(1, frame[1])
      ..setUint16(2, frameId, Endian.little)
      ..setUint8(4, index)
      ..setUint8(5, 2)
      ..setUint16(6, frame.length, Endian.little);
    final bytes = data.buffer.asUint8List();
    bytes.setRange(8, bytes.length, payload);
    return bytes;
  });
}

Uint8List _statusBatch() {
  final bytes = ByteData(108)
    ..setUint8(0, 3)
    ..setUint8(1, 4)
    ..setUint8(2, 1)
    ..setUint8(3, 1)
    ..setUint8(4 + 14, 1)
    ..setUint8(4 + 18, 1)
    ..setUint8(4 + 19, 4)
    ..setUint16(4 + 22, 3, Endian.little)
    ..setUint32(4 + 40, 7, Endian.little);
  return bytes.buffer.asUint8List();
}

Future<void> _connectDashboard(WidgetTester tester, _FakeBlePlatform ble,
    {Future<void> Function(String, DateTime, String)? saveCsv}) async {
  UniversalBle.setInstance(ble);
  await tester.pumpWidget(MaterialApp(home: BleImuApp(saveCsv: saveCsv)));
  await tester.tap(find.byIcon(Icons.search));
  await tester.pump();
  if (ble.scanResult == null) {
    ble.updateScanResult(BleDevice(deviceId: _deviceId, name: _deviceName));
    await tester.pump();
  }
  await tester.tap(find.text('CONNECT'));
  await tester.pumpAndSettle();
}

Future<void> _toggle(WidgetTester tester, String label) async {
  final tile = find.widgetWithText(SwitchListTile, label);
  await tester.ensureVisible(tile);
  await tester.tap(tile);
  await tester.pumpAndSettle();
}

void _emit(_FakeBlePlatform ble, String characteristic, Uint8List frame) =>
    ble.updateCharacteristicValue(_deviceId, characteristic, frame, null);

void main() {
  test('ADC rate command uses its own opcode and validates bounds', () {
    expect(SetAdcRateCommand(1).serialize(), [0x08, 1, 0]);
    expect(SetAdcRateCommand(200).serialize(), [0x08, 200, 0]);
    expect(() => SetAdcRateCommand(0), throwsRangeError);
    expect(() => SetAdcRateCommand(201), throwsRangeError);
  });

  test('IMU actions encode distinct single-byte control commands', () {
    expect(RecoverImuStallCommand().serialize(), [0x09]);
    expect(ResetImuFifoCommand().serialize(), [0x06]);
  });

  testWidgets('legacy status survives RSSI opt-in rejection and reconnect',
      (tester) async {
    final ble = _FakeBlePlatform(
      scanResult: BleDevice(deviceId: _deviceId, name: _deviceName),
    )..rejectRssiStatus = true;
    await _connectDashboard(tester, ble);
    Iterable<Uint8List> rssiWrites() =>
        ble.writes.where((value) => value.first == 0x0a);
    expect(rssiWrites().single, [0x0a]);
    expect(find.byTooltip('Disconnect sensor'), findsOneWidget);
    _emit(ble, BleUuids.statusChar, statusFrame(adcNotificationRates: {0: 25}));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('87%'), findsOneWidget);
    expect(find.byIcon(Icons.signal_cellular_off), findsOneWidget);

    await tester.tap(find.byTooltip('Disconnect sensor'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('CONNECT'));
    await tester.pumpAndSettle();
    expect(rssiWrites(), hasLength(2));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('IMU actions write to the Host with the second glove selected',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 1800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final ble = _FakeBlePlatform(
      scanResult: BleDevice(deviceId: _deviceId, name: _deviceName),
    );
    await _connectDashboard(tester, ble);
    _emit(ble, BleUuids.statusChar, statusFrame(mask: 3));
    await tester.pump(const Duration(milliseconds: 50));
    final secondGlove = find.widgetWithText(ChoiceChip, 'Second glove');
    await tester.ensureVisible(secondGlove);
    await tester.tap(secondGlove);
    await tester.pump();
    expect(tester.widget<ChoiceChip>(secondGlove).selected, isTrue);

    final recover =
        find.widgetWithText(OutlinedButton, 'Recover IMU stall (0x09)');
    final reset = find.widgetWithText(OutlinedButton, 'Reset DMP FIFO (0x06)');
    await tester.scrollUntilVisible(recover, 300,
        scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    expect(find.text('Target glove'), findsOneWidget);
    final slaveTarget = find.widgetWithText(ChoiceChip, 'Slave');
    expect(tester.widget<ChoiceChip>(slaveTarget).onSelected, isNull);
    expect(
      find.text('Slave actions require compatible Host firmware.'),
      findsOneWidget,
    );

    final priorWrites = ble.writes.length;
    const hostControl = (
      _deviceId,
      BleUuids.deviceStatusService,
      BleUuids.controlChar,
      BleOutputProperty.withResponse,
    );
    await tester.tap(recover);
    await tester.pumpAndSettle();
    expect(ble.writes.skip(priorWrites), [
      [0x09]
    ]);
    expect(ble.lastWriteDestination, hostControl);
    const recoverAcknowledgement =
        'Host IMU stall recovery request acknowledged';
    expect(find.text(recoverAcknowledgement), findsOneWidget);

    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    await tester.tap(reset);
    await tester.pumpAndSettle();
    expect(ble.writes.skip(priorWrites), [
      [0x09],
      [0x06]
    ]);
    expect(ble.lastWriteDestination, hostControl);
    expect(
        find.text('Host DMP FIFO reset request acknowledged'), findsOneWidget);

    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    ble.rejectImuStallRecovery = true;
    await tester.tap(recover);
    await tester.pumpAndSettle();
    expect(ble.writes.skip(priorWrites), [
      [0x09],
      [0x06],
      [0x09]
    ]);
    expect(find.textContaining('Unsupported command'), findsOneWidget);
    expect(find.text(recoverAcknowledgement), findsNothing);
  });

  testWidgets(
    'targets each Slave action and keeps the Host safe on peer loss',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1200, 1800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final ble = _FakeBlePlatform(
        scanResult: BleDevice(deviceId: _deviceId, name: _deviceName),
      )..supportsSlaveActions = true;
      await _connectDashboard(tester, ble);
      final slaveTarget = find.widgetWithText(ChoiceChip, 'Slave');
      final recover = find.text('Recover IMU stall (0x09)');
      final reset = find.text('Reset DMP FIFO (0x06)');
      final power = find.text('Power Off (0x05)');
      Future<void> tap(Finder finder) async {
        await tester.ensureVisible(finder);
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      await tester.scrollUntilVisible(
        slaveTarget,
        300,
        scrollable: find.byType(Scrollable).first,
      );
      expect(tester.widget<ChoiceChip>(slaveTarget).onSelected, isNull);
      _emit(ble, BleUuids.statusChar, statusFrame(mask: 3));
      await tester.pump(const Duration(milliseconds: 100));
      await tap(slaveTarget);
      expect(tester.widget<ChoiceChip>(slaveTarget).selected, isTrue);
      final start = ble.writes.length;
      const slaveDestination = (
        _deviceId,
        BleUuids.deviceStatusService,
        BleUuids.relayActionChar,
        BleOutputProperty.withResponse,
      );

      ble.relayStatuses.addAll([0, 1]);
      await tester.ensureVisible(recover);
      await tester.tap(recover);
      await tester.pump();
      expect(
        find.text('Slave IMU stall recovery request acknowledged'),
        findsNothing,
      );
      await tester.pump(const Duration(milliseconds: 220));
      await tester.pumpAndSettle();
      expect(ble.lastWriteDestination, slaveDestination);
      expect(
        find.text('Slave IMU stall recovery request acknowledged'),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();

      ble.relayStatuses.add(2);
      await tap(reset);
      expect(ble.lastWriteDestination, slaveDestination);
      expect(
        find.textContaining('Slave did not accept the action'),
        findsOneWidget,
      );
      expect(
        find.text('Slave DMP FIFO reset request acknowledged'),
        findsNothing,
      );
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();

      await tap(power);
      expect(find.text('This will shut down the Slave glove.'), findsOneWidget);
      expect(ble.writes.length, start + 2);
      await tap(find.text('POWER OFF'));
      expect(ble.lastWriteDestination, slaveDestination);
      expect(ble.writes.skip(start), [
        [1, 0, 0x09],
        [2, 0, 0x06],
        [3, 0, 0x05, 0xa5, 0x5a],
      ]);

      await tap(power);
      _emit(ble, BleUuids.statusChar, statusFrame());
      await tester.pump(const Duration(milliseconds: 100));
      await tap(find.text('POWER OFF'));
      expect(ble.writes.length, start + 3);
      expect(tester.widget<ChoiceChip>(slaveTarget).selected, isTrue);
      expect(
        tester
            .widget<OutlinedButton>(
              find.widgetWithText(OutlinedButton, 'Power Off (0x05)'),
            )
            .onPressed,
        isNull,
      );
      await tap(find.widgetWithText(ChoiceChip, 'Host'));
      await tap(recover);
      expect(ble.lastWriteDestination?.$3, BleUuids.controlChar);
      expect(ble.writes.last, [0x09]);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('ADC rate is separate from the IMU and restores on reconnect',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final ble = _FakeBlePlatform();
    await _connectDashboard(tester, ble);
    final adcSlider = find.byWidgetPredicate(
      (widget) => widget is Slider && widget.label == 'ADC Sample Rate',
    );
    Iterable<Uint8List> adcWrites() => ble.writes.where((v) => v.first == 0x08);
    Future<void> showAdcRate() => tester.scrollUntilVisible(adcSlider, 300,
        scrollable: find.byType(Scrollable).first);
    expect(adcWrites(), isEmpty);
    await showAdcRate();

    void selectRate(double rate) {
      final slider = tester.widget<Slider>(adcSlider);
      slider.onChanged!(rate);
      slider.onChangeEnd!(rate);
    }

    selectRate(72);
    await tester.pumpAndSettle();
    expect(adcWrites().single, [0x08, 72, 0]);
    expect(find.text('Last ADC rate set by app: 72 Hz'), findsOneWidget);
    expect(find.text('IMU Sample Rate: 45 Hz'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();

    ble.rejectAdcRate = true;
    selectRate(90);
    await tester.pumpAndSettle();
    expect(find.text('ADC Sample Rate: 72 Hz'), findsOneWidget);
    expect(find.textContaining('firmware 1.4.1 or later'), findsOneWidget);

    Future<void> reconnect() async {
      await tester.tap(find.byTooltip('Disconnect sensor'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('CONNECT'));
      await tester.pumpAndSettle();
    }

    await reconnect();
    expect(adcWrites().last, [0x08, 72, 0]);
    expect(find.byTooltip('Disconnect sensor'), findsOneWidget);
    await showAdcRate();
    expect(find.text('Last ADC rate set by app: 72 Hz'), findsNothing);

    ble.rejectAdcRate = false;
    await reconnect();
    await showAdcRate();
    expect(adcWrites().last, [0x08, 72, 0]);
    expect(find.text('Last ADC rate set by app: 72 Hz'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('native scan requires a project name prefix or service',
      (tester) async {
    final ble = _FakeBlePlatform();
    UniversalBle.setInstance(ble);
    await tester.pumpWidget(const MaterialApp(home: BleImuApp()));
    await tester.tap(find.byIcon(Icons.search));
    await tester.pump();

    const unrelatedId = '11:22:33:44:55:66';
    ble.updateScanResult(BleDevice(
      deviceId: unrelatedId,
      name: 'Nearby XIAO-IMU-RAW',
      services: [BleUuids.batteryService],
      serviceData: {BleUuids.batteryService: Uint8List(1)},
    ));
    const nameOnly = 'xIaO-iMu-RaW-01';
    ble.updateScanResult(BleDevice(deviceId: _deviceId, name: nameOnly));
    await tester.pump();

    expect(find.text(nameOnly), findsOneWidget);
    expect(find.text(unrelatedId), findsNothing);
    expect(find.text('CONNECT'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final (serviceName, uuid) in [
    ('IMU', BleUuids.imuService),
    ('auxiliary', BleUuids.auxiliaryService),
    ('status', BleUuids.deviceStatusService),
  ]) {
    testWidgets(
        'native scan accepts $serviceName UUIDs without a matching name',
        (tester) async {
      final ble = _FakeBlePlatform();
      UniversalBle.setInstance(ble);
      await tester.pumpWidget(const MaterialApp(home: BleImuApp()));
      await tester.tap(find.byIcon(Icons.search));
      await tester.pump();

      const serviceDataId = '11:22:33:44:55:66';
      ble.updateScanResult(BleDevice(
        deviceId: _deviceId,
        name: null,
        services: [uuid],
      ));
      ble.updateScanResult(BleDevice(
        deviceId: serviceDataId,
        name: 'Sensor',
        serviceData: {uuid: Uint8List(1)},
      ));
      await tester.pump();

      expect(find.text(_deviceId), findsOneWidget);
      expect(find.text(serviceDataId), findsOneWidget);
      expect(find.text('CONNECT'), findsNWidgets(2));
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('native scan lists a later qualifying advertisement only once',
      (tester) async {
    final ble = _FakeBlePlatform();
    UniversalBle.setInstance(ble);
    await tester.pumpWidget(const MaterialApp(home: BleImuApp()));
    await tester.tap(find.byIcon(Icons.search));
    await tester.pump();

    const name = 'Sensor';
    ble.updateScanResult(BleDevice(deviceId: _deviceId, name: name));
    await tester.pump();
    expect(find.text(_deviceId), findsNothing);

    ble.updateScanResult(BleDevice(
      deviceId: _deviceId,
      name: name,
      services: [BleUuids.imuService],
    ));
    await tester.pump();
    expect(find.text(_deviceId), findsOneWidget);

    ble.updateScanResult(BleDevice(deviceId: _deviceId, name: _deviceName));
    await tester.pump();
    expect(find.text(_deviceId), findsOneWidget);
    expect(find.text('CONNECT'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('native scan keeps relay host advertisements visible',
      (tester) async {
    final ble = _FakeBlePlatform();
    UniversalBle.setInstance(ble);
    await tester.pumpWidget(const MaterialApp(home: BleImuApp()));
    await tester.tap(find.byIcon(Icons.search));
    await tester.pump();

    const secondId = '11:22:33:44:55:66';
    final unnamed = BleDevice(
        deviceId: secondId, name: null, services: [BleUuids.imuService]);
    ble.updateScanResult(unnamed);
    await tester.pump();
    expect(find.text(secondId), findsOneWidget);
    ble.updateScanResult(
        BleDevice(deviceId: secondId, name: 'XIAO-IMU-RAW-S-5566'));
    ble.updateScanResult(unnamed);
    ble.updateScanResult(
        BleDevice(deviceId: _deviceId, name: 'XIAO-IMU-RAW-H-EEFF'));
    await tester.pump();
    expect(find.text('XIAO-IMU-RAW-H-EEFF'), findsOneWidget);
    expect(find.text(secondId), findsNothing);
    expect(find.text('CONNECT'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('narrow dashboard supports dark mode and large text',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 700));
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
      tester.platformDispatcher.clearTextScaleFactorTestValue();
      tester.platformDispatcher.clearPlatformBrightnessTestValue();
    });
    final ble = _FakeBlePlatform();
    UniversalBle.setInstance(ble);
    await tester.pumpWidget(const BleImuMonitor());
    expect(Theme.of(tester.element(find.text('Find devices'))).brightness,
        Brightness.dark);
    await tester.tap(find.byTooltip('Search for Bluetooth devices'));
    await tester.pump();
    ble.updateScanResult(BleDevice(deviceId: _deviceId, name: _deviceName));
    await tester.pump();
    await tester.scrollUntilVisible(find.text('CONNECT'), 250);
    await tester.pumpAndSettle();
    await tester.tap(find.text('CONNECT'));
    await tester.pumpAndSettle();

    expect(find.byTooltip('Analyze IMU data'), findsOneWidget);
    expect(find.byTooltip('Disconnect sensor'), findsOneWidget);
    expect(find.byType(DeviceStatusTopBar), findsOneWidget);
    Finder counter(String value) => find.widgetWithText(Chip, value);
    _emit(ble, BleUuids.rawImuChar, _batch(1, [0], sequence: 1, timestamp: 1));
    await tester.pump(const Duration(milliseconds: 50));
    final sequenceSize = tester.getSize(counter('Sequence 1'));
    final timestampSize = tester.getSize(counter('1 ms'));
    _emit(ble, BleUuids.rawImuChar,
        _batch(1, [0], sequence: 2147483647, timestamp: 4294967295));
    await tester.pump(const Duration(milliseconds: 50));
    expect(tester.getSize(counter('Sequence 2147483647')), sequenceSize);
    expect(tester.getSize(counter('4294967295 ms')), timestampSize);
    for (final heading in [
      'Raw ICM-20948 Data',
      'BLE subscriptions',
      'Raw data visualization',
      'ADC auxiliary · raw counts',
      'Control Commands',
    ]) {
      await tester.scrollUntilVisible(find.text(heading), 250,
          scrollable: find.byType(Scrollable).first);
    }
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('analysis page receives live packets from the connected device',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final ble = _FakeBlePlatform();
    UniversalBle.setInstance(ble);
    await tester.pumpWidget(const MaterialApp(home: BleImuApp()));
    await tester.tap(find.byIcon(Icons.search));
    await tester.pump();
    ble.updateScanResult(BleDevice(deviceId: _deviceId, name: _deviceName));
    await tester.pump();
    await tester.tap(find.text('CONNECT'));
    await tester.pumpAndSettle();
    expect(ble.writes.first, orderedEquals(SetRateCommand(45).serialize()));
    await tester.tap(find.byIcon(Icons.analytics_outlined));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('IMU frequency analysis'), findsOneWidget);

    for (var i = 0; i < 151; i++) {
      final data = ByteData(20)
        ..setUint8(0, 2)
        ..setUint8(1, 7)
        ..setUint16(2, i, Endian.little)
        ..setUint32(4, i * 40, Endian.little)
        ..setInt16(14, (1000 * math.sin(2 * math.pi * 2 * i / 25)).round(),
            Endian.little);
      ble.updateCharacteristicValue(
          _deviceId, BleUuids.rawImuChar, data.buffer.asUint8List(), null);
    }
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Observed sample rate: 25.0 Hz'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Frequency estimates'), 300,
        scrollable: find.byType(Scrollable).last);
    expect(find.text('1.99 Hz'), findsOneWidget);
    ble.updateConnection(_deviceId, false);
    await tester.pump();
    expect(find.text('1.99 Hz'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('analysis settings survive returning to the dashboard',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 3600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _connectDashboard(
      tester,
      _FakeBlePlatform(
          scanResult: BleDevice(deviceId: _deviceId, name: _deviceName)),
    );

    Future<void> openAnalysis() async {
      await tester.tap(find.byTooltip('Analyze IMU data'));
      await tester.pumpAndSettle();
    }

    Finder labeledOption(String label) => find.byWidgetPredicate(
        (widget) => widget is Semantics && widget.properties.label == label);

    Finder dropdown(String label) => find.descendant(
        of: labeledOption(label), matching: find.byType(DropdownButton<int>));

    Future<void> choose(String label, int value) async {
      tester.widget<DropdownButton<int>>(dropdown(label)).onChanged!(value);
      await tester.pumpAndSettle();
    }

    Future<void> setGate(String counts) async {
      final gate = find.text('Vibration gate: ≥ 50 counts').first;
      await tester.ensureVisible(gate);
      await tester.tap(gate);
      await tester.pumpAndSettle();
      await tester.enterText(
          find.widgetWithText(TextFormField, 'ADC high threshold (counts)'),
          counts);
      await tester.tap(find.text('Apply gate'));
      await tester.pumpAndSettle();
    }

    await openAnalysis();
    final angularVelocity = find.widgetWithText(ChoiceChip, 'Angular velocity');
    final acceleration = find.widgetWithText(ChoiceChip, 'Acceleration');
    expect(tester.widget<ChoiceChip>(angularVelocity).selected, isTrue);
    await tester.tap(acceleration);
    await tester.pump();

    const bands = {
      'Percussion min': '1.5',
      'Percussion max': '4.5',
      'Vibration min': '6.75',
      'Vibration max': '9.75',
    };
    for (final entry in bands.entries) {
      await tester.enterText(
          find.widgetWithText(TextField, entry.key), entry.value);
    }
    await tester.tap(find.text('Apply bands'));
    await tester.pump();
    await setGate('700');
    await choose('ADC analysis channel', 1);
    await setGate('1200');
    final hiddenSeries = find.widgetWithText(FilterChip, 'Fused vibration');
    await tester.ensureVisible(hiddenSeries);
    await tester.tap(hiddenSeries);
    await tester.pump();
    await choose('Display window', 60);
    await choose('History buffer', 30);
    await choose('Recording duration', -1);
    await tester.enterText(
        find.widgetWithText(TextFormField, 'Seconds (1–3600)'), '37');
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text(BleImuMonitor.title), findsOneWidget);
    await openAnalysis();

    expect(tester.widget<ChoiceChip>(acceleration).selected, isTrue);
    for (final entry in bands.entries) {
      final field =
          tester.widget<TextField>(find.widgetWithText(TextField, entry.key));
      expect(field.controller!.text, entry.value);
    }
    expect(find.text('1.5–4.5 Hz'), findsWidgets);
    expect(find.text('6.75–9.75 Hz'), findsWidgets);
    expect(tester.widget<FilterChip>(hiddenSeries).selected, isFalse);
    expect(
        tester
            .widget<DropdownButton<int>>(dropdown('ADC analysis channel'))
            .value,
        1);
    expect(find.text('Vibration gate: ≥ 1200 counts'), findsOneWidget);
    await choose('ADC analysis channel', 0);
    expect(find.text('Vibration gate: ≥ 700 counts'), findsOneWidget);
    expect(tester.widget<DropdownButton<int>>(dropdown('Display window')).value,
        60);
    expect(tester.widget<DropdownButton<int>>(dropdown('History buffer')).value,
        30);
    expect(
        tester
            .widget<Semantics>(labeledOption('Recording duration'))
            .properties
            .value,
        '37 seconds');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'dashboard receives AUX notifications and retains them on reconnect',
      (tester) async {
    final ble = _FakeBlePlatform();
    UniversalBle.setInstance(ble);
    await tester.pumpWidget(const MaterialApp(home: BleImuApp()));

    await tester.tap(find.byIcon(Icons.search));
    await tester.pump();
    ble.updateScanResult(BleDevice(deviceId: _deviceId, name: _deviceName));
    await tester.pump();
    expect(find.text(_deviceName), findsOneWidget);
    await tester.tap(find.text('CONNECT'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.link_off), findsOneWidget);

    final auxiliary = find.widgetWithText(SwitchListTile, 'Auxiliary sensor');
    await tester.ensureVisible(auxiliary);
    expect(tester.widget<SwitchListTile>(auxiliary).value, isTrue);
    expect(
        ble.subscriptions,
        contains(
            '${BleUuids.auxiliaryService}/${BleUuids.auxiliaryChar}/${BleInputProperty.notification}'));

    ble.updateCharacteristicValue('11:22:33:44:55:66', BleUuids.auxiliaryChar,
        _auxPacket(1, List.filled(8, 999)), null);
    ble.updateCharacteristicValue(_deviceId, BleUuids.auxiliaryChar,
        _auxPacket(7, [-10, 20, 30, 40, 50, 60, 70, 800]), null);
    ble.updateCharacteristicValue(
        _deviceId, BleUuids.auxiliaryChar, Uint8List(3), null);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.scrollUntilVisible(
        find.text('ADC auxiliary · raw counts'), 400,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('CH1: -10'), findsOneWidget);
    expect(find.text('CH8: 800'), findsOneWidget);
    expect(find.textContaining('Sequence 7'), findsOneWidget);
    expect(find.text('Rejected ADC packets: 1'), findsOneWidget);
    expect(find.text('CH1: 999'), findsNothing);

    await tester.tap(find.byIcon(Icons.link_off));
    await tester.pumpAndSettle();
    await tester.tap(find.text('CONNECT'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
        find.text('ADC auxiliary · raw counts'), 400,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('Waiting for auxiliary ADC data...'), findsNothing);
    expect(find.text('Rejected ADC packets: 1'), findsNothing);
    expect(find.text('CH1: -10'), findsOneWidget);
    expect(
        ble.subscriptions
            .where((entry) => entry.contains(BleUuids.auxiliaryChar)),
        hasLength(2));

    ble.updateCharacteristicValue(_deviceId, BleUuids.auxiliaryChar,
        _auxPacket(8, [11, 22, 33, 44, 55, 66, 77, 88]), null);
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('CH1: 11'), findsOneWidget);
    expect(find.text('CH8: 88'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('raw batch expands history, recording and CSV with provenance',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final saved = <(String, String)>[];
    final ble = _FakeBlePlatform();
    await _connectDashboard(tester, ble, saveCsv: (csv, _, prefix) async {
      saved.add((csv, prefix));
    });
    await tester.ensureVisible(find.text('Record CSV'));
    await tester.tap(find.text('Record CSV'));
    final frame = _batch(1, [0, 20, 70], mask: 3);
    _emit(ble, BleUuids.rawImuChar, frame);
    _emit(
        ble, BleUuids.rawImuChar, frame); // duplicate rows are not added twice
    final malformed = _batch(1, [0, 20], sequence: 103)..[3] = 3;
    _emit(ble, BleUuids.rawImuChar, malformed);
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Save buffer CSV (3 samples)'), findsOneWidget);
    final points = tester.widget<RawImuChart>(find.byType(RawImuChart)).history;
    expect(points.map((p) => p.sample.sequence), [100, 101, 102]);
    expect(points.map((p) => p.sample.gloveId), everyElement(0));
    expect(points.map((p) => p.receivedAt).toSet(), hasLength(1));
    expect(points.last.sampledAt, points.last.receivedAt);
    expect(
        points[1].sampledAt.difference(points[0].sampledAt).inMilliseconds, 20);
    expect(
        points[2].sampledAt.difference(points[1].sampledAt).inMilliseconds, 50);
    expect(points.map((p) => p.deviceId), everyElement(_deviceId));
    expect(points.map((p) => p.sessionId).toSet(), hasLength(1));

    await tester.ensureVisible(find.text('Save buffer CSV (3 samples)'));
    await tester.tap(find.text('Save buffer CSV (3 samples)'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 10));
    expect(saved.map((s) => s.$2), ['raw_imu_buffer', 'raw_imu']);
    for (final (csv, _) in saved) {
      final rows = const LineSplitter().convert(csv);
      expect(rows, hasLength(4));
      final header = rows.first.split(',');
      final values = rows.skip(1).map((r) => r.split(',')).toList();
      String cell(int row, String column) =>
          values[row][header.indexOf(column)];
      expect(header.take(5), [
        'received_iso8601',
        'elapsed_ms',
        'packet_version',
        'sequence',
        'sensor_timestamp_ms',
      ]);
      expect(cell(0, 'received_iso8601'), cell(2, 'received_iso8601'));
      expect(
          DateTime.parse(cell(2, 'sample_iso8601'))
              .difference(DateTime.parse(cell(0, 'sample_iso8601')))
              .inMilliseconds,
          70);
      expect(values.map((r) => r[header.indexOf('device_id')]),
          everyElement(_deviceId));
      expect(cell(0, 'session_id'), points.first.sessionId.toString());
      expect(cell(0, 'glove_slot'), '0');
      expect(cell(2, 'mag_x_count'), '206');
      expect(cell(2, 'temperature_count'), '209');
    }
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('relay isolates glove histories and restarts only the peer',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final ble = _FakeBlePlatform(
        scanResult: BleDevice(deviceId: _deviceId, name: _deviceName));
    await _connectDashboard(tester, ble);

    final raw = find.byType(RawImuChart);
    final adc = find.byType(AdcChart);
    final bar = find.byType(DeviceStatusTopBar);
    final peer = find.widgetWithText(ChoiceChip, 'Second glove');
    DeviceStatusSnapshot status() =>
        tester.widget<DeviceStatusTopBar>(bar).listenable.value.host;
    Uint8List pairedStatus(int peerUptime) {
      final frame = statusFrame(
          mask: 3,
          adcNotificationRates: {0: 60, 1: 17},
          rssiDbm: {0: -55, 1: -84});
      ByteData.sublistView(frame)
        ..setUint32(4 + 52, peerUptime, Endian.little)
        ..setUint8(4 + 52 + 16, 38);
      return frame;
    }

    final secondRaw = _fragments(
      _batch(1, [0, 39], mask: 2, timestamp: 70000, measuredRate: 25),
      20,
    );
    _emit(ble, BleUuids.rawImuChar, _batch(1, [0, 19], measuredRate: 50));
    _emit(ble, BleUuids.rawImuChar, secondRaw.first);
    await tester.pump(const Duration(milliseconds: 50));
    expect(peer, findsNothing);
    _emit(ble, BleUuids.rawImuChar, secondRaw.last);
    _emit(ble, BleUuids.statusChar, pairedStatus(75000));
    final secondAdc = _batch(3, [0, 12], mask: 2, timestamp: 70000);
    _emit(ble, BleUuids.auxiliaryChar, _batch(3, [0, 8], measuredRate: 100));
    _emit(ble, BleUuids.auxiliaryChar, secondAdc);
    _emit(ble, BleUuids.auxiliaryChar, secondAdc);
    await tester.pump(const Duration(milliseconds: 50));

    final mainPoints = tester.widget<RawImuChart>(raw).history;
    final mainSession =
        mainPoints.singleWhere((p) => p.sample.sequence == 100).sessionId;
    expect(status().telemetry?.batteryPercent, 87);
    expect(status().telemetry?.rssiDbm, -55);
    expect(status().imuSampleRateHz, 50);
    expect(status().adcSampleRateHz, 100);
    expect(tester.widget<AdcChart>(adc).history.map((p) => p.sample.gloveId),
        [0, 0]);
    await tester.tap(peer);
    await tester.pump();

    final secondPoints = tester.widget<RawImuChart>(raw).history;
    final secondSession = secondPoints.first.sessionId;
    expect(secondSession, isNot(mainSession));
    expect(secondPoints.map((p) => p.sample.gloveId), [1, 1]);
    expect(secondPoints.map((p) => p.sample.sequence), [100, 101]);
    expect(secondPoints.last.sampledAt, secondPoints.last.receivedAt);
    expect(secondPoints.last.sampledAt.difference(secondPoints.first.sampledAt),
        const Duration(milliseconds: 39));
    expect(tester.widget<AdcChart>(adc).history.map((p) => p.sample.gloveId),
        [1, 1]);
    expect(find.text('CH1: 1100'), findsOneWidget);
    expect(status().telemetry?.batteryPercent, 87);
    final slave =
        tester.widget<DeviceStatusTopBar>(bar).listenable.value.slave!;
    expect(slave.telemetry?.batteryPercent, 38);
    expect(slave.telemetry?.rssiDbm, -84);
    expect(slave.telemetry?.adcNotificationRate, 17);
    expect(slave.imuSampleRateHz, 25);
    expect(
        find.descendant(of: bar, matching: find.text('38%')), findsOneWidget);
    expect(
        find.descendant(of: bar, matching: find.text('87%')), findsOneWidget);

    _emit(ble, BleUuids.statusChar, statusFrame());
    _emit(ble, BleUuids.rawImuChar,
        _batch(1, [0], sequence: 102, timestamp: 1040));
    await tester.pump(const Duration(milliseconds: 50));
    expect(peer, findsNothing);
    final uninterrupted = tester.widget<RawImuChart>(raw).history;
    expect(uninterrupted.map((p) => p.sample.sequence), [100, 101, 102]);
    expect(uninterrupted.map((p) => p.sessionId), everyElement(mainSession));
    expect(tester.widget<AdcChart>(adc).history, hasLength(2));
    expect(status().telemetry?.batteryPercent, 87);

    _emit(ble, BleUuids.statusChar, pairedStatus(5000));
    _emit(ble, BleUuids.rawImuChar,
        _batch(1, [0], sequence: 1, timestamp: 5000, mask: 2));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(peer);
    await tester.pump();
    final rejoined = tester.widget<RawImuChart>(raw).history.single;
    expect(rejoined.sample.sequence, 1);
    expect(rejoined.sessionId, isNot(secondSession));
    expect(rejoined.sampledAt, rejoined.receivedAt);
    expect(tester.widget<AdcChart>(adc).history, isEmpty);

    // Host stays connected and reports the peer reboot as a lower uptime.
    _emit(ble, BleUuids.statusChar, pairedStatus(700));
    _emit(ble, BleUuids.rawImuChar,
        _batch(1, [0], sequence: 0, timestamp: 700, mask: 2));
    _emit(ble, BleUuids.auxiliaryChar,
        _batch(3, [0], sequence: 0, timestamp: 700, mask: 2));
    await tester.pump(const Duration(milliseconds: 50));
    final restarted = tester.widget<RawImuChart>(raw).history.single;
    expect(restarted.sample.gloveId, 1);
    expect(restarted.sample.sequence, 0);
    expect(restarted.sessionId, isNot(rejoined.sessionId));
    expect(tester.widget<AdcChart>(adc).history.single.sample.gloveId, 1);
    expect(tester.widget<ChoiceChip>(peer).selected, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('raw CSV uses its chosen glove and analysis receives both gloves',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final saved = <(String, String)>[];
    final ble = _FakeBlePlatform(
        scanResult: BleDevice(deviceId: _deviceId, name: _deviceName));
    await _connectDashboard(tester, ble, saveCsv: (csv, _, prefix) async {
      saved.add((csv, prefix));
    });
    _emit(ble, BleUuids.statusChar, statusFrame(mask: 3));
    await tester.pump(const Duration(milliseconds: 50));

    Future<void> selectGlove(String name) async {
      final chip = find.widgetWithText(ChoiceChip, name);
      await tester.ensureVisible(chip);
      await tester.tap(chip);
      await tester.pump();
    }

    await selectGlove('Second glove');
    final record = find.text('Record CSV');
    await tester.ensureVisible(record);
    await tester.tap(record);
    await selectGlove('Main glove');
    _emit(ble, BleUuids.rawImuChar, _batch(1, [0], sequence: 91));
    _emit(ble, BleUuids.rawImuChar, _batch(1, [0], sequence: 63, mask: 2));
    await tester.pump(const Duration(milliseconds: 50));
    await selectGlove('Second glove');
    final save = find.text('Save buffer CSV (1 samples)');
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pump(const Duration(seconds: 10));
    expect(saved.map((item) => item.$2), ['raw_imu_buffer', 'raw_imu']);
    for (final (csv, _) in saved) {
      final rows = const LineSplitter().convert(csv);
      expect(rows, hasLength(2));
      final columns = rows.first.split(',');
      final values = rows.last.split(',');
      expect(values[columns.indexOf('device_id')], _deviceId);
      expect(values[columns.indexOf('glove_slot')], '1');
      expect(values[columns.indexOf('sequence')], '63');
    }

    await tester.tap(find.byTooltip('Analyze IMU data'));
    await tester.pumpAndSettle();
    expect(find.text('Glove analysis'), findsOneWidget);
    Finder heatMap(int slot) => find.descendant(
          of: find.byKey(ValueKey('heat-map-$slot')),
          matching: find.byType(AdcGloveHeatMap),
        );
    final mainMap = heatMap(0);
    final peerMap = heatMap(1);
    final options = find.widgetWithText(OutlinedButton, 'Heat map options');
    final swapHands = find.widgetWithText(SwitchListTile, 'Swap glove hands');
    final showBack = find.widgetWithText(SwitchListTile, 'Show back of hands');
    final order = find.widgetWithText(SwitchListTile, 'Reverse panel order');
    Future<void> openOptions() async {
      await tester.ensureVisible(options);
      await tester.tap(options);
      await tester.pumpAndSettle();
    }

    expect(swapHands, findsNothing);
    expect(find.text('Palm view'), findsOneWidget);
    expect(tester.widget<AdcGloveHeatMap>(mainMap).hand, GloveHand.right);
    expect(tester.widget<AdcGloveHeatMap>(peerMap).hand, GloveHand.left);
    expect(find.text('Host glove · Right hand'), findsOneWidget);
    expect(find.text('Slave glove · Left hand'), findsOneWidget);
    expect(tester.getTopLeft(mainMap).dy, tester.getTopLeft(peerMap).dy);
    expect(
        tester.getTopLeft(mainMap).dx, lessThan(tester.getTopLeft(peerMap).dx));
    _emit(ble, BleUuids.auxiliaryChar, _batch(3, [0]));
    await tester.pump(const Duration(milliseconds: 60));
    expect(tester.widget<AdcGloveHeatMap>(mainMap).sample?.gloveId, 0);
    expect(tester.widget<AdcGloveHeatMap>(peerMap).sample, isNull);
    _emit(ble, BleUuids.auxiliaryChar, _batch(3, [0], mask: 2));
    await tester.pump(const Duration(milliseconds: 60));
    expect(tester.widget<AdcGloveHeatMap>(peerMap).sample?.gloveId, 1);
    await openOptions();
    expect(tester.widget<SwitchListTile>(swapHands).value, isFalse);
    await tester.tap(order);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(
        tester.getTopLeft(mainMap).dx, lessThan(tester.getTopLeft(peerMap).dx));

    await openOptions();
    await tester.tap(showBack);
    await tester.pumpAndSettle();
    await tester.tap(order);
    await tester.pumpAndSettle();
    await tester.tap(swapHands);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Apply'));
    await tester.pumpAndSettle();
    expect(tester.widget<AdcGloveHeatMap>(mainMap).hand, GloveHand.left);
    expect(tester.widget<AdcGloveHeatMap>(peerMap).hand, GloveHand.right);
    expect(find.text('Host glove · Left hand'), findsOneWidget);
    expect(find.text('Slave glove · Right hand'), findsOneWidget);
    expect(find.text('Back view'), findsOneWidget);
    expect(tester.widget<AdcGloveHeatMap>(mainMap).showBack, isTrue);
    expect(tester.widget<AdcGloveHeatMap>(peerMap).showBack, isTrue);
    expect(
        tester.getTopLeft(peerMap).dx, lessThan(tester.getTopLeft(mainMap).dx));
    expect(tester.widget<AdcGloveHeatMap>(mainMap).sample?.gloveId, 0);
    expect(tester.widget<AdcGloveHeatMap>(peerMap).sample?.gloveId, 1);
    _emit(ble, BleUuids.statusChar, statusFrame());
    await tester.pump(const Duration(milliseconds: 60));
    expect(tester.widget<AdcGloveHeatMap>(mainMap).sample?.gloveId, 0);
    expect(tester.widget<AdcGloveHeatMap>(peerMap).sample, isNull);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Analyze IMU data'));
    await tester.pumpAndSettle();
    expect(tester.widget<AdcGloveHeatMap>(mainMap).hand, GloveHand.left);
    expect(tester.widget<AdcGloveHeatMap>(peerMap).hand, GloveHand.right);
    expect(tester.widget<AdcGloveHeatMap>(mainMap).showBack, isTrue);
    expect(
        tester.getTopLeft(peerMap).dx, lessThan(tester.getTopLeft(mainMap).dx));
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'both app bars receive live device status and clear on disconnect',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final ble = _FakeBlePlatform(
        scanResult: BleDevice(deviceId: _deviceId, name: _deviceName));
    await _connectDashboard(tester, ble);
    final aux = find.widgetWithText(SwitchListTile, 'Auxiliary sensor');
    if (!tester.widget<SwitchListTile>(aux).value) {
      await _toggle(tester, 'Auxiliary sensor');
    }

    final bar = find.byType(DeviceStatusTopBar);
    DeviceStatusSnapshot snapshot() =>
        tester.widget<DeviceStatusTopBar>(bar).listenable.value.host;
    Finder reading(String value) =>
        find.descendant(of: bar, matching: find.text(value));
    expect(snapshot().connection, DeviceStatusConnection.connected);
    expect(snapshot().deviceName, _deviceName);
    expect(snapshot().telemetry, isNull);

    _emit(ble, BleUuids.statusChar, statusFrame());
    _emit(ble, BleUuids.rawImuChar, _batch(1, [0, 22], measuredRate: 45));
    _emit(ble, BleUuids.auxiliaryChar, _batch(3, [0, 10], measuredRate: 100));
    await tester.pump(const Duration(milliseconds: 50));
    expect(reading('87%'), findsOneWidget);
    expect(reading('45 Hz'), findsOneWidget);
    expect(reading('100 Hz'), findsOneWidget);
    expect(reading('50 pkt/s'), findsOneWidget);
    expect(snapshot().telemetry?.adcNotificationRate, isNull);
    final initialStatusAt = snapshot().statusUpdatedAt;
    expect(initialStatusAt, isNotNull);

    final parts = _fragments(statusFrame(adcNotificationRates: {0: 25}), 1);
    _emit(ble, BleUuids.statusChar, parts.first);
    await tester.pump(const Duration(milliseconds: 50));
    expect(snapshot().telemetry?.adcNotificationRate, isNull);
    expect(snapshot().statusUpdatedAt, initialStatusAt);
    _emit(ble, BleUuids.statusChar, parts.last);
    await tester.pump(const Duration(milliseconds: 50));
    expect(reading('25 pkt/s'), findsOneWidget);
    final completeStatusAt = snapshot().statusUpdatedAt;
    expect(completeStatusAt, isNotNull);
    _emit(ble, BleUuids.rawImuChar, _batch(1, [44], sequence: 102));
    await tester.pump(const Duration(milliseconds: 50));
    expect(snapshot().statusUpdatedAt, completeStatusAt);

    await tester.tap(find.byTooltip('Analyze IMU data'));
    await tester.pumpAndSettle();
    expect(reading('87%'), findsOneWidget);
    expect(reading('25 pkt/s'), findsOneWidget);
    final updated = statusFrame(adcNotificationRates: {0: 0}, rssiDbm: {0: -65})
      ..[4 + 16] = 12;
    _emit(ble, BleUuids.statusChar, updated);
    await tester.pump(const Duration(milliseconds: 50));
    expect(reading('12%'), findsOneWidget);
    expect(reading('0 pkt/s'), findsOneWidget);
    expect(reading('-65 dBm'), findsOneWidget);

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(reading('12%'), findsOneWidget);
    await _toggle(tester, 'Device status');
    expect(snapshot().statusEnabled, isFalse);
    expect(snapshot().telemetry, isNull);
    expect(snapshot().statusUpdatedAt, isNull);
    expect(reading('12%'), findsNothing);
    expect(reading('-65 dBm'), findsNothing);
    expect(reading('45 Hz'), findsOneWidget);

    await tester.tap(find.byTooltip('Analyze IMU data'));
    await tester.pumpAndSettle();
    ble.updateConnection(_deviceId, false);
    await tester.pump();
    expect(snapshot().connection, DeviceStatusConnection.disconnected);
    expect(snapshot().imuSampleRateHz, isNull);
    expect(snapshot().adcSampleRateHz, isNull);
    expect(snapshot().statusUpdatedAt, isNull);
    expect(reading('45 Hz'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('interleaved raw and AUX fragments emit only complete batches',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final ble = _FakeBlePlatform();
    await _connectDashboard(tester, ble);
    final raw = _fragments(_batch(1, [0, 17, 60]), 1);
    final aux = _fragments(_batch(3, [0, 25, 50, 80]), 1);
    final status = _fragments(_statusBatch(), 1);
    DeviceStatus? telemetry() => tester
        .widget<DeviceStatusTopBar>(find.byType(DeviceStatusTopBar))
        .listenable
        .value
        .host
        .telemetry;
    _emit(ble, BleUuids.rawImuChar, raw.first);
    _emit(ble, BleUuids.auxiliaryChar, aux.first);
    _emit(ble, BleUuids.statusChar, status.first);
    await tester.pump(const Duration(milliseconds: 50));
    expect(
        tester.widget<RawImuChart>(find.byType(RawImuChart)).history, isEmpty);
    expect(tester.widget<AdcChart>(find.byType(AdcChart)).history, isEmpty);
    expect(find.textContaining('Rejected ADC packets'), findsNothing);
    expect(telemetry(), isNull);
    _emit(ble, BleUuids.auxiliaryChar, aux.last);
    _emit(ble, BleUuids.rawImuChar, raw.last);
    _emit(ble, BleUuids.statusChar, status.last);
    await tester.pump(const Duration(milliseconds: 50));
    expect(tester.widget<RawImuChart>(find.byType(RawImuChart)).history,
        hasLength(3));
    final points = tester.widget<AdcChart>(find.byType(AdcChart)).history;
    expect(points, hasLength(4));
    expect(points.map((p) => p.sample.channels.first), [0, 100, 200, 300]);
    expect(points.map((p) => p.receivedAt).toSet(), hasLength(1));
    expect(
        points.last.sampledAt.difference(points.first.sampledAt).inMilliseconds,
        80);
    expect(find.textContaining('Rejected ADC packets'), findsNothing);
    expect(telemetry()?.firmwareVersion, '1.4.0');
    expect(telemetry()?.bufferDroppedSamples, 7);
    // Even a valid first row of a malformed AUX frame must not be committed.
    final invalid = _batch(3, [0, 20], sequence: 104);
    invalid[invalid.length - 1] = 1; // absent peer slot must remain zero
    _emit(ble, BleUuids.auxiliaryChar, invalid);
    await tester.pump(const Duration(milliseconds: 50));
    expect(
        tester.widget<AdcChart>(find.byType(AdcChart)).history, hasLength(4));
    expect(find.text('Rejected ADC packets: 1'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('raw toggle resets partial frames and retains previous history',
      (tester) async {
    final ble = _FakeBlePlatform();
    await _connectDashboard(tester, ble);
    _emit(ble, BleUuids.rawImuChar, _batch(1, [0, 20]));
    final partial = _fragments(_batch(1, [0, 20], sequence: 102), 2);
    _emit(ble, BleUuids.rawImuChar, partial.first);
    await _toggle(tester, 'IMU raw');
    _emit(ble, BleUuids.rawImuChar, partial.last); // disabled callbacks ignored
    await _toggle(tester, 'IMU raw');
    _emit(ble, BleUuids.rawImuChar, partial.last); // cannot resume old partial
    await tester.pump(const Duration(milliseconds: 50));
    await tester.scrollUntilVisible(find.byType(RawImuChart), 250,
        scrollable: find.byType(Scrollable).first);
    expect(tester.widget<RawImuChart>(find.byType(RawImuChart)).history,
        hasLength(2));
    _emit(ble, BleUuids.rawImuChar,
        _batch(1, [0, 35], sequence: 1, timestamp: 2));
    await tester.pump(const Duration(milliseconds: 50));
    final points = tester.widget<RawImuChart>(find.byType(RawImuChart)).history;
    expect(points, hasLength(4));
    expect(points.last.sessionId, isNot(points.first.sessionId));
    expect(points.last.sampledAt, points.last.receivedAt);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('Android requests MTU 247 for raw with AUX disabled',
      (tester) async {
    final ble = _FakeBlePlatform()..negotiatedMtu = 23;
    await _connectDashboard(tester, ble);
    expect(ble.requestedMtus, [247]);
    expect(find.byTooltip('Disconnect sensor'), findsOneWidget);
    final raw = _fragments(_batch(1, [0, 20]), 1);
    for (final part in raw) {
      _emit(ble, BleUuids.rawImuChar, part);
    }
    await tester.pump(const Duration(milliseconds: 50));
    await tester.scrollUntilVisible(
        find.text('Save buffer CSV (2 samples)'), 300,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('Save buffer CSV (2 samples)'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets(
      'reconnect resets partial frames and timelines, retaining buffers',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final ble = _FakeBlePlatform();
    await _connectDashboard(tester, ble);
    _emit(ble, BleUuids.rawImuChar, _batch(1, [0, 20]));
    _emit(ble, BleUuids.auxiliaryChar, _batch(3, [0, 25]));
    final raw = _fragments(_batch(1, [0, 20], sequence: 102), 2);
    final aux = _fragments(_batch(3, [0, 25], sequence: 102), 2);
    _emit(ble, BleUuids.rawImuChar, raw.first);
    _emit(ble, BleUuids.auxiliaryChar, aux.first);
    await tester.tap(find.byTooltip('Disconnect sensor'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('CONNECT'));
    await tester.pumpAndSettle();
    _emit(ble, BleUuids.rawImuChar, raw.last);
    _emit(ble, BleUuids.auxiliaryChar, aux.last);
    await tester.pump(const Duration(milliseconds: 50));
    expect(tester.widget<RawImuChart>(find.byType(RawImuChart)).history,
        hasLength(2));
    expect(
        tester.widget<AdcChart>(find.byType(AdcChart)).history, hasLength(2));

    _emit(ble, BleUuids.rawImuChar,
        _batch(1, [0, 35], sequence: 1, timestamp: 5000));
    _emit(ble, BleUuids.auxiliaryChar,
        _batch(3, [0, 35], sequence: 1, timestamp: 5000));
    await tester.pump(const Duration(milliseconds: 50));
    final rawPoints =
        tester.widget<RawImuChart>(find.byType(RawImuChart)).history;
    final adcPoints = tester.widget<AdcChart>(find.byType(AdcChart)).history;
    expect(rawPoints, hasLength(4));
    expect(adcPoints, hasLength(4));
    expect(rawPoints.last.sessionId, isNot(rawPoints.first.sessionId));
    expect(rawPoints.last.sampledAt, rawPoints.last.receivedAt);
    expect(adcPoints.last.sampledAt, adcPoints.last.receivedAt);

    final nextAux = _fragments(_batch(3, [0, 20], sequence: 3), 3);
    _emit(ble, BleUuids.auxiliaryChar, nextAux.first);
    await _toggle(tester, 'Auxiliary sensor');
    await _toggle(tester, 'Auxiliary sensor');
    _emit(ble, BleUuids.auxiliaryChar, nextAux.last);
    _emit(ble, BleUuids.auxiliaryChar,
        _batch(3, [0, 20], sequence: 1, timestamp: 9000));
    await tester.pump(const Duration(milliseconds: 50));
    final afterToggle = tester.widget<AdcChart>(find.byType(AdcChart)).history;
    expect(afterToggle, hasLength(6));
    expect(afterToggle.last.sampledAt, afterToggle.last.receivedAt);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('analysis uses local IMU and ADC rows from v3 BLE batches',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 3600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final ble = _FakeBlePlatform();
    await _connectDashboard(tester, ble);
    await tester.tap(find.byTooltip('Analyze IMU data'));
    await tester.pumpAndSettle();
    int impact(int timeMs) {
      final distance = (timeMs % 500 - 200) / 40;
      return (3000 * math.exp(-distance * distance / 2)).round();
    }

    void emitSignal(int kind, int start, int end, int periodMs,
        int Function(int timeMs) signal) {
      for (var base = start; base < end; base += 8) {
        final count = math.min(8, end - base);
        final frame = _batch(kind, List.generate(count, (i) => i * periodMs),
            sequence: base, timestamp: base * periodMs, mask: 3);
        final data = ByteData.sublistView(frame);
        for (var i = 0; i < count; i++) {
          final value = signal((base + i) * periodMs);
          if (kind == 1) {
            final offset = 28 + i * 48 + 4;
            data.setInt16(offset, 0, Endian.little);
            data.setInt16(offset + 2, 0, Endian.little);
            data.setInt16(offset + 4, 16384, Endian.little);
            data.setInt16(offset + 6, value, Endian.little);
            data.setInt16(offset + 8, 0, Endian.little);
            data.setInt16(offset + 10, 0, Endian.little);
          } else {
            final offset = 28 + i * 40 + 4;
            data.setInt16(offset, 500, Endian.little);
            data.setInt16(offset + 2, value, Endian.little);
          }
        }
        _emit(ble, kind == 1 ? BleUuids.rawImuChar : BleUuids.auxiliaryChar,
            frame);
      }
    }

    emitSignal(1, 0, 151, 40, impact);
    emitSignal(3, 0, 601, 10, (timeMs) => 500 + impact(timeMs));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Observed sample rate: 25.0 Hz'), findsNWidgets(2));
    final adc = find.byKey(const ValueKey('frequency-result-adcPercussion'));
    final fused =
        find.byKey(const ValueKey('frequency-result-fusedPercussion'));
    Finder peakIn(Finder card) =>
        find.descendant(of: card, matching: find.text('2.00 Hz'));
    expect(peakIn(adc), findsNothing); // The default input is flat.
    expect(peakIn(fused), findsNothing);
    await tester.ensureVisible(find.text('Channel 1').first);
    await tester.tap(find.text('Channel 1').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Channel 2').last);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1));
    expect(peakIn(adc), findsOneWidget);
    expect(peakIn(fused), findsOneWidget);
    final chart = find.byKey(const ValueKey('frequency-history-0'));
    await tester.scrollUntilVisible(chart, 300,
        scrollable: find.byType(Scrollable).last);
    final plot = tester.widget<FrequencyHistoryChart>(chart);
    expect(plot.selected, containsAll(FrequencySeries.values));
    for (final series in [
      FrequencySeries.adcPercussion,
      FrequencySeries.fusedPercussion
    ]) {
      final segments = frequencyPlotSegments(plot.history, series);
      expect(series.result(segments.single.single)?.peakHz, closeTo(2, 0.05));
      expect(segments.single.single.adcChannel, 1);
    }
    // A different window has one sustained high and an 8 Hz IMU signal.
    // Keep acquisition continuous while advancing the device clock.
    emitSignal(3, 601, 1841, 10, (timeMs) => timeMs < 12000 ? 500 : 2500);
    emitSignal(
        1,
        151,
        461,
        40,
        (timeMs) => timeMs < 12000
            ? 0
            : (2000 * math.sin(2 * math.pi * 8 * timeMs / 1000)).round());
    await tester.pump(const Duration(seconds: 1));
    final latestPlot = tester.widget<FrequencyHistoryChart>(chart);
    const vibration = FrequencySeries.fusedVibration;
    final vibrationSegments =
        frequencyPlotSegments(latestPlot.history, vibration);
    final vibrationHz = vibration.result(vibrationSegments.last.last)!.peakHz!;
    expect(vibrationHz, closeTo(8, 0.15));
    final fusedVibration =
        find.byKey(const ValueKey('frequency-result-fusedVibration'));
    final vibrationReadout = find.descendant(
      of: fusedVibration,
      matching: find.textContaining(RegExp(r'^\d+\.\d+ Hz$')),
    );
    void expectVibrationNearEight() {
      expect(vibrationReadout, findsOneWidget);
      final display = tester.widget<Text>(vibrationReadout).data!;
      expect(double.parse(display.split(' ').first), closeTo(8, 0.15));
    }

    expectVibrationNearEight();

    Future<void> setGate(String current, String value) async {
      final gate = find.text(current).first;
      await tester.ensureVisible(gate);
      await tester.tap(gate);
      await tester.pumpAndSettle();
      await tester.enterText(
          find.widgetWithText(TextFormField, 'ADC high threshold (counts)'),
          value);
      await tester.tap(find.text('Apply gate'));
      await tester.pumpAndSettle();
    }

    await setGate('Vibration gate: ≥ 50 counts', '2600');
    expect(vibrationReadout, findsNothing);
    await setGate('Vibration gate: ≥ 2600 counts', '1500');
    expectVibrationNearEight();
    ble.updateConnection(_deviceId, false);
    await tester.pump();
    expect(tester.widget<FrequencyHistoryChart>(chart).history, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('Windows shows peer raw and ADC with status disabled',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 1800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final ble = _FakeBlePlatform();
    await _connectDashboard(tester, ble);
    expect(find.byTooltip('Disconnect sensor'), findsOneWidget);
    expect(ble.requestedMtus, isEmpty);
    expect(ble.subscriptions, [
      '${BleUuids.auxiliaryService}/${BleUuids.auxiliaryChar}/${BleInputProperty.notification}',
      '${BleUuids.imuService}/${BleUuids.rawImuChar}/${BleInputProperty.notification}',
    ]);
    expect(ble.writes.first, orderedEquals(SetRateCommand(45).serialize()));
    expect(find.text('Second glove'), findsNothing);
    _emit(ble, BleUuids.rawImuChar, _batch(1, [0, 20], mask: 2));
    _emit(ble, BleUuids.auxiliaryChar, _batch(3, [0], mask: 2));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.text('Second glove'));
    await tester.pump();
    final status = tester
        .widget<DeviceStatusTopBar>(find.byType(DeviceStatusTopBar))
        .listenable
        .value
        .slave!;
    expect(status.statusEnabled, isFalse);
    expect(status.imuSampleRateHz, 25);
    expect(status.adcSampleRateHz, 25);
    expect(find.text('CH1: 1000'), findsOneWidget);
    Iterable<Uint8List> rssiWrites() =>
        ble.writes.where((value) => value.first == 0x0a);
    expect(rssiWrites(), isEmpty);
    await _toggle(tester, 'Device status');
    expect(rssiWrites().single, [0x0a]);
    _emit(ble, BleUuids.statusChar,
        statusFrame(mask: 3, rssiDbm: {0: -53, 1: -81}));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('-53 dBm'), findsOneWidget);
    expect(find.text('-81 dBm'), findsOneWidget);
    await _toggle(tester, 'Device status');
    expect(find.text('-53 dBm'), findsNothing);
    expect(find.text('-81 dBm'), findsNothing);
    await _toggle(tester, 'Device status');
    expect(rssiWrites(), hasLength(1));
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
