import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart';
import 'package:sensors_plus/sensors_plus.dart';

import 'capture_orientation.dart';
import 'capture_focus.dart';

import 'capture_record.dart';

abstract class CaptureCamera {
  Future<void> initialize();
  ValueListenable<CaptureOrientation?> get orientationChanges;
  Widget preview({double? aspectRatio});
  Future<bool> focusAt(Offset visiblePoint, Size viewport);
  Future<CaptureSettings> prepare();
  Future<String> takePicture();
  Future<void> releaseOrientation();
  Future<void> close();
}

class CaptureSensorsPermissionDenied extends CaptureFailure {
  const CaptureSensorsPermissionDenied()
    : super(
        'Allow Sensors for Oxbow in app settings so the camera preview can follow phone rotation, then retry camera.',
      );
}

const _orientationSensorsChannel = MethodChannel(
  'org.rewilding.rewilding_app/orientation_sensors',
);

Future<bool> _requestOrientationSensors() async {
  if (!Platform.isAndroid) return true;
  try {
    return await _orientationSensorsChannel.invokeMethod<bool>('request') ??
        false;
  } on PlatformException {
    throw const CaptureFailure(
      'Could not check camera orientation access. Retry camera.',
    );
  }
}

class DeviceCaptureCamera implements CaptureCamera {
  DeviceCaptureCamera({
    Future<List<CameraDescription>> Function()? cameras,
    CameraController Function(CameraDescription)? createController,
    Stream<CaptureOrientationReading> Function()? orientationReadings,
    Future<bool> Function()? requestOrientationSensors,
  }) : _cameras = cameras ?? availableCameras,
       _requestSensors =
           requestOrientationSensors ?? _requestOrientationSensors,
       _orientationReadings =
           orientationReadings ??
           (() =>
               accelerometerEventStream(
                 samplingPeriod: SensorInterval.normalInterval,
               ).map(
                 (event) => CaptureOrientationReading(
                   x: event.x,
                   y: event.y,
                   measuredAt: event.timestamp,
                 ),
               )),
       _createController =
           createController ??
           ((description) => CameraController(
             description,
             ResolutionPreset.high,
             enableAudio: false,
             imageFormatGroup: ImageFormatGroup.jpeg,
           ));
  final Future<List<CameraDescription>> Function() _cameras;
  final Future<bool> Function() _requestSensors;
  final CameraController Function(CameraDescription) _createController;
  CameraController? _controller;
  final ValueNotifier<CaptureOrientation?> _orientation = ValueNotifier(null);
  @override
  ValueListenable<CaptureOrientation?> get orientationChanges => _orientation;
  int _revision = 0;
  Future<void>? _pendingCameraDisposal;
  final Stream<CaptureOrientationReading> Function() _orientationReadings;
  StreamSubscription<CaptureOrientationReading>? _orientationSubscription;
  Completer<void>? _firstOrientation;
  Timer? _orientationExpiry;
  PhysicalCaptureOrientation _physicalOrientation =
      PhysicalCaptureOrientation();

  Future<void> _stopOrientationTracking() async {
    final subscription = _orientationSubscription;
    final first = _firstOrientation;
    _orientationSubscription = null;
    _firstOrientation = null;
    _orientationExpiry?.cancel();
    _orientationExpiry = null;
    _physicalOrientation = PhysicalCaptureOrientation();
    _orientation.value = null;
    if (first != null && !first.isCompleted) first.complete();
    await subscription?.cancel();
  }

  Future<void> _disposeController(CameraController? controller) {
    if (controller == null) {
      return _pendingCameraDisposal?.catchError((Object _) {}) ??
          Future.value();
    }
    final disposing = controller.dispose();
    _pendingCameraDisposal = disposing;
    return disposing;
  }

  void _startOrientationTracking(int revision) {
    final first = Completer<void>();
    _firstOrientation = first;
    void received() {
      if (!first.isCompleted) first.complete();
    }

    try {
      _orientationSubscription = _orientationReadings().listen(
        (reading) {
          if (revision == _revision) {
            _physicalOrientation.update(reading);
            _orientation.value = _physicalOrientation.current(DateTime.now());
            _orientationExpiry?.cancel();
            _orientationExpiry = Timer(const Duration(seconds: 2), () {
              if (revision == _revision) _orientation.value = null;
            });
          }
          received();
        },
        onError: (Object _, StackTrace _) => received(),
        onDone: received,
        cancelOnError: true,
      );
    } catch (_) {
      received();
    }
  }

  @override
  Future<void> initialize() async {
    final revision = ++_revision;
    final previous = _controller;
    _controller = null;
    await Future.wait([
      _stopOrientationTracking(),
      _disposeController(previous),
    ]);
    CameraController? candidate;
    try {
      if (!await _requestSensors()) {
        throw const CaptureSensorsPermissionDenied();
      }
      if (revision != _revision) return;
      final descriptions = await _cameras();
      if (revision != _revision) return;
      final rear = descriptions.where(
        (camera) => camera.lensDirection == CameraLensDirection.back,
      );
      if (rear.isEmpty) {
        throw const CaptureFailure(
          'A rear camera is required to take a spot photograph.',
        );
      }
      candidate = _createController(rear.first);
      _controller = candidate;
      await candidate.initialize();
      if (revision != _revision || _controller != candidate) {
        await candidate.dispose();
        return;
      }
      await candidate.setZoomLevel(1);
      try {
        await candidate.setFocusMode(FocusMode.auto);
        await candidate.setFocusPoint(null);
      } on CameraException {
        // Fixed-focus cameras cannot honor these requests; keep the preview usable.
      }
      if (revision == _revision) {
        _startOrientationTracking(revision);
        await _firstOrientation?.future.timeout(
          const Duration(milliseconds: 500),
          onTimeout: () {},
        );
      }
    } catch (error) {
      if (identical(_controller, candidate)) _controller = null;
      try {
        await _disposeController(candidate);
      } catch (_) {
        // Report the camera failure; a later open or close retries disposal.
      }
      if (error is CameraException) {
        throw CaptureFailure(
          error.code.contains('Access')
              ? 'Camera permission is required. Allow it in app settings and retry.'
              : 'Could not open the camera. Retry after closing other camera apps.',
        );
      }
      rethrow;
    }
  }

  CameraController get _ready {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) {
      throw const CaptureFailure('The camera is not ready. Retry camera.');
    }
    return controller;
  }

  @override
  Widget preview({double? aspectRatio}) {
    final controller = _ready;
    if (aspectRatio == null) return CameraPreview(controller);
    return ValueListenableBuilder<CameraValue>(
      valueListenable: controller,
      builder: (context, value, _) {
        final orientation =
            value.previewPauseOrientation ??
            value.lockedCaptureOrientation ??
            value.deviceOrientation;
        final landscape = [
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ].contains(orientation);
        final size = value.previewSize ?? const Size(1, 1);
        return AspectRatio(
          aspectRatio: aspectRatio,
          child: ClipRect(
            child: FittedBox(
              fit: BoxFit.cover,
              child: SizedBox(
                width: landscape ? size.width : size.height,
                height: landscape ? size.height : size.width,
                child: CameraPreview(controller),
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  Future<bool> focusAt(Offset visiblePoint, Size viewport) async {
    final controller = _ready;
    final value = controller.value;
    final previewSize = value.previewSize;
    if (previewSize == null) return false;
    final orientation =
        value.previewPauseOrientation ??
        value.lockedCaptureOrientation ??
        value.deviceOrientation;
    final landscape = [
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ].contains(orientation);
    final orientedSize = landscape
        ? previewSize
        : Size(previewSize.height, previewSize.width);
    try {
      await controller.setFocusPoint(
        mapVisibleFocusPoint(visiblePoint, viewport, orientedSize),
      );
      return controller == _controller;
    } on CameraException {
      return false;
    }
  }

  @override
  Future<CaptureSettings> prepare() async {
    final controller = _ready;
    if (controller != _controller) {
      throw const CaptureFailure('The camera was interrupted. Retry camera.');
    }
    final physical = _physicalOrientation.current(DateTime.now());
    final orientation = physical == null
        ? controller.value.deviceOrientation
        : DeviceOrientation.values.byName(physical.name);
    await controller.lockCaptureOrientation(orientation);
    if (controller != _controller) {
      throw const CaptureFailure('The camera was interrupted. Retry camera.');
    }
    return CaptureSettings(
      cameraName: controller.description.name,
      orientation: CaptureOrientation.values.byName(orientation.name),
      orientationSource: physical == null
          ? CaptureOrientationSource.cameraUi
          : CaptureOrientationSource.sensor,
    );
  }

  @override
  Future<String> takePicture() async => (await _ready.takePicture()).path;
  @override
  Future<void> releaseOrientation() async {
    final controller = _controller;
    if (controller != null && controller.value.isInitialized) {
      await controller.unlockCaptureOrientation();
    }
  }

  @override
  Future<void> close() async {
    _revision++;
    final controller = _controller;
    _controller = null;
    await Future.wait([
      _stopOrientationTracking(),
      _disposeController(controller),
    ]);
  }
}
