import 'package:ble_imu_visualizer/models/protocol.dart';
import 'package:ble_imu_visualizer/widgets/device_status_top_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final scale in [1.0, 2.0]) {
    testWidgets('fits a 320 px AppBar at ${scale}x text', (tester) async {
      final snapshots = ValueNotifier(_snapshot(
          telemetry: _status(
        battery: 100,
        imuState: 1,
        imuPackets: 65535,
        adcPackets: 65534,
      )));
      addTearDown(snapshots.dispose);
      await _showBar(tester, snapshots, scale);

      for (final label in [
        'Sensor',
        'Details',
        '100%',
        'IMU initializing',
        'IMU',
        'ADC',
        '72 Hz',
        '120 Hz',
        '65535 pkt/s',
        '65534 pkt/s',
        '00:00:26',
      ]) {
        expect(find.text(label).hitTestable(), findsOneWidget);
      }
      expect(find.byIcon(Icons.battery_full), findsOneWidget);
      final details =
          tester.getSize(find.widgetWithText(TextButton, 'Details'));
      expect(details.width, greaterThanOrEqualTo(48));
      expect(details.height, greaterThanOrEqualTo(48));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('clips a long name visually and exposes the full device name',
      (tester) async {
    const name = 'Sensor with an exceptionally long Bluetooth advertising name';
    final snapshots = ValueNotifier(_snapshot(deviceName: name));
    addTearDown(snapshots.dispose);
    await _showBar(tester, snapshots, 2);

    final paragraph = tester.renderObject<RenderParagraph>(find.descendant(
      of: find.text(name),
      matching: find.byType(RichText),
    ));
    expect(paragraph.didExceedMaxLines, isTrue);
    expect(paragraph.overflow, TextOverflow.ellipsis);
    final connection = find.bySemanticsLabel('Bluetooth');
    expect(tester.getSemantics(connection).value, 'Connected to $name');
    expect(find.byTooltip('Bluetooth · Connected to $name'), findsOneWidget);
  });

  testWidgets('distinguishes missing values and adapts the battery icon',
      (tester) async {
    final snapshots = ValueNotifier(
        _snapshot(connection: DeviceStatusConnection.disconnected));
    addTearDown(snapshots.dispose);
    await _showBar(tester, snapshots, 2);

    expect(find.text('Disconnected'), findsOneWidget);
    expect(find.byIcon(Icons.battery_unknown), findsOneWidget);
    expect(find.text('72 Hz'), findsNothing);

    snapshots.value = _snapshot(connection: DeviceStatusConnection.connecting);
    await tester.pump();
    expect(find.text('Connecting'), findsOneWidget);

    snapshots.value = _snapshot(statusEnabled: false, telemetry: _status());
    await tester.pump();
    expect(find.text('Status disabled'), findsOneWidget);
    expect(find.text('— pkt/s'), findsNWidgets(2));
    expect(find.text('72 Hz'), findsOneWidget);

    snapshots.value = _snapshot();
    await tester.pump();
    expect(find.text('Waiting for status'), findsOneWidget);
    expect(find.byIcon(Icons.battery_unknown), findsOneWidget);

    snapshots.value = _snapshot(telemetry: _status(battery: 8));
    await tester.pump();
    expect(find.text('8%'), findsOneWidget);
    expect(find.byIcon(Icons.battery_1_bar), findsOneWidget);
    expect(find.text('N/A pkt/s'), findsOneWidget);
    final adcRate = find.bySemanticsLabel('ADC BLE notification rate');
    expect(tester.getSemantics(adcRate).value, 'Unavailable on this firmware');

    snapshots.value = _snapshot(
      imuSampleRateHz: null,
      telemetry:
          _status(battery: 0, adcPackets: 0, imuState: 255, actualRate: 0),
    );
    await tester.pump();
    expect(find.text('0%'), findsOneWidget);
    expect(find.byIcon(Icons.battery_0_bar), findsOneWidget);
    expect(find.text('IMU unknown (255)'), findsOneWidget);
    expect(find.text('0 Hz'), findsOneWidget);
    expect(find.text('0 pkt/s'), findsOneWidget);
    expect(tester.getSemantics(adcRate).value, '0 packets per second');
    expect(tester.takeException(), isNull);
  });

  for (final scale in [1.0, 2.0]) {
    testWidgets(
        'paired readings share the top bar at 320 px and ${scale}x text',
        (tester) async {
      final statuses = ValueNotifier(_snapshot(
        telemetry: _status(battery: 92, rssi: -55),
        slave: _snapshot(
          telemetry: _status(battery: 34, rssi: -78, uptimeMs: 90065000),
        ).host,
      ));
      addTearDown(statuses.dispose);
      await _showBar(tester, statuses, scale);
      final host = tester.getTopLeft(find.text('Host'));
      final slave = tester.getTopLeft(find.text('Slave'));
      expect(slave.dy, host.dy);
      expect(slave.dx, greaterThan(host.dx));
      expect(find.text('92%'), findsOneWidget);
      expect(find.text('34%'), findsOneWidget);
      expect(find.text('00:00:26').hitTestable(), findsOneWidget);
      expect(find.text('25:01:05').hitTestable(), findsOneWidget);
      final hostUptime = find.bySemanticsLabel('Host Uptime');
      final slaveUptime = find.bySemanticsLabel('Slave Uptime');
      expect(tester.getSemantics(hostUptime).value,
          '0 hours, 0 minutes, 26 seconds');
      expect(tester.getSemantics(slaveUptime).value,
          '25 hours, 1 minute, 5 seconds');
      expect(find.byIcon(Icons.signal_cellular_alt), findsOneWidget);
      expect(find.byIcon(Icons.signal_cellular_alt_1_bar), findsOneWidget);
      expect(
          tester
              .getSemantics(find.bySemanticsLabel('Host–Slave relay RSSI'))
              .value,
          '-78 dBm');
      expect(
          tester
              .getSemantics(find.bySemanticsLabel('Computer–Host RSSI'))
              .value,
          '-55 dBm');
      if (scale == 1) {
        expect(find.text('-55 dBm'), findsOneWidget);
        expect(find.text('-78 dBm'), findsOneWidget);
      }

      statuses.value = _snapshot(
        telemetry: _status(rssi: -66),
        slave: _snapshot().host,
      );
      await tester.pump();
      expect(find.byIcon(Icons.signal_cellular_alt_2_bar), findsOneWidget);
      expect(find.byIcon(Icons.signal_cellular_off), findsOneWidget);
      expect(find.text('25:01:05'), findsNothing);
      expect(tester.getSemantics(slaveUptime).value, 'Waiting for status');
      expect(
          tester
              .getSemantics(find.bySemanticsLabel('Host–Slave relay RSSI'))
              .value,
          'Waiting for status');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('last update uses local 24-hour time for each glove',
      (tester) async {
    final hostTime = DateTime(2026, 12, 11, 7, 4, 9).toUtc();
    final peerTime = DateTime(2026, 12, 11, 21, 5, 8).toUtc();
    final hostStatus = _status();
    final peerStatus = _status();
    final statuses = ValueNotifier(_snapshot(
      telemetry: hostStatus,
      statusUpdatedAt: hostTime,
      slave: _snapshot(
        telemetry: peerStatus,
        statusUpdatedAt: peerTime,
      ).host,
    ));
    addTearDown(statuses.dispose);
    await _showBar(tester, statuses, 1);
    await tester.tap(find.text('Details'));
    await tester.pumpAndSettle();

    final dialog = find.byType(AlertDialog);
    Finder detail(String text) =>
        find.descendant(of: dialog, matching: find.text(text));
    expect(detail('Last update'), findsOneWidget);
    expect(detail('07:04:09'), findsOneWidget);
    expect(detail('21:05:08'), findsOneWidget);
    expect(tester.getTopLeft(detail('21:05:08')).dx,
        greaterThan(tester.getTopLeft(detail('07:04:09')).dx));

    statuses.value = _snapshot(
      telemetry: _status(),
      statusUpdatedAt: hostTime.add(const Duration(seconds: 1)),
      slave: _snapshot(
        telemetry: peerStatus,
        statusUpdatedAt: peerTime,
        statusEnabled: false,
      ).host,
    );
    await tester.pump();
    expect(detail('07:04:10'), findsOneWidget);
    expect(detail('07:04:09'), findsNothing);
    expect(detail('21:05:08'), findsNothing);
    final missing = find.descendant(
      of: dialog,
      matching: find.bySemanticsLabel('Slave Last update'),
    );
    expect(tester.getSemantics(missing).value, '—');
    expect(tester.takeException(), isNull);
  });

  testWidgets('live rates keep detail rows and both value columns in place',
      (tester) async {
    final statuses = ValueNotifier(_snapshot(
      telemetry: _status(actualRate: 72, rssi: -55),
      slave: _snapshot(telemetry: _status(rssi: -78)).host,
    ));
    addTearDown(statuses.dispose);
    await _showBar(tester, statuses, 1);
    await tester.tap(find.text('Details'));
    await tester.pumpAndSettle();
    final dialog = find.byType(AlertDialog);
    Finder detail(String text) =>
        find.descendant(of: dialog, matching: find.text(text));
    final row = tester.getTopLeft(detail('Signal strength (RSSI)'));
    final hostValue = tester.getTopLeft(detail('-55 dBm'));
    final slaveValue = tester.getTopLeft(detail('-78 dBm'));
    statuses.value = _snapshot(
      telemetry: _status(actualRate: 999, rssi: -111),
      slave: _snapshot(telemetry: _status(rssi: -60)).host,
    );
    await tester.pump();
    expect(tester.getTopLeft(detail('Signal strength (RSSI)')), row);
    expect(tester.getTopLeft(detail('-111 dBm')), hostValue);
    expect(tester.getTopLeft(detail('-60 dBm')), slaveValue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('details scroll and update while open', (tester) async {
    final snapshots = ValueNotifier(_snapshot(telemetry: _status()));
    addTearDown(snapshots.dispose);
    await _showBar(tester, snapshots, 2);
    await tester.tap(find.text('Details'));
    await tester.pumpAndSettle();

    final dialog = find.byType(AlertDialog);
    Finder detail(String value) =>
        find.descendant(of: dialog, matching: find.text(value));
    expect(detail('XIAO ESP32-S3'), findsOneWidget);
    expect(detail('Firmware'), findsOneWidget);
    expect(detail('Battery voltage'), findsOneWidget);
    expect(detail('Requested IMU sample rate'), findsOneWidget);
    expect(detail('ATT MTU'), findsOneWidget);
    expect(detail('Dropped notifications'), findsOneWidget);
    expect(detail('Discarded sensor samples'), findsOneWidget);
    expect(detail('FIFO recoveries'), findsOneWidget);
    final errors = detail('I2C errors');
    expect(errors.hitTestable(), findsNothing);
    await tester.ensureVisible(errors);
    await tester.pumpAndSettle();
    expect(errors.hitTestable(), findsOneWidget);

    snapshots.value = _snapshot(telemetry: _status(version: 2));
    await tester.pump();
    expect(detail('Combined FIFO and I2C errors'), findsOneWidget);
    expect(detail('FIFO recoveries'), findsNothing);
    expect(errors, findsNothing);

    snapshots.value = _snapshot(
      connection: DeviceStatusConnection.disconnected,
      telemetry: _status(),
    );
    await tester.pump();
    expect(detail('Disconnected'), findsOneWidget);
    expect(detail('Dropped notifications'), findsNothing);
    expect(find.text('57%'), findsNothing);
    await tester.tap(detail('Close'));
    await tester.pumpAndSettle();
    expect(dialog, findsNothing);
    expect(tester.takeException(), isNull);
  });
}

Future<void> _showBar(
  WidgetTester tester,
  ValueNotifier<GloveStatusSnapshot> snapshots,
  double scale,
) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(320, 640);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final scaler = TextScaler.linear(scale);
  return tester.pumpWidget(MaterialApp(
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: scaler),
      child: child!,
    ),
    home: Scaffold(
      appBar: AppBar(
        title: const Text('Monitor'),
        bottom: DeviceStatusTopBar(listenable: snapshots, textScaler: scaler),
      ),
    ),
  ));
}

GloveStatusSnapshot _snapshot({
  DeviceStatusConnection connection = DeviceStatusConnection.connected,
  String? deviceName = 'Sensor',
  DeviceStatus? telemetry,
  DateTime? statusUpdatedAt,
  bool statusEnabled = true,
  int? imuSampleRateHz = 72,
  DeviceStatusSnapshot? slave,
}) =>
    (
      slave: slave,
      host: (
        connection: connection,
        deviceName: deviceName,
        telemetry: telemetry,
        statusUpdatedAt: statusUpdatedAt,
        imuSampleRateHz: imuSampleRateHz,
        adcSampleRateHz: 120,
        statusEnabled: statusEnabled,
        rawEnabled: true,
        adcEnabled: true,
        rawStalled: false,
      )
    );

DeviceStatus _status({
  int battery = 57,
  int? rssi,
  int imuState = 2,
  int imuPackets = 20,
  int actualRate = 90,
  int? adcPackets,
  int version = 3,
  int uptimeMs = 26890,
}) =>
    DeviceStatus(
      version: version,
      boardName: 'XIAO ESP32-S3',
      firmwareVersion: '1.5.0',
      imuState: imuState,
      uptimeMs: uptimeMs,
      requestedRate: 100,
      actualSensorRate: actualRate,
      notificationRate: imuPackets,
      adcNotificationRate: adcPackets,
      batteryMilliVolts: 3900,
      batteryPercent: battery,
      rssiDbm: rssi,
      attMtu: 247,
      droppedNotifications: 12,
      bufferDroppedSamples: 13,
      fifoRecoveries: 14,
      i2cErrors: version == 2 ? 14 : 15,
    );
