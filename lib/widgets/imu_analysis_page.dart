import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:file_saver/file_saver.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../models/adc_frequency_analysis.dart';
import '../models/adc_history.dart';
import '../models/frequency_history.dart';
import '../models/frequency_recording_csv.dart';
import '../models/imu_frequency_analysis.dart';
import '../models/raw_imu_history.dart';
import 'adc_glove_heat_map.dart';
import 'device_status_top_bar.dart';
import 'frequency_history_chart.dart';

/// Analysis preferences that the dashboard retains across page visits.
class ImuAnalysisSettings {
  RawSensorType _sensor = RawSensorType.gyroscope;
  List<FrequencyBand> _bands = [
    FrequencyBand('Percussion band', ImuFrequencyAnalyzer.defaultBands[0].minHz,
        ImuFrequencyAnalyzer.defaultBands[0].maxHz),
    FrequencyBand('Vibration band', ImuFrequencyAnalyzer.defaultBands[1].minHz,
        ImuFrequencyAnalyzer.defaultBands[1].maxHz),
  ];
  final _selectedSeries = FrequencySeries.values.toSet();
  Duration _chartPeriod = const Duration(seconds: 10);
  Duration _historyRetention = const Duration(minutes: 10);
  Duration _recordingPeriod = const Duration(seconds: 10);
  int _adcChannel = 0;
  final _adcHighThresholds = <int, int>{};
}

/// Live, session-scoped analysis of one connected glove.
/// A null event clears the current session.
class ImuAnalysisPage extends StatefulWidget {
  const ImuAnalysisPage({
    super.key,
    required this.samples,
    this.adcSamples,
    this.settings,
    this.deviceStatus,
    this.gloveLabel,
    this.gloveSlot,
    this.deviceId,
    this.clock,
    this.saveCsv,
  });

  final Stream<RawImuHistoryPoint?> samples;
  final Stream<AdcHistoryPoint?>? adcSamples;

  /// Pass the same instance when opening a new route to retain its settings.
  final ImuAnalysisSettings? settings;
  final ValueListenable<DeviceStatusSnapshot>? deviceStatus;
  final String? gloveLabel;
  final int? gloveSlot;
  final String? deviceId;

  /// Optional clock for deterministic tests.
  final DateTime Function()? clock;

  /// Override CSV saving in tests.
  final Future<void> Function(String csv, DateTime startedAt, String prefix)?
      saveCsv;

  @override
  State<ImuAnalysisPage> createState() => _ImuAnalysisPageState();
}

class _ImuAnalysisPageState extends State<ImuAnalysisPage> {
  static const _staleAfter = Duration(seconds: 3);
  static const _retention = Duration(seconds: 12);
  static const _maxSamples = 4096;

  final _points = <RawImuHistoryPoint>[];
  final _adcPoints = ListQueue<AdcHistoryPoint>();
  final _heatMapSample = ValueNotifier<AdcSample?>(null);
  Timer? _heatMapTimer;
  late final _settings = widget.settings ?? ImuAnalysisSettings();
  late final _frequencyHistory =
      FrequencyHistory(retention: _settings._historyRetention);
  final _recordedFrequency = <FrequencyHistoryPoint>[];
  DateTime? _recordingStartedAt;
  Timer? _recordingTimer;
  bool _recording = false;
  bool _saving = false;
  RawImuHistoryPoint? _lastLoggedSample;
  AdcHistoryPoint? _lastLoggedAdc;
  bool _adcSeen = false;
  int? get _adcHighThreshold =>
      _settings._adcHighThresholds[_settings._adcChannel] ??
      50; //default threshold
  int _adcEpoch = 0;
  bool _gapLogged = false;
  late final _lowerMin =
      TextEditingController(text: _settings._bands[0].minHz.toString());
  late final _lowerMax =
      TextEditingController(text: _settings._bands[0].maxHz.toString());
  late final _upperMin =
      TextEditingController(text: _settings._bands[1].minHz.toString());
  late final _upperMax =
      TextEditingController(text: _settings._bands[1].maxHz.toString());
  StreamSubscription<RawImuHistoryPoint?>? _subscription;
  StreamSubscription<AdcHistoryPoint?>? _adcSubscription;
  Timer? _timer;
  DateTime? _lastArrival;
  DateTime? _lastAdcArrival;
  ImuFrequencyAnalysis? _analysis;
  ImuFrequencyAnalysis? _adcAnalysis;
  ImuFrequencyAnalysis? _fusedAnalysis;
  String? _bandError;
  bool _streamEnded = false;
  DateTime _now() => widget.clock?.call() ?? DateTime.now();

  @override
  void initState() {
    super.initState();
    _listen();
    _listenAdc();
    _timer = Timer.periodic(
        const Duration(seconds: 1), (_) => _update(recordHistory: true));
  }

  @override
  void didUpdateWidget(covariant ImuAnalysisPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.samples != widget.samples) {
      _subscription?.cancel();
      _reset();
      _listen();
    }
    if (oldWidget.adcSamples != widget.adcSamples) {
      _adcSubscription?.cancel();
      _clearAdc();
      _listenAdc();
    }
  }

  void _listenAdc() {
    _adcSubscription = widget.adcSamples?.listen((point) {
      if (!mounted) return;
      if (point == null) {
        setState(_clearAdc);
        return;
      }
      _adcSeen = true;
      _lastAdcArrival = _now();
      _adcPoints.addLast(point);
      final cutoff = point.receivedAt.subtract(_retention);
      while (_adcPoints.length > _maxSamples ||
          _adcPoints.first.receivedAt.isBefore(cutoff)) {
        _adcPoints.removeFirst();
      }
      // Keep the map responsive to taps without rerunning frequency analysis
      // or rebuilding the rest of the page for each row of a BLE batch.
      _heatMapTimer ??= Timer(const Duration(milliseconds: 50), () {
        _heatMapTimer = null;
        if (mounted &&
            _adcPoints.isNotEmpty &&
            _fresh(_lastAdcArrival, _now())) {
          _heatMapSample.value = _adcPoints.last.sample;
        }
      });
    }, onDone: _adcEnded, onError: (Object _) => _adcEnded());
  }

  void _adcEnded() {
    if (mounted) setState(_clearAdc);
  }

  void _clearAdc() {
    _heatMapTimer?.cancel();
    _heatMapTimer = null;
    _heatMapSample.value = null;
    _adcPoints.clear();
    _lastAdcArrival = null;
    _adcAnalysis = null;
    _fusedAnalysis = null;
    _adcEpoch++;
  }

  void _listen() {
    _subscription = widget.samples.listen((point) {
      if (!mounted) return;
      if (point == null) {
        setState(_reset);
        return;
      }
      _streamEnded = false;
      _lastArrival = _now();
      _points.add(point);
      final cutoff = point.receivedAt.subtract(_retention);
      _points.removeWhere((p) => p.receivedAt.isBefore(cutoff));
      if (_points.length > _maxSamples) {
        _points.removeRange(0, _points.length - _maxSamples);
      }
    }, onDone: () {
      if (mounted) {
        setState(() {
          _reset();
          _streamEnded = true;
        });
      }
    }, onError: (Object error) {
      if (mounted) {
        setState(() {
          _reset();
          _streamEnded = true;
        });
      }
    });
  }

  void _reset() {
    if (_recording) {
      _appendGap('Connection ended.');
      _recordingTimer?.cancel();
      _recording = false;
    }
    _points.clear();
    _clearAdc();
    _adcSeen = false;
    _frequencyHistory.clear();
    _lastLoggedSample = null;
    _lastLoggedAdc = null;
    _gapLogged = false;
    _lastArrival = null;
    _analysis = null;
    _streamEnded = false;
  }

  void _update({bool recordHistory = false}) {
    if (!mounted) return;
    final now = _now();
    final imuFresh = _fresh(_lastArrival, now);
    final adcFresh = _fresh(_lastAdcArrival, now);
    if (!imuFresh) _points.clear();
    if (!adcFresh && _adcPoints.isNotEmpty) {
      _adcPoints.clear();
      _heatMapSample.value = null;
      _adcEpoch++;
    }
    final latestImu = imuFresh && _points.isNotEmpty ? _points.last : null;
    final latestAdc =
        adcFresh && _adcPoints.isNotEmpty ? _adcPoints.last : null;
    final analysis = latestImu == null
        ? null
        : ImuFrequencyAnalyzer.analyze(
            _points,
            bands: _settings._bands,
            sensor: _settings._sensor,
            percussionBandIndex: 0,
          );
    final adcResults = latestAdc == null
        ? null
        : AdcFrequencyAnalyzer.analyze(
            _adcPoints.toList(growable: false), _points,
            bands: _settings._bands,
            sensor: _settings._sensor,
            channel: _settings._adcChannel,
            highThreshold: _adcHighThreshold);
    setState(() {
      _analysis = analysis;
      _adcAnalysis = adcResults?.adc;
      _fusedAnalysis = adcResults?.fused;
      if (recordHistory &&
          (!identical(_lastLoggedSample, latestImu) ||
              !identical(_lastLoggedAdc, latestAdc))) {
        final rawStopped = _lastLoggedSample != null && latestImu == null;
        _lastLoggedSample = latestImu;
        _lastLoggedAdc = latestAdc;
        _gapLogged = false;
        if (latestImu == null && latestAdc == null) {
          _appendGap(
              rawStopped ? 'Raw IMU data stopped.' : 'ADC data stopped.');
        } else {
          _appendFrequency(FrequencyHistoryPoint(
            timestamp: now,
            sensor: _settings._sensor,
            analysis: analysis ??
                _unavailable(_settings._bands, 'Raw IMU data unavailable.'),
            adc: _adcSeen
                ? _adcAnalysis ??
                    _unavailable(
                        [_settings._bands.first], 'ADC data unavailable.')
                : null,
            fused: _adcSeen
                ? _fusedAnalysis ??
                    _unavailable(_settings._bands, 'ADC data unavailable.')
                : null,
            adcChannel: _settings._adcChannel,
            adcEpoch: _adcEpoch,
            adcHighThreshold: _adcHighThreshold,
          ));
        }
      }
      _frequencyHistory.prune(now);
    });
  }

  bool _fresh(DateTime? arrival, DateTime now) =>
      arrival != null && now.difference(arrival) < _staleAfter;

  void _appendFrequency(FrequencyHistoryPoint point) {
    // A wall-clock correction starts a new display segment instead of
    // connecting estimates whose timestamps went backwards.
    if (_frequencyHistory.points.isNotEmpty &&
        point.timestamp.isBefore(_frequencyHistory.points.last.timestamp)) {
      _frequencyHistory.clear();
    }
    _frequencyHistory.add(point);
    if (_recording) _recordedFrequency.add(point);
  }

  void _appendGap(String reason) {
    if (_gapLogged) return;
    _gapLogged = true;
    _appendFrequency(FrequencyHistoryPoint(
      timestamp: _now(),
      sensor: _settings._sensor,
      analysis: _unavailable(_settings._bands, reason),
      adc: _adcSeen ? _unavailable([_settings._bands.first], reason) : null,
      fused: _adcSeen ? _unavailable(_settings._bands, reason) : null,
      adcChannel: _settings._adcChannel,
      adcEpoch: _adcEpoch,
      adcHighThreshold: _adcHighThreshold,
    ));
  }

  ImuFrequencyAnalysis _unavailable(List<FrequencyBand> bands, String reason) =>
      ImuFrequencyAnalysis(
        error: reason,
        sampleRateHz: null,
        nyquistHz: null,
        duration: Duration.zero,
        sampleCount: 0,
        bands: [
          for (final band in bands) FrequencyBandResult(band, null, reason)
        ],
      );

  void _applyBands() {
    final values = [_lowerMin, _lowerMax, _upperMin, _upperMax]
        .map((controller) => double.tryParse(controller.text.trim()))
        .toList();
    if (values.any((value) => value == null || !value.isFinite) ||
        values[0]! <= 0 ||
        values[2]! <= 0 ||
        values[1]! <= values[0]! ||
        values[3]! <= values[2]!) {
      setState(() => _bandError =
          'Enter positive frequency ranges with the maximum greater than the minimum.');
      return;
    }
    setState(() {
      _bandError = null;
      _settings._bands = [
        FrequencyBand('Percussion band', values[0]!, values[1]!),
        FrequencyBand('Vibration band', values[2]!, values[3]!),
      ];
      _analysis = null;
      _lastLoggedSample = null;
      _lastLoggedAdc = null;
    });
    _update();
  }

  void _startRecording() {
    if (_recording) return;
    _recordingTimer?.cancel();
    setState(() {
      _recordedFrequency.clear();
      _recordingStartedAt = _now();
      _recording = true;
    });
    _recordingTimer = Timer(_settings._recordingPeriod, _finishRecording);
  }

  Future<void> _finishRecording() async {
    _recordingTimer?.cancel();
    if (!mounted) return;
    setState(() => _recording = false);
    await _saveRecording();
  }

  Future<void> _saveRecording() async {
    if (_recordedFrequency.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No frequency estimates were recorded.')),
      );
      return;
    }
    await _saveFrequencyCsv(
        List.of(_recordedFrequency),
        _recordingStartedAt ?? _recordedFrequency.first.timestamp,
        'imu_frequency');
  }

  Future<void> _saveBuffer() async {
    _frequencyHistory.prune(_now());
    final points = List<FrequencyHistoryPoint>.of(_frequencyHistory.points);
    if (points.isEmpty) return;
    await _saveFrequencyCsv(
        points, points.first.timestamp, 'imu_frequency_buffer');
  }

  Future<void> _saveFrequencyCsv(List<FrequencyHistoryPoint> points,
      DateTime startedAt, String prefix) async {
    if (_saving) return;
    setState(() => _saving = true);
    final csv = frequencyRecordingCsv(
      points,
      startedAt: startedAt,
      gloveSlot: widget.gloveSlot,
      deviceId: widget.deviceId,
    );
    try {
      final save = widget.saveCsv;
      if (save != null) {
        await save(csv, startedAt, prefix);
      } else {
        final timestamp = startedAt
            .toUtc()
            .toIso8601String()
            .replaceAll(':', '-')
            .replaceAll('.', '-');
        final bytes = Uint8List.fromList(utf8.encode(csv));
        if (kIsWeb) {
          await FileSaver.instance.saveFile(
              name: '${prefix}_$timestamp',
              bytes: bytes,
              fileExtension: 'csv',
              mimeType: MimeType.csv);
        } else {
          await FileSaver.instance.saveAs(
              name: '${prefix}_$timestamp',
              bytes: bytes,
              fileExtension: 'csv',
              mimeType: MimeType.csv);
        }
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('CSV save failed: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _selectCustomRecordingPeriod() async {
    var input = '${_settings._recordingPeriod.inSeconds}';
    String? error;
    final seconds = await showDialog<int>(
      context: context,
      builder: (context) => StatefulBuilder(builder: (context, updateDialog) {
        return AlertDialog(
          title: const Text('Recording duration'),
          scrollable: true,
          content: TextFormField(
            initialValue: input,
            onChanged: (value) => input = value,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              labelText: 'Seconds (1–3600)',
              errorText: error,
              errorMaxLines: 4,
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancel')),
            FilledButton(
                onPressed: () {
                  final value = int.tryParse(input.trim());
                  if (value == null || value < 1 || value > 3600) {
                    updateDialog(
                        () => error = 'Enter a whole number from 1 to 3600.');
                  } else {
                    Navigator.pop(context, value);
                  }
                },
                child: const Text('Apply')),
          ],
        );
      }),
    );
    if (mounted && seconds != null) {
      setState(() => _settings._recordingPeriod = Duration(seconds: seconds));
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _heatMapTimer?.cancel();
    _recordingTimer?.cancel();
    _subscription?.cancel();
    _adcSubscription?.cancel();
    _heatMapSample.dispose();
    _lowerMin.dispose();
    _lowerMax.dispose();
    _upperMin.dispose();
    _upperMax.dispose();
    super.dispose();
  }

  Widget _numberField(String label, TextEditingController controller) =>
      TextField(
        controller: controller,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        decoration: InputDecoration(
          border: const OutlineInputBorder(),
          floatingLabelBehavior: FloatingLabelBehavior.always,
          labelText: label,
          suffixText: 'Hz',
        ),
      );

  Widget _liveSignal({
    required bool hasArrival,
    required bool stale,
    required ImuFrequencyAnalysis? analysis,
  }) {
    final status = switch ((_streamEnded, hasArrival, stale, analysis)) {
      (true, _, _, _) => 'Stream ended. Reconnect the glove to continue.',
      (_, false, _, _) => 'Waiting for raw IMU data from this glove.',
      (_, _, true, _) => 'Raw IMU data stopped. Waiting for fresh samples.',
      (_, _, _, null) => 'Collecting samples for analysis…',
      (_, _, _, final result?) => result.error ?? 'Receiving raw IMU data.',
    };
    final theme = Theme.of(context).textTheme;
    final rate = analysis?.sampleRateHz?.toStringAsFixed(1);
    final nyquist = analysis?.nyquistHz?.toStringAsFixed(1);
    final window = analysis == null
        ? '—'
        : '${(analysis.duration.inMilliseconds / 1000).toStringAsFixed(1)} s · ${analysis.sampleCount} samples';
    final largeText = MediaQuery.textScalerOf(context).scale(14) >= 21;
    return _AnalysisSection(
      title: 'Live signal',
      children: [
        Semantics(
          container: true,
          liveRegion: true,
          child: Tooltip(
            message: status,
            excludeFromSemantics: true,
            child: _ReadoutLine(status,
                style: theme.titleSmall!, lines: largeText ? 3 : 2),
          ),
        ),
        for (final value in [
          'Observed sample rate: ${rate == null ? '—' : '$rate Hz'}',
          'Nyquist limit: ${nyquist == null ? '—' : '$nyquist Hz'}',
          'Window: $window',
        ])
          _ReadoutLine(value,
              style: theme.bodyMedium!, lines: largeText ? 2 : 1),
        const SizedBox(height: 8),
        const Text(
            'The Nyquist limit is only an upper bound. Motion above it can alias into lower frequencies unless filtered before sampling.'),
      ],
    );
  }

  Widget _frequencyResults(ImuFrequencyAnalysis? analysis,
      {required bool adcFresh}) {
    final showAdc = widget.adcSamples != null;
    final adc = adcFresh ? _adcAnalysis : null;
    final fused = adcFresh ? _fusedAnalysis : null;
    final primaryReadouts = _ControlGrid(
      minWidth: showAdc ? 188 : 254,
      maxColumns: showAdc ? 3 : 2,
      children: [
        for (var i = 0; i < _settings._bands.length; i++)
          _frequencyResult(
            i == 0 ? FrequencySeries.percussion : FrequencySeries.vibration,
            analysis,
            key: 'frequency-result-$i',
          ),
        if (showAdc)
          _frequencyResult(FrequencySeries.adcPercussion, adc,
              waiting: 'Waiting for ADC samples.'),
      ],
    );
    final fusedReadouts = showAdc
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                header: true,
                child: Text('Fused ADC + IMU',
                    style: Theme.of(context).textTheme.titleMedium),
              ),
              const SizedBox(height: 8),
              SizedBox(width: 230, child: _adcChannelSelect()),
              if (!adcFresh) ...[
                const SizedBox(height: 8),
                const Text(
                    'Enable Auxiliary sensor in BLE subscriptions to receive ADC data.'),
              ],
              const SizedBox(height: 12),
              _ControlGrid(
                minWidth: 254,
                maxColumns: 2,
                children: [
                  for (final series in [
                    FrequencySeries.fusedPercussion,
                    FrequencySeries.fusedVibration
                  ])
                    _frequencyResult(series, fused,
                        waiting: 'Waiting for both ADC and IMU samples.'),
                ],
              ),
              const SizedBox(height: 8),
              OutlinedButton(
                onPressed: _selectVibrationGate,
                child: Text(_adcHighThreshold == null
                    ? 'Vibration gate: Automatic'
                    : 'Vibration gate: ≥ $_adcHighThreshold counts'),
              ),
            ],
          )
        : const SizedBox.shrink();
    return _AnalysisSection(
      title: 'Frequency estimates',
      children: [
        const Text(
            'A peak may reflect noise or a harmonic, rather than the movement frequency. Weak real signals may be suppressed. Verify against a reference measurement.'),
        const SizedBox(height: 12),
        if (!showAdc)
          primaryReadouts
        else
          LayoutBuilder(builder: (context, constraints) {
            const gap = 16.0;
            final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
            final heatMap = ValueListenableBuilder<AdcSample?>(
              valueListenable: _heatMapSample,
              builder: (_, sample, __) => AdcGloveHeatMap(sample: sample),
            );
            if (constraints.maxWidth >= 720 * scale + gap) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        primaryReadouts,
                        const SizedBox(height: gap),
                        fusedReadouts,
                      ],
                    ),
                  ),
                  const SizedBox(width: gap),
                  SizedBox(width: constraints.maxWidth * 0.34, child: heatMap),
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                primaryReadouts,
                const SizedBox(height: gap),
                heatMap,
                const SizedBox(height: gap),
                fusedReadouts,
              ],
            );
          }),
      ],
    );
  }

  Widget _adcChannelSelect() {
    final activeCount =
        _adcPoints.isEmpty ? 8 : _adcPoints.last.sample.activeChannelCount;
    return _OptionSelect(
      label: 'ADC analysis channel',
      value: _settings._adcChannel,
      options: {for (var i = 0; i < 8; i++) i: 'Channel ${i + 1}'},
      disabledValues: {for (var i = activeCount; i < 8; i++) i},
      onChanged: (channel) {
        if (channel == null || channel == _settings._adcChannel) return;
        _settings._adcChannel = channel;
        _lastLoggedAdc = null;
        _update();
      },
    );
  }

  Future<void> _selectVibrationGate() async {
    final channel = _settings._adcChannel;
    var input = _adcHighThreshold?.toString() ?? '';
    String? error;
    final result = await showDialog<({int? threshold})>(
      context: context,
      builder: (context) => StatefulBuilder(builder: (context, updateDialog) {
        final latest = _adcPoints.isEmpty ? null : _adcPoints.last.sample;
        return AlertDialog(
          title: Text('Vibration gate · Channel ${channel + 1}'),
          scrollable: true,
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('Set the minimum ADC count for vibration. Leave blank '
                  'to detect a rise from a recent low reading automatically.'),
              if (latest != null && channel < latest.activeChannelCount)
                Text('Last reading: ${latest.channels[channel]} counts'),
              const SizedBox(height: 12),
              TextFormField(
                initialValue: input,
                onChanged: (value) => input = value,
                keyboardType:
                    const TextInputType.numberWithOptions(signed: true),
                decoration: InputDecoration(
                  labelText: 'ADC high threshold (counts)',
                  errorText: error,
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancel')),
            FilledButton(
              onPressed: () {
                final text = input.trim();
                final value = int.tryParse(text);
                if (text.isNotEmpty &&
                    (value == null || value < -32768 || value > 32767)) {
                  updateDialog(() =>
                      error = 'Enter a whole count from −32768 to 32767.');
                  return;
                }
                Navigator.pop(context, (threshold: value));
              },
              child: const Text('Apply gate'),
            ),
          ],
        );
      }),
    );
    if (!mounted ||
        result == null ||
        result.threshold == _settings._adcHighThresholds[channel]) {
      return;
    }
    if (result.threshold case final threshold?) {
      _settings._adcHighThresholds[channel] = threshold;
    } else {
      _settings._adcHighThresholds.remove(channel);
    }
    _lastLoggedAdc = null;
    _update();
  }

  Widget _frequencyResult(
      FrequencySeries series, ImuFrequencyAnalysis? analysis,
      {String? key, String waiting = 'Waiting for reliable samples.'}) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final index = series.bandIndex;
    final result = analysis != null && index < analysis.bands.length
        ? analysis.bands[index]
        : null;
    final band = result?.band ?? _settings._bands[index];
    final peak = result?.peakHz;
    final scaler = MediaQuery.textScalerOf(context);
    final largeText = scaler.scale(14) >= 21;
    final labelStyle = theme.textTheme.titleSmall!;
    final detailStyle = theme.textTheme.bodySmall!;
    final peakStyle = theme.textTheme.headlineMedium!.copyWith(
      fontWeight: FontWeight.bold,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final explanation = peak == null
        ? result?.unavailableReason ?? analysis?.error ?? waiting
        : switch (series) {
            FrequencySeries.adcPercussion ||
            FrequencySeries.fusedPercussion =>
              'Typical tap cadence',
            _ => 'Candidate estimate',
          };
    final range = '${band.minHz}–${band.maxHz} Hz';
    return Container(
      key: ValueKey(key ?? 'frequency-result-${series.name}'),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _ReadoutLine(series.label,
              style: labelStyle, lines: largeText ? 2 : 1),
          _ReadoutLine(range, style: detailStyle),
          const SizedBox(height: 8),
          ExcludeSemantics(
            excluding: peak == null,
            child: _ReadoutLine(
              peak == null ? '—' : '${peak.toStringAsFixed(2)} Hz',
              style: peakStyle,
              fit: true,
            ),
          ),
          const SizedBox(height: 4),
          Tooltip(
            message: explanation,
            excludeFromSemantics: true,
            child: _ReadoutLine(explanation,
                style: detailStyle, lines: largeText ? 4 : 3),
          ),
        ],
      ),
    );
  }

  Widget _bandSettings() {
    return _AnalysisSection(
      title: 'Frequency bands',
      children: [
        const Text(
            'These ranges are exploratory placeholders, not validated definitions. Adjust them for your experiment.'),
        const SizedBox(height: 16),
        _ControlGrid(
          minWidth: 170,
          maxColumns: 4,
          children: [
            _numberField('Percussion min', _lowerMin),
            _numberField('Percussion max', _lowerMax),
            _numberField('Vibration min', _upperMin),
            _numberField('Vibration max', _upperMax),
          ],
        ),
        if (_bandError != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Semantics(
              container: true,
              liveRegion: true,
              child: Text(
                _bandError!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          ),
        const SizedBox(height: 12),
        OutlinedButton(
            onPressed: _applyBands, child: const Text('Apply bands')),
      ],
    );
  }

  Widget _historySection() {
    final scheme = Theme.of(context).colorScheme;
    final history = _frequencyHistory.points;
    return _AnalysisSection(
      title: 'Frequency history',
      children: [
        const Text(
            'Estimates update once per second from recent samples. Gaps mean no reliable estimate.'),
        const SizedBox(height: 8),
        const Text(
            'History clears on disconnect. Lines break when the input or band settings change.'),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final series in FrequencySeries.values)
              if (widget.adcSamples != null ||
                  series == FrequencySeries.percussion ||
                  series == FrequencySeries.vibration)
                FilterChip(
                  label: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(series.marker,
                          size: 12, color: series.color(scheme)),
                      const SizedBox(width: 6),
                      Flexible(child: Text(series.label)),
                    ],
                  ),
                  selected: _settings._selectedSeries.contains(series),
                  onSelected: (selected) => setState(() {
                    if (selected) {
                      _settings._selectedSeries.add(series);
                    } else {
                      _settings._selectedSeries.remove(series);
                    }
                  }),
                ),
          ],
        ),
        const SizedBox(height: 12),
        _ControlGrid(
          minWidth: 192,
          maxColumns: 2,
          children: [
            _OptionSelect(
              label: 'Display window',
              value: _settings._chartPeriod.inSeconds,
              options: const {
                10: '10 seconds',
                30: '30 seconds',
                60: '1 minute',
                300: '5 minutes',
              },
              onChanged: (seconds) {
                if (seconds != null) {
                  setState(() =>
                      _settings._chartPeriod = Duration(seconds: seconds));
                }
              },
            ),
            _OptionSelect(
              label: 'History buffer',
              value: _frequencyHistory.retention.inMinutes,
              options: const {
                1: '1 minute',
                5: '5 minutes',
                10: '10 minutes',
                30: '30 minutes',
                60: '60 minutes',
              },
              onChanged: (minutes) {
                if (minutes != null) {
                  final retention = Duration(minutes: minutes);
                  setState(() {
                    _settings._historyRetention = retention;
                    _frequencyHistory.setRetention(retention, _now());
                  });
                }
              },
            ),
          ],
        ),
        const SizedBox(height: 12),
        FrequencyHistoryChart(
          history: history,
          visiblePeriod: _settings._chartPeriod,
          selected: _settings._selectedSeries,
          now: _now(),
        ),
        const SizedBox(height: 12),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            onPressed: history.isEmpty || _saving ? null : _saveBuffer,
            icon: const Icon(Icons.download),
            label: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text('Save buffer CSV (${history.length} estimates)'),
            ),
          ),
        ),
      ],
    );
  }

  Widget _recordingSection({required bool canRecord}) {
    const options = {
      5: '5 seconds',
      10: '10 seconds',
      30: '30 seconds',
      -1: 'Custom'
    };
    final seconds = _settings._recordingPeriod.inSeconds;
    return _AnalysisSection(
      title: 'CSV recording',
      children: [
        SizedBox(
          width: 280,
          child: _OptionSelect(
            label: 'Recording duration',
            value: options.containsKey(seconds) ? seconds : -1,
            options: options,
            semanticValue: options[seconds] ?? '$seconds seconds',
            onChanged: _recording
                ? null
                : (value) {
                    if (value == -1) {
                      _selectCustomRecordingPeriod();
                    } else if (value != null) {
                      setState(() => _settings._recordingPeriod =
                          Duration(seconds: value));
                    }
                  },
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            if (!_recording)
              FilledButton.icon(
                onPressed: canRecord ? _startRecording : null,
                icon: const Icon(Icons.fiber_manual_record),
                label: const Text('Record CSV'),
              )
            else ...[
              FilledButton.icon(
                onPressed: _finishRecording,
                icon: const Icon(Icons.stop),
                label: const Text('Stop and save'),
              ),
              OutlinedButton(
                onPressed: () {
                  _recordingTimer?.cancel();
                  setState(() {
                    _recording = false;
                    _recordingStartedAt = null;
                    _recordedFrequency.clear();
                  });
                },
                child: const Text('Cancel'),
              ),
            ],
            if (!_recording && _recordedFrequency.isNotEmpty)
              OutlinedButton(
                onPressed: _saving ? null : _saveRecording,
                child: const Text('Save recording CSV'),
              ),
          ],
        ),
        if (_recording) ...[
          const SizedBox(height: 8),
          Text('Recording ${_recordedFrequency.length} estimates…'),
          Semantics(
            container: true,
            liveRegion: true,
            child:
                const Text('Stop and save or cancel before leaving this page.'),
          ),
        ],
        if (!_recording && _recordedFrequency.isNotEmpty) ...[
          const SizedBox(height: 8),
          Semantics(
            container: true,
            liveRegion: true,
            child: const Text(
                'Recording retained on this page; save it before leaving.'),
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final arrival = _lastArrival;
    final deviceStatus = widget.deviceStatus;
    final now = _now();
    final stale = arrival != null && !_fresh(arrival, now);
    final adcFresh = _fresh(_lastAdcArrival, now);
    final analysis = stale ? null : _analysis;
    final theme = Theme.of(context);
    final titleSize = theme.textTheme.titleLarge?.fontSize ?? 22;
    final scaledTitle = MediaQuery.textScalerOf(context).scale(titleSize);
    final toolbarHeight = (kToolbarHeight + (scaledTitle - titleSize) * 3)
        .clamp(kToolbarHeight, 84.0);

    return PopScope(
      canPop: !_recording,
      child: Scaffold(
        appBar: AppBar(
          title:
              const Text('IMU frequency analysis', softWrap: true, maxLines: 2),
          toolbarHeight: toolbarHeight,
          bottom: deviceStatus == null
              ? null
              : DeviceStatusTopBar(
                  listenable: deviceStatus,
                  textScaler: MediaQuery.textScalerOf(context),
                ),
        ),
        body: SafeArea(
          top: false,
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1000),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
                children: [
                  Semantics(
                    container: true,
                    header: true,
                    child: Text(
                        '${widget.gloveLabel ?? 'Single glove'} · live sensors',
                        style: theme.textTheme.headlineSmall),
                  ),
                  const SizedBox(height: 8),
                  const Text('Select the IMU signal for motion analysis.'),
                  const SizedBox(height: 12),
                  Semantics(
                    label: 'IMU signal',
                    container: true,
                    explicitChildNodes: true,
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        for (final choice in const [
                          (RawSensorType.accelerometer, 'Acceleration'),
                          (RawSensorType.gyroscope, 'Angular velocity'),
                        ])
                          ChoiceChip(
                            label: Text(choice.$2),
                            selected: _settings._sensor == choice.$1,
                            onSelected: (_) {
                              setState(() {
                                _settings._sensor = choice.$1;
                                _analysis = null;
                                _lastLoggedSample = null;
                              });
                              _update();
                            },
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  _liveSignal(
                      hasArrival: arrival != null,
                      stale: stale,
                      analysis: analysis),
                  const SizedBox(height: 12),
                  _frequencyResults(analysis, adcFresh: adcFresh),
                  const SizedBox(height: 12),
                  _bandSettings(),
                  const SizedBox(height: 12),
                  _historySection(),
                  const SizedBox(height: 12),
                  _recordingSection(
                    canRecord: ((arrival != null && !stale && !_streamEnded) ||
                            adcFresh) &&
                        !_saving,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Reserves the same space for a live value and its unavailable state.
class _ReadoutLine extends StatelessWidget {
  const _ReadoutLine(this.text,
      {required this.style, this.lines = 1, this.fit = false});

  final String text;
  final TextStyle style;
  final int lines;
  final bool fit;

  @override
  Widget build(BuildContext context) {
    const lineHeight = 1.25;
    final height = MediaQuery.textScalerOf(context).scale(style.fontSize!) *
        lineHeight *
        lines;
    final label = Text(text,
        maxLines: lines,
        overflow: TextOverflow.ellipsis,
        style: style.copyWith(height: lineHeight));
    return SizedBox(
      height: height.ceilToDouble() + 1,
      child: fit
          ? FittedBox(
              alignment: AlignmentDirectional.centerStart,
              fit: BoxFit.scaleDown,
              child: label,
            )
          : label,
    );
  }
}

class _AnalysisSection extends StatelessWidget {
  const _AnalysisSection({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      color: scheme.surfaceContainerLow,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: scheme.outlineVariant),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: DefaultTextStyle.merge(
          style: TextStyle(color: scheme.onSurface),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                container: true,
                header: true,
                child: Text(title, style: theme.textTheme.titleLarge),
              ),
              const SizedBox(height: 8),
              ...children,
            ],
          ),
        ),
      ),
    );
  }
}

class _ControlGrid extends StatelessWidget {
  const _ControlGrid({
    required this.minWidth,
    required this.maxColumns,
    required this.children,
  });

  final double minWidth;
  final int maxColumns;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    const gap = 12.0;
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    return LayoutBuilder(builder: (context, constraints) {
      final available = constraints.maxWidth;
      final columns = ((available + gap) / (minWidth * scale + gap))
          .floor()
          .clamp(1, maxColumns);
      final width = (available - gap * (columns - 1)) / columns;
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: [
          for (final child in children) SizedBox(width: width, child: child),
        ],
      );
    });
  }
}

class _OptionSelect extends StatelessWidget {
  const _OptionSelect({
    required this.label,
    required this.value,
    required this.options,
    required this.onChanged,
    this.semanticValue,
    this.disabledValues = const {},
  });

  final String label;
  final int value;
  final Map<int, String> options;
  final ValueChanged<int?>? onChanged;
  final String? semanticValue;
  final Set<int> disabledValues;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final borderRadius = BorderRadius.circular(8);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ExcludeSemantics(
          child: Text(label, style: theme.textTheme.labelLarge),
        ),
        const SizedBox(height: 4),
        Semantics(
          label: label,
          value: semanticValue ?? options[value],
          enabled: onChanged != null,
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: borderRadius,
              border: Border.all(color: theme.colorScheme.outline),
            ),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<int>(
                value: value,
                isExpanded: true,
                itemHeight: null,
                borderRadius: borderRadius,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                items: [
                  for (final entry in options.entries)
                    DropdownMenuItem(
                      value: entry.key,
                      enabled: !disabledValues.contains(entry.key),
                      child: Text(entry.value),
                    ),
                ],
                selectedItemBuilder: (context) => [
                  for (final name in options.values)
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: ExcludeSemantics(child: Text(name)),
                    ),
                ],
                onChanged: onChanged,
              ),
            ),
          ),
        ),
      ],
    );
  }
}
