import 'dart:io';

import 'package:flutter/services.dart';

import 'capture_record.dart';

abstract class CaptureGallery {
  Future<void> publish(String id, File original, ImageFacts image);
}

class AndroidCaptureGallery implements CaptureGallery {
  const AndroidCaptureGallery();

  static const _channel = MethodChannel(
    'org.rewilding.rewilding_app/capture_gallery',
  );

  @override
  Future<void> publish(String id, File original, ImageFacts image) async {
    if (!isCaptureId(id)) {
      throw const CaptureFailure('The capture identifier is invalid.');
    }
    try {
      await _channel.invokeMethod<void>('publish', {
        'id': id,
        'path': original.path,
        'checksum': image.checksum,
        'length': image.length,
        'mediaType': image.mediaType,
      });
    } on PlatformException {
      throw const CaptureFailure(
        'Could not copy the photograph to Pictures/Oxbow. The original is safe in the app.',
      );
    }
  }
}
