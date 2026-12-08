import 'dart:typed_data';

import 'package:ble_imu_visualizer/models/adc_history.dart';
import 'package:ble_imu_visualizer/widgets/adc_glove_heat_map.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'batch_test_fixtures.dart';

const _panelKey = ValueKey('glove panel');
final _thumb = find.bySemanticsLabel('Channel 1, Thumb tip');
final _little = find.bySemanticsLabel('Channel 5, Little fingertip');

void main() {
  testWidgets('shows exact, aligned counts at panel width', (tester) async {
    await _show(tester, _sample([7, 12, 81, 4095, 120, 140, 160, 180]));

    expect(find.text('ADC glove heat map'), findsOneWidget);
    expect(find.text('ADC counts · logarithmic color scale'), findsOneWidget);
    expect(find.text('63'), findsOneWidget);
    expect(tester.getSemantics(_thumb).value, '7 ADC counts');
    expect(tester.getSemantics(_little).value, '120 ADC counts');
    final countPosition = tester.getRect(_valueSlot('7'));
    const quarterColor = Color(0xFF3B528B);
    expect(await _thumbColor(tester), quarterColor);

    await _show(tester, _sample([7, 120, 140, 160, 180]));
    expect(await _thumbColor(tester), quarterColor);

    await _show(tester, _sample([63]));
    expect(await _thumbColor(tester), const Color(0xFF21918C));

    await _show(tester, _sample([32767]));
    expect(tester.getRect(_valueSlot('32767')), countPosition);
    expect(tester.getSemantics(_thumb).value, '32767 ADC counts');
    expect(tester.getSemantics(_little).value, 'Inactive');
    expect(await _thumbColor(tester), const Color(0xFFFDE725));
    expect(tester.takeException(), isNull);
  });

  testWidgets('clears valid readings for invalid and stale samples',
      (tester) async {
    await _show(tester, _sample([0]));
    expect(tester.getSemantics(_thumb).value, '0 ADC counts');
    expect(await _thumbColor(tester), const Color(0xFF440154));

    await _show(tester, _sample([123], valid: false));
    expect(find.text('Invalid ADC sample'), findsOneWidget);
    expect(find.text('123'), findsNothing);
    expect(tester.getSemantics(_thumb).value, 'Invalid ADC sample');
    expect(tester.getSemantics(_little).value, 'Inactive');
    final invalidColor = await _thumbColor(tester);
    expect(invalidColor, isNot(const Color(0xFF440154)));

    await _show(tester, null);
    expect(find.text('No fresh ADC sample'), findsOneWidget);
    expect(tester.getSemantics(_little).value, 'No fresh ADC sample');
    expect(await _thumbColor(tester), invalidColor);
  });

  testWidgets('fits a 250 px dark panel at 2x text', (tester) async {
    await _show(
      tester,
      _sample([-32768, 300, 4095]),
      width: 250,
      textScale: 2,
      dark: true,
    );

    expect(tester.getSize(find.byKey(_panelKey)).width, 250);
    expect(tester.getSemantics(_thumb).value, '-32768 ADC counts');
    expect(tester.getSemantics(_little).value, 'Inactive');
    expect(tester.getTopLeft(find.text('CH2')).dy,
        greaterThan(tester.getTopLeft(find.text('CH1')).dy));
    expect(tester.takeException(), isNull);
  });

  testWidgets('panel stays the same size as sample availability changes',
      (tester) async {
    const width = 318.0;
    final panel = find.byKey(_panelKey);
    await _show(tester, null, width: width);
    final staleSize = tester.getSize(panel);

    for (final sample in [
      _sample([-32768]),
      _sample([7], valid: false),
      _sample([1, 2, 3, 4, 5, 6, 7, 8]),
    ]) {
      await _show(tester, sample, width: width);
      expect(tester.getSize(panel), staleSize);
    }
    expect(tester.takeException(), isNull);
  });
}

Finder _valueSlot(String value) => find.ancestor(
      of: find.text(value),
      matching: find.byType(FittedBox),
    );

AdcSample _sample(List<int> counts, {bool valid = true}) {
  final bytes = sensorFrame(kind: 3, rows: 1);
  final data = ByteData.sublistView(bytes)
    ..setUint8(14, counts.length)
    ..setUint8(31, valid ? 1 : 0);
  for (var i = 0; i < 8; i++) {
    data.setInt16(32 + i * 2, i < counts.length ? counts[i] : 0, Endian.little);
  }
  return AdcSample.decode(bytes)!;
}

Future<void> _show(
  WidgetTester tester,
  AdcSample? sample, {
  double width = 300,
  double textScale = 1,
  bool dark = false,
}) {
  return tester.pumpWidget(MaterialApp(
    theme: dark ? ThemeData.dark() : ThemeData.light(),
    home: Scaffold(
      body: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
        child: SingleChildScrollView(
          child: Center(
            child: SizedBox(
              width: width,
              child: RepaintBoundary(
                key: _panelKey,
                child: AdcGloveHeatMap(sample: sample),
              ),
            ),
          ),
        ),
      ),
    ),
  ));
}

Future<Color?> _thumbColor(WidgetTester tester) {
  final panel =
      tester.renderObject<RenderRepaintBoundary>(find.byKey(_panelKey));
  final plot = find.descendant(
    of: find.byType(AdcGloveHeatMap),
    matching: find.byWidgetPredicate(
        (widget) => widget is CustomPaint && widget.painter != null),
  );
  final plotBounds = tester.getRect(plot);
  final origin = tester.getTopLeft(find.byKey(_panelKey));
  // Pick a point inside the thumb region, to the right of its number.
  final x = (plotBounds.left - origin.dx + plotBounds.width * .95).floor();
  final y = (plotBounds.top - origin.dy + plotBounds.height * .56).floor();
  return tester.runAsync(() async {
    final image = await panel.toImage();
    try {
      final bytes = (await image.toByteData())!;
      final offset = (y * image.width + x) * 4;
      return Color.fromARGB(bytes.getUint8(offset + 3), bytes.getUint8(offset),
          bytes.getUint8(offset + 1), bytes.getUint8(offset + 2));
    } finally {
      image.dispose();
    }
  });
}
