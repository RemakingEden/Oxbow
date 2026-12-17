import 'dart:math';

import '../api_contract_limits.dart';
import '../projects/project.dart';
import 'capture_upload.dart';
import 'upload_image.dart';

class CaptureFailure implements Exception {
  const CaptureFailure(this.message);
  final String message;
  @override
  String toString() => message;
}

String captureId() {
  final random = Random.secure();
  return uuidV4FromBytes(List<int>.generate(16, (_) => random.nextInt(256)));
}

String uuidV4FromBytes(List<int> randomBytes) {
  final bytes = randomBytes.sublist(0, 16);
  bytes[6] = (bytes[6] & 15) | 64;
  bytes[8] = (bytes[8] & 63) | 128;
  final hex = bytes
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}

bool isCaptureId(String value) => RegExp(
  r'^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$',
).hasMatch(value);

enum CaptureOrientation {
  portraitUp,
  portraitDown,
  landscapeLeft,
  landscapeRight,
}

enum CaptureState {
  capturing,
  saving,
  awaitingLocation,
  review,
  discarded,
  complete,
  attention,
  recovered,
}

class CapturePosition {
  const CapturePosition({
    required this.latitude,
    required this.longitude,
    required this.accuracy,
    required this.measuredAt,
  });
  final double latitude;
  final double longitude;
  final double accuracy;
  final DateTime measuredAt;

  void validate(DateTime now) {
    validateReading(now);
    if (accuracy > maxFirstCaptureAccuracyMetres) {
      throw CaptureFailure(
        'Location accuracy is ${accuracy.round()} metres. Wait for 25 metres or better and retry.',
      );
    }
  }

  void validateReading(DateTime now) {
    if (!latitude.isFinite ||
        latitude.abs() > 90 ||
        !longitude.isFinite ||
        longitude.abs() > 180 ||
        !accuracy.isFinite ||
        accuracy < 0) {
      throw const CaptureFailure(
        'The location reading is invalid. Retry location.',
      );
    }
    final age = now.difference(measuredAt);
    if (age > maxLocationAge || age < -maxFutureLocationOffset) {
      throw const CaptureFailure(
        'A fresh location reading is required. Retry location.',
      );
    }
  }

  Map<String, Object?> toJson() => {
    'latitude': latitude,
    'longitude': longitude,
    'accuracy': accuracy,
    'measuredAt': measuredAt.toUtc().toIso8601String(),
  };
  factory CapturePosition.fromJson(Map<String, dynamic> json) =>
      CapturePosition(
        latitude: (json['latitude'] as num).toDouble(),
        longitude: (json['longitude'] as num).toDouble(),
        accuracy: (json['accuracy'] as num).toDouble(),
        measuredAt: DateTime.parse(json['measuredAt'] as String),
      );
}

enum CaptureOrientationSource { sensor, cameraUi }

class CaptureSettings {
  const CaptureSettings({
    required this.cameraName,
    required this.orientation,
    this.orientationSource = CaptureOrientationSource.cameraUi,
  });
  final String cameraName;
  final CaptureOrientation orientation;
  final CaptureOrientationSource orientationSource;
  Map<String, Object?> toJson() => {
    'cameraName': cameraName,
    'lensDirection': 'back',
    'zoom': 1.0,
    'orientation': orientation.name,
    'orientationSource': orientationSource.name,
  };
  factory CaptureSettings.fromJson(Map<String, dynamic> json) =>
      CaptureSettings(
        cameraName: json['cameraName'] as String,
        orientationSource: CaptureOrientationSource.values.byName(
          json['orientationSource'] as String? ?? 'cameraUi',
        ),
        orientation: CaptureOrientation.values.byName(
          json['orientation'] as String,
        ),
      );
}

class CaptureReference {
  CaptureReference({
    required this.observationId,
    required this.latitude,
    required this.longitude,
  }) {
    if (!isCaptureId(observationId) ||
        !latitude.isFinite ||
        latitude.abs() > 90 ||
        !longitude.isFinite ||
        longitude.abs() > 180) {
      throw const CaptureFailure(
        'The reference spot is invalid. Reopen it before capturing.',
      );
    }
  }
  final String observationId;
  final double latitude, longitude;
  Map<String, Object> toJson() => {
    'referenceObservationId': observationId,
    'spotPosition': {'latitude': latitude, 'longitude': longitude},
  };
}

class CaptureIntent {
  CaptureIntent({
    required this.id,
    required this.spotId,
    required this.projectId,
    required this.projectName,
    required this.baseUrl,
    required String spotName,
    this.descriptionMarkdown,
    required this.capturedAt,
    required this.timezoneOffsetMinutes,
    required this.position,
    required this.settings,
    required List<String> cacheInventory,
    this.reference,
    this.awaitingLocation = false,
    this.spotLatitude,
    this.spotLongitude,
    this.spotPositionSelection,
    this.spotGps,
    this.reviewId,
    this.reviewReferencePath,
    this.uploadImagePolicy,
  }) : spotName = spotName.trim(),
       cacheInventory = List.unmodifiable(cacheInventory) {
    if (!isCaptureId(id) ||
        !isCaptureId(spotId) ||
        !isCaptureId(projectId) ||
        this.spotName.isEmpty ||
        this.spotName.length > maxSpotNameLength ||
        (descriptionMarkdown != null &&
            (reference != null ||
                descriptionMarkdown!.length > maxSpotDescriptionLength)) ||
        (reviewId != null && !isCaptureId(reviewId!))) {
      throw const CaptureFailure(
        'Enter a spot name between 1 and 200 characters.',
      );
    }
    if (reference == null && position == null && !awaitingLocation) {
      throw const CaptureFailure('New spots require a capture position.');
    }
    if ((spotLatitude == null) != (spotLongitude == null) ||
        (spotLatitude != null &&
            (!spotLatitude!.isFinite ||
                spotLatitude!.abs() > 90 ||
                !spotLongitude!.isFinite ||
                spotLongitude!.abs() > 180)) ||
        (spotLatitude == null) != (spotPositionSelection == null)) {
      throw const CaptureFailure('The chosen spot location is invalid.');
    }
    if (spotPositionSelection != null &&
        !['accurateGps', 'userConfirmed'].contains(spotPositionSelection)) {
      throw const CaptureFailure('The chosen spot location is invalid.');
    }
    if ((spotPositionSelection == 'accurateGps') != (spotGps != null) ||
        (spotLatitude != null && reference != null)) {
      throw const CaptureFailure('The chosen spot location is invalid.');
    }
  }
  final String id;
  final String spotId;
  final String projectId;
  final String projectName;
  final String baseUrl;
  final String spotName;
  final String? descriptionMarkdown;
  final DateTime capturedAt;
  final int timezoneOffsetMinutes;
  final CapturePosition? position;
  final CaptureReference? reference;
  final bool awaitingLocation;
  final double? spotLatitude, spotLongitude;
  final String? spotPositionSelection;
  final CapturePosition? spotGps;
  final String? reviewId;
  final String? reviewReferencePath;
  final UploadImagePolicy? uploadImagePolicy;
  bool get isRepeat => reference != null;
  final CaptureSettings settings;
  final List<String> cacheInventory;

  Map<String, Object?> toJson() => {
    'id': id,
    'spotId': spotId,
    'projectId': projectId,
    'projectName': projectName,
    'baseUrl': baseUrl,
    'spotName': spotName,
    if (descriptionMarkdown != null) 'descriptionMarkdown': descriptionMarkdown,
    'capturedAt': capturedAt.toUtc().toIso8601String(),
    'timezoneOffsetMinutes': timezoneOffsetMinutes,
    'position': position?.toJson(),
    'settings': settings.toJson(),
    'cacheInventory': cacheInventory,
    'heading': null,
    'tilt': null,
    'sensorStatus': 'not_collected_in_this_story',
    if (awaitingLocation) 'awaitingLocation': true,
    if (reviewId != null) 'reviewId': reviewId,
    if (reviewReferencePath != null) 'reviewReferencePath': reviewReferencePath,
    if (uploadImagePolicy != null)
      'uploadImagePolicy': uploadImagePolicy!.toJson(),
    if (spotLatitude != null) ...{
      'spotPosition': {'latitude': spotLatitude, 'longitude': spotLongitude},
      'spotPositionSelection': spotPositionSelection,
      if (spotGps != null) 'spotGps': spotGps!.toJson(),
    },
    if (reference != null) ...{
      'kind': 'repeat',
      ...reference!.toJson(),
      'locationStatus': position == null ? 'unavailable' : 'available',
    },
  };
  factory CaptureIntent.fromJson(Map<String, dynamic> json) {
    if (json['kind'] != null && json['kind'] != 'repeat') {
      throw const CaptureFailure(
        'The capture kind is invalid. Existing files were retained.',
      );
    }
    return CaptureIntent(
      id: json['id'] as String,
      spotId: json['spotId'] as String,
      projectId: json['projectId'] as String,
      projectName: json['projectName'] as String,
      baseUrl: json['baseUrl'] as String,
      spotName: json['spotName'] as String,
      descriptionMarkdown: json['descriptionMarkdown'] as String?,
      capturedAt: DateTime.parse(json['capturedAt'] as String),
      timezoneOffsetMinutes: json['timezoneOffsetMinutes'] as int,
      position: json['position'] == null
          ? null
          : CapturePosition.fromJson(json['position'] as Map<String, dynamic>),
      reference: json['kind'] == 'repeat'
          ? CaptureReference(
              observationId: json['referenceObservationId'] as String,
              latitude: (json['spotPosition']['latitude'] as num).toDouble(),
              longitude: (json['spotPosition']['longitude'] as num).toDouble(),
            )
          : null,
      awaitingLocation: json['awaitingLocation'] == true,
      spotLatitude: json['kind'] == 'repeat' || json['spotPosition'] == null
          ? null
          : (json['spotPosition']['latitude'] as num).toDouble(),
      spotLongitude: json['kind'] == 'repeat' || json['spotPosition'] == null
          ? null
          : (json['spotPosition']['longitude'] as num).toDouble(),
      spotPositionSelection: json['spotPositionSelection'] as String?,
      spotGps: json['spotGps'] == null
          ? null
          : CapturePosition.fromJson(json['spotGps'] as Map<String, dynamic>),
      reviewId: json['reviewId'] as String?,
      reviewReferencePath: json['reviewReferencePath'] as String?,
      uploadImagePolicy: json['uploadImagePolicy'] == null
          ? null
          : UploadImagePolicy.fromJson(json['uploadImagePolicy']),
      settings: CaptureSettings.fromJson(
        json['settings'] as Map<String, dynamic>,
      ),
      cacheInventory: (json['cacheInventory'] as List).cast<String>(),
    );
  }
}

class ImageFacts {
  const ImageFacts({
    required this.checksum,
    required this.length,
    required this.mediaType,
  });
  final String checksum;
  final int length;
  final String mediaType;
  Map<String, Object?> toJson() => {
    'checksum': checksum,
    'length': length,
    'mediaType': mediaType,
  };
  factory ImageFacts.fromJson(Map<String, dynamic> json) => ImageFacts(
    checksum: json['checksum'] as String,
    length: json['length'] as int,
    mediaType: json['mediaType'] as String,
  );
  bool matches(ImageFacts other) =>
      checksum == other.checksum &&
      length == other.length &&
      mediaType == other.mediaType;
}

class CaptureRecord {
  const CaptureRecord({
    required this.id,
    required this.state,
    this.intent,
    this.sourcePath,
    this.image,
    this.relativePath,
    this.error,
    this.viewQuarterTurns = 0,
    this.upload,
    this.uploadImage,
    this.isCorrupt = false,
  });
  final String id;
  final CaptureState state;
  final CaptureIntent? intent;
  final String? sourcePath;
  final ImageFacts? image;
  final String? relativePath;
  final String? error;
  final int viewQuarterTurns;
  final CaptureUpload? upload;
  final UploadImage? uploadImage;
  final bool isCorrupt;

  ImageFacts? get imageToSend =>
      uploadImage?.image ?? (intent?.uploadImagePolicy == null ? image : null);
  String? get pathToSend =>
      uploadImage?.relativePath ??
      (intent?.uploadImagePolicy == null ? relativePath : null);
}
