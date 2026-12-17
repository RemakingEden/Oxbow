import 'package:crypto/crypto.dart';

import '../api_contract_limits.dart';
import '../captures/capture_record.dart';
import 'shared_spot.dart';

class PublishedObservation {
  const PublishedObservation._(
    this.observationId,
    this.capturedAt,
    this.receivedAt,
    this.image, [
    this.contributorId,
  ]);
  final String observationId;
  final String? contributorId;
  final String capturedAt;
  final String receivedAt;
  final ImageFacts image;
  factory PublishedObservation.fromLocalCapture(CaptureRecord record) {
    final intent = record.intent;
    final image = record.image;
    if (intent == null || image == null) {
      throw ArgumentError.value(
        record.id,
        'record',
        'Missing local photo facts',
      );
    }
    final timestamp = intent.capturedAt.toUtc().toIso8601String();
    return PublishedObservation._(record.id, timestamp, timestamp, image);
  }
  factory PublishedObservation.fromJson(Map<String, dynamic> json) {
    final observationId = json['observationId'];
    final image = json['image'];
    if (observationId is! String ||
        !isCaptureId(observationId) ||
        !validSpotTimestamp(json['capturedAt']) ||
        !validSpotTimestamp(json['receivedAt']) ||
        image is! Map<String, dynamic> ||
        image['checksum'] is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(image['checksum'] as String) ||
        image['length'] is! int ||
        (image['length'] as int) < 5 ||
        (image['length'] as int) > maxImageBytes ||
        image['mediaType'] != 'image/jpeg') {
      throw const SpotReadFailure(SpotFailureKind.malformed);
    }
    return PublishedObservation._(
      observationId,
      json['capturedAt'] as String,
      json['receivedAt'] as String,
      ImageFacts.fromJson(image),
      readContributorId(json['contributorId']),
    );
  }
  Map<String, Object> toJson() => {
    'observationId': observationId,
    'capturedAt': capturedAt,
    'receivedAt': receivedAt,
    'image': image.toJson(),
    'contributorId': ?contributorId,
  };
  bool matchesReference(PublishedSpot spot) =>
      observationId == spot.observationId &&
      capturedAt == spot.capturedAt &&
      image.matches(spot.image);
}

int compareObservations(
  PublishedObservation first,
  PublishedObservation second,
) {
  final timeComparison = DateTime.parse(first.capturedAt)
      .compareTo(DateTime.parse(second.capturedAt));
  return timeComparison == 0
      ? first.observationId.compareTo(second.observationId)
      : timeComparison;
}

bool publishedImageMatches(List<int> bytes, ImageFacts image) =>
    bytes.length == image.length &&
    bytes.length >= 5 &&
    bytes[0] == 255 &&
    bytes[1] == 216 &&
    bytes[2] == 255 &&
    bytes[bytes.length - 2] == 255 &&
    bytes.last == 217 &&
    sha256.convert(bytes).toString() == image.checksum;
