import 'dart:async';

import 'package:ble_imu_visualizer/widgets/app_bar_version_title.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';

void main() {
  testWidgets('shows the installed release version in the AppBar', (
    tester,
  ) async {
    PackageInfo.setMockInitialValues(
      appName: 'BLE IMU Monitor',
      packageName: 'com.example.hello_',
      version: ' 2.2.0 ',
      buildNumber: '12',
      buildSignature: '',
    );
    await tester.pumpWidget(
      _app(const AppBarVersionTitle(title: 'BLE IMU Monitor')),
    );
    await tester.pump();

    expect(find.text('BLE IMU Monitor'), findsOneWidget);
    expect(find.text('v2.2.0'), findsOneWidget);
    expect(find.bySemanticsLabel('BLE IMU Monitor, version 2.2.0'),
        findsOneWidget);
  }, semanticsEnabled: true);

  testWidgets('keeps the title while loading and reuses the pending lookup', (
    tester,
  ) async {
    final pending = Completer<PackageInfo>();
    var calls = 0;
    Future<PackageInfo> loadPackageInfo() {
      calls++;
      return pending.future;
    }

    await tester.pumpWidget(
      _app(AppBarVersionTitle(
          title: 'Monitor', loadPackageInfo: loadPackageInfo)),
    );
    expect(find.text('Monitor'), findsOneWidget);
    expect(find.text('v2.2.0'), findsNothing);

    await tester.pumpWidget(
      _app(AppBarVersionTitle(
          title: 'Analysis', loadPackageInfo: loadPackageInfo)),
    );
    expect(find.text('Analysis'), findsOneWidget);
    pending.complete(_packageInfo());
    await tester.pumpAndSettle();
    expect(find.text('v2.2.0'), findsOneWidget);
    expect(calls, 1);
  });

  testWidgets('keeps the title when the platform returns a blank version', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        AppBarVersionTitle(
          title: 'Analysis',
          loadPackageInfo: () async => _packageInfo(version: ' \t '),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Analysis'), findsOneWidget);
    expect(find.text('v'), findsNothing);
  });

  testWidgets('keeps the title when the platform lookup fails', (tester) async {
    await tester.pumpWidget(
      _app(
        AppBarVersionTitle(
          title: 'Analysis',
          loadPackageInfo: () async => throw StateError('Metadata unavailable'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Analysis'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('fits with toolbar controls on a narrow, scaled screen', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 480);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    var actionInvoked = false;

    await tester.pumpWidget(
      _app(
        AppBarVersionTitle(
          title: 'BLE IMU Monitor',
          loadPackageInfo: () async => _packageInfo(),
        ),
        onAction: () => actionInvoked = true,
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(
      tester.getRect(find.text('BLE IMU Monitor')).left,
      greaterThanOrEqualTo(tester.getRect(find.byTooltip('Back')).right),
    );
    expect(
      tester.getRect(find.text('v2.2.0')).right,
      lessThanOrEqualTo(tester.getRect(find.byTooltip('Device action')).left),
    );
    await tester.tap(find.byTooltip('Device action'));
    expect(actionInvoked, isTrue);
  });
}

Widget _app(Widget title, {VoidCallback? onAction}) {
  return MaterialApp(
    home: Scaffold(
      appBar: AppBar(
        leading: const BackButton(),
        title: title,
        actions: [
          IconButton(
            tooltip: 'Device action',
            onPressed: onAction ?? () {},
            icon: const Icon(Icons.settings),
          ),
          IconButton(
            tooltip: 'More',
            onPressed: () {},
            icon: const Icon(Icons.more_vert),
          ),
        ],
      ),
    ),
  );
}

PackageInfo _packageInfo({String version = '2.2.0'}) => PackageInfo(
      appName: 'BLE IMU Monitor',
      packageName: 'com.example.hello_',
      version: version,
      buildNumber: '12',
    );
