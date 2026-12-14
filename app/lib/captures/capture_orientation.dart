import 'capture_record.dart';

class CaptureOrientationReading {
  const CaptureOrientationReading({
    required this.x,
    required this.y,
    required this.measuredAt,
  });
  final double x;
  final double y;
  final DateTime measuredAt;
}

class PhysicalCaptureOrientation {
  CaptureOrientation? _orientation;
  DateTime? _measuredAt;

  void update(CaptureOrientationReading reading) {
    if (!reading.x.isFinite || !reading.y.isFinite) return;
    final x = reading.x.abs();
    final y = reading.y.abs();
    if (x >= 4 && x > y * 1.2) {
      _orientation = reading.x > 0
          ? CaptureOrientation.landscapeLeft
          : CaptureOrientation.landscapeRight;
    } else if (y >= 4 && y > x * 1.2) {
      _orientation = reading.y > 0
          ? CaptureOrientation.portraitUp
          : CaptureOrientation.portraitDown;
    }
    if (_orientation != null) _measuredAt = reading.measuredAt;
  }

  CaptureOrientation? current(DateTime now) {
    final timestamp = _measuredAt;
    if (timestamp == null) return null;
    final age = now.difference(timestamp);
    return age >= const Duration(milliseconds: -250) &&
            age <= const Duration(seconds: 2)
        ? _orientation
        : null;
  }
}
