import 'dart:async';

import 'package:camera/camera.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:rewilding_app/captures/capture_camera.dart';
import 'package:rewilding_app/captures/capture_orientation.dart';
import 'package:rewilding_app/captures/capture_location.dart';
import 'package:rewilding_app/captures/capture_record.dart';

class LocationDevice extends GeolocatorPlatform {
  bool enabled = true;
  LocationPermission permission = LocationPermission.whileInUse;
  double accuracy = 5;
  Future<Position>? result;
  Stream<Position>? updates;
  LocationSettings? streamSettings;
  @override
  Stream<Position> getPositionStream({LocationSettings? locationSettings}) {
    streamSettings = locationSettings;
    return updates!;
  }

  @override
  Future<bool> isLocationServiceEnabled() async => enabled;
  @override
  Future<LocationPermission> checkPermission() async => permission;
  @override
  Future<LocationPermission> requestPermission() async => permission;
  @override
  Future<Position> getCurrentPosition({
    LocationSettings? locationSettings,
  }) async {
    if (locationSettings?.accuracy != LocationAccuracy.high ||
        locationSettings?.timeLimit != const Duration(seconds: 20)) {
      throw StateError('Unbounded or low-accuracy location request');
    }
    return result ??
        Position(
          longitude: -2,
          latitude: 54,
          timestamp: DateTime.now(),
          accuracy: accuracy,
          altitude: 0,
          altitudeAccuracy: 0,
          heading: 0,
          headingAccuracy: 0,
          speed: 0,
          speedAccuracy: 0,
        );
  }
}

class CameraDevice extends CameraController {
  CameraDevice(CameraDescription description)
    : super(description, ResolutionPreset.high, enableAudio: false);
  Completer<void>? initialization;
  Completer<void>? disposal;
  DeviceOrientation? locked;
  double? zoom;
  FocusMode? focusMode;
  bool centeredFocus = false;
  Offset? selectedFocusPoint;
  bool closed = false;
  bool failInitialize = false;
  bool failZoom = false;
  bool failFocus = false;
  bool failPointFocus = false;
  @override
  Future<void> initialize() async {
    await initialization?.future;
    if (failInitialize) throw CameraException('CameraAccess', 'Denied');
    if (!closed) {
      value = value.copyWith(
        isInitialized: true,
        deviceOrientation: value.deviceOrientation,
      );
    }
  }

  @override
  Future<void> setZoomLevel(double value) async {
    if (failZoom) throw CameraException('zoom', 'Failed');
    zoom = value;
  }

  @override
  Future<void> setFocusMode(FocusMode mode) async {
    if (failFocus) throw CameraException('focus', 'Unsupported');
    focusMode = mode;
  }

  @override
  Future<void> setFocusPoint(Offset? point) async {
    if (failPointFocus) throw CameraException('focus', 'Unsupported');
    centeredFocus = point == null;
    selectedFocusPoint = point;
  }

  @override
  Future<void> lockCaptureOrientation([DeviceOrientation? orientation]) async {
    locked = orientation;
  }

  @override
  Future<void> unlockCaptureOrientation() async {
    locked = null;
  }

  @override
  Future<XFile> takePicture() async => XFile('/cache/CAP123.jpg');
  @override
  Future<void> dispose() async {
    closed = true;
    await disposal?.future;
    await super.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const rear = CameraDescription(
    name: 'rear-0',
    lensDirection: CameraLensDirection.back,
    sensorOrientation: 90,
  );
  test(
    'camera requests orientation sensors before opening on Android',
    () async {
      var cameraDiscoveryCalled = false;
      final camera = DeviceCaptureCamera(
        requestOrientationSensors: () async => false,
        cameras: () async {
          cameraDiscoveryCalled = true;
          return [rear];
        },
        orientationReadings: () => const Stream.empty(),
      );

      await expectLater(
        camera.initialize(),
        throwsA(isA<CaptureSensorsPermissionDenied>()),
      );
      expect(cameraDiscoveryCalled, isFalse);
      await camera.close();
    },
  );

  test('camera opens after orientation sensors are allowed', () async {
    final device = CameraDevice(rear);
    final camera = DeviceCaptureCamera(
      requestOrientationSensors: () async => true,
      cameras: () async => [rear],
      createController: (_) => device,
      orientationReadings: () => const Stream.empty(),
    );

    await camera.initialize();
    expect(device.value.isInitialized, isTrue);
    expect(camera.orientationChanges.value, isNull);
    await camera.close();
  });
  test('fixed-focus camera remains available for capture', () async {
    final device = CameraDevice(rear)..failFocus = true;
    final camera = DeviceCaptureCamera(
      cameras: () async => [rear],
      createController: (_) => device,
      orientationReadings: () => const Stream.empty(),
    );
    await camera.initialize();
    expect(await camera.takePicture(), '/cache/CAP123.jpg');
    await camera.close();
  });
  test('tap focus maps through the visible preview crop', () async {
    final device = CameraDevice(rear);
    final camera = DeviceCaptureCamera(
      cameras: () async => [rear],
      createController: (_) => device,
      orientationReadings: () => const Stream.empty(),
    );
    await camera.initialize();
    device.value = device.value.copyWith(previewSize: const Size(400, 300));
    expect(
      await camera.focusAt(const Offset(0, 300), const Size(300, 600)),
      isTrue,
    );
    expect(device.selectedFocusPoint!.dx, closeTo(1 / 6, 0.001));
    expect(device.selectedFocusPoint!.dy, 0.5);
    await camera.close();
  });
  test('point focus failure leaves the shutter usable', () async {
    final device = CameraDevice(rear)..failPointFocus = true;
    final camera = DeviceCaptureCamera(
      cameras: () async => [rear],
      createController: (_) => device,
      orientationReadings: () => const Stream.empty(),
    );
    await camera.initialize();
    expect(
      await camera.focusAt(const Offset(50, 50), const Size(100, 100)),
      isFalse,
    );
    expect(await camera.takePicture(), '/cache/CAP123.jpg');
    await camera.close();
  });
  for (final failure in ['initialize', 'zoom']) {
    test('failed camera $failure releases the controller', () async {
      final device = CameraDevice(rear)
        ..failInitialize = failure == 'initialize'
        ..failZoom = failure == 'zoom';
      final camera = DeviceCaptureCamera(
        cameras: () async => [rear],
        createController: (_) => device,
        orientationReadings: () => const Stream.empty(),
      );
      await expectLater(camera.initialize(), throwsA(isA<CaptureFailure>()));
      expect(device.closed, isTrue);
      await camera.close();
    });
  }
  test(
    'foreground location accepts 25m and rejects poor or denied readings',
    () async {
      final platform = LocationDevice()..accuracy = 25;
      final location = DeviceCaptureLocation(platform: platform);
      expect((await location.current()).accuracy, 25);
      platform.accuracy = 25.01;
      await expectLater(location.current(), throwsA(isA<CaptureFailure>()));
      platform.permission = LocationPermission.deniedForever;
      await expectLater(location.current(), throwsA(isA<CaptureFailure>()));
      platform.enabled = false;
      await expectLater(location.current(), throwsA(isA<CaptureFailure>()));
    },
  );
  testWidgets('unresponsive GPS is bounded without invoking a shutter', (
    tester,
  ) async {
    final platform = LocationDevice()..result = Completer<Position>().future;
    CaptureFailure? failure;
    DeviceCaptureLocation(platform: platform).current().then(
      (_) {},
      onError: (Object error) {
        failure = error as CaptureFailure;
      },
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 21));
    expect(failure?.message, contains('timed out'));
  });
  test('foreground GPS stream exposes poor fixes and stops its native subscription', () async {
    var cancelled = false;
    final updates = StreamController<Position>(
      onCancel: () => cancelled = true,
    );
    final platform = LocationDevice()..updates = updates.stream;
    final location = DeviceCaptureLocation(platform: platform);
    final received = <CapturePosition>[];
    final subscription = location.readings().listen(received.add);
    await Future<void>.delayed(Duration.zero);
    updates.add(
      Position(
        longitude: -2,
        latitude: 54,
        timestamp: DateTime.now(),
        accuracy: 80,
        altitude: 0,
        altitudeAccuracy: 0,
        heading: 0,
        headingAccuracy: 0,
        speed: 0,
        speedAccuracy: 0,
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(received.single.accuracy, 80);
    expect(platform.streamSettings?.accuracy, LocationAccuracy.high);
    await subscription.cancel();
    expect(cancelled, isTrue);
    await updates.close();
  });
  test(
    'disabled services and denied permission fail before subscribing to GPS',
    () async {
      for (final enabled in [false, true]) {
        final platform = LocationDevice()
          ..enabled = enabled
          ..permission = LocationPermission.deniedForever;
        await expectLater(
          DeviceCaptureLocation(platform: platform).readings(),
          emitsError(isA<CaptureFailure>()),
        );
        expect(platform.streamSettings, isNull);
      }
    },
  );
  for (final orientation in DeviceOrientation.values) {
    test('camera preserves $orientation for one shutter operation', () async {
      late CameraDevice device;
      final camera = DeviceCaptureCamera(
        orientationReadings: () => const Stream.empty(),
        cameras: () async => [rear],
        createController: (description) => device = CameraDevice(description),
      );
      await camera.initialize();
      device.value = device.value.copyWith(deviceOrientation: orientation);
      final settings = await camera.prepare();
      expect(settings.orientation.name, orientation.name);
      expect(device.locked, orientation);
      expect(device.zoom, 1);
      expect(device.focusMode, FocusMode.auto);
      expect(device.centeredFocus, isTrue);
      expect(await camera.takePicture(), '/cache/CAP123.jpg');
      await camera.releaseOrientation();
      expect(device.locked, isNull);
      await camera.close();
      expect(device.closed, true);
    });
  }
  test('front-only camera is not silently used for a reference', () async {
    final camera = DeviceCaptureCamera(
      orientationReadings: () => const Stream.empty(),
      cameras: () async => [
        const CameraDescription(
          name: 'front',
          lensDirection: CameraLensDirection.front,
          sensorOrientation: 90,
        ),
      ],
    );
    await expectLater(camera.initialize(), throwsA(isA<CaptureFailure>()));
  });
  test(
    'closing during initialization prevents a stale camera becoming usable',
    () async {
      final gate = Completer<void>();
      late CameraDevice device;
      final camera = DeviceCaptureCamera(
        orientationReadings: () => const Stream.empty(),
        cameras: () async => [rear],
        createController: (description) =>
            device = CameraDevice(description)..initialization = gate,
      );
      final opening = camera.initialize();
      await Future<void>.delayed(Duration.zero);
      await camera.close();
      gate.complete();
      await opening;
      await expectLater(camera.prepare(), throwsA(isA<CaptureFailure>()));
      expect(device.closed, true);
    },
  );
  test(
    'camera locks physical landscape while screen remains portrait',
    () async {
      late CameraDevice device;
      final camera = DeviceCaptureCamera(
        cameras: () async => [rear],
        createController: (description) => device = CameraDevice(description),
        orientationReadings: () => Stream.value(
          CaptureOrientationReading(x: 9.8, y: 0, measuredAt: DateTime.now()),
        ),
      );
      await camera.initialize();
      expect(camera.orientationChanges.value, CaptureOrientation.landscapeLeft);
      final settings = await camera.prepare();
      expect(device.value.deviceOrientation, DeviceOrientation.portraitUp);
      expect(settings.orientation, CaptureOrientation.landscapeLeft);
      expect(settings.orientationSource, CaptureOrientationSource.sensor);
      expect(device.locked, DeviceOrientation.landscapeLeft);
      await camera.close();
    },
  );
  test(
    'old cancellation cannot erase a resumed session physical reading',
    () async {
      final cancelled = Completer<void>();
      final oldReadings = StreamController<CaptureOrientationReading>(
        onCancel: () => cancelled.future,
      );
      var sessions = 0;
      final camera = DeviceCaptureCamera(
        cameras: () async => [rear],
        createController: CameraDevice.new,
        orientationReadings: () => sessions++ == 0
            ? oldReadings.stream
            : Stream.value(
                CaptureOrientationReading(
                  x: 9.8,
                  y: 0,
                  measuredAt: DateTime.now(),
                ),
              ),
      );
      await camera.initialize();
      final closing = camera.close();
      await camera.initialize();
      expect(
        (await camera.prepare()).orientation,
        CaptureOrientation.landscapeLeft,
      );
      cancelled.complete();
      await closing;
      expect(
        (await camera.prepare()).orientation,
        CaptureOrientation.landscapeLeft,
      );
      await camera.close();
      await oldReadings.close();
    },
  );
  test(
    'silent sensor acquisition is bounded and records the UI fallback',
    () async {
      final readings = StreamController<CaptureOrientationReading>();
      final camera = DeviceCaptureCamera(
        cameras: () async => [rear],
        createController: CameraDevice.new,
        orientationReadings: () => readings.stream,
      );
      await camera.initialize();
      final settings = await camera.prepare().timeout(
        const Duration(seconds: 2),
      );
      expect(settings.orientationSource, CaptureOrientationSource.cameraUi);
      expect(settings.orientation, CaptureOrientation.portraitUp);
      await camera.close();
      expect(readings.hasListener, false);
      await readings.close();
    },
  );
  test(
    'sensor errors and stale samples retain an explicit UI fallback',
    () async {
      for (final readings in <Stream<CaptureOrientationReading>>[
        Stream.error(StateError('no accelerometer')),
        Stream.value(
          CaptureOrientationReading(
            x: 9.8,
            y: 0,
            measuredAt: DateTime.now().subtract(const Duration(seconds: 3)),
          ),
        ),
      ]) {
        final camera = DeviceCaptureCamera(
          cameras: () async => [rear],
          createController: CameraDevice.new,
          orientationReadings: () => readings,
        );
        await camera.initialize();
        final settings = await camera.prepare();
        expect(settings.orientationSource, CaptureOrientationSource.cameraUi);
        expect(settings.orientation, CaptureOrientation.portraitUp);
        await camera.close();
      }
    },
  );

  test('resumed camera waits for previous hardware disposal', () async {
    final disposal = Completer<void>();
    var created = 0;
    final camera = DeviceCaptureCamera(
      cameras: () async => [rear],
      createController: (description) {
        final device = CameraDevice(description);
        if (created++ == 0) device.disposal = disposal;
        return device;
      },
      orientationReadings: () => const Stream.empty(),
    );
    await camera.initialize();
    final closing = camera.close();
    final reopening = camera.initialize();
    await Future<void>.delayed(Duration.zero);
    expect(created, 1);
    disposal.complete();
    await closing;
    await reopening;
    expect(created, 2);
    await camera.close();
  });
}
