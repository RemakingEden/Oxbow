import 'package:rewilding_app/captures/capture_record.dart';

CapturePosition position(
  DateTime measuredAt, {
  double accuracy = 5,
  double latitude = 54,
  double longitude = -2,
}) => CapturePosition(
  latitude: latitude,
  longitude: longitude,
  accuracy: accuracy,
  measuredAt: measuredAt,
);

CaptureIntent intent({
  String id = '11111111-1111-4111-8111-111111111111',
  String projectId = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  String baseUrl = 'https://meadow.example',
  CaptureOrientation orientation = CaptureOrientation.portraitUp,
  String? reviewId,
  String? descriptionMarkdown,
}) => CaptureIntent(
  id: id,
  spotId: 'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
  projectId: projectId,
  projectName: 'Meadow',
  baseUrl: baseUrl,
  spotName: 'Old oak',
  descriptionMarkdown: descriptionMarkdown,
  capturedAt: DateTime.utc(2026, 11, 1, 12),
  timezoneOffsetMinutes: 0,
  position: position(DateTime.utc(2026, 11, 1, 12)),
  settings: CaptureSettings(cameraName: 'rear-0', orientation: orientation),
  cacheInventory: const [],
  reviewId: reviewId,
);
