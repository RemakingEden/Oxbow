import 'dart:io';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:latlong2/latlong.dart';

import '../api_contract_limits.dart';
import '../projects/project.dart';
import 'capture_record.dart';

class RepeatCaptureTarget {
  const RepeatCaptureTarget._({
    required this.project,
    required this.spotId,
    required this.name,
    required this.reference,
    required this.file,
    required this.aspectRatio,
  });
  final Project project;
  final String spotId, name;
  final CaptureReference reference;
  final File file;
  final double aspectRatio;
  String? get orientationLabel => aspectRatio == 1
      ? null
      : aspectRatio > 1
      ? 'landscape'
      : 'portrait';

  bool matchesOrientation(CaptureOrientation? orientation) {
    if (orientationLabel == null) return true;
    if (orientation == null) return false;
    final landscape =
        orientation == CaptureOrientation.landscapeLeft ||
        orientation == CaptureOrientation.landscapeRight;
    return landscape == (aspectRatio > 1);
  }

  void validateOrientation(CaptureOrientation orientation) {
    if (!matchesOrientation(orientation)) {
      throw CaptureFailure(
        'Turn your phone to $orientationLabel to match the reference photograph.',
      );
    }
  }

  static Future<RepeatCaptureTarget> open({
    required Project project,
    required String spotId,
    required String name,
    required CaptureReference reference,
    required File file,
    required ImageFacts image,
  }) async {
    try {
      if (!isCaptureId(spotId) ||
          await FileSystemEntity.type(file.path, followLinks: false) !=
              FileSystemEntityType.file ||
          await file.length() != image.length ||
          image.length > maxImageBytes) {
        throw const FormatException();
      }
      final bytes = await file.readAsBytes();
      if (bytes.length != image.length ||
          sha256.convert(bytes).toString() != image.checksum) {
        throw const FormatException();
      }
      final codec = await ui.instantiateImageCodec(bytes);
      late double ratio;
      try {
        final frame = await codec.getNextFrame();
        try {
          ratio = frame.image.width / frame.image.height;
        } finally {
          frame.image.dispose();
        }
      } finally {
        codec.dispose();
      }
      return RepeatCaptureTarget._(
        project: project,
        spotId: spotId,
        name: name,
        reference: reference,
        file: file,
        aspectRatio: ratio,
      );
    } catch (_) {
      throw const CaptureFailure(
        'The reference photograph could not be verified. Reopen or retry its reference before taking another photo.',
      );
    }
  }
}

CapturePosition? usableRepeatPosition(CapturePosition? position) {
  if (position == null) return null;
  try {
    position.validate(DateTime.now());
    return position;
  } catch (_) {
    return null;
  }
}

double repeatDistance(CapturePosition position, CaptureReference reference) =>
    const Distance().as(
      LengthUnit.Meter,
      LatLng(position.latitude, position.longitude),
      LatLng(reference.latitude, reference.longitude),
    );
