import 'package:ble_imu_visualizer/models/frequency_history.dart';
import 'package:ble_imu_visualizer/models/frequency_recording_csv.dart';
import 'package:ble_imu_visualizer/models/imu_frequency_analysis.dart';
import 'package:ble_imu_visualizer/models/raw_imu_history.dart';
import 'package:flutter_test/flutter_test.dart';

const _legacyHeader = 'estimate_time_utc,elapsed_ms,sensor,window_duration_ms,'
    'sample_count,sample_rate_hz,nyquist_hz,analysis_error,'
    'band,band_min_hz,band_max_hz,candidate_peak_hz,unavailable_reason';

void main() {
  test('exports every band and preserves unavailable estimates and settings',
      () {
    final startedAt = DateTime.utc(2026, 11, 2);
    final point = FrequencyHistoryPoint(
      timestamp: startedAt.add(const Duration(milliseconds: 1250)),
      sensor: RawSensorType.accelerometer,
      analysis: const ImuFrequencyAnalysis(
        error: null,
        sampleRateHz: 25,
        nyquistHz: 12.5,
        duration: Duration(seconds: 8),
        sampleCount: 201,
        bands: [
          FrequencyBandResult(FrequencyBand('Percussion', 1, 5), 2.25, null),
          FrequencyBandResult(FrequencyBand('Vibration', 6.5, 10), null,
              'Too slow, collect "more" data'),
        ],
      ),
    );

    final csv = frequencyRecordingCsv([point], startedAt: startedAt);
    final lines = csv.trim().split('\n');
    expect(lines, hasLength(3));
    expect(lines.first, _legacyHeader);
    final first = lines[1].split(',');
    expect(first[0], '2026-11-02T00:00:01.250Z');
    expect(first[2], 'accelerometer');
    expect([1, 3, 4, 5, 6, 9, 10, 11].map((i) => num.parse(first[i])),
        [1250, 8000, 201, 25, 12.5, 1, 5, 2.25]);
    expect([first[7], first[8], first[12]], ['', 'Percussion', '']);
    final second = lines[2].split(',');
    expect(second.take(8), first.take(8));
    expect(second[8], 'Vibration');
    expect(second.sublist(9, 11).map(num.parse), [6.5, 10]);
    expect(second[11], isEmpty);
    expect(lines[2], endsWith('"Too slow, collect ""more"" data"'));
  });

  test('records errors even if no band result is present', () {
    final now = DateTime.utc(2026, 11, 2);
    final point = FrequencyHistoryPoint(
      timestamp: now,
      sensor: RawSensorType.gyroscope,
      analysis: const ImuFrequencyAnalysis(
        error: 'Stream ended',
        sampleRateHz: null,
        nyquistHz: null,
        duration: Duration.zero,
        sampleCount: 0,
        bands: [],
      ),
    );
    final lines =
        frequencyRecordingCsv([point], startedAt: now).trim().split('\n');
    expect(lines, hasLength(2));
    final fields = lines[1].split(',');
    expect(fields[0], '2026-11-02T00:00:00.000Z');
    expect(num.parse(fields[1]), 0);
    expect(fields.skip(2).join(','),
        'gyroscope,0,0,,,Stream ended,,,,,Stream ended');
  });

  test('distinguishes ADC and fused rows by the input channel', () {
    const percussion =
        FrequencyBandResult(FrequencyBand('Percussion', 1, 5), 2, null);
    const vibration =
        FrequencyBandResult(FrequencyBand('Vibration', 6.5, 10), 8, null);
    ImuFrequencyAnalysis analysis(List<FrequencyBandResult> bands) =>
        ImuFrequencyAnalysis(
          error: null,
          sampleRateHz: 50,
          nyquistHz: 25,
          duration: const Duration(seconds: 6),
          sampleCount: 301,
          bands: bands,
        );
    final start = DateTime.utc(2026, 11, 24);
    final csv = frequencyRecordingCsv([
      FrequencyHistoryPoint(
        timestamp: start,
        sensor: RawSensorType.gyroscope,
        analysis: analysis([percussion, vibration]),
        adc: analysis([percussion]),
        fused: analysis([percussion, vibration]),
        adcChannel: 2,
      ),
    ], startedAt: start, deviceId: 'relay-address', gloveSlot: 1);
    final lines = csv.trim().split('\n');
    expect(lines.first, endsWith(',device_id,glove_slot'));
    expect(lines.skip(1), everyElement(endsWith(',relay-address,1')));
    final rows = lines.skip(1).map((row) => row.split(','));
    expect(rows.map((row) => (row[2], row[8], num.parse(row[11]))), [
      ('gyroscope', 'Percussion', 2),
      ('gyroscope', 'Vibration', 8),
      ('adc_ch_3', 'Percussion', 2),
      ('fused_gyroscope_adc_ch_3', 'Percussion', 2),
      ('fused_gyroscope_adc_ch_3', 'Vibration', 8),
    ]);
  });

  test('merges glove histories chronologically and orders timestamp ties', () {
    final start = DateTime.utc(2026, 11, 24);
    const band = FrequencyBand('Percussion', 1.5, 5.5);
    const estimate = ImuFrequencyAnalysis(
      error: null,
      sampleRateHz: 60,
      nyquistHz: 30,
      duration: Duration(seconds: 4),
      sampleCount: 241,
      bands: [FrequencyBandResult(band, 3, null)],
    );
    const gap = ImuFrequencyAnalysis(
      error: 'Stream ended',
      sampleRateHz: null,
      nyquistHz: null,
      duration: Duration.zero,
      sampleCount: 0,
      bands: [FrequencyBandResult(band, null, 'Stream ended')],
    );
    final tied = start.add(const Duration(milliseconds: 200));
    final last = FrequencyHistoryPoint(
      timestamp: start.add(const Duration(milliseconds: 300)),
      sensor: RawSensorType.gyroscope,
      analysis: estimate,
    );
    final first = FrequencyHistoryPoint(
      timestamp: start.add(const Duration(milliseconds: 100)),
      sensor: RawSensorType.accelerometer,
      analysis: estimate,
    );
    final csv = frequencyRecordingCsvForGloves({
      2: [
        last,
        FrequencyHistoryPoint(
          timestamp: tied,
          sensor: RawSensorType.accelerometer,
          analysis: gap,
        ),
        first,
      ],
      1: [
        FrequencyHistoryPoint(
          timestamp: tied.toLocal(),
          sensor: RawSensorType.gyroscope,
          analysis: estimate,
          adc: estimate,
          fused: estimate,
          adcChannel: 3,
        ),
        FrequencyHistoryPoint(
          timestamp: tied,
          sensor: RawSensorType.accelerometer,
          analysis: estimate,
        ),
      ],
    }, startedAt: start, deviceId: 'relay-address');

    final lines = csv.trim().split('\n');
    expect(lines.first, '$_legacyHeader,device_id,glove_slot');
    final rows = lines.skip(1).map((line) => line.split(',')).toList();
    expect(rows, everyElement(hasLength(15)));
    expect(rows.map((row) => row[13]), everyElement('relay-address'));
    expect(rows.map((row) => (num.parse(row[1]), row[2], row[14])), [
      (100, 'accelerometer', '2'),
      (200, 'gyroscope', '1'),
      (200, 'adc_ch_4', '1'),
      (200, 'fused_gyroscope_adc_ch_4', '1'),
      (200, 'accelerometer', '1'),
      (200, 'accelerometer', '2'),
      (300, 'gyroscope', '2'),
    ]);
    expect(rows[1][0], '2026-11-24T00:00:00.200Z');
    expect(rows[1].sublist(3, 13).map((cell) => num.tryParse(cell) ?? cell),
        [4000, 241, 60, 30, '', 'Percussion', 1.5, 5.5, 3, '']);
    expect(rows[5].sublist(3, 13).join(','),
        '0,0,,,Stream ended,Percussion,1.5,5.5,,Stream ended');
    final legacy = frequencyRecordingCsv([last, first], startedAt: start);
    expect(
        legacy
            .trim()
            .split('\n')
            .skip(1)
            .map((row) => num.parse(row.split(',')[1])),
        [300, 100]);
  });

  test('keeps the glove columns for empty input and optional device IDs', () {
    final start = DateTime.utc(2026, 11, 24);
    expect(frequencyRecordingCsvForGloves({}, startedAt: start),
        '$_legacyHeader,device_id,glove_slot\n');
    final point = FrequencyHistoryPoint(
      timestamp: start,
      sensor: RawSensorType.gyroscope,
      analysis: const ImuFrequencyAnalysis(
        error: 'Stream ended',
        sampleRateHz: null,
        nyquistHz: null,
        duration: Duration.zero,
        sampleCount: 0,
        bands: [],
      ),
    );
    final histories = {
      1: <FrequencyHistoryPoint>[],
      2: [point]
    };
    final noDevice =
        frequencyRecordingCsvForGloves(histories, startedAt: start);
    final lines = noDevice.trim().split('\n');
    expect(lines, hasLength(2));
    expect(lines.first, '$_legacyHeader,device_id,glove_slot');
    final row = lines.last.split(',');
    expect(row.first, '2026-11-24T00:00:00.000Z');
    expect(num.parse(row[1]), 0);
    expect(row.skip(2).join(','),
        'gyroscope,0,0,,,Stream ended,,,,,Stream ended,,2');
    final withDevice = frequencyRecordingCsvForGloves(histories,
        startedAt: start, deviceId: 'relay, "test"');
    expect(
        withDevice.trim().split('\n').last, endsWith(',"relay, ""test""",2'));
  });
}
