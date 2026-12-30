import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'package:desk_console/utils/color_utils.dart';

/// A single data series rendered inside [SparklineChart].
@immutable
class SparklineSeries {
  const SparklineSeries({
    required this.values,
    required this.color,
    this.fillArea = true,
    this.strokeWidth = 2.0,
  });

  final List<double> values;
  final Color color;
  final bool fillArea;
  final double strokeWidth;
}

/// Lightweight 60-second rolling sparkline built with Flutter [CustomPainter].
///
/// Zero third-party chart libraries and zero `BackdropFilter` blur passes.
/// Wrapped in [RepaintBoundary] so 1Hz telemetry updates repaint only the
/// sparkline rect.
class SparklineChart extends StatelessWidget {
  const SparklineChart({
    super.key,
    required this.series,
    this.maxSamples = 60,
    this.minValue = 0.0,
    this.maxValue,
    this.minAutoCeiling = 1.0,
  });

  final List<SparklineSeries> series;
  final int maxSamples;
  final double minValue;
  final double? maxValue;
  final double minAutoCeiling;

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: CustomPaint(
        painter: _SparklinePainter(
          series: series,
          maxSamples: maxSamples,
          minValue: minValue,
          maxValue: maxValue,
          minAutoCeiling: minAutoCeiling,
        ),
        child: const SizedBox.expand(),
      ),
    );
  }
}

class _SparklinePainter extends CustomPainter {
  _SparklinePainter({
    required this.series,
    required this.maxSamples,
    required this.minValue,
    required this.maxValue,
    required this.minAutoCeiling,
  });

  final List<SparklineSeries> series;
  final int maxSamples;
  final double minValue;
  final double? maxValue;
  final double minAutoCeiling;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 2 || size.height <= 2) {
      return;
    }

    const topPadding = 4.0;
    const bottomPadding = 3.0;
    final usableHeight = math.max(1.0, size.height - topPadding - bottomPadding);

    // Subtle horizontal reference gridlines (25%, 50%, 75%).
    final gridPaint = Paint()
      ..color = ColorUtils.withAlphaFactor(Colors.white, 0.07)
      ..strokeWidth = 1.0;
    for (final fraction in const <double>[0.25, 0.5, 0.75]) {
      final y = topPadding + usableHeight * fraction;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }

    // Determine Y-axis ceiling.
    double ceiling;
    if (maxValue != null) {
      ceiling = maxValue!;
    } else {
      var observedMax = minAutoCeiling;
      for (final s in series) {
        for (final v in s.values) {
          if (v.isFinite && v > observedMax) {
            observedMax = v;
          }
        }
      }
      ceiling = observedMax * 1.12;
    }
    final range = math.max(0.0001, ceiling - minValue);

    final slotDenominator = math.max(1, maxSamples - 1);

    for (final s in series) {
      if (s.values.isEmpty) {
        continue;
      }

      final values = s.values;
      final count = values.length;
      final startSlot = math.max(0, maxSamples - count);
      final points = <Offset>[];

      for (var i = 0; i < count; i++) {
        final raw = values[i].isFinite ? values[i] : minValue;
        final normalized = ((raw - minValue) / range).clamp(0.0, 1.0);
        final x = count == 1
            ? size.width
            : ((startSlot + i) / slotDenominator) * size.width;
        final y = topPadding + usableHeight * (1.0 - normalized);
        points.add(Offset(x, y));
      }

      if (points.length == 1) {
        final dot = points.first;
        canvas.drawCircle(
          dot,
          3.2,
          Paint()..color = s.color,
        );
        continue;
      }

      final linePath = Path()..moveTo(points.first.dx, points.first.dy);
      for (var i = 1; i < points.length; i++) {
        linePath.lineTo(points[i].dx, points[i].dy);
      }

      if (s.fillArea) {
        final fillPath = Path.from(linePath)
          ..lineTo(points.last.dx, size.height)
          ..lineTo(points.first.dx, size.height)
          ..close();

        final fillPaint = Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: <Color>[
              ColorUtils.withAlphaFactor(s.color, 0.28),
              ColorUtils.withAlphaFactor(s.color, 0.02),
            ],
          ).createShader(Offset.zero & size);
        canvas.drawPath(fillPath, fillPaint);
      }

      final strokePaint = Paint()
        ..color = s.color
        ..style = PaintingStyle.stroke
        ..strokeWidth = s.strokeWidth
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
      canvas.drawPath(linePath, strokePaint);

      // Luminous dot at the latest sample.
      final latest = points.last;
      canvas.drawCircle(
        latest,
        4.5,
        Paint()..color = ColorUtils.withAlphaFactor(s.color, 0.30),
      );
      canvas.drawCircle(
        latest,
        2.4,
        Paint()..color = s.color,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _SparklinePainter oldDelegate) {
    if (oldDelegate.maxSamples != maxSamples ||
        oldDelegate.minValue != minValue ||
        oldDelegate.maxValue != maxValue ||
        oldDelegate.series.length != series.length) {
      return true;
    }
    for (var i = 0; i < series.length; i++) {
      final a = oldDelegate.series[i];
      final b = series[i];
      if (a.color != b.color ||
          a.fillArea != b.fillArea ||
          a.strokeWidth != b.strokeWidth ||
          a.values.length != b.values.length) {
        return true;
      }
      for (var j = 0; j < a.values.length; j++) {
        if (a.values[j] != b.values[j]) {
          return true;
        }
      }
    }
    return false;
  }
}
