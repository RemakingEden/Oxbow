import 'dart:math' as math;

import 'package:flutter/widgets.dart';

Offset mapVisibleFocusPoint(Offset tap, Size viewport, Size preview) {
  if (viewport.isEmpty || preview.isEmpty) return const Offset(0.5, 0.5);
  final scale = math.max(
    viewport.width / preview.width,
    viewport.height / preview.height,
  );
  final renderedWidth = preview.width * scale;
  final renderedHeight = preview.height * scale;
  final cropLeft = (renderedWidth - viewport.width) / 2;
  final cropTop = (renderedHeight - viewport.height) / 2;
  return Offset(
    ((tap.dx + cropLeft) / renderedWidth).clamp(0.0, 1.0),
    ((tap.dy + cropTop) / renderedHeight).clamp(0.0, 1.0),
  );
}
