import 'package:flutter_test/flutter_test.dart';
import 'package:rewilding_app/captures/capture_record.dart';

void main() {
  test('externally supplied IDs are lowercase UUIDv4', () {
    expect(isCaptureId(captureId()), isTrue);
    expect(isCaptureId('123e4567-e89b-12d3-a456-426614174000'), isFalse);
    expect(isCaptureId('123e4567-e89b-42d3-7456-426614174000'), isFalse);
    expect(isCaptureId(captureId().toUpperCase()), isFalse);
    expect(isCaptureId('../originals/example.jpg'), isFalse);
  });
}
