import 'dart:math' as math;
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:rewilding_app/map/project_map.dart';
import 'package:rewilding_app/map/map_configuration.dart';
import 'package:rewilding_app/captures/capture_location.dart';
import 'package:rewilding_app/captures/capture_record.dart';
import 'package:rewilding_app/spots/shared_spot.dart';

import '../support/test_tile_provider.dart';
import '../spots/fixtures.dart';

class MapLocation extends CaptureLocation {
  final updates = StreamController<CapturePosition>();

  @override
  Stream<CapturePosition> readings() => updates.stream;

  @override
  Future<CapturePosition> current() => throw UnimplementedError();

  @override
  Future<void> openSettings() async {}
}

void main() {
  testWidgets('map focus controls form a right-aligned stack', (tester) async {
    final location = MapLocation();
    addTearDown(location.updates.close);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ProjectMap(
            location: location,
            controlsBottomInset: 68,
            localSpots: const [
              LocalSpotMarker(
                captureId: '44444444-4444-4444-8444-444444444444',
                spotId: '55555555-5555-4555-8555-555555555555',
                projectId: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
                baseUrl: 'https://meadow.example',
                name: 'First local',
                latitude: 54.001,
                longitude: -2,
              ),
            ],
            createTileProvider: () => TestTileProvider(),
          ),
        ),
      ),
    );
    location.updates.add(
      CapturePosition(
        latitude: 51.5,
        longitude: -0.1,
        accuracy: 35,
        measuredAt: DateTime.now(),
      ),
    );
    await tester.pumpAndSettle();

    final showAll = find.byTooltip('Show all spots');
    final myLocation = find.byTooltip('Center on my location');
    expect(showAll, findsOneWidget);
    expect(myLocation, findsOneWidget);
    expect(tester.getTopRight(myLocation).dx, tester.getTopRight(showAll).dx);
    expect(
      tester.getBottomRight(myLocation).dy,
      lessThan(tester.getTopRight(showAll).dy),
    );
  });
  testWidgets('shows the current position and GPS accuracy in metres', (
    tester,
  ) async {
    final location = MapLocation();
    addTearDown(location.updates.close);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ProjectMap(
            location: location,
            createTileProvider: () => TestTileProvider(),
          ),
        ),
      ),
    );
    expect(find.bySemanticsLabel('Your location'), findsNothing);

    location.updates.add(
      CapturePosition(
        latitude: 51.5,
        longitude: -0.1,
        accuracy: 35,
        measuredAt: DateTime.now(),
      ),
    );
    await tester.pumpAndSettle();

    final circle = tester
        .widget<CircleLayer>(find.byType(CircleLayer))
        .circles
        .single;
    expect(circle.point, const LatLng(51.5, -0.1));
    expect(circle.radius, 35);
    expect(circle.useRadiusInMeter, isTrue);
    expect(find.bySemanticsLabel('Your location'), findsOneWidget);
    expect(
      MapCamera.of(tester.element(find.byType(MarkerLayer))).center,
      const LatLng(51.5, -0.1),
    );
  });
  testWidgets('a precise accuracy ring remains visible around the dot', (
    tester,
  ) async {
    final location = MapLocation();
    addTearDown(location.updates.close);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ProjectMap(
            location: location,
            createTileProvider: () => TestTileProvider(),
          ),
        ),
      ),
    );
    location.updates.add(
      CapturePosition(
        latitude: 51.5,
        longitude: -0.1,
        accuracy: 5,
        measuredAt: DateTime.now(),
      ),
    );
    await tester.pumpAndSettle();
    final camera = MapCamera.of(tester.element(find.byType(MarkerLayer)));
    final center = camera.latLngToScreenOffset(const LatLng(51.5, -0.1));
    final north = camera.latLngToScreenOffset(const LatLng(51.500045, -0.1));
    expect((center - north).distance, greaterThan(14));
  });
  testWidgets(
    'improving GPS accuracy keeps the ring visible until the map is moved',
    (tester) async {
      final location = MapLocation();
      addTearDown(location.updates.close);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ProjectMap(
              location: location,
              createTileProvider: () => TestTileProvider(),
            ),
          ),
        ),
      );
      location.updates.add(
        CapturePosition(
          latitude: 51.5,
          longitude: -0.1,
          accuracy: 80,
          measuredAt: DateTime.now(),
        ),
      );
      await tester.pumpAndSettle();
      location.updates.add(
        CapturePosition(
          latitude: 51.5,
          longitude: -0.1,
          accuracy: 5,
          measuredAt: DateTime.now(),
        ),
      );
      await tester.pumpAndSettle();

      final camera = MapCamera.of(tester.element(find.byType(MarkerLayer)));
      final center = camera.latLngToScreenOffset(const LatLng(51.5, -0.1));
      final north = camera.latLngToScreenOffset(const LatLng(51.500045, -0.1));
      expect((center - north).distance, greaterThan(14));
    },
  );
  testWidgets('location updates keep the map where the user panned', (
    tester,
  ) async {
    final location = MapLocation();
    addTearDown(location.updates.close);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ProjectMap(
            location: location,
            createTileProvider: () => TestTileProvider(),
          ),
        ),
      ),
    );
    location.updates.add(
      CapturePosition(
        latitude: 51.5,
        longitude: -0.1,
        accuracy: 35,
        measuredAt: DateTime.now(),
      ),
    );
    await tester.pumpAndSettle();
    final controller = tester
        .widget<FlutterMap>(find.byType(FlutterMap))
        .mapController!;
    await tester.drag(find.byType(FlutterMap), const Offset(120, 80));
    await tester.pumpAndSettle();
    final pannedCenter = controller.camera.center;

    location.updates.add(
      CapturePosition(
        latitude: 51.6,
        longitude: -0.2,
        accuracy: 12,
        measuredAt: DateTime.now(),
      ),
    );
    await tester.pumpAndSettle();
    expect(controller.camera.center, pannedCenter);
    expect(
      tester
          .widget<CircleLayer>(find.byType(CircleLayer))
          .circles
          .single
          .radius,
      12,
    );

    await tester.tap(find.byTooltip('Center on my location'));
    await tester.pumpAndSettle();
    expect(controller.camera.center, const LatLng(51.6, -0.2));
  });
  testWidgets('location failures are visible without a stale marker', (
    tester,
  ) async {
    final location = MapLocation();
    addTearDown(location.updates.close);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ProjectMap(
            location: location,
            createTileProvider: () => TestTileProvider(),
          ),
        ),
      ),
    );

    location.updates.addError(const CaptureFailure('Location unavailable.'));
    await tester.pumpAndSettle();
    expect(find.text('Location unavailable.'), findsOneWidget);
    expect(find.bySemanticsLabel('Your location'), findsNothing);
  });
  test('validates map providers without allowing insecure or credential-bearing requests', () {
    expect(const MapConfiguration().isValid, true);
    for (final url in [
      'http://maps.example/{z}/{x}/{y}.png',
      'https://u:p@maps.example/{z}/{x}/{y}.png',
      'https://maps.example/no-template',
    ]) {
      expect(MapConfiguration(tileUrl: url).isValid, false);
    }
    expect(
      const MapConfiguration(
        tileUrl: 'https://maps.example/{z}/{x}/{y}.png',
        attribution: 'Example Maps',
        attributionUrl: 'https://maps.example/terms',
      ).isValid,
      true,
    );
  });
  testWidgets(
    'renders a real map with visible attribution and no observation markers',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ProjectMap(createTileProvider: () => TestTileProvider()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(FlutterMap), findsOneWidget);
      expect(find.text('© OpenStreetMap contributors'), findsOneWidget);
      expect(find.byType(MarkerLayer), findsNothing);
    },
  );
  testWidgets('a tap on the location dot selects the spot beneath it', (
    tester,
  ) async {
    final location = MapLocation();
    addTearDown(location.updates.close);
    const local = LocalSpotMarker(
      captureId: '44444444-4444-4444-8444-444444444444',
      spotId: '11111111-1111-4111-8111-111111111111',
      projectId: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
      baseUrl: 'https://meadow.example',
      name: 'New oak',
      latitude: 53.5,
      longitude: -1.5,
    );
    String? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ProjectMap(
            location: location,
            localSpots: const [local],
            focusedLocalSpotId: local.captureId,
            onSelectLocalSpot: (id) => selected = id,
            createTileProvider: () => TestTileProvider(),
          ),
        ),
      ),
    );
    location.updates.add(
      CapturePosition(
        latitude: local.latitude,
        longitude: local.longitude,
        accuracy: 35,
        measuredAt: DateTime.now(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tapAt(
      tester.getCenter(find.bySemanticsLabel('Your location')),
    );
    expect(selected, local.captureId);
  });
  testWidgets(
    'saved local spot appears immediately and yields to its published marker',
    (tester) async {
      const local = LocalSpotMarker(
        captureId: '44444444-4444-4444-8444-444444444444',
        spotId: '11111111-1111-4111-8111-111111111111',
        projectId: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
        baseUrl: 'https://meadow.example',
        name: 'New oak',
        latitude: 53.5,
        longitude: -1.5,
      );
      String? selected;
      Widget map(List<ScopedSpot> shared) => MaterialApp(
        home: Scaffold(
          body: ProjectMap(
            localSpots: const [local],
            spots: shared,
            focusedLocalSpotId: local.captureId,
            onSelectLocalSpot: (id) => selected = id,
            createTileProvider: () => TestTileProvider(),
          ),
        ),
      );
      await tester.pumpWidget(map(const []));
      await tester.pumpAndSettle();
      expect(find.byTooltip('New oak — saved on this phone'), findsOneWidget);
      expect(
        tester
            .widget<Icon>(
              find.descendant(
                of: find.byTooltip('New oak — saved on this phone'),
                matching: find.byIcon(Icons.location_pin),
              ),
            )
            .color,
        const Color(0xFF777E78),
      );
      expect(
        MapCamera.of(tester.element(find.byType(MarkerLayer))).center,
        const LatLng(53.5, -1.5),
      );
      await tester.tap(find.byTooltip('New oak — saved on this phone'));
      expect(selected, local.captureId);
      await tester.pumpWidget(
        map([
          ScopedSpot(
            meadow,
            PublishedSpot.fromJson(summary(latitude: 53.5, longitude: -1.5)),
          ),
        ]),
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip('New oak — saved on this phone'), findsNothing);
      expect(
        tester.widget<MarkerLayer>(find.byType(MarkerLayer)).markers,
        hasLength(1),
      );
    },
  );
  testWidgets('overlapping local and shared spots use one group marker', (
    tester,
  ) async {
    const local = LocalSpotMarker(
      captureId: '44444444-4444-4444-8444-444444444444',
      spotId: '55555555-5555-4555-8555-555555555555',
      projectId: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
      baseUrl: 'https://meadow.example',
      name: 'New oak',
      latitude: 54.001,
      longitude: -2,
    );
    List<SpotMarkerItem>? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ProjectMap(
            spots: [ScopedSpot(meadow, PublishedSpot.fromJson(summary()))],
            localSpots: const [local],
            onSelectGroup: (group) => selected = group,
            createTileProvider: () => TestTileProvider(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester.widget<MarkerLayer>(find.byType(MarkerLayer)).markers,
      hasLength(1),
    );
    expect(find.byTooltip('2 spots at this location'), findsOneWidget);
    await tester.tap(find.byTooltip('2 spots at this location'));
    expect(selected, hasLength(2));
    expect(selected!.first.shared?.spot.spotId, summary()['spotId']);
    expect(selected!.last.local?.captureId, local.captureId);
  });
  testWidgets('a published spot with a failed upload uses a grey pin', (
    tester,
  ) async {
    final selected = ScopedSpot(meadow, PublishedSpot.fromJson(summary()));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ProjectMap(
            spots: [selected],
            failedSpotKeys: {selected.key},
            createTileProvider: () => TestTileProvider(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.byTooltip('Old oak — Meadow — image upload failed'),
      findsOneWidget,
    );
    expect(
      tester
          .widget<Icon>(
            find.descendant(
              of: find.byTooltip('Old oak — Meadow — image upload failed'),
              matching: find.byIcon(Icons.location_on),
            ),
          )
          .color,
      const Color(0xFF777E78),
    );
  });
  testWidgets('administrator removed spot has a grey map pin', (tester) async {
    final selected = ScopedSpot(meadow, PublishedSpot.fromJson(summary()));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ProjectMap(
            spots: [selected],
            removedSpotKeys: {selected.key},
            createTileProvider: () => TestTileProvider(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final marker = find.byTooltip('Old oak — Meadow — being deleted');
    expect(marker, findsOneWidget);
    expect(
      tester
          .widget<Icon>(
            find.descendant(
              of: marker,
              matching: find.byIcon(Icons.location_on),
            ),
          )
          .color,
      const Color(0xFF777E78),
    );
  });
  testWidgets('nearby grey local spots group and separate at higher zoom', (
    tester,
  ) async {
    const locals = [
      LocalSpotMarker(
        captureId: '44444444-4444-4444-8444-444444444444',
        spotId: '55555555-5555-4555-8555-555555555555',
        projectId: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
        baseUrl: 'https://meadow.example',
        name: 'First local',
        latitude: 54.001,
        longitude: -2,
      ),
      LocalSpotMarker(
        captureId: '66666666-6666-4666-8666-666666666666',
        spotId: '77777777-7777-4777-8777-777777777777',
        projectId: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
        baseUrl: 'https://meadow.example',
        name: 'Second local',
        latitude: 54.002,
        longitude: -2,
      ),
    ];
    List<SpotMarkerItem>? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ProjectMap(
            localSpots: locals,
            onSelectGroup: (group) => selected = group,
            createTileProvider: () => TestTileProvider(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester.widget<MarkerLayer>(find.byType(MarkerLayer)).markers,
      hasLength(1),
    );
    await tester.tap(find.byTooltip('2 spots at this location'));
    expect(selected!.map((item) => item.local!.captureId), [
      locals.first.captureId,
      locals.last.captureId,
    ]);
    final controller = tester
        .widget<FlutterMap>(find.byType(FlutterMap))
        .mapController!;
    controller.move(controller.camera.center, 19);
    await tester.pumpAndSettle();
    expect(
      tester.widget<MarkerLayer>(find.byType(MarkerLayer)).markers,
      hasLength(2),
    );
  });
  testWidgets(
    'nearby spots group while their markers overlap and separate after zooming',
    (tester) async {
      final spots = [
        ScopedSpot(meadow, PublishedSpot.fromJson(summary())),
        ScopedSpot(
          forest,
          PublishedSpot.fromJson(
            summary(
              id: '33333333-3333-4333-8333-333333333333',
              latitude: 54.0015,
            ),
          ),
        ),
      ];
      List<ScopedSpot>? selected;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ProjectMap(
              spots: spots,
              onSelect: (group) => selected = group,
              createTileProvider: () => TestTileProvider(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        tester.widget<MarkerLayer>(find.byType(MarkerLayer)).markers,
        hasLength(1),
      );
      await tester.tap(find.byTooltip('2 spots at this location'));
      expect(selected, orderedEquals(spots));

      final zoomPoint =
          tester.getCenter(find.byType(FlutterMap)) + const Offset(150, 0);
      await tester.tapAt(zoomPoint);
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tapAt(zoomPoint);
      await tester.pumpAndSettle();
      await tester.tapAt(zoomPoint);
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tapAt(zoomPoint);
      await tester.pumpAndSettle();

      expect(
        tester.widget<MarkerLayer>(find.byType(MarkerLayer)).markers,
        hasLength(2),
      );
    },
  );
  testWidgets('overlapping spot groups retain every spot across zoom levels', (
    tester,
  ) async {
    final spots = [
      ScopedSpot(meadow, PublishedSpot.fromJson(summary(name: 'First'))),
      ScopedSpot(
        forest,
        PublishedSpot.fromJson(
          summary(
            id: '33333333-3333-4333-8333-333333333333',
            name: 'Second',
            latitude: 54.003,
          ),
        ),
      ),
      ScopedSpot(
        meadow,
        PublishedSpot.fromJson(
          summary(
            id: '44444444-4444-4444-8444-444444444444',
            name: 'Third',
            latitude: 54.0042,
          ),
        ),
      ),
    ];
    List<ScopedSpot>? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ProjectMap(
            spots: spots,
            onSelect: (group) => selected = group,
            createTileProvider: () => TestTileProvider(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final controller = tester
        .widget<FlutterMap>(find.byType(FlutterMap))
        .mapController!;
    List<String> markerLabels() => tester
        .widget<MarkerLayer>(find.byType(MarkerLayer))
        .markers
        .map((marker) => (marker.child as Tooltip).message!)
        .toList();
    void expectGroupMarkerCentered(List<ScopedSpot> members) {
      final camera = controller.camera;
      final marker = tester
          .widget<MarkerLayer>(find.byType(MarkerLayer))
          .markers
          .singleWhere(
            (marker) =>
                (marker.child as Tooltip).message ==
                '${members.length} spots at this location',
          );
      final center =
          members.fold<Offset>(
            Offset.zero,
            (sum, member) =>
                sum +
                camera.latLngToScreenOffset(
                  LatLng(member.spot.latitude, member.spot.longitude),
                ),
          ) /
          members.length.toDouble();
      expect(
        (camera.latLngToScreenOffset(marker.point) - center).distance,
        lessThan(1),
      );
    }

    controller.move(controller.camera.center, 19);
    await tester.pumpAndSettle();
    expect(markerLabels(), hasLength(3));
    expect(
      tester
          .widget<MarkerLayer>(find.byType(MarkerLayer))
          .markers
          .map((marker) => marker.point),
      orderedEquals([
        for (final selected in spots)
          LatLng(selected.spot.latitude, selected.spot.longitude),
      ]),
    );

    controller.move(controller.camera.center, 16);
    await tester.pumpAndSettle();
    expect(markerLabels(), hasLength(3));

    controller.move(controller.camera.center, 15);
    await tester.pumpAndSettle();
    expect(markerLabels(), contains('2 spots at this location'));
    expectGroupMarkerCentered(spots.sublist(1));
    final twoSpotCenter = tester
        .widget<MarkerLayer>(find.byType(MarkerLayer))
        .markers
        .singleWhere(
          (marker) =>
              (marker.child as Tooltip).message == '2 spots at this location',
        )
        .point;

    controller.move(controller.camera.center, 14);
    await tester.pumpAndSettle();
    expect(markerLabels(), ['3 spots at this location']);
    expectGroupMarkerCentered(spots);
    final threeSpotCenter = tester
        .widget<MarkerLayer>(find.byType(MarkerLayer))
        .markers
        .single
        .point;
    expect(threeSpotCenter.latitude, lessThan(twoSpotCenter.latitude));
    void expectStableCenter() {
      final center = tester
          .widget<MarkerLayer>(find.byType(MarkerLayer))
          .markers
          .single
          .point;
      expect(center.latitude, closeTo(threeSpotCenter.latitude, 0.00001));
      expect(center.longitude, closeTo(threeSpotCenter.longitude, 0.00001));
    }

    await tester.tap(find.byTooltip('3 spots at this location'));
    expect(selected, orderedEquals(spots));

    controller.move(controller.camera.center, 13);
    await tester.pumpAndSettle();
    expect(markerLabels(), ['3 spots at this location']);
    expectGroupMarkerCentered(spots);
    expectStableCenter();

    controller.rotate(45);
    await tester.pumpAndSettle();
    expect(markerLabels(), ['3 spots at this location']);
    expectGroupMarkerCentered(spots);
    expectStableCenter();
    controller.rotate(0);
    await tester.pumpAndSettle();

    controller.move(controller.camera.center, 5);
    await tester.pumpAndSettle();
    expect(markerLabels(), ['3 spots at this location']);
    expectStableCenter();

    controller.move(controller.camera.center, 2);
    await tester.pumpAndSettle();
    expect(markerLabels(), ['3 spots at this location']);
    expectStableCenter();

    controller.move(controller.camera.center, 16);
    await tester.pumpAndSettle();
    expect(markerLabels(), hasLength(3));
  });
  testWidgets('a deliberate twist can rotate after pinch zoom starts', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ProjectMap(createTileProvider: () => TestTileProvider()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final controller = tester
        .widget<FlutterMap>(find.byType(FlutterMap))
        .mapController!;
    final center = tester.getCenter(find.byType(FlutterMap));
    final first = await tester.startGesture(center + const Offset(-80, 0));
    final second = await tester.startGesture(
      center + const Offset(80, 0),
      pointer: 2,
    );
    await tester.pump();
    await first.moveTo(center + const Offset(-90, 0));
    await second.moveTo(center + const Offset(90, 0));
    await tester.pump();
    await first.moveTo(center + const Offset(-110, 0));
    await second.moveTo(center + const Offset(110, 0));
    await tester.pump();
    expect(controller.camera.zoom, greaterThan(5));

    for (var degrees = 5; degrees <= 50; degrees += 5) {
      final angle = degrees * math.pi / 180;
      final fingerOffset = Offset(110 * math.cos(angle), 110 * math.sin(angle));
      await first.moveTo(center - fingerOffset);
      await second.moveTo(center + fingerOffset);
      await tester.pump(const Duration(milliseconds: 16));
      if (degrees == 20) {
        expect(controller.camera.rotation.abs(), lessThan(2));
      }
    }
    expect(controller.camera.rotation.abs(), greaterThan(10));
    await first.up();
    await second.up();
  });
  testWidgets(
    'invalid map configuration displays a local error instead of requesting tiles',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ProjectMap(
              configuration: const MapConfiguration(tileUrl: 'http://invalid'),
              createTileProvider: () =>
                  throw StateError('must not request tiles'),
            ),
          ),
        ),
      );
      expect(
        find.textContaining('Map configuration is invalid'),
        findsOneWidget,
      );
      expect(find.byType(FlutterMap), findsNothing);
    },
  );
  testWidgets(
    'tile failure displays retry and can recover with a new provider',
    (tester) async {
      var fail = true;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ProjectMap(
              createTileProvider: () => TestTileProvider(fail: fail),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Map tiles unavailable'), findsOneWidget);
      fail = false;
      await tester.tap(find.text('Retry map'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Map tiles unavailable'), findsNothing);
      expect(find.byType(FlutterMap), findsOneWidget);
    },
  );
}
