import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ble_imu_visualizer/models/adc_history.dart';
import 'package:ble_imu_visualizer/models/protocol.dart';
import 'package:ble_imu_visualizer/models/raw_imu_history.dart';
import 'package:ble_imu_visualizer/widgets/adc_glove_heat_map.dart';
import 'package:ble_imu_visualizer/widgets/imu_analysis_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'batch_test_fixtures.dart' show sensorFrame;

RawImuHistoryPoint sample(int index, DateTime start, {int? timestampMs}) {
  final ms = timestampMs ?? index * 40;
  final value = (1000 * math.sin(2 * math.pi * 2 * ms / 1000)).round();
  return RawImuHistoryPoint(
    receivedAt: start.add(Duration(milliseconds: ms)),
    sample: RawImuSample(
      version: 1,
      flags: const RawImuFlags(7, 1),
      accelerometerRangeCode: 0,
      gyroscopeRangeCode: 0,
      sequence: index,
      timestampMs: ms,
      accelerometerX: value,
      accelerometerY: 0,
      accelerometerZ: 16384,
      gyroscopeX: value,
      gyroscopeY: 0,
      gyroscopeZ: 0,
    ),
  );
}

void main() {
  testWidgets('initial controls select angular velocity and the default bands',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final samples = StreamController<RawImuHistoryPoint?>(sync: true);
    await tester.pumpWidget(
        MaterialApp(home: ImuAnalysisPage(samples: samples.stream)));
    expect(
        tester
            .widget<ChoiceChip>(
                find.widgetWithText(ChoiceChip, 'Angular velocity'))
            .selected,
        isTrue);
    for (final entry in {
      'Percussion min': 1.0,
      'Percussion max': 5.0,
      'Vibration min': 6.5,
      'Vibration max': 10.0,
    }.entries) {
      final field =
          tester.widget<TextField>(find.widgetWithText(TextField, entry.key));
      expect(double.parse(field.controller!.text), entry.value);
    }
    await tester.pumpWidget(const SizedBox());
    unawaited(samples.close());
  });

  testWidgets('percussion recovers from a short sample gap on the live page',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final samples = StreamController<RawImuHistoryPoint?>(sync: true);
    final start = DateTime.utc(2026);
    var now = start;
    await tester.pumpWidget(MaterialApp(
      home: ImuAnalysisPage(samples: samples.stream, clock: () => now),
    ));
    final first = find.byKey(const ValueKey('frequency-result-0'));
    final second = find.byKey(const ValueKey('frequency-result-1'));
    final gapMessage = find.textContaining('gap in the sample window');
    final points = [
      for (var i = 0; i <= 186; i++)
        if (i != 70 && i != 71)
          sample(i, start, timestampMs: (1000 * i / 45).round()),
    ];
    const initialCount = 93;
    now = points[initialCount - 1].receivedAt;
    for (final point in points.take(initialCount)) {
      samples.add(point);
    }
    await tester.pump(const Duration(seconds: 1));
    expect(find.descendant(of: first, matching: gapMessage), findsOneWidget);

    now = points.last.receivedAt;
    for (final point in points.skip(initialCount)) {
      samples.add(point);
    }
    await tester.pump(const Duration(seconds: 1));
    expect(
        find.descendant(
            of: first,
            matching:
                find.textContaining(RegExp(r'^(1\.9[5-9]|2\.0[0-5]) Hz$'))),
        findsOneWidget);
    expect(find.descendant(of: second, matching: gapMessage), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    unawaited(samples.close());
  });

  testWidgets('frequency results use two columns and stack on narrow screens',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final samples = StreamController<RawImuHistoryPoint?>(sync: true);
    await tester.pumpWidget(
        MaterialApp(home: ImuAnalysisPage(samples: samples.stream)));
    final first = find.byKey(const ValueKey('frequency-result-0'));
    final second = find.byKey(const ValueKey('frequency-result-1'));
    expect(tester.getTopLeft(first).dy, tester.getTopLeft(second).dy);
    expect(
        tester.getTopLeft(second).dx, greaterThan(tester.getTopLeft(first).dx));

    await tester.binding.setSurfaceSize(const Size(320, 900));
    await tester.pump();
    expect(
        tester.getTopLeft(second).dy, greaterThan(tester.getTopLeft(first).dy));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    unawaited(samples.close());
  });

  testWidgets('live ADC heat map and frequency cards keep their geometry',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final imu = StreamController<RawImuHistoryPoint?>(sync: true);
    final adc = StreamController<AdcHistoryPoint?>(sync: true);
    final start = DateTime.utc(2026);
    var now = start;
    await tester.pumpWidget(MaterialApp(
      home: ImuAnalysisPage(
        samples: imu.stream,
        adcSamples: adc.stream,
        clock: () => now,
      ),
    ));

    final map = find.byType(AdcGloveHeatMap);
    final card = find.byKey(const ValueKey('frequency-result-0'));
    final cardSize = tester.getSize(card);
    final mapSize = tester.getSize(map);
    final mapPosition = tester.getTopLeft(map);
    expect(tester.getBottomLeft(map).dy, lessThan(tester.getTopLeft(card).dy));
    expect(tester.widget<AdcGloveHeatMap>(map).sample, isNull);

    final reading = AdcSample.decode(sensorFrame(kind: 3, rows: 1))!;
    adc.add(AdcHistoryPoint(now, reading));
    await tester.pump(const Duration(milliseconds: 50));
    expect(tester.widget<AdcGloveHeatMap>(map).sample, same(reading));
    for (var i = 0; i <= 150; i++) {
      imu.add(sample(i, start));
    }
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('1.99 Hz'), findsOneWidget);
    expect(tester.getSize(card), cardSize);
    expect(tester.getSize(map), mapSize);
    expect(tester.getTopLeft(map), mapPosition);

    now = now.add(const Duration(seconds: 4));
    await tester.pump(const Duration(seconds: 1));
    expect(tester.widget<AdcGloveHeatMap>(map).sample, isNull);
    expect(tester.getSize(card), cardSize);
    expect(tester.getSize(map), mapSize);

    await tester.binding.setSurfaceSize(const Size(320, 2400));
    await tester.pump();
    expect(tester.getBottomLeft(map).dy, lessThan(tester.getTopLeft(card).dy));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    unawaited(imu.close());
    unawaited(adc.close());
  });

  testWidgets('sums two glove cadences and exports only the chosen gloves',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 3600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final raw = List.generate(
        2, (_) => StreamController<RawImuHistoryPoint?>(sync: true));
    final adc =
        List.generate(2, (_) => StreamController<AdcHistoryPoint?>(sync: true));
    final exports = <String>[];
    final start = DateTime.utc(2026);
    var now = start;
    await tester.pumpWidget(MaterialApp(
      home: ImuAnalysisPage(
        samples: raw[0].stream,
        adcSamples: adc[0].stream,
        peer:
            ImuAnalysisPeer(samples: raw[1].stream, adcSamples: adc[1].stream),
        deviceId: 'relay',
        clock: () => now,
        saveCsv: (csv, _, __) async => exports.add(csv),
      ),
    ));
    int impact(int ms, int slot) {
      final distance = (ms % (slot == 0 ? 500 : 400) - 200) / 35;
      return (3000 * math.exp(-distance * distance / 2)).round();
    }

    void emit(int slot, int from, int to) {
      for (var ms = from; ms <= to; ms += 10) {
        final receivedAt = start.add(Duration(milliseconds: ms));
        final peak = impact(ms, slot);
        final frame = sensorFrame(
            kind: 3,
            rows: 1,
            mask: 1 << slot,
            sequence: ms ~/ 10,
            timestamp: ms);
        ByteData.sublistView(frame)
            .setInt16(32 + slot * 20, 500 + peak, Endian.little);
        adc[slot].add(
            AdcHistoryPoint(receivedAt, AdcSample.decodeAll(frame)!.single));
        if (ms % 20 != 0) continue;
        raw[slot].add(RawImuHistoryPoint(
          receivedAt: receivedAt,
          sample: RawImuSample(
            version: 3,
            gloveId: slot,
            flags: const RawImuFlags(7, 3),
            accelerometerRangeCode: 0,
            gyroscopeRangeCode: 0,
            sequence: ms ~/ 20,
            timestampMs: ms,
            accelerometerX: 0,
            accelerometerY: 0,
            accelerometerZ: 16384,
            gyroscopeX: peak,
            gyroscopeY: 0,
            gyroscopeZ: 0,
          ),
        ));
      }
    }

    Finder combined(String kind) => find.descendant(
        of: find.byKey(ValueKey('Combined $kind percussion')),
        matching: find.text('4.50 Hz'));
    emit(0, 0, 6000);
    await tester.pump(const Duration(seconds: 1));
    expect(combined('ADC'), findsNothing);
    emit(1, 0, 6000);
    await tester.pump(const Duration(seconds: 1));
    expect(combined('ADC'), findsOneWidget);
    expect(combined('fused'), findsOneWidget);
    final mainMap = find.byType(AdcGloveHeatMap).first;
    final peerMap = find.byType(AdcGloveHeatMap).last;
    final mainPlot = find.byKey(const ValueKey('frequency-history-0'));
    final peerPlot = find.byKey(const ValueKey('frequency-history-1'));
    final average = find.byKey(const ValueKey('Average fused vibration'));
    final adcSum = find.byKey(const ValueKey('Combined ADC percussion'));
    expect(tester.getTopLeft(average).dy, tester.getTopLeft(adcSum).dy);
    expect(tester.getTopLeft(average).dx,
        greaterThan(tester.getTopLeft(adcSum).dx));
    expect(find.textContaining('The Nyquist limit is half'), findsOneWidget);
    expect(tester.getTopLeft(mainMap).dy, tester.getTopLeft(peerMap).dy);
    expect(
        tester.getTopLeft(mainMap).dx, lessThan(tester.getTopLeft(peerMap).dx));
    expect(tester.getTopLeft(mainPlot).dy, tester.getTopLeft(peerPlot).dy);
    expect(tester.getTopLeft(mainPlot).dx,
        lessThan(tester.getTopLeft(peerPlot).dx));

    Set<String> slots(String csv) => const LineSplitter()
        .convert(csv)
        .skip(1)
        .map((row) => row.split(',').last)
        .toSet();
    final record = find.text('Record CSV');
    final stop = find.text('Stop and save');
    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tester.pump();
    }

    await tap(record);
    now = start.add(const Duration(seconds: 7));
    for (var slot = 0; slot < 2; slot++) {
      emit(slot, 6010, 7000);
    }
    await tester.pump(const Duration(seconds: 1));
    raw[1].add(null);
    await tester.pump();
    expect(stop, findsOneWidget);
    expect(combined('ADC'), findsNothing);
    now = start.add(const Duration(seconds: 8));
    emit(0, 7010, 8000);
    emit(1, 0, 6000);
    await tester.pump(const Duration(seconds: 1));
    await tap(stop);
    expect(slots(exports.single), {'0', '1'});
    expect(exports.single, contains('Connection ended.'));

    await tap(find.widgetWithText(FilterChip, 'Main glove'));
    await tap(record);
    now = start.add(const Duration(seconds: 9));
    emit(0, 8010, 9000);
    emit(1, 6010, 7000);
    await tester.pump(const Duration(seconds: 1));
    await tap(stop);
    expect(slots(exports.last), {'1'});
    await tap(find.textContaining('Save buffer CSV'));
    expect(exports, hasLength(3));
    expect(slots(exports.last), {'1'});

    final gate =
        find.bySemanticsLabel('Second glove. Vibration gate: ≥ 50 counts');
    await tap(gate);
    await tester.enterText(find.byType(TextFormField), '');
    await tester.tap(find.text('Apply gate'));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Second glove. Vibration gate: Automatic'),
        findsOneWidget);
    expect(find.bySemanticsLabel('Main glove. Vibration gate: ≥ 50 counts'),
        findsOneWidget);

    raw[1].add(null);
    await tester.pump();
    expect(combined('ADC'), findsNothing);
    expect(combined('fused'), findsNothing);

    await tester.binding.setSurfaceSize(const Size(320, 6000));
    await tester.pump();
    expect(
        tester.getTopLeft(mainMap).dy, lessThan(tester.getTopLeft(peerMap).dy));
    expect(tester.getTopLeft(mainPlot).dy,
        lessThan(tester.getTopLeft(peerPlot).dy));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    for (final controller in [...raw, ...adc]) {
      unawaited(controller.close());
    }
  });

  testWidgets('averages both fused vibration frequencies while fresh',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final start = DateTime.utc(2026);
    var now = start;
    final raw = [
      StreamController<RawImuHistoryPoint?>(sync: true),
      StreamController<RawImuHistoryPoint?>(sync: true),
    ];
    final adc = [
      StreamController<AdcHistoryPoint?>(sync: true),
      StreamController<AdcHistoryPoint?>(sync: true),
    ];
    await tester.pumpWidget(MaterialApp(
      home: ImuAnalysisPage(
        samples: raw[0].stream,
        adcSamples: adc[0].stream,
        peer:
            ImuAnalysisPeer(samples: raw[1].stream, adcSamples: adc[1].stream),
        clock: () => now,
      ),
    ));

    void vibrate(int slot, double frequencyHz) {
      for (var ms = 0; ms <= 5000; ms += 20) {
        final receivedAt = start.add(Duration(milliseconds: ms));
        final frame = sensorFrame(
          kind: 3,
          rows: 1,
          mask: 1 << slot,
          sequence: ms ~/ 20,
          timestamp: ms,
        );
        ByteData.sublistView(frame)
            .setInt16(32 + slot * 20, 1200, Endian.little);
        adc[slot].add(
            AdcHistoryPoint(receivedAt, AdcSample.decodeAll(frame)!.single));
        raw[slot].add(RawImuHistoryPoint(
          receivedAt: receivedAt,
          sample: RawImuSample(
            version: 3,
            gloveId: slot,
            flags: const RawImuFlags(7, 3),
            accelerometerRangeCode: 0,
            gyroscopeRangeCode: 0,
            sequence: ms ~/ 20,
            timestampMs: ms,
            accelerometerX: 0,
            accelerometerY: 0,
            accelerometerZ: 16384,
            gyroscopeX: (3000 * math.sin(2 * math.pi * frequencyHz * ms / 1000))
                .round(),
            gyroscopeY: 0,
            gyroscopeZ: 0,
          ),
        ));
      }
    }

    final average = find.byKey(const ValueKey('Average fused vibration'));
    final value = find.descendant(
      of: average,
      matching: find.textContaining(RegExp(r'^\d+\.\d+ Hz$')),
    );
    vibrate(0, 7);
    await tester.pump(const Duration(seconds: 1));
    expect(value, findsNothing);
    vibrate(1, 9);
    await tester.pump(const Duration(seconds: 1));
    expect(value, findsOneWidget);
    final label = tester.widget<Text>(value).data!;
    expect(double.parse(label.split(' ').first), closeTo(8, 0.05));

    now = now.add(const Duration(seconds: 4));
    await tester.pump(const Duration(seconds: 1));
    expect(value, findsNothing);
    await tester.pumpWidget(const SizedBox());
    for (final controller in [...raw, ...adc]) {
      unawaited(controller.close());
    }
  });

  testWidgets('timed recording saves automatically and keeps a retry copy',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final samples = StreamController<RawImuHistoryPoint?>(sync: true);
    final exports = <String>[];
    var now = DateTime(2026, 1, 1);
    final start = now;
    await tester.pumpWidget(MaterialApp(
      home: ImuAnalysisPage(
        samples: samples.stream,
        clock: () => now,
        saveCsv: (csv, _, __) async => exports.add(csv),
      ),
    ));
    for (var i = 0; i < 151; i++) {
      samples.add(sample(i, start));
    }
    await tester.pump(const Duration(seconds: 1));
    await tester.scrollUntilVisible(find.text('Record CSV'), 300,
        scrollable: find.byType(Scrollable).last);
    await tester.tap(find.text('10 seconds').last);
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    await tester.tap(find.text('5 seconds').last);
    await tester.pump();
    await tester.tap(find.text('Record CSV'));
    await tester.pump();
    for (var second = 1; second <= 5; second++) {
      for (var i = 0; i < 25; i++) {
        samples.add(sample(150 + (second - 1) * 25 + i + 1, start));
      }
      now = now.add(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
    }
    await tester.pump();
    expect(exports, hasLength(1));
    expect(find.text('Save recording CSV'), findsOneWidget);
    expect(const LineSplitter().convert(exports.single).length, greaterThan(1));
    await tester.pumpWidget(const SizedBox());
    unawaited(samples.close());
  });

  testWidgets('disconnect preserves a partial recording with a gap',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final samples = StreamController<RawImuHistoryPoint?>(sync: true);
    final exports = <String>[];
    var now = DateTime(2026, 1, 1);
    final start = now;
    await tester.pumpWidget(MaterialApp(
      home: ImuAnalysisPage(
        samples: samples.stream,
        clock: () => now,
        saveCsv: (csv, _, __) async => exports.add(csv),
      ),
    ));
    for (var i = 0; i < 151; i++) {
      samples.add(sample(i, start));
    }
    await tester.pump(const Duration(seconds: 1));
    await tester.scrollUntilVisible(find.text('Record CSV'), 300,
        scrollable: find.byType(Scrollable).last);
    await tester.tap(find.text('Record CSV'));
    await tester.pump();
    samples.add(sample(151, start));
    now = now.add(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    samples.add(null);
    await tester.pump();
    expect(find.text('Save recording CSV'), findsOneWidget);
    await tester.tap(find.text('Save recording CSV'));
    await tester.pump();
    expect(exports.single, contains('Connection ended.'));
    expect(const LineSplitter().convert(exports.single), hasLength(5));
    await tester.pumpWidget(const SizedBox());
    unawaited(samples.close());
  });

  testWidgets('records new frequency estimates and exports their metadata',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final samples = StreamController<RawImuHistoryPoint?>(sync: true);
    final exports = <String>[];
    var now = DateTime(2026, 1, 1);
    final start = now;
    await tester.pumpWidget(MaterialApp(
      home: ImuAnalysisPage(
        samples: samples.stream,
        clock: () => now,
        saveCsv: (csv, _, __) async => exports.add(csv),
      ),
    ));
    await tester.tap(find.widgetWithText(ChoiceChip, 'Acceleration'));
    await tester.pump();
    for (var i = 0; i < 151; i++) {
      samples.add(sample(i, start));
    }
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.scrollUntilVisible(find.text('Record CSV'), 300,
        scrollable: find.byType(Scrollable).last);
    await tester.tap(find.text('Record CSV'));
    await tester.pump();
    for (var i = 151; i < 176; i++) {
      samples.add(sample(i, start));
    }
    now = now.add(const Duration(seconds: 1));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Recording 1 estimates…'), findsOneWidget);

    // Rebuilding without another raw packet must not duplicate an estimate.
    now = now.add(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Recording 1 estimates…'), findsOneWidget);
    await tester.tap(find.text('Stop and save'));
    await tester.pump();
    expect(exports, hasLength(1));
    final rows = const LineSplitter().convert(exports.single);
    expect(rows, hasLength(3)); // header plus one row per band
    expect(rows.first, contains('estimate_time_utc'));
    expect(rows[1], contains('accelerometer'));
    final percussion = rows[1].split(',');
    final vibration = rows[2].split(',');
    expect(percussion[8], 'Percussion band');
    expect(percussion.sublist(9, 11).map(double.parse), [1.0, 5.0]);
    expect(vibration[8], 'Vibration band');
    expect(vibration.sublist(9, 11).map(double.parse), [6.5, 10.0]);
    await tester.pumpWidget(const SizedBox());
    unawaited(samples.close());
  });

  testWidgets(
      'live analysis clears estimates when data stops or session resets',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final samples = StreamController<RawImuHistoryPoint?>(sync: true);
    var now = DateTime(2026, 1, 1);
    await tester.pumpWidget(MaterialApp(
      home: ImuAnalysisPage(samples: samples.stream, clock: () => now),
    ));
    expect(
        find.text('Waiting for raw IMU data from this glove.'), findsOneWidget);

    final start = now;
    for (var i = 0; i < 151; i++) {
      samples.add(sample(i, start));
    }
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Observed sample rate: 25.0 Hz'), findsOneWidget);
    expect(find.text('1.99 Hz'), findsOneWidget);

    now = now.add(const Duration(seconds: 4));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Raw IMU data stopped. Waiting for fresh samples.'),
        findsOneWidget);
    expect(find.text('1.99 Hz'), findsNothing);

    samples.add(null);
    await tester.pump();
    expect(
        find.text('Waiting for raw IMU data from this glove.'), findsOneWidget);
    expect(find.text('1.99 Hz'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    unawaited(samples.close());
  });

  testWidgets('invalid bands are rejected and signal can be changed',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final samples = StreamController<RawImuHistoryPoint?>(sync: true);
    await tester.pumpWidget(
        MaterialApp(home: ImuAnalysisPage(samples: samples.stream)));
    await tester.enterText(
        find.widgetWithText(TextField, 'Percussion max'), '0');
    await tester.tap(find.text('Apply bands'));
    await tester.pump();
    expect(
        find.textContaining('Enter positive frequency ranges'), findsOneWidget);
    final acceleration = find.widgetWithText(ChoiceChip, 'Acceleration');
    await tester.ensureVisible(acceleration);
    await tester.tap(acceleration);
    await tester.pump();
    expect(tester.widget<ChoiceChip>(acceleration).selected, isTrue);
    await tester.pumpWidget(const SizedBox());
    unawaited(samples.close());
  });

  testWidgets('controls reflow at 200% text size on a narrow phone',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final samples = StreamController<RawImuHistoryPoint?>(sync: true);
    final adcSamples = StreamController<AdcHistoryPoint?>(sync: true);
    final peerSamples = StreamController<RawImuHistoryPoint?>(sync: true);
    final peerAdcSamples = StreamController<AdcHistoryPoint?>(sync: true);
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF0D6F73)),
      ),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: const TextScaler.linear(2)),
        child: child!,
      ),
      home: ImuAnalysisPage(
        samples: samples.stream,
        adcSamples: adcSamples.stream,
        peer: ImuAnalysisPeer(
          samples: peerSamples.stream,
          adcSamples: peerAdcSamples.stream,
        ),
      ),
    ));
    final pageScroll = find
        .descendant(
            of: find.byType(ListView), matching: find.byType(Scrollable))
        .first;
    final options = find.widgetWithText(OutlinedButton, 'Heat map options');
    await tester.scrollUntilVisible(options.hitTestable(), 220,
        scrollable: pageScroll);
    await tester.tap(options);
    await tester.pumpAndSettle();
    final dialog = find.byType(AlertDialog);
    final reverse = find.widgetWithText(SwitchListTile, 'Reverse panel order');
    await tester.ensureVisible(reverse);
    await tester.tap(reverse);
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(
        of: dialog, matching: find.widgetWithText(FilledButton, 'Apply')));
    await tester.pumpAndSettle();
    expect(dialog, findsNothing);
    final minimum = find.widgetWithText(TextField, 'Percussion min');
    final maximum = find.widgetWithText(TextField, 'Percussion max');
    await tester.scrollUntilVisible(minimum, 300, scrollable: pageScroll);
    await tester.ensureVisible(maximum);
    expect(tester.getTopLeft(maximum).dx, tester.getTopLeft(minimum).dx);
    expect(tester.getTopLeft(maximum).dy,
        greaterThan(tester.getTopLeft(minimum).dy));
    await tester.scrollUntilVisible(find.text('Record CSV'), 300,
        scrollable: pageScroll);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    unawaited(samples.close());
    unawaited(adcSamples.close());
    unawaited(peerSamples.close());
    unawaited(peerAdcSamples.close());
  });

  testWidgets('duration controls announce their names, values and actions',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final samples = StreamController<RawImuHistoryPoint?>(sync: true);
    await tester.pumpWidget(
        MaterialApp(home: ImuAnalysisPage(samples: samples.stream)));

    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    expect(tester.getSemantics(find.bySemanticsLabel('Frequency history')),
        containsSemantics(isHeader: true));
    for (final entry in {
      'Display window': '10 seconds',
      'History buffer': '10 minutes',
      'Recording duration': '10 seconds',
    }.entries) {
      expect(
        tester.getSemantics(find.bySemanticsLabel(entry.key)),
        containsSemantics(
          label: entry.key,
          value: entry.value,
          isButton: true,
          isEnabled: true,
          hasTapAction: true,
        ),
      );
    }
    await tester.tap(find.text('10 seconds').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Custom').last);
    await tester.pumpAndSettle();
    final customDuration = find.widgetWithText(TextField, 'Seconds (1–3600)');
    await tester.enterText(customDuration, '0');
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(find.text('Enter a whole number from 1 to 3600.'), findsOneWidget);
    await tester.enterText(customDuration, '17');
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(
      tester.getSemantics(find.bySemanticsLabel('Recording duration')),
      containsSemantics(value: '17 seconds', hasTapAction: true),
    );

    await tester.pumpWidget(const SizedBox());
    unawaited(samples.close());
  });
}
