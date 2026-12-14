import 'dart:async';

import 'package:geolocator/geolocator.dart';

import 'capture_record.dart';

const locationAcquisitionTimeout = Duration(seconds: 20);

abstract class CaptureLocation {
  Future<CapturePosition> current();
  Stream<CapturePosition> readings() => Stream.fromFuture(current());
  Future<void> openSettings();
}

class DeviceCaptureLocation extends CaptureLocation {
  DeviceCaptureLocation({GeolocatorPlatform? platform})
    : _platform = platform ?? GeolocatorPlatform.instance;
  final GeolocatorPlatform _platform;

  Future<void> _checkAccess() async {
    if (!await _platform.isLocationServiceEnabled()) {
      throw const CaptureFailure(
        'Location services are off. Enable location and retry.',
      );
    }
    var permission = await _platform.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await _platform.requestPermission();
    }
    if (permission != LocationPermission.whileInUse &&
        permission != LocationPermission.always) {
      throw const CaptureFailure(
        'Location permission is required. Allow precise location in app settings and retry.',
      );
    }
  }

  CapturePosition _position(Position reading) => CapturePosition(
    latitude: reading.latitude,
    longitude: reading.longitude,
    accuracy: reading.accuracy,
    measuredAt: reading.timestamp,
  );

  @override
  Stream<CapturePosition> readings() async* {
    try {
      await _checkAccess();
      yield* _platform
          .getPositionStream(
            locationSettings: const LocationSettings(
              accuracy: LocationAccuracy.high,
            ),
          )
          .map(_position);
    } on CaptureFailure {
      rethrow;
    } catch (_) {
      throw const CaptureFailure(
        'Could not obtain location. Check location settings and retry.',
      );
    }
  }

  @override
  Future<CapturePosition> current() async {
    try {
      await _checkAccess();
      final reading = await _platform
          .getCurrentPosition(
            locationSettings: const LocationSettings(
              accuracy: LocationAccuracy.high,
              timeLimit: locationAcquisitionTimeout,
            ),
          )
          .timeout(locationAcquisitionTimeout);
      final position = _position(reading);
      position.validate(DateTime.now());
      return position;
    } on CaptureFailure {
      rethrow;
    } on TimeoutException {
      throw const CaptureFailure(
        'Location timed out. Move where GPS is available and retry.',
      );
    } catch (_) {
      throw const CaptureFailure(
        'Could not obtain location. Check location settings and retry.',
      );
    }
  }

  @override
  Future<void> openSettings() async {
    if (await _platform.isLocationServiceEnabled()) {
      await _platform.openAppSettings();
    } else {
      await _platform.openLocationSettings();
    }
  }
}
