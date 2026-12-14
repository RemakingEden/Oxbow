import 'package:flutter_test/flutter_test.dart';
import 'package:rewilding_app/captures/capture_orientation.dart';
import 'package:rewilding_app/captures/capture_record.dart';

void main() {
  final now = DateTime.utc(2026, 11, 2);
  test(
    'physical orientation handles both landscape sides with portrait UI lock',
    () {
      final tracker = PhysicalCaptureOrientation();
      for (final entry in [
        (9.8, 0.0, CaptureOrientation.landscapeLeft),
        (-9.8, 0.0, CaptureOrientation.landscapeRight),
        (0.0, 9.8, CaptureOrientation.portraitUp),
        (0.0, -9.8, CaptureOrientation.portraitDown),
      ]) {
        tracker.update(
          CaptureOrientationReading(x: entry.$1, y: entry.$2, measuredAt: now),
        );
        expect(tracker.current(now), entry.$3);
      }
    },
  );
  test(
    'flat invalid and stale sensor readings do not invent an orientation',
    () {
      final tracker = PhysicalCaptureOrientation();
      tracker.update(CaptureOrientationReading(x: 0, y: 0, measuredAt: now));
      expect(tracker.current(now), isNull);
      tracker.update(
        CaptureOrientationReading(x: double.nan, y: 0, measuredAt: now),
      );
      expect(tracker.current(now), isNull);
      tracker.update(CaptureOrientationReading(x: 9.8, y: 0, measuredAt: now));
      expect(tracker.current(now.add(const Duration(seconds: 3))), isNull);
    },
  );
}
