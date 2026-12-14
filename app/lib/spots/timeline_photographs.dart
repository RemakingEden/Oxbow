import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import 'shared_spot.dart';

class TimelinePhotograph {
  TimelinePhotograph._(
    this.file,
    this.aspectRatio,
    this.decoded,
    this._release,
  );
  final File file;
  final double aspectRatio;
  final ui.Image decoded;
  final void Function() _release;

  bool _disposed = false;
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    decoded.dispose();
    _release();
  }

  static Future<TimelinePhotograph> open(File file) {
    final result = Completer<TimelinePhotograph>();
    final stream = FileImage(file).resolve(ImageConfiguration.empty);
    late ImageStreamListener listener;
    var released = false;
    void release() {
      if (released) return;
      released = true;
      stream.removeListener(listener);
    }

    listener = ImageStreamListener(
      (info, synchronousCall) {
        try {
          if (!result.isCompleted) {
            result.complete(
              TimelinePhotograph._(
                file,
                info.image.width / info.image.height,
                info.image.clone(),
                release,
              ),
            );
          }
        } finally {
          info.dispose();
        }
      },
      onError: (Object error, StackTrace? stack) {
        release();
        if (!result.isCompleted) {
          result.completeError(
            const SpotReadFailure(SpotFailureKind.malformed),
          );
        }
      },
    );
    try {
      stream.addListener(listener);
    } catch (_) {
      release();
      if (!result.isCompleted) {
        result.completeError(const SpotReadFailure(SpotFailureKind.malformed));
      }
    }
    return result.future;
  }
}
