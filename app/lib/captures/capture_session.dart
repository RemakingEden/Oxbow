import '../projects/project.dart';
import 'capture_camera.dart';
import 'capture_record.dart';
import 'capture_repository.dart';
import 'repeat_capture.dart';

Future<String> saveCameraCapture({
  required CaptureCamera camera,
  required CaptureRepository repository,
  required Project project,
  required String spotName,
  String? descriptionMarkdown,
  required CapturePosition? position,
  required RepeatCaptureTarget? repeatTarget,
  required void Function(String observationId) onIntentPrepared,
  void Function(String sourcePath)? onPhotoTaken,
}) async {
  final settings = await camera.prepare();
  repeatTarget?.validateOrientation(settings.orientation);
  final cameraCacheInventory = await repository.files.cameraSources();
  final capturedAt = DateTime.now();
  if (repeatTarget == null) {
    if (position != null) {
      try {
        position.validateReading(capturedAt);
      } on CaptureFailure {
        position = null;
      }
    }
  } else {
    position = usableRepeatPosition(position);
  }

  final intent = CaptureIntent(
    id: captureId(),
    spotId: repeatTarget?.spotId ?? captureId(),
    projectId: project.installationId,
    projectName: project.name,
    baseUrl: project.baseUrl,
    spotName: spotName,
    descriptionMarkdown: repeatTarget == null ? descriptionMarkdown : null,
    capturedAt: capturedAt.toUtc(),
    timezoneOffsetMinutes: capturedAt.timeZoneOffset.inMinutes,
    position: position,
    settings: settings,
    cacheInventory: cameraCacheInventory,
    reference: repeatTarget?.reference,
    awaitingLocation: repeatTarget == null,
    reviewId: captureId(),
    reviewReferencePath: repeatTarget?.file.path,
    uploadImagePolicy: project.uploadImage,
  );
  await repository.prepare(intent);
  onIntentPrepared(intent.id);
  final sourcePath = await camera.takePicture();
  onPhotoTaken?.call(sourcePath);
  await repository.save(intent.id, sourcePath);
  return intent.id;
}
