import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../models/protocol.dart';

enum DeviceStatusConnection { disconnected, waiting, connecting, connected }

typedef DeviceStatusSnapshot = ({
  DeviceStatusConnection connection,
  String? deviceName,
  DeviceStatus? telemetry,
  // Local arrival time of the latest complete, decoded status frame.
  DateTime? statusUpdatedAt,
  int? imuSampleRateHz,
  int? adcSampleRateHz,
  bool statusEnabled,
  bool rawEnabled,
  bool adcEnabled,
  bool rawStalled,
});

const DeviceStatusSnapshot disconnectedDeviceStatus = (
  connection: DeviceStatusConnection.disconnected,
  deviceName: null,
  telemetry: null,
  statusUpdatedAt: null,
  imuSampleRateHz: null,
  adcSampleRateHz: null,
  statusEnabled: false,
  rawEnabled: false,
  adcEnabled: false,
  rawStalled: false,
);

typedef GloveStatusSnapshot = ({
  DeviceStatusSnapshot host,
  DeviceStatusSnapshot? slave,
});

/// Live device and stream status for an [AppBar.bottom].
class DeviceStatusTopBar extends StatelessWidget
    implements PreferredSizeWidget {
  const DeviceStatusTopBar({
    super.key,
    required this.listenable,
    required this.textScaler,
  });

  final ValueListenable<GloveStatusSnapshot> listenable;

  /// Use the same scaler as the surrounding [MediaQuery].
  final TextScaler textScaler;

  static const _metricSize = 12.0;
  static const _headerSize = 14.0;
  static const _lineHeight = 1.25;

  double get _metricHeight => textScaler.scale(_metricSize) * _lineHeight + 4;
  double get _headerHeight => math.max(
        kMinInteractiveDimension,
        textScaler.scale(_headerSize) * _lineHeight + 8,
      );

  @override
  Size get preferredSize =>
      Size.fromHeight(_headerHeight + 5 * _metricHeight + 5);

  void _showDetails(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (context) => _DeviceStatusDetails(listenable: listenable),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final metricStyle =
        (theme.textTheme.bodySmall ?? const TextStyle()).copyWith(
      color: colors.onSurface,
      fontSize: _metricSize,
      height: _lineHeight,
      letterSpacing: 0,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final headerStyle = metricStyle.copyWith(
        fontSize: _headerSize, fontWeight: FontWeight.w600);

    return MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: textScaler),
      child: Material(
        color: colors.surfaceContainerLow,
        child: Container(
          height: preferredSize.height,
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: colors.outlineVariant)),
          ),
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
          alignment: Alignment.center,
          child: ConstrainedBox(
            constraints: BoxConstraints(
                maxWidth: listenable.value.slave == null ? 520 : 1040),
            child: DefaultTextStyle(
              style: metricStyle,
              child: ValueListenableBuilder<GloveStatusSnapshot>(
                valueListenable: listenable,
                builder: (context, gloves, detailsButton) {
                  final snapshot = gloves.host;
                  final slave = gloves.slave;
                  final sections = [
                    _GloveReadings(
                        snapshot: snapshot,
                        role: slave == null ? null : 'Host',
                        lineHeight: _metricHeight),
                    if (slave != null)
                      _GloveReadings(
                          snapshot: slave,
                          role: 'Slave',
                          lineHeight: _metricHeight),
                  ];
                  return Column(
                    children: [
                      SizedBox(
                        height: _headerHeight,
                        child: Row(
                          children: [
                            Expanded(
                              child: DefaultTextStyle(
                                style: headerStyle,
                                child: _Reading(
                                  label: 'Bluetooth',
                                  text: snapshot.connectionTitle,
                                  spokenValue: snapshot.connectionDescription,
                                  liveRegion: true,
                                  icon: switch (snapshot.connection) {
                                    DeviceStatusConnection.disconnected =>
                                      Icons.bluetooth_disabled,
                                    DeviceStatusConnection.connecting ||
                                    DeviceStatusConnection.waiting =>
                                      Icons.bluetooth_searching,
                                    DeviceStatusConnection.connected =>
                                      Icons.bluetooth_connected,
                                  },
                                  iconColor: snapshot.isConnected
                                      ? colors.primary
                                      : colors.onSurfaceVariant,
                                ),
                              ),
                            ),
                            detailsButton!,
                          ],
                        ),
                      ),
                      if (slave != null)
                        Row(children: [
                          Expanded(child: sections.first),
                          const SizedBox(width: 16),
                          Expanded(child: sections.last),
                        ])
                      else
                        ...sections,
                    ],
                  );
                },
                child: Tooltip(
                  message: 'Device status details',
                  excludeFromSemantics: true,
                  child: TextButton(
                    onPressed: () => _showDetails(context),
                    style: TextButton.styleFrom(
                      textStyle: headerStyle,
                      minimumSize: const Size.square(kMinInteractiveDimension),
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    child: const Text('Details',
                        semanticsLabel: 'Device status details'),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

extension on DeviceStatusSnapshot {
  bool get isConnected => connection == DeviceStatusConnection.connected;

  DeviceStatus? get status => isConnected && statusEnabled ? telemetry : null;

  String get connectionLabel => switch (connection) {
        DeviceStatusConnection.disconnected => 'Disconnected',
        DeviceStatusConnection.connecting => 'Connecting',
        DeviceStatusConnection.waiting => 'Waiting for Slave',
        DeviceStatusConnection.connected => 'Connected',
      };

  String? get displayName {
    final name = deviceName?.trim();
    return name == null || name.isEmpty ? null : name;
  }

  String get connectionTitle =>
      isConnected ? displayName ?? connectionLabel : connectionLabel;

  String get connectionDescription {
    final name = displayName;
    if (connection == DeviceStatusConnection.disconnected || name == null) {
      return connectionLabel;
    }
    return '$connectionLabel to $name';
  }

  /// The device-reported IMU rate can describe DMP when raw sampling is off.
  int? get imuRate {
    if (!isConnected) return null;
    return (rawEnabled && !rawStalled ? imuSampleRateHz : null) ??
        status?.actualSensorRate;
  }

  int? get adcRate => isConnected && adcEnabled ? adcSampleRateHz : null;

  String? get statusMessage {
    if (!isConnected) return connectionLabel;
    if (!statusEnabled) return 'Status disabled';
    if (status == null) return 'Waiting for status';
    return null;
  }

  String get rawStreamState => switch ((rawEnabled, rawStalled)) {
        (false, _) => 'Disabled',
        (true, true) => 'Stalled',
        (true, false) => 'Enabled',
      };

  String sampleUnavailable(String stream) {
    if (!isConnected) return connectionLabel;
    if (stream == 'ADC') {
      return adcEnabled ? 'Unavailable' : 'ADC stream disabled';
    }
    if (rawStalled && rawEnabled) return 'Raw IMU stream stalled';
    return rawEnabled ? 'Unavailable' : 'Raw IMU stream disabled';
  }
}

String _hms(int hours, int minutes, int seconds) =>
    [hours, minutes, seconds].map((part) => '$part'.padLeft(2, '0')).join(':');

String _formatUpdateTime(DateTime? updatedAt) {
  final local = updatedAt?.toLocal();
  return local == null ? '—' : _hms(local.hour, local.minute, local.second);
}

String _spokenDurationPart(int count, String unit) =>
    '$count $unit${count == 1 ? '' : 's'}';

class _GloveReadings extends StatelessWidget {
  const _GloveReadings({
    required this.snapshot,
    required this.role,
    required this.lineHeight,
  });

  final DeviceStatusSnapshot snapshot;
  final String? role;
  final double lineHeight;

  @override
  Widget build(BuildContext context) {
    final status = snapshot.status;
    final battery = status?.batteryPercent;
    final uptime =
        status == null ? null : Duration(milliseconds: status.uptimeMs);
    final rssi = status?.rssiDbm;
    final colors = Theme.of(context).colorScheme;
    final prefix = role == null ? '' : '$role ';
    final link = switch (role) {
      'Host' => 'Computer–Host',
      'Slave' => 'Host–Slave relay',
      _ => 'Computer–glove',
    };
    return Semantics(
      container: true,
      explicitChildNodes: true,
      child: Column(children: [
        SizedBox(
          height: lineHeight,
          child: Row(children: [
            if (role != null) ...[
              Text(role!, style: const TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(width: 8),
            ],
            Expanded(
              child: _Reading(
                label: '${prefix}IMU state',
                text: status != null
                    ? 'IMU ${status.imuStateString.toLowerCase()}'
                    : snapshot.isConnected || role != null
                        ? snapshot.statusMessage
                        : 'IMU —',
              ),
            ),
            if (snapshot.isConnected &&
                snapshot.rawEnabled &&
                snapshot.rawStalled)
              _Reading(
                label: '${prefix}Raw IMU stream stalled',
                icon: Icons.warning_amber_rounded,
                iconColor: colors.error,
              ),
          ]),
        ),
        SizedBox(
          height: lineHeight,
          child: LayoutBuilder(builder: (context, constraints) {
            final scale = MediaQuery.textScalerOf(context).scale(12);
            final signalTextFits = constraints.maxWidth >= 48 + scale * 7.8;
            return Row(children: [
              SizedBox(
                width: math.min(
                    math.max(0, constraints.maxWidth - 22), 26 + scale * 3),
                child: _Reading(
                  label: '${prefix}Battery',
                  text: battery == null ? '—' : '$battery%',
                  spokenValue: battery == null
                      ? snapshot.statusMessage
                      : '$battery percent',
                  icon: switch (battery) {
                    null => Icons.battery_unknown,
                    0 => Icons.battery_0_bar,
                    <= 15 => Icons.battery_1_bar,
                    <= 30 => Icons.battery_2_bar,
                    <= 45 => Icons.battery_3_bar,
                    <= 60 => Icons.battery_4_bar,
                    <= 75 => Icons.battery_5_bar,
                    <= 90 => Icons.battery_6_bar,
                    _ => Icons.battery_full,
                  },
                  iconColor:
                      battery != null && battery <= 15 ? colors.error : null,
                ),
              ),
              Expanded(
                child: _Reading(
                  label: '$link RSSI',
                  text: signalTextFits
                      ? (rssi == null ? '— dBm' : '$rssi dBm')
                      : null,
                  spokenValue: rssi == null
                      ? snapshot.statusMessage ?? 'Unavailable'
                      : '$rssi dBm',
                  icon: switch (rssi) {
                    null => Icons.signal_cellular_off,
                    >= -60 => Icons.signal_cellular_alt,
                    >= -75 => Icons.signal_cellular_alt_2_bar,
                    _ => Icons.signal_cellular_alt_1_bar,
                  },
                ),
              ),
            ]);
          }),
        ),
        for (final stream in ['IMU', 'ADC'])
          SizedBox(
            height: lineHeight,
            child: _RateRow(
              stream: stream,
              prefix: prefix,
              labelWidth: MediaQuery.textScalerOf(context).scale(12) * 2.25,
              sampleRate: stream == 'IMU' ? snapshot.imuRate : snapshot.adcRate,
              notificationRate: stream == 'IMU'
                  ? status?.notificationRate
                  : status?.adcNotificationRate,
              sampleUnavailable: snapshot.sampleUnavailable(stream),
              notificationUnavailable: snapshot.statusMessage,
            ),
          ),
        SizedBox(
          height: lineHeight,
          width: double.infinity,
          child: _Reading(
            label: '${prefix}Uptime',
            text: uptime == null
                ? '—'
                : _hms(
                    uptime.inHours,
                    uptime.inMinutes.remainder(60),
                    uptime.inSeconds.remainder(60),
                  ),
            spokenValue: uptime == null
                ? snapshot.statusMessage ?? 'Unavailable'
                : [
                    _spokenDurationPart(uptime.inHours, 'hour'),
                    _spokenDurationPart(
                        uptime.inMinutes.remainder(60), 'minute'),
                    _spokenDurationPart(
                        uptime.inSeconds.remainder(60), 'second'),
                  ].join(', '),
            icon: Icons.timer_outlined,
          ),
        ),
      ]),
    );
  }
}

class _RateRow extends StatelessWidget {
  const _RateRow({
    required this.stream,
    required this.prefix,
    required this.labelWidth,
    required this.sampleRate,
    required this.notificationRate,
    required this.sampleUnavailable,
    required this.notificationUnavailable,
  });

  final String stream;
  final String prefix;
  final double labelWidth;
  final int? sampleRate;
  final int? notificationRate;
  final String sampleUnavailable;
  final String? notificationUnavailable;

  @override
  Widget build(BuildContext context) {
    final legacyUnavailable =
        notificationRate == null && notificationUnavailable == null;
    return Row(
      children: [
        ExcludeSemantics(
          child: SizedBox(
            width: labelWidth,
            child: Text(stream,
                style: const TextStyle(fontWeight: FontWeight.w600),
                maxLines: 1,
                overflow: TextOverflow.ellipsis),
          ),
        ),
        Expanded(
          flex: 44,
          child: _Reading(
            label: '$prefix$stream sample rate',
            text: '${sampleRate ?? '—'} Hz',
            spokenValue:
                sampleRate == null ? sampleUnavailable : '$sampleRate hertz',
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          flex: 56,
          child: _Reading(
            label: '$prefix$stream BLE notification rate',
            text:
                '${notificationRate ?? (legacyUnavailable ? 'N/A' : '—')} pkt/s',
            spokenValue: notificationRate == null
                ? notificationUnavailable ?? 'Unavailable on this firmware'
                : '$notificationRate packets per second',
          ),
        ),
      ],
    );
  }
}

class _Reading extends StatelessWidget {
  const _Reading({
    required this.label,
    this.text,
    this.spokenValue,
    this.icon,
    this.iconColor,
    this.liveRegion = false,
  });

  final String label;
  final String? text;
  final String? spokenValue;
  final IconData? icon;
  final Color? iconColor;
  final bool liveRegion;

  @override
  Widget build(BuildContext context) {
    final value = spokenValue ?? text;
    final reading =
        Text(text ?? '', maxLines: 1, overflow: TextOverflow.ellipsis);
    return Semantics(
      container: true,
      excludeSemantics: true,
      liveRegion: liveRegion,
      label: label,
      value: value,
      child: Tooltip(
        message: value == null ? label : '$label · $value',
        excludeFromSemantics: true,
        child: icon == null
            ? reading
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 18, color: iconColor),
                  if (text != null) ...[
                    const SizedBox(width: 4),
                    Flexible(child: reading),
                  ],
                ],
              ),
      ),
    );
  }
}

class _DeviceStatusDetails extends StatelessWidget {
  const _DeviceStatusDetails({required this.listenable});

  final ValueListenable<GloveStatusSnapshot> listenable;

  @override
  Widget build(BuildContext context) {
    const inset = EdgeInsets.symmetric(horizontal: 16, vertical: 24);
    const padding = EdgeInsets.fromLTRB(20, 16, 20, 0);
    return AlertDialog(
      title: const Text('Device status details'),
      scrollable: true,
      insetPadding: inset,
      contentPadding: padding,
      content: ValueListenableBuilder<GloveStatusSnapshot>(
        valueListenable: listenable,
        builder: (context, gloves, _) {
          final slave = gloves.slave;
          final hostValues = _readings(gloves.host,
              slave == null ? 'Computer to glove' : 'Computer to Host');
          final slaveValues =
              slave == null ? null : _readings(slave, 'Host to Slave');
          final labels = {...hostValues.keys, ...?slaveValues?.keys};
          final theme = Theme.of(context);
          final valueStyle = theme.textTheme.bodyMedium?.copyWith(
            fontFeatures: const [FontFeature.tabularFigures()],
          );
          Widget valueCell(String role, String label, String value) =>
              Semantics(
                container: true,
                excludeSemantics: true,
                label: '$role$label',
                value: value,
                child: Tooltip(
                  message: value,
                  excludeFromSemantics: true,
                  child: Text(value,
                      style: valueStyle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis),
                ),
              );
          final preferredWidth = slave == null ? 480.0 : 680.0;
          final viewportWidth = MediaQuery.sizeOf(context).width -
              inset.horizontal -
              padding.horizontal;
          final minTableWidth = MediaQuery.textScalerOf(context).scale(14) * 17;
          return SizedBox(
            width: preferredWidth,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SizedBox(
                width: math.max(
                    math.min(viewportWidth, preferredWidth), minTableWidth),
                child: Table(
                  defaultVerticalAlignment: TableCellVerticalAlignment.middle,
                  columnWidths: {
                    0: FlexColumnWidth(slave == null ? 1 : 1.25),
                    1: const FlexColumnWidth(),
                    if (slave != null) 2: const FlexColumnWidth(),
                  },
                  children: [
                    if (slave != null)
                      TableRow(children: [
                        const SizedBox.shrink(),
                        Text('Host', style: theme.textTheme.titleSmall),
                        Text('Slave', style: theme.textTheme.titleSmall),
                      ]),
                    for (final label in labels)
                      TableRow(children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(0, 6, 10, 6),
                          child:
                              Text(label, style: theme.textTheme.labelMedium),
                        ),
                        valueCell(slave == null ? '' : 'Host ', label,
                            hostValues[label] ?? '—'),
                        if (slaveValues != null)
                          valueCell('Slave ', label, slaveValues[label] ?? '—'),
                      ]),
                  ],
                ),
              ),
            ),
          );
        },
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          style: TextButton.styleFrom(
            minimumSize: const Size.square(kMinInteractiveDimension),
          ),
          child: const Text('Close'),
        ),
      ],
    );
  }

  Map<String, String> _readings(DeviceStatusSnapshot snapshot, String link) {
    final status = snapshot.status;
    final imuRate = snapshot.imuRate;
    final adcRate = snapshot.adcRate;
    final rssi = status?.rssiDbm;
    final adcNotificationRate = status?.adcNotificationRate;
    return {
      'Bluetooth': snapshot.connectionDescription,
      'Last update':
          _formatUpdateTime(status == null ? null : snapshot.statusUpdatedAt),
      if (snapshot.isConnected) ...{
        'Bluetooth link': link,
        'Device status': snapshot.statusMessage ?? 'Receiving',
        'Raw IMU stream': snapshot.rawStreamState,
        'ADC stream': snapshot.adcEnabled ? 'Enabled' : 'Disabled',
        'IMU sample rate':
            imuRate == null ? snapshot.sampleUnavailable('IMU') : '$imuRate Hz',
        'ADC sample rate':
            adcRate == null ? snapshot.sampleUnavailable('ADC') : '$adcRate Hz',
        'Board': status?.boardName ?? '—',
        'Firmware': status == null || status.version == 2
            ? 'Unavailable'
            : status.firmwareVersion,
        'Battery charge': status == null ? '—' : '${status.batteryPercent}%',
        'Battery voltage':
            status == null ? '—' : '${status.batteryMilliVolts} mV',
        'Signal strength (RSSI)': rssi == null ? 'Unavailable' : '$rssi dBm',
        'IMU state': status?.imuStateString.toLowerCase() ?? '—',
        'Requested IMU sample rate':
            status == null ? '—' : '${status.requestedRate} Hz',
        'Device-reported IMU sample rate':
            status == null ? '—' : '${status.actualSensorRate} Hz',
        'IMU BLE notification rate':
            status == null ? '—' : '${status.notificationRate} packets/s',
        'ADC BLE notification rate': adcNotificationRate != null
            ? '$adcNotificationRate packets/s'
            : status == null
                ? '—'
                : 'Unavailable on this firmware',
        'Uptime': status == null
            ? '—'
            : '${(status.uptimeMs / 1000).toStringAsFixed(1)} s',
        'ATT MTU': status == null ? '—' : '${status.attMtu} bytes',
        'Dropped notifications':
            status == null ? '—' : '${status.droppedNotifications}',
        'Discarded sensor samples': status?.version == 3
            ? '${status!.bufferDroppedSamples}'
            : 'Unavailable',
        if (status?.version == 2)
          'Combined FIFO and I2C errors': '${status!.fifoRecoveries}'
        else ...{
          'FIFO recoveries': status == null ? '—' : '${status.fifoRecoveries}',
          'I2C errors': status == null ? '—' : '${status.i2cErrors}',
        },
      },
    };
  }
}
