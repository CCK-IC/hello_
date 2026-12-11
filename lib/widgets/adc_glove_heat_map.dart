import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../models/adc_history.dart';

const _maxCount = 4095;
const _midCount = 63; // log(1 + 63) is half of log(1 + 4095).
const _viewBoxSize = 100.0;
const _heatColors = [
  Color(0xFF440154),
  Color(0xFF3B528B),
  Color(0xFF21918C),
  Color(0xFF5EC962),
  Color(0xFFFDE725),
];

const _regions = [
  _GloveRegion('Thumb tip', Offset(92, 56)),
  _GloveRegion('Index fingertip', Offset(62, 11)),
  _GloveRegion('Middle fingertip', Offset(43, 8)),
  _GloveRegion('Ring fingertip', Offset(28, 17)),
  _GloveRegion('Little fingertip', Offset(10, 32)),
  _GloveRegion('Upper palm across the knuckles', Offset(42, 50), Size(30, 10)),
  _GloveRegion('Lower palm, little finger side', Offset(35, 78)),
  _GloveRegion('Lower palm, thumb side', Offset(59, 77)),
];

enum GloveHand { left, right }

/// Shows raw ADC counts on a glove viewed from either side.
/// Supply the latest fresh sample, or null when no fresh reading is available.
class AdcGloveHeatMap extends StatelessWidget {
  const AdcGloveHeatMap({
    super.key,
    required this.sample,
    this.hand = GloveHand.right,
    this.showBack = false,
  });

  final AdcSample? sample;
  final GloveHand hand;

  /// Projects the same palm-side sensor regions onto the back of the glove.
  final bool showBack;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final current = sample;
    final activeChannels = current?.activeChannelCount ?? 0;
    final counts = [
      for (var i = 0; i < _regions.length; i++)
        if (current != null && current.sampleValid && i < activeChannels)
          current.channels[i]
        else
          null,
    ];
    final status = switch (current) {
      null => 'No fresh ADC sample',
      AdcSample(sampleValid: false) => 'Invalid ADC sample',
      _ => 'Live ADC readings',
    };
    final labelStyle = theme.textTheme.bodySmall?.copyWith(
      color: scheme.onSurfaceVariant,
    );
    final scaler = MediaQuery.textScalerOf(context);
    const lineHeight = 1.4;
    final readingStyle =
        (theme.textTheme.bodyMedium ?? const TextStyle(fontSize: 14)).copyWith(
      height: lineHeight,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final statusStyle =
        (theme.textTheme.labelMedium ?? const TextStyle(fontSize: 12)).copyWith(
      height: lineHeight,
    );

    Widget fittedLine(
      String text,
      TextStyle style,
      AlignmentGeometry alignment,
    ) {
      return SizedBox(
        height: scaler.scale(style.fontSize ?? 14) * lineHeight,
        child: FittedBox(
          alignment: alignment,
          fit: BoxFit.scaleDown,
          child: Text(text, style: style, maxLines: 1, softWrap: false),
        ),
      );
    }

    Widget reading(int index) {
      final count = counts[index];
      final inactive = current != null && index >= activeChannels;
      final label = 'CH${index + 1}';
      final value = count?.toString() ?? (inactive ? 'Inactive' : '—');
      final spokenValue = switch (count) {
        int n => '$n ADC counts',
        _ when inactive => 'Inactive',
        _ => status,
      };
      return Semantics(
        label: 'Channel ${index + 1}, ${_regions[index].name}',
        value: spokenValue,
        excludeSemantics: true,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            textDirection: TextDirection.ltr,
            children: [
              Text(label, style: labelStyle, maxLines: 1, softWrap: false),
              const SizedBox(width: 8),
              Expanded(
                child: fittedLine(
                  value,
                  readingStyle.copyWith(
                    color: count == null ? scheme.onSurfaceVariant : null,
                  ),
                  Alignment.centerRight,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.surface,
        border: Border.all(color: scheme.outlineVariant),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Semantics(
              header: true,
              child: Text(
                'ADC glove heat map',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(height: 8),
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 300),
                child: AspectRatio(
                  aspectRatio: 1,
                  child: CustomPaint(
                    painter: _GlovePainter(
                      counts,
                      scheme,
                      readingStyle.fontFamily,
                      hand,
                      showBack,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            _AdcScale(labelStyle: labelStyle, outline: scheme.outline),
            const SizedBox(height: 8),
            fittedLine(status, statusStyle, AlignmentDirectional.centerStart),
            LayoutBuilder(
              builder: (context, constraints) {
                final fontSize = readingStyle.fontSize ?? 14;
                final textScale = scaler.scale(fontSize) / fontSize;
                final columns = constraints.maxWidth >= 220 * textScale ? 2 : 1;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < _regions.length; i += columns)
                      if (columns == 1)
                        reading(i)
                      else
                        Row(
                          textDirection: TextDirection.ltr,
                          children: [
                            Expanded(child: reading(i)),
                            const SizedBox(width: 20),
                            Expanded(child: reading(i + 1)),
                          ],
                        ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _AdcScale extends StatelessWidget {
  const _AdcScale({required this.labelStyle, required this.outline});

  final TextStyle? labelStyle;
  final Color outline;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'Logarithmic color scale, 0 to $_maxCount ADC counts, '
          'midpoint $_midCount counts',
      excludeSemantics: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('ADC counts · logarithmic color scale', style: labelStyle),
          const SizedBox(height: 4),
          Container(
            height: 8,
            decoration: BoxDecoration(
              border: Border.all(color: outline),
              borderRadius: BorderRadius.circular(4),
              gradient: const LinearGradient(colors: _heatColors),
            ),
          ),
          Center(child: Container(width: 1, height: 4, color: outline)),
          Row(
            textDirection: TextDirection.ltr,
            children: [
              Expanded(
                  child:
                      Text('0', style: labelStyle, textAlign: TextAlign.left)),
              Expanded(
                  child: Text('$_midCount',
                      style: labelStyle, textAlign: TextAlign.center)),
              Expanded(
                  child: Text('$_maxCount',
                      style: labelStyle, textAlign: TextAlign.right)),
            ],
          ),
        ],
      ),
    );
  }
}

class _GloveRegion {
  const _GloveRegion(this.name, this.center, [this.size = const Size(9, 9)]);

  final String name;
  final Offset center;
  final Size size;
}

class _GlovePainter extends CustomPainter {
  _GlovePainter(
    this.counts,
    this.scheme,
    this.fontFamily,
    this.hand,
    this.showBack,
  );

  final List<int?> counts;
  final ColorScheme scheme;
  final String? fontFamily;
  final GloveHand hand;
  final bool showBack;

  // A square 100-unit view box keeps centers on the attachment's normalized
  // positions and the sensor marks the same shape at every display width.
  static final _silhouette = Path()
    ..moveTo(29, 97)
    ..lineTo(29, 88)
    ..cubicTo(24, 81, 23, 69, 21, 60)
    ..cubicTo(20, 54, 17, 52, 13, 46)
    ..cubicTo(9, 40, 4, 35, 4.5, 31)
    ..cubicTo(5, 26, 10, 25, 13, 29)
    ..cubicTo(17, 35, 22, 41, 27, 46)
    ..quadraticBezierTo(30, 45, 29, 40)
    ..cubicTo(27, 32, 23, 22, 22.5, 16)
    ..cubicTo(22, 9, 30, 7, 32, 14)
    ..cubicTo(34, 21, 36, 32, 37.5, 40)
    ..quadraticBezierTo(39, 41, 39, 37)
    ..cubicTo(39, 27, 37.5, 15, 38, 8)
    ..cubicTo(38.5, 0, 46.5, -0.5, 47.5, 7)
    ..cubicTo(49, 16, 48.5, 31, 49, 39)
    ..quadraticBezierTo(51, 42, 53.5, 39)
    ..cubicTo(54.5, 31, 55, 23, 57, 14)
    ..cubicTo(58, 8, 59, 4.5, 63, 5)
    ..cubicTo(68, 5.5, 68, 11, 67, 18)
    ..cubicTo(66, 29, 62, 40, 62, 47)
    ..lineTo(62, 55)
    ..cubicTo(64, 59, 69, 64, 74, 62)
    ..cubicTo(80, 58, 86, 51, 92, 50)
    ..cubicTo(97, 49, 100, 53, 97.5, 57)
    ..cubicTo(95, 61, 88, 64, 83, 69)
    ..cubicTo(76, 76, 73, 83, 64, 89)
    ..quadraticBezierTo(61, 92, 60, 97)
    ..close();

  static final _cuff = Path()
    ..moveTo(28, 86)
    ..quadraticBezierTo(45, 92, 64, 89)
    ..moveTo(29, 92)
    ..quadraticBezierTo(44, 96, 61.5, 94);

  static final _palmDetails = Path.from(_cuff)
    ..moveTo(28, 63)
    ..quadraticBezierTo(40, 58, 53, 59)
    ..moveTo(47, 83)
    ..quadraticBezierTo(47, 67, 60, 61)
    ..moveTo(14, 42)
    ..lineTo(19, 39)
    ..moveTo(28, 31)
    ..lineTo(33, 29.5)
    ..moveTo(40.5, 28)
    ..lineTo(46.5, 28)
    ..moveTo(57.5, 28)
    ..lineTo(63, 29)
    ..moveTo(83, 61)
    ..lineTo(86, 65);

  static final _backDetails = Path.from(_cuff)
    ..moveTo(24, 54)
    ..quadraticBezierTo(26, 51, 29, 52)
    ..moveTo(30, 43)
    ..quadraticBezierTo(33, 41, 36, 43)
    ..moveTo(40, 42)
    ..quadraticBezierTo(44, 39, 48, 42)
    ..moveTo(53, 44)
    ..quadraticBezierTo(56, 42, 59, 44)
    ..moveTo(32, 58)
    ..quadraticBezierTo(39, 68, 44, 84)
    ..moveTo(45, 58)
    ..quadraticBezierTo(50, 71, 50, 85)
    ..moveTo(57, 56)
    ..quadraticBezierTo(62, 61, 64, 68)
    ..moveTo(73, 67)
    ..quadraticBezierTo(76, 67, 78, 70);

  static final _reflection = Matrix4.identity()
    ..setEntry(0, 0, -1)
    ..setEntry(0, 3, _viewBoxSize);
  static final _reflectedSilhouette = _silhouette.transform(
    _reflection.storage,
  );
  static final _reflectedPalmDetails = _palmDetails.transform(
    _reflection.storage,
  );
  static final _reflectedBackDetails = _backDetails.transform(
    _reflection.storage,
  );

  static Color _heatColor(int count) {
    final fraction =
        math.log(1 + count.clamp(0, _maxCount)) / math.log(1 + _maxCount);
    final position = fraction * (_heatColors.length - 1);
    return Color.lerp(
      _heatColors[position.floor()],
      _heatColors[position.ceil()],
      position - position.floor(),
    )!;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final reflected = (hand == GloveHand.left) != showBack;
    final silhouette = reflected ? _reflectedSilhouette : _silhouette;
    final details = switch ((showBack, reflected)) {
      (true, true) => _reflectedBackDetails,
      (true, false) => _backDetails,
      (false, true) => _reflectedPalmDetails,
      (false, false) => _palmDetails,
    };
    canvas.save();
    canvas.scale(size.width / _viewBoxSize);
    final fill = Paint()..color = scheme.surfaceContainerLow;
    final outline = Paint()
      ..color = scheme.outline
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.6;
    canvas.drawPath(silhouette, fill);
    canvas.drawPath(silhouette, outline);
    outline
      ..color = scheme.outlineVariant
      ..strokeCap = StrokeCap.round;
    canvas.drawPath(details, outline);

    outline.color = scheme.outline;
    for (var i = 0; i < _regions.length; i++) {
      final region = _regions[i];
      final count = counts[i];
      final center = reflected
          ? Offset(_viewBoxSize - region.center.dx, region.center.dy)
          : region.center;
      final rect = Rect.fromCenter(
        center: center,
        width: region.size.width,
        height: region.size.height,
      );
      final color =
          count == null ? scheme.surfaceContainerHighest : _heatColor(count);
      canvas.drawOval(rect, fill..color = color);
      canvas.drawOval(rect, outline);
      // At this luminance, black and white provide equal contrast.
      final foreground =
          color.computeLuminance() > 0.179 ? Colors.black : Colors.white;
      final number = TextPainter(
        text: TextSpan(
          text: '${i + 1}',
          style: TextStyle(
            color: foreground,
            fontFamily: fontFamily,
            fontSize: 5.4,
            fontWeight: FontWeight.w700,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      number.paint(canvas, center - number.size.center(Offset.zero));
      number.dispose();
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _GlovePainter oldDelegate) =>
      hand != oldDelegate.hand ||
      showBack != oldDelegate.showBack ||
      scheme != oldDelegate.scheme ||
      fontFamily != oldDelegate.fontFamily ||
      !listEquals(counts, oldDelegate.counts);
}
