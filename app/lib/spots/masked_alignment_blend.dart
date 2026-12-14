import 'dart:ui' as ui;

import 'package:flutter/material.dart';

class MaskedAlignmentBlend extends StatelessWidget {
  const MaskedAlignmentBlend({
    super.key,
    required this.earlier,
    required this.later,
    required this.fraction,
    this.fit = BoxFit.contain,
  });

  final ui.Image earlier;
  final ui.Image later;
  final double fraction;
  final BoxFit fit;

  @override
  Widget build(BuildContext context) => CustomPaint(
    key: const ValueKey('masked-alignment-blend'),
    painter: _MaskAwarePainter(earlier, later, fraction, fit),
    child: const SizedBox.expand(),
  );
}

class _MaskAwarePainter extends CustomPainter {
  _MaskAwarePainter(this.earlier, this.later, this.fraction, this.fit);

  final ui.Image earlier;
  final ui.Image later;
  final double fraction;
  final BoxFit fit;

  void _drawFitted(Canvas canvas, Size size, ui.Image image, Paint paint) {
    final imageSize = Size(image.width.toDouble(), image.height.toDouble());
    final fitted = applyBoxFit(fit, imageSize, size);
    final source = Alignment.center.inscribe(
      fitted.source,
      Offset.zero & imageSize,
    );
    final destination = Alignment.center.inscribe(
      fitted.destination,
      Offset.zero & size,
    );
    canvas.drawImageRect(image, source, destination, paint);
  }

  void _applyMask(Canvas canvas, Size size, ui.Image image) {
    canvas.saveLayer(Offset.zero & size, Paint()..blendMode = BlendMode.dstIn);
    _drawFitted(canvas, size, image, Paint());
    canvas.restore();
  }

  @override
  void paint(Canvas canvas, Size size) {
    canvas.saveLayer(Offset.zero & size, Paint());
    _drawFitted(canvas, size, earlier, Paint());
    _drawFitted(
      canvas,
      size,
      later,
      Paint()..color = Colors.white.withValues(alpha: fraction),
    );
    _applyMask(canvas, size, earlier);
    _applyMask(canvas, size, later);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _MaskAwarePainter oldDelegate) =>
      earlier != oldDelegate.earlier ||
      later != oldDelegate.later ||
      fraction != oldDelegate.fraction ||
      fit != oldDelegate.fit;
}
