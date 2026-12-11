import 'package:collection/collection.dart';

import 'frequency_history.dart';
import 'imu_frequency_analysis.dart';

/// Serialize frequency-analysis snapshots as one row per configured band.
///
/// Timestamps identify when an estimate (or gap marker) was generated, not
/// necessarily the last sample's timestamp. Empty peak fields mean an estimate
/// was unavailable, never that the measured frequency is 0.
String frequencyRecordingCsv(
  Iterable<FrequencyHistoryPoint> points, {
  required DateTime startedAt,
  int? gloveSlot,
  String? deviceId,
}) =>
    _frequencyRecordingCsv(
      points.map((point) => (point: point, gloveSlot: gloveSlot)),
      startedAt: startedAt,
      deviceId: deviceId,
      hasGloveIdentity: gloveSlot != null || deviceId != null,
    );

/// Serialize glove recordings against a shared start time. Points are ordered
/// by timestamp, then by ascending glove slot. Ties within a slot retain input
/// order. The device and slot columns are always included.
String frequencyRecordingCsvForGloves(
  Map<int, Iterable<FrequencyHistoryPoint>> pointsByGlove, {
  required DateTime startedAt,
  String? deviceId,
}) {
  final points = [
    for (final MapEntry(key: slot, value: history) in pointsByGlove.entries)
      for (final point in history) (point: point, gloveSlot: slot),
  ];
  mergeSort(points, compare: (a, b) {
    final timeOrder = a.point.timestamp.compareTo(b.point.timestamp);
    return timeOrder == 0 ? a.gloveSlot.compareTo(b.gloveSlot) : timeOrder;
  });
  return _frequencyRecordingCsv(
    points,
    startedAt: startedAt,
    deviceId: deviceId,
    hasGloveIdentity: true,
  );
}

String _frequencyRecordingCsv(
  Iterable<({FrequencyHistoryPoint point, int? gloveSlot})> points, {
  required DateTime startedAt,
  required String? deviceId,
  required bool hasGloveIdentity,
}) {
  final output = StringBuffer()
    ..writeln('estimate_time_utc,elapsed_ms,sensor,window_duration_ms,'
        'sample_count,sample_rate_hz,nyquist_hz,analysis_error,'
        'band,band_min_hz,band_max_hz,candidate_peak_hz,unavailable_reason'
        '${hasGloveIdentity ? ',device_id,glove_slot' : ''}');

  for (final (:point, :gloveSlot) in points) {
    final adcName = 'adc_ch_${point.adcChannel + 1}';
    final sources = <String, ImuFrequencyAnalysis>{
      point.sensor.name: point.analysis,
      if (point.adc case final adc?) adcName: adc,
      if (point.fused case final fused?)
        'fused_${point.sensor.name}_$adcName': fused,
    };
    for (final MapEntry(key: source, value: analysis) in sources.entries) {
      final bands = analysis.bands.isEmpty ? [null] : analysis.bands;
      for (final band in bands) {
        final values = <Object?>[
          point.timestamp.toUtc().toIso8601String(),
          point.timestamp.difference(startedAt).inMicroseconds / 1000.0,
          source,
          analysis.duration.inMilliseconds,
          analysis.sampleCount,
          analysis.sampleRateHz,
          analysis.nyquistHz,
          analysis.error,
          band?.band.label,
          band?.band.minHz,
          band?.band.maxHz,
          band?.peakHz,
          band?.unavailableReason ?? analysis.error,
          if (hasGloveIdentity) ...[deviceId, gloveSlot],
        ];
        output.writeln(values.map(_csvCell).join(','));
      }
    }
  }
  return output.toString();
}

String _csvCell(Object? value) {
  if (value == null) return '';
  final text = value.toString();
  if (!text.contains(RegExp('[,"\\r\\n]'))) return text;
  return '"${text.replaceAll('"', '""')}"';
}
