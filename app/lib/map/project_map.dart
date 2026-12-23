import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:url_launcher/url_launcher.dart';

import 'map_configuration.dart';
import 'spot_marker_groups.dart';
import '../captures/capture_location.dart';
import '../captures/capture_record.dart';
import '../spots/shared_spot.dart';

class LocalSpotMarker {
  const LocalSpotMarker({
    required this.captureId,
    required this.spotId,
    required this.projectId,
    this.projectName = '',
    required this.baseUrl,
    required this.name,
    required this.latitude,
    required this.longitude,
    this.uploadFailed = false,
  });
  final String captureId;
  final String spotId;
  final String projectId;
  final String projectName;
  final String baseUrl;
  final String name;
  final double latitude;
  final double longitude;
  final bool uploadFailed;
}

class SpotMarkerItem {
  const SpotMarkerItem.shared(
    this.shared, {
    this.isGray = false,
    this.isRemoved = false,
  }) : local = null;
  const SpotMarkerItem.local(this.local)
    : shared = null,
      isGray = true,
      isRemoved = false;

  final ScopedSpot? shared;
  final LocalSpotMarker? local;
  final bool isGray;
  final bool isRemoved;
  String get uploadLabel {
    if (local case final marker?) {
      return marker.uploadFailed ? 'Spot upload failed' : 'Saved on this phone';
    }
    return isGray ? 'Image upload failed' : '';
  }

  String get name => shared?.spot.name ?? local!.name;
  String get projectName => shared?.project.name ?? local!.projectName;
  String get projectId => shared?.project.installationId ?? local!.projectId;
  LatLng get point => shared != null
      ? LatLng(shared!.spot.latitude, shared!.spot.longitude)
      : LatLng(local!.latitude, local!.longitude);
}

class ProjectMap extends StatefulWidget {
  const ProjectMap({
    super.key,
    this.configuration = const MapConfiguration(),
    this.createTileProvider,
    this.spots = const [],
    this.localSpots = const [],
    this.failedSpotKeys = const {},
    this.removedSpotKeys = const {},
    this.focusedLocalSpotId,
    this.onSelectLocalSpot,
    this.colourFor,
    this.onSelect,
    this.onSelectGroup,
    this.location,
    this.controlsBottomInset = 0,
  });
  final List<ScopedSpot> spots;
  final List<LocalSpotMarker> localSpots;
  final Set<String> failedSpotKeys;
  final Set<String> removedSpotKeys;
  final String? focusedLocalSpotId;
  final ValueChanged<String>? onSelectLocalSpot;
  final int Function(String installationId)? colourFor;
  final void Function(List<ScopedSpot>)? onSelect;
  final void Function(List<SpotMarkerItem>)? onSelectGroup;
  final CaptureLocation? location;
  final double controlsBottomInset;
  final MapConfiguration configuration;
  final TileProvider Function()? createTileProvider;
  @override
  State<ProjectMap> createState() => _ProjectMapState();
}

class _ProjectMapState extends State<ProjectMap> {
  static const _rotationStartThresholdDegrees = 25.0;
  final _map = MapController();
  final _touchPositions = <int, Offset>{};
  double? _previousTouchAngle;
  double _touchRotationDegrees = 0;
  bool _isTouchRotating = false;
  bool _mapReady = false, _fitted = false;
  TileProvider? _provider;
  int _revision = 0;
  bool _failed = false;
  StreamSubscription<CapturePosition>? _locationSubscription;
  Timer? _locationFreshnessTimer;
  CapturePosition? _currentLocation;
  String? _locationError;
  bool _followingLocation = true;
  int _locationGeneration = 0;

  List<LocalSpotMarker> get _visibleLocalSpots => widget.localSpots
      .where(
        (local) => !widget.spots.any(
          (published) =>
              published.spot.spotId == local.spotId &&
              published.project.installationId == local.projectId &&
              published.project.baseUrl == local.baseUrl,
        ),
      )
      .toList();

  @override
  void initState() {
    super.initState();
    if (widget.configuration.isValid) _provider = _newProvider();
    _startLocation();
  }

  void _startLocation() {
    final generation = ++_locationGeneration;
    _locationSubscription?.cancel();
    _locationFreshnessTimer?.cancel();
    final location = widget.location;
    if (location == null) return;
    _locationError = null;
    _locationSubscription = location.readings().listen(
      (reading) {
        if (generation != _locationGeneration) return;
        try {
          reading.validateReading(DateTime.now());
        } on CaptureFailure {
          return;
        }
        if (!mounted) return;
        setState(() {
          _currentLocation = reading;
          _locationError = null;
        });
        if (_followingLocation &&
            _mapReady &&
            widget.focusedLocalSpotId == null) {
          _fitted = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted &&
                _mapReady &&
                _followingLocation &&
                widget.focusedLocalSpotId == null) {
              _showLocation();
            }
          });
        }
      },
      onError: (Object error) {
        if (!mounted || generation != _locationGeneration) return;
        setState(() {
          _currentLocation = null;
          _locationError = error is CaptureFailure ? error.message : 'Could not get your location. Check location settings and retry.';
        });
      },
    );
    _locationFreshnessTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      final reading = _currentLocation;
      if (mounted &&
          reading != null &&
          DateTime.now().difference(reading.measuredAt) >
              const Duration(seconds: 30)) {
        setState(() => _currentLocation = null);
      }
    });
  }

  void _showLocation() {
    final reading = _currentLocation;
    if (!_mapReady || reading == null) return;
    _followingLocation = true;
    _map.move(
      LatLng(reading.latitude, reading.longitude),
      _locationZoom(reading),
    );
  }

  double _locationZoom(CapturePosition reading) {
    final metresPerPixelAtZoomZero =
        156543.03392 * math.cos(reading.latitude * math.pi / 180);
    final zoom =
        math.log(
          metresPerPixelAtZoomZero * 24 / math.max(reading.accuracy, 1),
        ) /
        math.ln2;
    return zoom.clamp(12.0, 19.0);
  }

  TileProvider _newProvider() =>
      widget.createTileProvider?.call() ?? NetworkTileProvider();

  @override
  void didUpdateWidget(ProjectMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.location != widget.location) {
      _currentLocation = null;
      _followingLocation = true;
      _startLocation();
    }
    if (!_fitted &&
        (widget.spots.isNotEmpty || _visibleLocalSpots.isNotEmpty)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _fitFirst();
      });
    }
    if (oldWidget.focusedLocalSpotId != widget.focusedLocalSpotId &&
        widget.focusedLocalSpotId != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focusLocalSpot();
      });
    }
    if (oldWidget.configuration.isValid != widget.configuration.isValid ||
        oldWidget.configuration.tileUrl != widget.configuration.tileUrl ||
        oldWidget.createTileProvider != widget.createTileProvider) {
      _revision++;
      _failed = false;
      _provider = widget.configuration.isValid ? _newProvider() : null;
    }
  }

  void _fitFirst() {
    if (!_fitted &&
        _mapReady &&
        (widget.spots.isNotEmpty || _visibleLocalSpots.isNotEmpty)) {
      _fitted = true;
      if (!_focusLocalSpot()) _fit();
    }
  }

  bool _focusLocalSpot() {
    if (!_mapReady) return false;
    for (final local in widget.localSpots) {
      if (local.captureId == widget.focusedLocalSpotId) {
        _followingLocation = false;
        _map.move(LatLng(local.latitude, local.longitude), 16);
        return true;
      }
    }
    return false;
  }

  void _fit() {
    if (!_mapReady || (widget.spots.isEmpty && _visibleLocalSpots.isEmpty)) {
      return;
    }
    final points =
        widget.spots
            .map(
              (selected) =>
                  LatLng(selected.spot.latitude, selected.spot.longitude),
            )
            .toList()
          ..addAll(
            _visibleLocalSpots.map(
              (local) => LatLng(local.latitude, local.longitude),
            ),
          );
    if (points.every((point) => point == points.first)) {
      _map.move(points.first, 15);
    } else {
      _map.fitCamera(
        CameraFit.bounds(
          bounds: LatLngBounds.fromPoints(points),
          padding: const EdgeInsets.fromLTRB(48, 130, 48, 90),
          maxZoom: 15,
          minZoom: 2,
        ),
      );
    }
  }

  List<Marker> _markers(MapCamera camera) {
    final spots = [
      for (final spot in widget.spots)
        SpotMarkerItem.shared(
          spot,
          isGray: widget.failedSpotKeys.contains(spot.key),
          isRemoved: widget.removedSpotKeys.contains(spot.key),
        ),
      for (final local in _visibleLocalSpots) SpotMarkerItem.local(local),
    ];
    return [
      for (final group in groupSpotsByMarkerOverlap(
        spots,
        camera,
        (spot) => spot.point,
      ))
        _markerForGroup(group, camera),
    ];
  }

  Color _colourForSpot(SpotMarkerItem spot) => spot.isRemoved || spot.isGray
      ? const Color(0xFF777E78)
      : Color(widget.colourFor?.call(spot.projectId) ?? 0xff365c3b);

  void _selectMarkerGroup(List<SpotMarkerItem> group) {
    final local = group.length == 1 ? group.single.local : null;
    if (local != null) {
      widget.onSelectLocalSpot?.call(local.captureId);
      return;
    }
    if (widget.onSelectGroup != null) {
      widget.onSelectGroup!(List.unmodifiable(group));
      return;
    }
    final shared = [
      for (final spot in group)
        if (spot.shared != null) spot.shared!,
    ];
    if (shared.isNotEmpty) widget.onSelect?.call(List.unmodifiable(shared));
  }

  Marker _markerForGroup(List<SpotMarkerItem> group, MapCamera camera) {
    final first = group.first;
    final isLocal = group.length == 1 && first.local != null;
    final label = group.length > 1
        ? '${group.length} spots at this location'
        : isLocal
        ? '${first.name} — ${first.uploadLabel.toLowerCase()}'
        : '${first.name} — ${first.projectName}${first.isRemoved
              ? ' — being deleted'
              : first.isGray
              ? ' — ${first.uploadLabel.toLowerCase()}'
              : ''}';
    final ownerColours = <String, Color>{};
    for (final spot in group) {
      ownerColours[spot.projectId] = spot.isRemoved || spot.isGray
          ? const Color(0xFF777E78)
          : ownerColours[spot.projectId] ?? _colourForSpot(spot);
    }
    return Marker(
      point: centerOfSpotGroup(group, camera, (spot) => spot.point),
      width: spotMarkerWidthPixels,
      height: spotMarkerHeightPixels,
      child: Tooltip(
        message: label,
        child: Semantics(
          button: true,
          label: label,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => _selectMarkerGroup(group),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  isLocal ? Icons.location_pin : Icons.location_on,
                  color: group.any((spot) => spot.isRemoved || spot.isGray)
                      ? const Color(0xFF777E78)
                      : _colourForSpot(first),
                  size: isLocal ? 42 : 34,
                ),
                if (group.length > 1) ...[
                  Text(
                    '${group.length}',
                    style: Theme.of(context).textTheme.labelLarge,
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      for (final colour in ownerColours.values.take(4))
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 2),
                          child: Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color: colour,
                              shape: BoxShape.circle,
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _onPointerDown(PointerDownEvent event) {
    _touchPositions[event.pointer] = event.localPosition;
    _resetTouchRotation();
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (!_touchPositions.containsKey(event.pointer)) return;
    _touchPositions[event.pointer] = event.localPosition;
    if (_touchPositions.length != 2 || !_mapReady) return;
    final positions = _touchPositions.values.toList();
    final difference = positions[1] - positions[0];
    final angle = math.atan2(difference.dy, difference.dx);
    final previousAngle = _previousTouchAngle;
    _previousTouchAngle = angle;
    if (previousAngle == null) return;
    var angleChange = angle - previousAngle;
    if (angleChange > math.pi) angleChange -= 2 * math.pi;
    if (angleChange < -math.pi) angleChange += 2 * math.pi;
    final rotationChangeDegrees = angleChange * 180 / math.pi;
    _touchRotationDegrees += rotationChangeDegrees;
    if (!_isTouchRotating) {
      if (_touchRotationDegrees.abs() < _rotationStartThresholdDegrees) return;
      _isTouchRotating = true;
      return;
    }
    _map.rotate(_map.camera.rotation + rotationChangeDegrees);
  }

  void _onPointerEnd(PointerEvent event) {
    _touchPositions.remove(event.pointer);
    _resetTouchRotation();
  }

  void _resetTouchRotation() {
    _previousTouchAngle = null;
    _touchRotationDegrees = 0;
    _isTouchRotating = false;
  }

  @override
  void dispose() {
    _locationSubscription?.cancel();
    _locationFreshnessTimer?.cancel();
    _map.dispose();
    super.dispose();
  }

  void _tileFailed(int revision) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && revision == _revision && !_failed) {
        setState(() => _failed = true);
      }
    });
  }

  void _retry() => setState(() {
    _failed = false;
    _revision++;
    _provider = _newProvider();
  });
  Future<void> _openAttribution() async {
    try {
      if (await launchUrl(Uri.parse(widget.configuration.attributionUrl))) {
        return;
      }
    } catch (_) {
      // The same visible failure is shown for a rejected launch and a thrown one.
    }
    if (mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(
          content: Text('Could not open the map attribution link.'),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.configuration.isValid) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'Map configuration is invalid. You can still manage projects.',
          ),
        ),
      );
    }
    final revision = _revision;
    return Stack(
      children: [
        Listener(
          onPointerDown: _onPointerDown,
          onPointerMove: _onPointerMove,
          onPointerUp: _onPointerEnd,
          onPointerCancel: _onPointerEnd,
          child: FlutterMap(
            mapController: _map,
            options: MapOptions(
              onMapReady: () {
                _mapReady = true;
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (!mounted) return;
                  if (_currentLocation != null &&
                      widget.focusedLocalSpotId == null) {
                    _fitted = true;
                    _showLocation();
                  } else {
                    _fitFirst();
                  }
                });
              },
              initialCenter: LatLng(54, -2),
              initialZoom: 5,
              minZoom: 2,
              maxZoom: 19,
              // FlutterMap's gesture race blocks rotation after a pinch wins.
              // Touch rotation below applies its own threshold during zoom.
              interactionOptions: const InteractionOptions(
                flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
              ),
              onPositionChanged: (_, hasGesture) {
                if (hasGesture) _followingLocation = false;
              },
            ),
            children: [
              TileLayer(
                key: ValueKey(revision),
                urlTemplate: widget.configuration.tileUrl,
                userAgentPackageName: 'com.oxbowapp.oxbow',
                panBuffer: 0,
                maxNativeZoom: 19,
                tileProvider: _provider,
                errorTileCallback: (_, error, stack) => _tileFailed(revision),
              ),
              if (_currentLocation != null)
                IgnorePointer(
                  child: CircleLayer(
                    circles: [
                      CircleMarker(
                        point: LatLng(
                          _currentLocation!.latitude,
                          _currentLocation!.longitude,
                        ),
                        radius: _currentLocation!.accuracy,
                        useRadiusInMeter: true,
                        color: const Color(0x332E77C7),
                        borderColor: const Color(0xFF2E77C7),
                        borderStrokeWidth: 2,
                      ),
                    ],
                  ),
                ),
              if (widget.spots.isNotEmpty ||
                  _visibleLocalSpots.isNotEmpty ||
                  _currentLocation != null)
                Builder(
                  builder: (context) => MarkerLayer(
                    markers: [
                      ..._markers(MapCamera.of(context)),
                      if (_currentLocation != null)
                        Marker(
                          point: LatLng(
                            _currentLocation!.latitude,
                            _currentLocation!.longitude,
                          ),
                          width: 24,
                          height: 24,
                          child: IgnorePointer(
                            child: Semantics(
                              container: true,
                              label: 'Your location',
                              child: const Center(
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: Color(0xFF2E77C7),
                                    shape: BoxShape.circle,
                                    border: Border.fromBorderSide(
                                      BorderSide(color: Colors.white, width: 3),
                                    ),
                                  ),
                                  child: SizedBox(width: 12, height: 12),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        Positioned(
          left: 12,
          bottom: 8 + MediaQuery.paddingOf(context).bottom,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: MediaQuery.sizeOf(context).width - 88,
            ),
            child: Material(
              color: Theme.of(context).colorScheme.surface
                  .withValues(alpha: 0.88),
              borderRadius: BorderRadius.circular(4),
              child: Semantics(
                link: true,
                child: InkWell(
                  onTap: _openAttribution,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 4,
                    ),
                    child: Text(
                      widget.configuration.attribution,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        if (widget.spots.isNotEmpty || _visibleLocalSpots.isNotEmpty)
          Positioned(
            bottom: 12 + widget.controlsBottomInset,
            right: 12,
            child: FloatingActionButton.small(
              heroTag: null,
              tooltip: 'Show all spots',
              onPressed: () {
                _followingLocation = false;
                _fit();
              },
              child: const Icon(Icons.center_focus_strong),
            ),
          ),
        if (_currentLocation != null)
          Positioned(
            bottom:
                (widget.spots.isNotEmpty || _visibleLocalSpots.isNotEmpty
                    ? 64
                    : 12) +
                widget.controlsBottomInset,
            right: 12,
            child: FloatingActionButton.small(
              heroTag: null,
              tooltip: 'Center on my location',
              onPressed: _showLocation,
              child: const Icon(Icons.my_location),
            ),
          ),
        if (_locationError != null)
          Positioned(
            bottom: (_failed ? 160 : 48) + widget.controlsBottomInset,
            left: 12,
            right: 12,
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(_locationError!),
                    TextButton(
                      onPressed: () {
                        setState(() => _locationError = null);
                        _startLocation();
                      },
                      child: const Text('Retry location'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        if (_failed)
          Positioned(
            bottom: 48 + widget.controlsBottomInset,
            left: 12,
            right: 12,
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      'Map tiles unavailable. You can still manage projects.',
                    ),
                    TextButton(
                      onPressed: _retry,
                      child: const Text('Retry map'),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}
