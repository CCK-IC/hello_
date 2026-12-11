import 'package:ble_imu_visualizer/models/frequency_history.dart';
import 'package:ble_imu_visualizer/models/imu_frequency_analysis.dart';
import 'package:ble_imu_visualizer/models/raw_imu_history.dart';
import 'package:ble_imu_visualizer/widgets/frequency_history_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

FrequencyHistoryPoint point(int second,
    {double? peak = 2,
    double? vibrationPeak,
    double max = 5,
    RawSensorType sensor = RawSensorType.accelerometer}) {
  return FrequencyHistoryPoint(
    timestamp: DateTime(2026).add(Duration(seconds: second)),
    sensor: sensor,
    analysis: ImuFrequencyAnalysis(
      error: null,
      sampleRateHz: 25,
      nyquistHz: 12.5,
      duration: const Duration(seconds: 8),
      sampleCount: 200,
      bands: [
        FrequencyBandResult(FrequencyBand('Percussion band', 1, max), peak,
            peak == null ? 'No peak' : null),
        FrequencyBandResult(const FrequencyBand('Vibration band', 6.5, 10),
            vibrationPeak, vibrationPeak == null ? 'Unavailable' : null),
      ],
    ),
  );
}

void main() {
  test('history retention and point cap keep the latest measurements', () {
    final history =
        FrequencyHistory(retention: const Duration(seconds: 3), maxPoints: 3);
    for (var i = 0; i <= 5; i++) {
      history.add(point(i));
    }
    expect(history.points.map((p) => p.timestamp.second), [3, 4, 5]);
    history.setRetention(const Duration(seconds: 1),
        DateTime(2026).add(const Duration(seconds: 5)));
    expect(history.points.map((p) => p.timestamp.second), [4, 5]);
  });

  test('segments break on missing data, time gaps and configuration changes',
      () {
    final points = [
      point(0),
      point(1),
      point(2, peak: null),
      point(3),
      point(6),
      point(7, max: 4),
      point(8, max: 4, sensor: RawSensorType.gyroscope)
    ];
    final segments = frequencyPlotSegments(points, FrequencySeries.percussion);
    expect(segments.map((s) => s.length), [2, 1, 1, 1, 1]);
    expect(frequencyPlotSegments(points, FrequencySeries.vibration), isEmpty);
  });

  test('shared maximum uses visible finite peaks from selected series', () {
    final now = point(10).timestamp;
    final histories = [
      [
        point(4, peak: 50),
        point(5, peak: 4),
        point(6, peak: double.infinity),
        point(7, peak: double.nan),
      ],
      [point(10, peak: 3, vibrationPeak: 8), point(11, peak: 50)],
    ];

    expect(
      sharedFrequencyHistoryMaximum(histories,
          visiblePeriod: const Duration(seconds: 5),
          selected: const {FrequencySeries.percussion},
          now: now),
      4.4,
    );
    expect(
      sharedFrequencyHistoryMaximum(histories,
          visiblePeriod: const Duration(seconds: 5),
          selected: const {
            FrequencySeries.percussion,
            FrequencySeries.vibration
          },
          now: now),
      8.8,
    );
    expect(
      sharedFrequencyHistoryMaximum(histories,
          visiblePeriod: const Duration(seconds: 5),
          selected: const {FrequencySeries.adcPercussion},
          now: now),
      isNull,
    );
  });

  testWidgets('chart handles empty selection and missing estimates',
      (tester) async {
    final now = DateTime(2026).add(const Duration(seconds: 10));
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: FrequencyHistoryChart(
                history: [point(9)],
                visiblePeriod: const Duration(seconds: 10),
                selected: const {},
                now: now))));
    expect(find.text('Select a frequency band to display.'), findsOneWidget);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: FrequencyHistoryChart(
                history: [point(9)],
                visiblePeriod: const Duration(seconds: 10),
                selected: const {FrequencySeries.vibration},
                maximumHz: 8.8,
                now: now))));
    expect(find.text('Waiting for frequency estimates...'), findsOneWidget);
    expect(find.text('8.8 Hz'), findsNothing);
  });

  testWidgets('side-by-side charts paint peaks on the shared scale',
      (tester) async {
    final now = point(10).timestamp;
    const period = Duration(seconds: 5);
    const selected = {FrequencySeries.percussion};
    final histories = [
      [point(10)],
      [point(10, peak: 4)],
    ];
    final maximum = sharedFrequencyHistoryMaximum(histories,
        visiblePeriod: period, selected: selected, now: now);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Row(children: [
          for (final history in histories)
            Expanded(
              child: FrequencyHistoryChart(
                history: history,
                visiblePeriod: period,
                selected: selected,
                now: now,
                maximumHz: maximum,
              ),
            ),
        ]),
      ),
    ));

    expect(find.text('4.4 Hz'), findsNWidgets(2));
    expect(
      find.bySemanticsLabel(RegExp(r'axis runs from 0 Hz to 4\.4 Hz')),
      findsNWidgets(2),
    );
    final plots = find.descendant(
        of: find.byType(FrequencyHistoryChart),
        matching: find.byType(CustomPaint));
    for (final (index, peak) in [2.0, 4.0].indexed) {
      final plot = plots.at(index);
      final size = tester.getSize(plot);
      final painter = tester.widget<CustomPaint>(plot).painter!;
      final expectedY = size.height - 4 - peak / 4.4 * (size.height - 8);
      expect((Canvas canvas) => painter.paint(canvas, size),
          paints..circle(y: expectedY, radius: 3));
    }
  });

  testWidgets('chart describes the visible window and selected series',
      (tester) async {
    final now = DateTime(2026).add(const Duration(seconds: 10));
    const seed = Color(0xFF0D6F73);
    await tester.binding.setSurfaceSize(const Size(320, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(
        colorScheme:
            ColorScheme.fromSeed(seedColor: seed, brightness: Brightness.dark),
      ),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: const TextScaler.linear(2)),
        child: child!,
      ),
      home: Scaffold(
        body: FrequencyHistoryChart(
          history: [point(3, peak: 5), point(8, peak: 2), point(9, peak: null)],
          visiblePeriod: const Duration(seconds: 5),
          selected: FrequencySeries.values.toSet(),
          now: now,
        ),
      ),
    ));

    final summary = find.bySemanticsLabel(RegExp(r'^Frequency history over'));
    expect(
      tester.getSemantics(summary),
      containsSemantics(
        isImage: true,
        label: 'Frequency history over the last 5 seconds. '
            'The frequency axis runs from 0 Hz to 2.2 Hz. '
            'The latest plotted peak for IMU percussion was 2.00 Hz, 2 seconds ago. '
            'IMU vibration has no estimate in this window. '
            'ADC percussion has no estimate in this window. '
            'Fused percussion has no estimate in this window. '
            'Fused vibration has no estimate in this window. '
            'Gaps mark missing estimates or changes in sensor or band settings.',
      ),
    );
    expect(find.text('2.2 Hz'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
