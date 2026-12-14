import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../map/map_configuration.dart';
import '../projects/project.dart';
import '../spots/shared_spot.dart';
import 'capture_library.dart';
import 'capture_record.dart';

class SpotLocationScreen extends StatefulWidget {
  const SpotLocationScreen({
    super.key,
    required this.library,
    required this.record,
    this.spots = const [],
    this.initialGps,
    this.createTileProvider,
    this.project,
  });
  final CaptureLibrary library;
  final CaptureRecord record;
  final List<ScopedSpot> spots;
  final CapturePosition? initialGps;
  final TileProvider Function()? createTileProvider;
  final Project? project;

  @override
  State<SpotLocationScreen> createState() => _SpotLocationScreenState();
}

class _SpotLocationScreenState extends State<SpotLocationScreen> {
  static const _lockedViewWidthMetres = 50.0;
  static const _provisionalViewWidthMetres = 250.0;
  final MapController _map = MapController();
  bool _mapReady = false;
  StreamSubscription<CapturePosition>? _gpsSubscription;
  Timer? _freshnessTimer;
  CapturePosition? _bestGps;
  late LatLng _pin;
  bool _manual = false;
  bool _provisional = true;
  bool _busy = false;
  String? _gpsError;
  String? _saveError;

  List<ScopedSpot> get _projectSpots => widget.spots
      .where(
        (entry) =>
            entry.project.installationId == widget.record.intent!.projectId &&
            entry.project.baseUrl == widget.record.intent!.baseUrl,
      )
      .toList();

  LatLng _fallback() {
    final spots = _projectSpots;
    if (spots.isEmpty) return const LatLng(54, -2);
    return LatLng(
      spots.map((spot) => spot.spot.latitude).reduce((a, b) => a + b) /
          spots.length,
      spots.map((spot) => spot.spot.longitude).reduce((a, b) => a + b) /
          spots.length,
    );
  }

  double _pinZoom(CapturePosition? gps) {
    final widthMetres = gps != null && gps.accuracy <= 25
        ? _lockedViewWidthMetres
        : _provisionalViewWidthMetres;
    final metresPerPixelAtZoomZero =
        156543.03392 * math.cos(_pin.latitude * math.pi / 180);
    final mapWidthPixels = MediaQuery.sizeOf(context).width;
    final zoom =
        math.log(metresPerPixelAtZoomZero * mapWidthPixels / widthMetres) /
        math.ln2;
    return zoom.clamp(2.0, 21.0);
  }

  @override
  void initState() {
    super.initState();
    _pin = _fallback();
    final initial = widget.initialGps;
    if (initial != null) _acceptGps(initial);
    _startGps();
    _freshnessTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (mounted) setState(() {});
    });
  }

  void _acceptGps(CapturePosition reading) {
    try {
      reading.validateReading(DateTime.now());
    } on CaptureFailure {
      return;
    }
    if (_bestGps != null &&
        (reading.accuracy >= _bestGps!.accuracy ||
            reading.measuredAt.isBefore(_bestGps!.measuredAt))) {
      return;
    }
    _bestGps = reading;
    _gpsError = null;
    if (!_manual) {
      _pin = LatLng(reading.latitude, reading.longitude);
      _provisional = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _mapReady && !_manual) {
          _map.move(_pin, _pinZoom(_bestGps));
        }
      });
    }
    if (mounted) setState(() {});
  }

  void _startGps() {
    _gpsSubscription?.cancel();
    setState(() => _gpsError = null);
    _gpsSubscription = widget.library.location.readings().listen(
      _acceptGps,
      onError: (Object error) {
        if (mounted) {
          setState(
            () => _gpsError = error is CaptureFailure
                ? error.message
                : 'Location unavailable.',
          );
        }
      },
      onDone: () {
        if (mounted && _gpsError == null) {
          setState(() => _gpsError = 'GPS stopped. Retry location.');
        }
      },
    );
  }

  void _mapMoved(MapCamera camera, bool hasGesture) {
    if (!mounted) return;
    if (camera.center == _pin && (!hasGesture || _manual)) return;
    setState(() {
      _pin = camera.center;
      if (hasGesture) {
        _manual = true;
        _provisional = false;
      }
    });
  }

  void _resetGps() {
    final gps = _bestGps;
    if (gps == null) return;
    setState(() {
      _manual = false;
      _provisional = false;
      _pin = LatLng(gps.latitude, gps.longitude);
    });
    _map.move(_pin, _pinZoom(gps));
  }

  Future<void> _confirm() async {
    if (_busy) return;
    final gps = _bestGps;
    final accurate =
        !_manual &&
        gps != null &&
        gps.accuracy <= 25 &&
        DateTime.now().difference(gps.measuredAt).inSeconds <= 30;
    setState(() {
      _busy = true;
      _saveError = null;
    });
    try {
      await widget.library.repository!.confirmSpotLocation(
        widget.record.id,
        _pin.latitude,
        _pin.longitude,
        accurate ? 'accurateGps' : 'userConfirmed',
        accurate ? gps : null,
      );
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      if (mounted) {
        setState(
          () => _saveError = error is CaptureFailure
              ? error.message
              : 'Could not save the location. Try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _gpsSubscription?.cancel();
    _freshnessTimer?.cancel();
    _map.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final gps = _bestGps;
    final compact = MediaQuery.sizeOf(context).height < 500;
    final gpsIsFresh =
        gps != null &&
        DateTime.now().difference(gps.measuredAt).inSeconds <= 30;
    final improving =
        _gpsError == null && (gps == null || !gpsIsFresh || gps.accuracy > 10);
    final accurate =
        !_manual && gps != null && gps.accuracy <= 25 && gpsIsFresh;
    final configuration = MapConfiguration(
      tileUrl: widget.project?.tileUrl ?? const MapConfiguration().tileUrl,
      attribution:
          widget.project?.attribution ?? const MapConfiguration().attribution,
    );
    return Scaffold(
      body: Stack(
        children: [
          Positioned.fill(
            child: FlutterMap(
              mapController: _map,
              options: MapOptions(
                initialCenter: _pin,
                initialZoom: _pinZoom(gps),
                onMapReady: () {
                  _mapReady = true;
                  if (_bestGps != null && !_manual) {
                    _map.move(_pin, _pinZoom(_bestGps));
                  }
                },
                minZoom: 2,
                maxZoom: 21,
                onPositionChanged: _mapMoved,
              ),
              children: [
                if (configuration.isValid)
                  TileLayer(
                    urlTemplate: configuration.tileUrl,
                    userAgentPackageName: 'org.rewilding.rewilding_app',
                    maxNativeZoom: 19,
                    tileProvider: widget.createTileProvider?.call(),
                  ),
                MarkerLayer(
                  markers: [
                    for (final entry in _projectSpots)
                      Marker(
                        point: LatLng(
                          entry.spot.latitude,
                          entry.spot.longitude,
                        ),
                        width: 42,
                        height: 42,
                        child: Tooltip(
                          message: entry.spot.name,
                          child: Icon(
                            Icons.place_outlined,
                            color: Theme.of(context).colorScheme.primary,
                            size: 32,
                          ),
                        ),
                      ),
                  ],
                ),
                SimpleAttributionWidget(
                  source: Text(configuration.attribution),
                ),
              ],
            ),
          ),
          Positioned.fill(
            child: IgnorePointer(
              child: Center(
                child: Transform.translate(
                  offset: const Offset(0, -26),
                  child: Tooltip(
                    message: 'Selected spot at map centre',
                    child: Icon(
                      Icons.location_pin,
                      key: const ValueKey('selected-location-pin'),
                      color: Theme.of(context).colorScheme.primary,
                      size: 56,
                      shadows: const [
                        Shadow(color: Colors.white, blurRadius: 5),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          SafeArea(
            child: Padding(
              padding: EdgeInsets.all(compact ? 8 : 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Material(
                        color: Theme.of(context).colorScheme.surface,
                        shape: const CircleBorder(),
                        elevation: 3,
                        child: IconButton(
                          tooltip: 'Back',
                          icon: const Icon(Icons.arrow_back),
                          onPressed: _busy
                              ? null
                              : () => Navigator.of(context).pop(),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Card(
                          elevation: 3,
                          child: Padding(
                            padding: EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: compact ? 4 : 10,
                            ),
                            child: Text(
                              'Set spot location',
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  Card(
                    elevation: 3,
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: compact ? 4 : 8,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (improving)
                            const SizedBox(
                              width: 17,
                              height: 17,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          else
                            Icon(
                              _gpsError == null
                                  ? Icons.gps_fixed
                                  : Icons.gps_off,
                              size: 18,
                            ),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              _gpsError ??
                                  (gps == null
                                      ? 'Finding GPS…'
                                      : !gpsIsFresh
                                      ? 'GPS fix old · still searching'
                                      : 'GPS accuracy ${gps.accuracy.round()} m${improving ? ' · improving' : ''}'),
                            ),
                          ),
                          if (_gpsError != null)
                            IconButton(
                              tooltip: 'Retry GPS',
                              onPressed: _startGps,
                              icon: const Icon(Icons.refresh),
                            ),
                          if (_gpsError != null)
                            IconButton(
                              tooltip: 'Location settings',
                              onPressed: () async {
                                try {
                                  await widget.library.location.openSettings();
                                } catch (_) {
                                  if (mounted) {
                                    setState(
                                      () => _gpsError =
                                          'Could not open location settings.',
                                    );
                                  }
                                }
                              },
                              icon: const Icon(Icons.settings_outlined),
                            ),
                        ],
                      ),
                    ),
                  ),
                  const Spacer(),
                  Align(
                    alignment: Alignment.centerRight,
                    child: FloatingActionButton.extended(
                      heroTag: null,
                      onPressed: gps == null ? null : _resetGps,
                      icon: const Icon(Icons.my_location),
                      label: const Text('Reset to GPS'),
                    ),
                  ),
                  SizedBox(height: compact ? 2 : 8),
                  Card(
                    elevation: 5,
                    child: Padding(
                      padding: EdgeInsets.all(compact ? 8 : 14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            widget.record.intent!.spotName,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          Text(
                            _manual
                                ? 'Pin placed by you'
                                : _provisional
                                ? 'Drag the map to place the pin, or choose this position'
                                : accurate
                                ? 'Following accurate GPS'
                                : 'GPS still improving · you can choose this pin',
                          ),
                          if (_saveError != null)
                            Text(
                              _saveError!,
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.error,
                              ),
                            ),
                          SizedBox(height: compact ? 2 : 8),
                          FilledButton.icon(
                            onPressed: _busy ? null : _confirm,
                            icon: _busy
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.check),
                            label: Text(
                              accurate || _manual
                                  ? 'Continue with this location'
                                  : 'Choose this location manually',
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
