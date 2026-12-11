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
import 'app_bar_version_title.dart';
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
  final _recordingSlots = <int>{0, 1};
  bool _swapGloveHands = false;
  bool _showBackOfHands = false;
  bool _reverseHeatMapOrder = false;
  int _adcChannel = 0;
  final _adcHighThresholds = <int, int?>{};
}

/// Independent data streams and ADC preferences for the relayed glove.
class ImuAnalysisPeer {
  const ImuAnalysisPeer(
      {required this.samples, this.adcSamples, this.settings});

  final Stream<RawImuHistoryPoint?> samples;
  final Stream<AdcHistoryPoint?>? adcSamples;
  final ImuAnalysisSettings? settings;
}

/// Live, session-scoped analysis of the connected glove and its peer.
/// A null event clears the current session.
class ImuAnalysisPage extends StatefulWidget {
  const ImuAnalysisPage({
    super.key,
    required this.samples,
    this.adcSamples,
    this.settings,
    this.deviceStatus,
    this.gloveLabel,
    this.peer,
    this.gloveSlot,
    this.deviceId,
    this.clock,
    this.saveCsv,
  });

  final Stream<RawImuHistoryPoint?> samples;
  final Stream<AdcHistoryPoint?>? adcSamples;

  /// Pass the same instance when opening a new route to retain its settings.
  final ImuAnalysisSettings? settings;
  final ValueListenable<GloveStatusSnapshot>? deviceStatus;
  final String? gloveLabel;
  final ImuAnalysisPeer? peer;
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

class _GloveAnalysis {
  _GloveAnalysis(this.slot, this.settings, Duration retention)
      : history = FrequencyHistory(retention: retention);

  final int slot;
  final ImuAnalysisSettings settings;
  final FrequencyHistory history;
  final points = <RawImuHistoryPoint>[];
  final adcPoints = ListQueue<AdcHistoryPoint>();
  final heatMapSample = ValueNotifier<AdcSample?>(null);
  Timer? heatMapTimer;
  StreamSubscription<RawImuHistoryPoint?>? rawSubscription;
  StreamSubscription<AdcHistoryPoint?>? adcSubscription;
  DateTime? lastArrival;
  DateTime? lastAdcArrival;
  RawImuHistoryPoint? lastLoggedSample;
  AdcHistoryPoint? lastLoggedAdc;
  ImuFrequencyAnalysis? analysis;
  ImuFrequencyAnalysis? adcAnalysis;
  ImuFrequencyAnalysis? fusedAnalysis;
  var adcSeen = false;
  var adcEpoch = 0;
  var gapLogged = false;
  var streamEnded = false;
  int get adcChannel => settings._adcChannel;
  int get activeChannels =>
      adcPoints.isEmpty ? 8 : adcPoints.last.sample.activeChannelCount;
  int? get adcHighThreshold =>
      settings._adcHighThresholds.containsKey(adcChannel)
          ? settings._adcHighThresholds[adcChannel]
          : 50;

  void dispose() {
    heatMapTimer?.cancel();
    rawSubscription?.cancel();
    adcSubscription?.cancel();
    heatMapSample.dispose();
  }
}

class _ImuAnalysisPageState extends State<ImuAnalysisPage> {
  static const _staleAfter = Duration(seconds: 3);
  static const _retention = Duration(seconds: 12);
  static const _maxSamples = 4096;

  late final _settings = widget.settings ?? ImuAnalysisSettings();
  late final _main = _GloveAnalysis(
      widget.gloveSlot ?? 0, _settings, _settings._historyRetention);
  late final _peer = _GloveAnalysis(
      1,
      widget.peer?.settings ?? ImuAnalysisSettings(),
      _settings._historyRetention);
  List<_GloveAnalysis> get _gloves => [_main, if (widget.peer != null) _peer];
  final _recordedFrequency = <int, List<FrequencyHistoryPoint>>{};
  int get _recordedCount =>
      _recordedFrequency.values.fold(0, (total, rows) => total + rows.length);
  Set<int> _activeRecordingSlots = {};
  DateTime? _recordingStartedAt;
  Timer? _recordingTimer;
  bool _recording = false;
  bool _saving = false;
  late final _lowerMin =
      TextEditingController(text: _settings._bands[0].minHz.toString());
  late final _lowerMax =
      TextEditingController(text: _settings._bands[0].maxHz.toString());
  late final _upperMin =
      TextEditingController(text: _settings._bands[1].minHz.toString());
  late final _upperMax =
      TextEditingController(text: _settings._bands[1].maxHz.toString());
  Timer? _timer;
  String? _bandError;
  DateTime _now() => widget.clock?.call() ?? DateTime.now();

  @override
  void initState() {
    super.initState();
    _listen(_main, widget.samples);
    _listenAdc(_main, widget.adcSamples);
    if (widget.peer case final peer?) {
      _listen(_peer, peer.samples);
      _listenAdc(_peer, peer.adcSamples);
    }
    _timer = Timer.periodic(
        const Duration(seconds: 1), (_) => _update(recordHistory: true));
  }

  @override
  void didUpdateWidget(covariant ImuAnalysisPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    _replaceStreams(_main, oldWidget.samples, widget.samples,
        oldWidget.adcSamples, widget.adcSamples);
    if (oldWidget.peer != null || widget.peer != null) {
      _replaceStreams(_peer, oldWidget.peer?.samples, widget.peer?.samples,
          oldWidget.peer?.adcSamples, widget.peer?.adcSamples);
    }
  }

  void _replaceStreams(
    _GloveAnalysis glove,
    Stream<RawImuHistoryPoint?>? oldRaw,
    Stream<RawImuHistoryPoint?>? raw,
    Stream<AdcHistoryPoint?>? oldAdc,
    Stream<AdcHistoryPoint?>? adc,
  ) {
    if (oldRaw != raw) {
      glove.rawSubscription?.cancel();
      _reset(glove);
      _listen(glove, raw);
    }
    if (oldAdc != adc) {
      glove.adcSubscription?.cancel();
      _clearAdc(glove);
      _listenAdc(glove, adc);
    }
  }

  void _listenAdc(_GloveAnalysis glove, Stream<AdcHistoryPoint?>? samples) {
    glove.adcSubscription = samples?.listen((point) {
      if (!mounted) return;
      if (point == null) {
        setState(() => _clearAdc(glove));
        return;
      }
      glove.adcSeen = true;
      glove.lastAdcArrival = _now();
      glove.adcPoints.addLast(point);
      final cutoff = point.receivedAt.subtract(_retention);
      while (glove.adcPoints.length > _maxSamples ||
          glove.adcPoints.first.receivedAt.isBefore(cutoff)) {
        glove.adcPoints.removeFirst();
      }
      // Keep the map responsive to taps without rerunning frequency analysis
      // or rebuilding the rest of the page for each row of a BLE batch.
      glove.heatMapTimer ??= Timer(const Duration(milliseconds: 50), () {
        glove.heatMapTimer = null;
        if (mounted &&
            glove.adcPoints.isNotEmpty &&
            _fresh(glove.lastAdcArrival, _now())) {
          glove.heatMapSample.value = glove.adcPoints.last.sample;
        }
      });
    }, onDone: () => _adcEnded(glove), onError: (Object _) => _adcEnded(glove));
  }

  void _adcEnded(_GloveAnalysis glove) {
    if (mounted) setState(() => _clearAdc(glove));
  }

  void _clearAdc(_GloveAnalysis glove) {
    glove.heatMapTimer?.cancel();
    glove.heatMapTimer = null;
    glove.heatMapSample.value = null;
    glove.adcPoints.clear();
    glove.lastAdcArrival = null;
    glove.adcAnalysis = null;
    glove.fusedAnalysis = null;
    glove.adcEpoch++;
  }

  void _listen(_GloveAnalysis glove, Stream<RawImuHistoryPoint?>? samples) {
    glove.rawSubscription = samples?.listen((point) {
      if (!mounted) return;
      if (point == null) {
        setState(() => _reset(glove));
        return;
      }
      glove.streamEnded = false;
      glove.lastArrival = _now();
      glove.points.add(point);
      final cutoff = point.receivedAt.subtract(_retention);
      glove.points.removeWhere((p) => p.receivedAt.isBefore(cutoff));
      if (glove.points.length > _maxSamples) {
        glove.points.removeRange(0, glove.points.length - _maxSamples);
      }
    }, onDone: () {
      if (mounted) {
        setState(() {
          _reset(glove);
          glove.streamEnded = true;
        });
      }
    }, onError: (Object error) {
      if (mounted) {
        setState(() {
          _reset(glove);
          glove.streamEnded = true;
        });
      }
    });
  }

  void _reset(_GloveAnalysis glove) {
    if (_recording && _activeRecordingSlots.contains(glove.slot)) {
      // A missing peer must not interrupt recording from the other glove.
      if (glove.lastArrival != null || glove.lastAdcArrival != null) {
        _appendGap(glove, 'Connection ended.');
      }
      final now = _now();
      final otherGloveIsRecording = _gloves.any((other) =>
          other != glove &&
          _activeRecordingSlots.contains(other.slot) &&
          _hasFreshData(other, now));
      if (!otherGloveIsRecording) {
        _recordingTimer?.cancel();
        _recording = false;
      }
    }
    glove.points.clear();
    _clearAdc(glove);
    glove.adcSeen = false;
    glove.history.clear();
    glove.lastLoggedSample = null;
    glove.lastLoggedAdc = null;
    glove.gapLogged = false;
    glove.lastArrival = null;
    glove.analysis = null;
    glove.streamEnded = false;
  }

  void _update({bool recordHistory = false}) {
    if (!mounted) return;
    final now = _now();
    setState(() {
      for (final glove in _gloves) {
        _updateGlove(glove, now, recordHistory: recordHistory);
      }
    });
  }

  void _updateGlove(_GloveAnalysis glove, DateTime now,
      {required bool recordHistory}) {
    final imuFresh = _fresh(glove.lastArrival, now);
    final adcFresh = _fresh(glove.lastAdcArrival, now);
    if (!imuFresh) glove.points.clear();
    if (!adcFresh && glove.adcPoints.isNotEmpty) {
      glove.adcPoints.clear();
      glove.heatMapSample.value = null;
      glove.adcEpoch++;
    }
    final latestImu =
        imuFresh && glove.points.isNotEmpty ? glove.points.last : null;
    final latestAdc =
        adcFresh && glove.adcPoints.isNotEmpty ? glove.adcPoints.last : null;
    final analysis = latestImu == null
        ? null
        : ImuFrequencyAnalyzer.analyze(
            glove.points,
            bands: _settings._bands,
            sensor: _settings._sensor,
            percussionBandIndex: 0,
          );
    final adcResults = latestAdc == null
        ? null
        : AdcFrequencyAnalyzer.analyze(
            glove.adcPoints.toList(growable: false), glove.points,
            bands: _settings._bands,
            sensor: _settings._sensor,
            channel: glove.adcChannel,
            highThreshold: glove.adcHighThreshold);
    glove.analysis = analysis;
    glove.adcAnalysis = adcResults?.adc;
    glove.fusedAnalysis = adcResults?.fused;
    if (recordHistory &&
        (!identical(glove.lastLoggedSample, latestImu) ||
            !identical(glove.lastLoggedAdc, latestAdc))) {
      final rawStopped = glove.lastLoggedSample != null && latestImu == null;
      glove.lastLoggedSample = latestImu;
      glove.lastLoggedAdc = latestAdc;
      glove.gapLogged = false;
      if (latestImu == null && latestAdc == null) {
        _appendGap(
            glove, rawStopped ? 'Raw IMU data stopped.' : 'ADC data stopped.');
      } else {
        _appendFrequency(
            glove,
            FrequencyHistoryPoint(
              timestamp: now,
              sensor: _settings._sensor,
              analysis: analysis ??
                  _unavailable(_settings._bands, 'Raw IMU data unavailable.'),
              adc: glove.adcSeen
                  ? glove.adcAnalysis ??
                      _unavailable(
                          [_settings._bands.first], 'ADC data unavailable.')
                  : null,
              fused: glove.adcSeen
                  ? glove.fusedAnalysis ??
                      _unavailable(_settings._bands, 'ADC data unavailable.')
                  : null,
              adcChannel: glove.adcChannel,
              adcEpoch: glove.adcEpoch,
              adcHighThreshold: glove.adcHighThreshold,
            ));
      }
    }
    glove.history.prune(now);
  }

  bool _fresh(DateTime? arrival, DateTime now) =>
      arrival != null && now.difference(arrival) < _staleAfter;

  void _appendFrequency(_GloveAnalysis glove, FrequencyHistoryPoint point) {
    // A wall-clock correction starts a new display segment instead of
    // connecting estimates whose timestamps went backwards.
    if (glove.history.points.isNotEmpty &&
        point.timestamp.isBefore(glove.history.points.last.timestamp)) {
      glove.history.clear();
    }
    glove.history.add(point);
    if (_recording && _activeRecordingSlots.contains(glove.slot)) {
      (_recordedFrequency[glove.slot] ??= []).add(point);
    }
  }

  void _appendGap(_GloveAnalysis glove, String reason) {
    if (glove.gapLogged) return;
    glove.gapLogged = true;
    _appendFrequency(
        glove,
        FrequencyHistoryPoint(
          timestamp: _now(),
          sensor: _settings._sensor,
          analysis: _unavailable(_settings._bands, reason),
          adc: glove.adcSeen
              ? _unavailable([_settings._bands.first], reason)
              : null,
          fused: glove.adcSeen ? _unavailable(_settings._bands, reason) : null,
          adcChannel: glove.adcChannel,
          adcEpoch: glove.adcEpoch,
          adcHighThreshold: glove.adcHighThreshold,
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
      for (final glove in _gloves) {
        glove.lastLoggedSample = null;
        glove.lastLoggedAdc = null;
      }
    });
    _update();
  }

  void _startRecording() {
    if (_recording) return;
    _recordingTimer?.cancel();
    setState(() {
      _recordedFrequency.clear();
      _activeRecordingSlots = {for (final glove in _selectedGloves) glove.slot};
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
        _recordedFrequency, _recordingStartedAt!, 'imu_frequency');
  }

  Iterable<_GloveAnalysis> get _selectedGloves => _gloves.where((glove) =>
      widget.peer == null || _settings._recordingSlots.contains(glove.slot));

  Future<void> _saveBuffer() async {
    final now = _now();
    final points = <int, List<FrequencyHistoryPoint>>{};
    for (final glove in _selectedGloves) {
      glove.history.prune(now);
      if (glove.history.points.isNotEmpty) {
        points[glove.slot] = List.of(glove.history.points);
      }
    }
    if (points.isEmpty) return;
    final startedAt = points.values
        .map((rows) => rows.first.timestamp)
        .reduce((a, b) => a.isBefore(b) ? a : b);
    await _saveFrequencyCsv(points, startedAt, 'imu_frequency_buffer');
  }

  Future<void> _saveFrequencyCsv(Map<int, List<FrequencyHistoryPoint>> points,
      DateTime startedAt, String prefix) async {
    if (_saving) return;
    setState(() => _saving = true);
    final csv = widget.peer == null
        ? frequencyRecordingCsv(points[_main.slot] ?? [],
            startedAt: startedAt,
            gloveSlot: widget.gloveSlot,
            deviceId: widget.deviceId)
        : frequencyRecordingCsvForGloves(points,
            startedAt: startedAt, deviceId: widget.deviceId);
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
    _recordingTimer?.cancel();
    _main.dispose();
    _peer.dispose();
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

  Widget _liveSignal(
    _GloveAnalysis glove, {
    required bool hasArrival,
    required bool stale,
    required ImuFrequencyAnalysis? analysis,
  }) {
    final status = switch ((glove.streamEnded, hasArrival, stale, analysis)) {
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
      title:
          widget.peer == null ? 'Live signal' : '${_gloveLabel(glove)} signal',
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
      ],
    );
  }

  String _gloveLabel(_GloveAnalysis glove) =>
      glove.slot == 0 ? 'Main glove' : 'Second glove';

  bool _hasAdc(_GloveAnalysis glove) =>
      (identical(glove, _main) ? widget.adcSamples : widget.peer?.adcSamples) !=
      null;

  bool _hasFreshData(_GloveAnalysis glove, DateTime now) =>
      _fresh(glove.lastArrival, now) || _fresh(glove.lastAdcArrival, now);

  Widget _gloveHeading(String label) => Semantics(
        header: true,
        child: Text(label, style: Theme.of(context).textTheme.titleMedium),
      );

  Widget _heatMaps() {
    final gloves = _gloves;
    return _AnalysisSection(
      title: 'Glove heat maps',
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 12,
          runSpacing: 4,
          children: [
            Text(_settings._showBackOfHands ? 'Back view' : 'Palm view'),
            OutlinedButton.icon(
              onPressed: _showHeatMapOptions,
              icon: const Icon(Icons.tune),
              label: const Text('Heat map options'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        _ControlGrid(
          minWidth: 275,
          maxColumns: gloves.length,
          children: [
            for (final glove
                in _settings._reverseHeatMapOrder ? gloves.reversed : gloves)
              _heatMap(glove),
          ],
        ),
      ],
    );
  }

  Future<void> _showHeatMapOptions() async {
    var back = _settings._showBackOfHands;
    var reverse = _settings._reverseHeatMapOrder;
    var swap = _settings._swapGloveHands;
    final hasPeer = widget.peer != null;
    final apply = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setOption) => AlertDialog(
          title: const Text('Heat map options'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Show back of hands'),
                value: back,
                onChanged: (value) => setOption(() => back = value),
              ),
              if (hasPeer) ...[
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Reverse panel order'),
                  subtitle: const Text('Change which glove appears first.'),
                  value: reverse,
                  onChanged: (value) => setOption(() => reverse = value),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Swap glove hands'),
                  subtitle: const Text(
                      'Exchange the Host and Slave hand assignments.'),
                  value: swap,
                  onChanged: (value) => setOption(() => swap = value),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Apply'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || apply != true) return;
    setState(() {
      _settings._showBackOfHands = back;
      _settings._reverseHeatMapOrder = reverse;
      _settings._swapGloveHands = swap;
    });
  }

  Widget _heatMap(_GloveAnalysis glove) {
    final isHost = glove.slot == 0;
    final hand =
        isHost != _settings._swapGloveHands ? GloveHand.right : GloveHand.left;
    final role = isHost ? 'Host' : 'Slave';
    final side = hand == GloveHand.right ? 'Right hand' : 'Left hand';
    final label = '$role glove · $side';
    return Column(
      key: ValueKey('heat-map-${glove.slot}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.peer != null) ...[
          _gloveHeading(label),
          const SizedBox(height: 8),
        ],
        ValueListenableBuilder<AdcSample?>(
          valueListenable: glove.heatMapSample,
          builder: (_, sample, __) => Semantics(
            container: true,
            explicitChildNodes: true,
            label: '$label heat map',
            child: AdcGloveHeatMap(
              sample: sample,
              hand: hand,
              showBack: _settings._showBackOfHands,
            ),
          ),
        ),
      ],
    );
  }

  Widget _frequencyResults(DateTime now) => _AnalysisSection(
        title: 'Frequency estimates',
        children: [
          if (widget.peer != null) ...[
            Semantics(
              header: true,
              child: Text('Combined glove estimates',
                  style: Theme.of(context).textTheme.titleMedium),
            ),
            const SizedBox(height: 8),
            _ControlGrid(
              minWidth: 190,
              maxColumns: 3,
              children: [
                _combinedEstimate(FrequencySeries.adcPercussion, now),
                _combinedEstimate(FrequencySeries.fusedPercussion, now),
                _combinedEstimate(FrequencySeries.fusedVibration, now),
              ],
            ),
            const SizedBox(height: 16),
          ],
          const Text(
              'A peak may reflect noise or a harmonic. Verify against a reference measurement.'),
          const SizedBox(height: 12),
          _ControlGrid(
            minWidth: 275,
            maxColumns: _gloves.length,
            children: [for (final glove in _gloves) _gloveReadouts(glove, now)],
          ),
        ],
      );

  Widget _combinedEstimate(FrequencySeries series, DateTime now) {
    final fused = series != FrequencySeries.adcPercussion;
    final average = series == FrequencySeries.fusedVibration;
    double? rate(_GloveAnalysis glove) {
      if (!_fresh(glove.lastAdcArrival, now) ||
          (fused && !_fresh(glove.lastArrival, now))) {
        return null;
      }
      final analysis = fused ? glove.fusedAnalysis : glove.adcAnalysis;
      if (analysis == null ||
          analysis.error != null ||
          analysis.bands.length <= series.bandIndex) {
        return null;
      }
      return analysis.bands[series.bandIndex].peakHz;
    }

    final mainRate = rate(_main);
    final peerRate = rate(_peer);
    final label = switch (series) {
      FrequencySeries.adcPercussion => 'Combined ADC percussion',
      FrequencySeries.fusedPercussion => 'Combined fused percussion',
      _ => 'Average fused vibration',
    };
    final combined = mainRate == null || peerRate == null
        ? null
        : (mainRate + peerRate) / (average ? 2 : 1);
    return _readoutCard(
      ValueKey(label),
      label,
      titleLines: 2,
      detail: average ? 'Mean of both gloves' : 'Sum of both gloves',
      peak: combined,
      explanation: combined == null
          ? 'Waiting for valid estimates from both gloves.'
          : average
              ? 'Average of the fused vibration frequencies'
              : 'Total percussion cadence',
    );
  }

  Widget _gloveReadouts(_GloveAnalysis glove, DateTime now) {
    final showAdc = _hasAdc(glove);
    final adcFresh = _fresh(glove.lastAdcArrival, now);
    final imu = _fresh(glove.lastArrival, now) ? glove.analysis : null;
    final adc = adcFresh ? glove.adcAnalysis : null;
    final fused = imu != null && adcFresh ? glove.fusedAnalysis : null;
    String key(String key) => identical(glove, _main) ? key : '$key-peer';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.peer != null) ...[
          _gloveHeading(_gloveLabel(glove)),
          const SizedBox(height: 8),
        ],
        _ControlGrid(
          minWidth: showAdc ? 188 : 254,
          maxColumns: showAdc ? 3 : 2,
          children: [
            _frequencyResult(FrequencySeries.percussion, imu,
                key: key('frequency-result-0')),
            _frequencyResult(FrequencySeries.vibration, imu,
                key: key('frequency-result-1')),
            if (showAdc)
              _frequencyResult(FrequencySeries.adcPercussion, adc,
                  key: key('frequency-result-adcPercussion'),
                  waiting: 'Waiting for ADC samples.'),
          ],
        ),
        if (showAdc) ...[
          const SizedBox(height: 16),
          SizedBox(width: 230, child: _adcChannelSelect(glove)),
          const SizedBox(height: 12),
          _ControlGrid(
            minWidth: 215,
            maxColumns: 2,
            children: [
              for (final series in [
                FrequencySeries.fusedPercussion,
                FrequencySeries.fusedVibration
              ])
                _frequencyResult(series, fused,
                    key: key('frequency-result-${series.name}'),
                    waiting: 'Waiting for both ADC and IMU samples.'),
            ],
          ),
          const SizedBox(height: 8),
          _vibrationGateButton(glove),
        ],
      ],
    );
  }

  Widget _vibrationGateButton(_GloveAnalysis glove) {
    final label = switch (glove.adcHighThreshold) {
      final threshold? => 'Vibration gate: ≥ $threshold counts',
      null => 'Vibration gate: Automatic',
    };
    return OutlinedButton(
      onPressed: () => _selectVibrationGate(glove),
      child: Text(
        label,
        semanticsLabel:
            widget.peer == null ? label : '${_gloveLabel(glove)}. $label',
      ),
    );
  }

  Widget _adcChannelSelect(_GloveAnalysis glove) {
    final activeCount = glove.activeChannels;
    return _OptionSelect(
      label: identical(glove, _main)
          ? 'ADC analysis channel'
          : 'Second glove ADC channel',
      value: glove.settings._adcChannel,
      options: {for (var i = 0; i < 8; i++) i: 'Channel ${i + 1}'},
      disabledValues: {for (var i = activeCount; i < 8; i++) i},
      onChanged: (channel) {
        if (channel == null || channel == glove.settings._adcChannel) return;
        glove.settings._adcChannel = channel;
        glove.lastLoggedAdc = null;
        _update();
      },
    );
  }

  Future<void> _selectVibrationGate(_GloveAnalysis glove) async {
    final channel = glove.settings._adcChannel;
    var input = glove.adcHighThreshold?.toString() ?? '';
    String? error;
    final result = await showDialog<({int? threshold})>(
      context: context,
      builder: (context) => StatefulBuilder(builder: (context, updateDialog) {
        final latest =
            glove.adcPoints.isEmpty ? null : glove.adcPoints.last.sample;
        return AlertDialog(
          title: Text(widget.peer == null
              ? 'Vibration gate · Channel ${channel + 1}'
              : '${_gloveLabel(glove)} vibration gate · Channel ${channel + 1}'),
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
        result.threshold == glove.adcHighThreshold) {
      return;
    }
    glove.settings._adcHighThresholds[channel] = result.threshold;
    glove.lastLoggedAdc = null;
    _update();
  }

  Widget _frequencyResult(
      FrequencySeries series, ImuFrequencyAnalysis? analysis,
      {String? key, String waiting = 'Waiting for reliable samples.'}) {
    final index = series.bandIndex;
    final result = analysis != null && index < analysis.bands.length
        ? analysis.bands[index]
        : null;
    final band = result?.band ?? _settings._bands[index];
    final peak = result?.peakHz;
    final explanation = peak == null
        ? result?.unavailableReason ?? analysis?.error ?? waiting
        : switch (series) {
            FrequencySeries.adcPercussion ||
            FrequencySeries.fusedPercussion =>
              'Typical tap cadence',
            _ => 'Candidate estimate',
          };
    return _readoutCard(
        ValueKey(key ?? 'frequency-result-${series.name}'), series.label,
        detail: '${band.minHz}–${band.maxHz} Hz',
        peak: peak,
        explanation: explanation);
  }

  Widget _readoutCard(Key key, String title,
      {required String detail,
      required double? peak,
      required String explanation,
      int titleLines = 1}) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final scaler = MediaQuery.textScalerOf(context);
    final largeText = scaler.scale(14) >= 21;
    final labelStyle = theme.textTheme.titleSmall!;
    final detailStyle = theme.textTheme.bodySmall!;
    final peakStyle = theme.textTheme.headlineMedium!.copyWith(
      fontWeight: FontWeight.bold,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Container(
      key: key,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _ReadoutLine(title,
              style: labelStyle, lines: largeText ? 2 : titleLines),
          _ReadoutLine(detail, style: detailStyle),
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
            'The Nyquist limit is half the observed sample rate. Motion above it can appear at lower frequencies unless filtered before sampling.'),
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

  Widget _historySection(DateTime now) {
    final scheme = Theme.of(context).colorScheme;
    final historyCount = _selectedGloves.fold<int>(
        0, (total, glove) => total + glove.history.points.length);
    final maximumHz = widget.peer == null
        ? null
        : sharedFrequencyHistoryMaximum(
            _gloves.map((glove) => glove.history.points),
            visiblePeriod: _settings._chartPeriod,
            selected: _settings._selectedSeries,
            now: now,
          );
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
              if (_gloves.any(_hasAdc) ||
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
              value: _settings._historyRetention.inMinutes,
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
                    for (final glove in _gloves) {
                      glove.history.setRetention(retention, now);
                    }
                  });
                }
              },
            ),
          ],
        ),
        const SizedBox(height: 12),
        _ControlGrid(
          minWidth: 300,
          maxColumns: _gloves.length,
          children: [
            for (final glove in _gloves)
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (widget.peer != null) ...[
                    _gloveHeading(_gloveLabel(glove)),
                    const SizedBox(height: 8),
                  ],
                  FrequencyHistoryChart(
                    key: ValueKey('frequency-history-${glove.slot}'),
                    history: glove.history.points,
                    visiblePeriod: _settings._chartPeriod,
                    selected: _settings._selectedSeries,
                    now: now,
                    maximumHz: maximumHz,
                  ),
                ],
              ),
          ],
        ),
        if (widget.peer != null) ...[
          const SizedBox(height: 12),
          const Text('Include in recording and CSV export'),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final glove in _gloves)
                FilterChip(
                  label: Text(_gloveLabel(glove)),
                  selected: _settings._recordingSlots.contains(glove.slot),
                  onSelected: _recording || _saving
                      ? null
                      : (selected) => setState(() {
                            if (selected) {
                              _settings._recordingSlots.add(glove.slot);
                            } else {
                              _settings._recordingSlots.remove(glove.slot);
                            }
                          }),
                ),
            ],
          ),
        ],
        const SizedBox(height: 12),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            onPressed:
                historyCount == 0 || _saving || _recording ? null : _saveBuffer,
            icon: const Icon(Icons.download),
            label: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text('Save buffer CSV ($historyCount estimates)'),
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
          Text('Recording $_recordedCount estimates…'),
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
    final deviceStatus = widget.deviceStatus;
    final now = _now();
    final theme = Theme.of(context);
    final titleSize = theme.textTheme.titleLarge?.fontSize ?? 22;
    final scaledTitle = MediaQuery.textScalerOf(context).scale(titleSize);
    final toolbarHeight = (kToolbarHeight + (scaledTitle - titleSize) * 3)
        .clamp(kToolbarHeight, 84.0);

    return PopScope(
      canPop: !_recording,
      child: Scaffold(
        appBar: AppBar(
          title: const AppBarVersionTitle(title: 'IMU frequency analysis'),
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
                        widget.peer == null
                            ? '${widget.gloveLabel ?? 'Single glove'} · live sensors'
                            : 'Glove analysis',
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
                                for (final glove in _gloves) {
                                  glove.lastLoggedSample = null;
                                }
                              });
                              _update();
                            },
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  _ControlGrid(
                    minWidth: 275,
                    maxColumns: _gloves.length,
                    children: [
                      for (final glove in _gloves)
                        _liveSignal(glove,
                            hasArrival: glove.lastArrival != null,
                            stale: glove.lastArrival != null &&
                                !_fresh(glove.lastArrival, now),
                            analysis: _fresh(glove.lastArrival, now)
                                ? glove.analysis
                                : null),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (_gloves.any(_hasAdc)) ...[
                    _heatMaps(),
                    const SizedBox(height: 12),
                  ],
                  _frequencyResults(now),
                  const SizedBox(height: 12),
                  _bandSettings(),
                  const SizedBox(height: 12),
                  _historySection(now),
                  const SizedBox(height: 12),
                  _recordingSection(
                    canRecord: !_saving &&
                        _selectedGloves
                            .any((glove) => _hasFreshData(glove, now)),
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
