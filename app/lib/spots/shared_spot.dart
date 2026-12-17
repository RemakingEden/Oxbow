import 'package:crypto/crypto.dart';

import '../api_contract_limits.dart';
import '../captures/capture_record.dart';
import '../captures/capture_upload.dart';
import '../projects/project.dart';

enum SpotFailureKind {
  unavailable,
  identity,
  unsupported,
  malformed,
  storage,
  cancelled,
  conflict,
  access,
  contributorBlocked,
  expired,
}

class SpotReadFailure implements Exception {
  const SpotReadFailure(this.kind);
  final SpotFailureKind kind;
  String get message => switch (kind) {
    SpotFailureKind.unavailable => 'Could not refresh this project. Saved spots and references are still available.',
    SpotFailureKind.identity => 'Project identity or address changed. Check its connection before refreshing spots.',
    SpotFailureKind.unsupported =>
      'This project backend needs an update to share spots on the map.',
    SpotFailureKind.malformed => 'This project returned invalid or changed spot data. Previously saved spots were kept.',
    SpotFailureKind.storage => 'Could not read or save shared spots on this phone. Check storage and retry.',
    SpotFailureKind.cancelled => 'Spot request interrupted. Retry when ready.',
    SpotFailureKind.conflict =>
      'This description changed elsewhere. Reopen it before saving.',
    SpotFailureKind.contributorBlocked => contributorBlockedMessage,
    SpotFailureKind.access =>
      'Administrator access is no longer valid. Check Projects and try again.',
    SpotFailureKind.expired => 'This spot can no longer be restored. Refresh the project to see its current state.',
  };
}

String spotScope(Project project) => project.connectionScope;
bool validSpotTimestamp(Object? value) {
  if (value is! String ||
      !RegExp(r'^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d{1,6})?Z$')
          .hasMatch(value)) {
    return false;
  }
  final date = DateTime.tryParse(value);
  return date != null &&
      date.toUtc().toIso8601String().substring(0, 19) == value.substring(0, 19);
}

String? readContributorId(Object? value) {
  if (value == null) return null;
  if (value is! String || !RegExp(r'^[a-f0-9]{64}$').hasMatch(value)) {
    throw const SpotReadFailure(SpotFailureKind.malformed);
  }
  return value;
}

class PublishedSpot {
  const PublishedSpot._({
    required this.spotId,
    required this.observationId,
    this.contributorId,
    required this.name,
    required this.latitude,
    required this.longitude,
    required this.capturedAt,
    required this.image,
  });
  final String spotId;
  final String? contributorId;
  final String observationId;
  final String name;
  final String capturedAt;
  final double latitude;
  final double longitude;
  final ImageFacts image;
  factory PublishedSpot.fromJson(Map<String, dynamic> json) {
    final spotId = json['spotId'];
    final observationId = json['observationId'];
    final name = json['name'];
    final position = json['position'];
    final image = json['image'];
    if (spotId is! String ||
        !isCaptureId(spotId) ||
        observationId is! String ||
        !isCaptureId(observationId) ||
        name is! String ||
        name.trim().isEmpty ||
        name.length > maxSpotNameLength ||
        position is! Map<String, dynamic> ||
        image is! Map<String, dynamic> ||
        !validSpotTimestamp(json['capturedAt'])) {
      throw const SpotReadFailure(SpotFailureKind.malformed);
    }
    final latitude = position['latitude'];
    final longitude = position['longitude'];
    final checksum = image['checksum'];
    final length = image['length'];
    if (latitude is! num ||
        !latitude.isFinite ||
        latitude.abs() > 90 ||
        longitude is! num ||
        !longitude.isFinite ||
        longitude.abs() > 180 ||
        checksum is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(checksum) ||
        length is! int ||
        length < 5 ||
        length > maxImageBytes ||
        image['mediaType'] != 'image/jpeg') {
      throw const SpotReadFailure(SpotFailureKind.malformed);
    }
    return PublishedSpot._(
      spotId: spotId,
      observationId: observationId,
      contributorId: readContributorId(json['contributorId']),
      name: name,
      latitude: latitude.toDouble(),
      longitude: longitude.toDouble(),
      capturedAt: json['capturedAt'] as String,
      image: ImageFacts.fromJson(image),
    );
  }
  Map<String, Object> toJson() => {
    'spotId': spotId,
    'observationId': observationId,
    'name': name,
    'position': {'latitude': latitude, 'longitude': longitude},
    'capturedAt': capturedAt,
    'image': image.toJson(),
    'contributorId': ?contributorId,
  };
}

class ScopedSpot {
  const ScopedSpot(this.project, this.spot);
  final Project project;
  final PublishedSpot spot;
  String get key => '${spotScope(project)}|${spot.spotId}';
}

bool referenceMatches(List<int> bytes, PublishedSpot spot) =>
    bytes.length == spot.image.length &&
    bytes.length >= 5 &&
    bytes[0] == 255 &&
    bytes[1] == 216 &&
    bytes[2] == 255 &&
    bytes[bytes.length - 2] == 255 &&
    bytes.last == 217 &&
    sha256.convert(bytes).toString() == spot.image.checksum;
