import 'dart:async';
import 'dart:io';

import 'package:rewilding_app/community/community.dart';
import 'package:rewilding_app/community/community_scope.dart';
import 'package:rewilding_app/spots/shared_spots.dart';
import 'package:rewilding_app/spots/shared_spot.dart';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:rewilding_app/captures/capture_camera.dart';
import 'package:rewilding_app/captures/capture_library.dart';
import 'package:rewilding_app/captures/capture_location.dart';
import 'package:rewilding_app/captures/capture_files.dart';
import 'package:rewilding_app/captures/capture_record.dart';
import 'package:rewilding_app/captures/capture_repository.dart';
import 'package:rewilding_app/captures/capture_screen.dart';
import 'package:rewilding_app/captures/capture_session.dart';
import 'package:rewilding_app/captures/capture_store.dart';
import 'package:rewilding_app/captures/saved_captures_screen.dart';
import 'package:rewilding_app/projects/project.dart';

import '../support/test_tile_provider.dart';

class BlockedSpots extends Fake implements SharedSpots {
  @override
  Future<void> checkCaptureAccess(Project project) async =>
      throw const SpotReadFailure(SpotFailureKind.contributorBlocked);
}

class TestCommunity extends Fake implements Community {
  @override
  String contributorId(String baseUrl, String installationId) => 'a' * 64;
}

class TestCamera implements CaptureCamera {
  TestCamera(this.source);
  File source;
  int shutters = 0;
  int openings = 0;
  Offset? focusedPoint;
  bool denyPermission = false;
  bool denySensors = false;
  bool fail = false;
  Completer<void>? shutterGate;
  Completer<void>? closeGate;
  List<int>? captureBytes;
  final orientationValue = ValueNotifier<CaptureOrientation?>(
    CaptureOrientation.portraitUp,
  );
  @override
  ValueListenable<CaptureOrientation?> get orientationChanges =>
      orientationValue;
  CaptureOrientation get orientation => orientationValue.value!;
  set orientation(CaptureOrientation value) => orientationValue.value = value;
  @override
  Future<void> initialize() async {
    openings++;
    if (denySensors) throw const CaptureSensorsPermissionDenied();
    if (denyPermission) {
      throw const CaptureFailure(
        'Camera permission is required. Allow it in app settings and retry.',
      );
    }
  }

  @override
  Widget preview({double? aspectRatio}) => const ColoredBox(
    key: ValueKey('live-camera'),
    color: Colors.green,
    child: Center(child: Text('Live camera')),
  );
  @override
  Future<bool> focusAt(Offset visiblePoint, Size viewport) async {
    focusedPoint = visiblePoint;
    return true;
  }

  @override
  Future<CaptureSettings> prepare() async =>
      CaptureSettings(cameraName: 'rear-0', orientation: orientation);
  @override
  Future<String> takePicture() async {
    shutters++;
    await shutterGate?.future;
    if (fail) throw const CaptureFailure('Camera was interrupted. Retry.');
    await source.writeAsBytes(
      captureBytes ?? File('test/fixtures/map_tile.png').readAsBytesSync(),
      flush: true,
    );
    return source.path;
  }

  @override
  Future<void> releaseOrientation() async {}
  @override
  Future<void> close() async => closeGate?.future;
}

class TestLocation extends CaptureLocation {
  double accuracy = 5;
  Completer<CapturePosition>? pending;
  Stream<CapturePosition>? updates;
  int requests = 0;
  @override
  Future<CapturePosition> current() async {
    requests++;
    return pending?.future ??
        CapturePosition(
          latitude: 54,
          longitude: -2,
          accuracy: accuracy,
          measuredAt: DateTime.now(),
        );
  }

  @override
  Stream<CapturePosition> readings() async* {
    yield await current();
    if (updates != null) yield* updates!;
  }

  @override
  Future<void> openSettings() async {}
}

const captureProject = Project(
  installationId: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  name: 'Meadow',
  baseUrl: 'https://meadow.example',
  allowVisitorSpotCreation: true,
  tileUrl: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
  attribution: 'OSM',
);
Future<void> waitFor(
  WidgetTester tester,
  Finder finder, {
  int attempts = 100,
}) async {
  for (var i = 0; i < attempts; i++) {
    await tester.pump();
    if (finder.evaluate().isNotEmpty) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  expect(finder, findsWidgets);
}

Future<void> waitForLocation(WidgetTester tester) async {
  for (var i = 0; i < 100; i++) {
    await tester.pump();
    if (find.text('Set spot location').evaluate().isNotEmpty) return;
    if (find.text('Review photograph').evaluate().isNotEmpty) {
      await tester.runAsync(() => tester.tap(find.text('Confirm photo')));
      break;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  await waitFor(tester, find.text('Set spot location'));
}

void main() {
  sqfliteFfiInit();
  late Directory dir;
  late CaptureLibrary library;
  late CaptureRepository repo;
  late TestCamera camera;
  late TestLocation location;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('capture-ui-');
    final cache = await Directory('${dir.path}/cache').create();
    camera = TestCamera(File('${cache.path}/CAP123.jpg'));
    location = TestLocation();
    repo = CaptureRepository(
      await CaptureStore.open(databaseFactoryFfi, '${dir.path}/db.sqlite'),
      CaptureFiles(Directory('${dir.path}/originals'), cache),
    );
    library = CaptureLibrary(
      openRepository: () async => repo,
      createCamera: () => camera,
      location: location,
    );
    await library.open();
  });
  tearDown(() async {
    await library.close();
    await dir.delete(recursive: true);
  });
  testWidgets('blocked new spot shows support before camera starts', (
    tester,
  ) async {
    await tester.pumpWidget(
      CommunityScope(
        community: TestCommunity(),
        spots: BlockedSpots(),
        child: MaterialApp(
          home: CaptureScreen(
            project: captureProject,
            library: library,
            createTileProvider: () => TestTileProvider(),
          ),
        ),
      ),
    );
    await tester.enterText(find.byKey(const ValueKey('spot-name')), 'Old oak');
    await tester.ensureVisible(find.text('Open camera'));
    await tester.tap(find.text('Open camera'));
    await waitFor(tester, find.text('support@oxbowapp.io'));
    expect(camera.openings, 0);
  });
  Future<void> openCamera(
    WidgetTester tester, {
    double textScale = 1,
    DateTime Function()? now,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: CaptureScreen(
          project: captureProject,
          library: library,
          now: now,
          createTileProvider: () => TestTileProvider(),
        ),
      ),
    );
    await tester.enterText(find.byKey(const ValueKey('spot-name')), 'Old oak');
    await tester.scrollUntilVisible(
      find.text('Open camera'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Open camera'));
    await waitFor(tester, find.text('Take photograph'));
  }

  testWidgets('empty name is rejected before camera opens', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: CaptureScreen(project: captureProject, library: library),
      ),
    );
    await tester.tap(find.text('Open camera'));
    await tester.pump();
    expect(find.textContaining('Enter a spot name'), findsOneWidget);
    expect(camera.openings, 0);
    expect(repo.records, isEmpty);
  });
  testWidgets('new spot setup uses the description editor pattern', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: CaptureScreen(project: captureProject, library: library),
      ),
    );
    expect(find.text('Create a photo spot'), findsOneWidget);
    const markdownHint =
        'Markdown supported · headings, lists, emphasis and links';
    expect(find.text(markdownHint), findsOneWidget);
    expect(
      tester.getBottomLeft(find.text(markdownHint)).dy,
      lessThan(
        tester.getTopLeft(find.byKey(const ValueKey('spot-description'))).dy,
      ),
    );
    await tester.enterText(
      find.byKey(const ValueKey('spot-description')),
      'A **new oak** beside the path.',
    );
    await tester.tap(find.text('Preview'));
    await tester.pump();
    expect(find.text(markdownHint), findsOneWidget);
    expect(find.textContaining('new oak', findRichText: true), findsWidgets);
    expect(find.text('Open camera'), findsOneWidget);
  });
  testWidgets('camera opens immediately while GPS is still pending', (
    tester,
  ) async {
    location.pending = Completer<CapturePosition>();
    await tester.pumpWidget(
      MaterialApp(
        home: CaptureScreen(project: captureProject, library: library),
      ),
    );
    await tester.enterText(find.byKey(const ValueKey('spot-name')), 'Old oak');
    expect(tester.testTextInput.isVisible, isTrue);
    await tester.tap(find.text('Open camera'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Take photograph'), findsOneWidget);
    expect(tester.testTextInput.isVisible, isFalse);
    expect(camera.openings, 1);
    expect(repo.records, isEmpty);
    location.pending!.complete(
      CapturePosition(
        latitude: 54,
        longitude: -2,
        accuracy: 5,
        measuredAt: DateTime.now(),
      ),
    );
    await tester.pumpAndSettle();
    expect(camera.openings, 1);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets(
    'new spot camera uses available space and keeps shutter visible',
    (tester) async {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await openCamera(tester);
      await tester.pumpAndSettle();
      final preview = tester.getRect(find.byKey(const ValueKey('live-camera')));
      final shutter = tester.getRect(
        find.widgetWithText(FilledButton, 'Take photograph'),
      );
      expect(preview.height, greaterThan(900 * .6));
      expect(preview.bottom, 900);
      expect(preview.top, 0);
      expect(shutter.bottom, lessThanOrEqualTo(preview.bottom));
      expect(find.text('Take photograph').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets('tapping the preview focuses without firing the shutter', (
    tester,
  ) async {
    await openCamera(tester);
    final preview = tester.getRect(find.byKey(const ValueKey('live-camera')));
    await tester.tapAt(preview.center);
    await tester.pump();
    expect(camera.focusedPoint, isNotNull);
    expect(camera.shutters, 0);
    expect(find.byKey(const ValueKey('focus-indicator')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('saved photo waits for review confirmation before location', (
    tester,
  ) async {
    await openCamera(tester);
    await tester.runAsync(() => tester.tap(find.text('Take photograph')));
    await waitFor(tester, find.text('Review photograph'));
    expect(repo.records.single.state, CaptureState.review);
    expect(repo.records.single.upload, isNull);
    await tester.tap(find.byKey(const ValueKey('review-open-fullscreen')));
    await waitFor(
      tester,
      find.byKey(const ValueKey('fullscreen-photo-viewer')),
    );
    expect(
      tester
          .widget<Slider>(find.byKey(const ValueKey('fullscreen-photo-slider')))
          .onChanged,
      isNull,
    );
    await tester.tap(find.byTooltip('Close fullscreen'));
    await waitFor(tester, find.text('Review photograph'));
    await tester.runAsync(() => tester.tap(find.text('Confirm photo')));
    await waitForLocation(tester);
    expect(repo.records.single.state, CaptureState.awaitingLocation);
    await tester.pageBack();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('cancel keeps the gallery original and never queues an upload', (
    tester,
  ) async {
    await openCamera(tester);
    await tester.runAsync(() => tester.tap(find.text('Take photograph')));
    await waitFor(tester, find.text('Review photograph'));
    final original = repo.files.file(repo.records.single.relativePath!);
    await tester.runAsync(() => tester.tap(find.text('Cancel')));
    for (
      var i = 0;
      i < 100 && repo.records.single.state != CaptureState.discarded;
      i++
    ) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    expect(repo.records.single.state, CaptureState.discarded);
    expect(repo.records.single.upload, isNull);
    expect(await tester.runAsync(original.exists), true);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('retake reopens the camera and preserves the first original', (
    tester,
  ) async {
    await openCamera(tester);
    await tester.runAsync(() => tester.tap(find.text('Take photograph')));
    await waitFor(tester, find.text('Review photograph'));
    final original = repo.files.file(repo.records.single.relativePath!);
    await tester.runAsync(() => tester.tap(find.text('Retake')));
    await waitFor(tester, find.text('Take photograph'));
    expect(camera.shutters, 1);
    expect(camera.openings, 2);
    expect(repo.records.single.state, CaptureState.discarded);
    expect(await tester.runAsync(original.exists), true);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets(
    'landscape camera fills the viewport without rotating the screen again',
    (tester) async {
      tester.view.physicalSize = const Size(900, 400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await openCamera(tester);
      final rotation = find.ancestor(
        of: find.byKey(const ValueKey('live-camera')),
        matching: find.byType(RotatedBox),
      );
      expect(rotation, findsNothing);
      expect(
        tester.getSize(find.byKey(const ValueKey('live-camera'))),
        const Size(900, 400),
      );
      expect(find.text('Take photograph').hitTestable(), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );
  for (final size in [const Size(400, 900), const Size(900, 400)]) {
    testWidgets(
      'new spot camera and shutter remain usable at $size with large text',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await openCamera(tester, textScale: 2);
        await tester.pumpAndSettle();
        expect(
          tester
              .getSize(find.byKey(const ValueKey('live-camera')))
              .shortestSide,
          greaterThan(100),
        );
        expect(find.text('Take photograph').hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
  testWidgets(
    'denied camera permission is not automatically requested again on resume',
    (tester) async {
      camera.denyPermission = true;
      await openCamera(tester);
      await waitFor(
        tester,
        find.textContaining('Camera permission is required'),
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(camera.openings, 1);
      expect(find.text('Retry camera'), findsWidgets);
      expect(repo.records, isEmpty);
    },
  );
  testWidgets('shutter saves a draft before opening the location map', (
    tester,
  ) async {
    await openCamera(tester);
    final requestsBeforeShutter = location.requests;
    await tester.runAsync(() => tester.tap(find.text('Take photograph')));
    await waitForLocation(tester);
    await tester.pump(const Duration(milliseconds: 400));
    expect(location.requests, greaterThanOrEqualTo(requestsBeforeShutter));
    expect(camera.shutters, 1);
    expect(repo.records.single.state, CaptureState.awaitingLocation);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('no GPS fix still opens the map with a resumable draft', (
    tester,
  ) async {
    location.pending = Completer<CapturePosition>();
    await openCamera(tester);
    await tester.runAsync(() => tester.tap(find.text('Take photograph')));
    await waitForLocation(tester);
    expect(find.text('Finding GPS…'), findsOneWidget);
    expect(find.text('Choose this location manually'), findsOneWidget);
    expect(repo.records.single.state, CaptureState.awaitingLocation);
    expect(repo.records.single.intent!.position, isNull);
    expect(repo.records.single.upload, isNull);
    location.pending!.completeError(
      const CaptureFailure('Location unavailable.'),
    );
    await tester.pump(const Duration(milliseconds: 400));
    await tester.runAsync(
      () => tester.tap(find.text('Choose this location manually')),
    );
    await waitFor(tester, find.text('Photo spot'));
    expect(find.text('Spot upload'), findsOneWidget);
    expect(repo.records.single.state, CaptureState.complete);
    expect(repo.records.single.intent!.spotPositionSelection, 'userConfirmed');
    expect(repo.records.single.upload, isNotNull);
  });
  testWidgets('confirmed new spot returns to the map with its saved record', (
    tester,
  ) async {
    location.pending = Completer<CapturePosition>();
    CaptureRecord? completed;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => FilledButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => CaptureScreen(
                    project: captureProject,
                    library: library,
                    createTileProvider: () => TestTileProvider(),
                    onSpotCreated: (record) => completed = record,
                  ),
                ),
              ),
              child: const Text('Main map'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Main map'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('spot-name')), 'Old oak');
    await tester.tap(find.text('Open camera'));
    await waitFor(tester, find.text('Take photograph'));
    await tester.runAsync(() => tester.tap(find.text('Take photograph')));
    await waitForLocation(tester);
    location.pending!.completeError(
      const CaptureFailure('Location unavailable.'),
    );
    await tester.pump(const Duration(milliseconds: 400));
    await tester.runAsync(
      () => tester.tap(find.text('Choose this location manually')),
    );
    await waitFor(tester, find.text('Main map'));
    expect(find.text('Choose a project'), findsNothing);
    expect(completed?.state, CaptureState.complete);
    expect(completed?.id, repo.records.single.id);
  });
  testWidgets(
    'resumed location draft returns to the main map after confirmation',
    (tester) async {
      location.pending = Completer<CapturePosition>();
      final draftId = await tester.runAsync(
        () => saveCameraCapture(
          camera: camera,
          repository: repo,
          project: captureProject,
          spotName: 'Old oak',
          position: null,
          repeatTarget: null,
          onIntentPrepared: (_) {},
        ),
      );
      CaptureRecord? completed;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => FilledButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => SavedCapturesScreen(
                      library: library,
                      projects: const [captureProject],
                      createTileProvider: () => TestTileProvider(),
                      onSpotCreated: (record) => completed = record,
                    ),
                  ),
                ),
                child: const Text('Main map'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Main map'));
      await waitFor(tester, find.text('Saved captures'));
      await tester.tap(find.text('Old oak'));
      await waitFor(tester, find.text('Saved photograph'));
      await tester.tap(find.text('Review photograph'));
      await waitFor(tester, find.text('Confirm photo'));
      await tester.tap(find.text('Confirm photo'));
      await waitFor(tester, find.text('Finding GPS…'));
      location.pending!.completeError(
        const CaptureFailure('Location unavailable.'),
      );
      await tester.pump(const Duration(milliseconds: 400));
      await tester.runAsync(
        () => tester.tap(find.text('Choose this location manually')),
      );
      for (var i = 0; i < 100 && completed == null; i++) {
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      expect(completed?.id, draftId);
      expect(completed?.state, CaptureState.complete);
      await tester.pumpAndSettle();
      expect(find.text('Saved captures'), findsNothing);
    },
  );
  testWidgets('map keeps manual placement available when GPS fails', (
    tester,
  ) async {
    final updates = StreamController<CapturePosition>.broadcast();
    addTearDown(updates.close);
    location.updates = updates.stream;
    await openCamera(tester);
    await tester.runAsync(() => tester.tap(find.text('Take photograph')));
    await waitForLocation(tester);
    await tester.pump(const Duration(milliseconds: 400));
    updates.addError(const CaptureFailure('Location permission is required.'));
    await tester.pump();
    expect(find.byTooltip('Retry GPS'), findsOneWidget);
    expect(find.byTooltip('Location settings'), findsOneWidget);
    expect(find.text('Continue with this location'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'preview accepts a fresher GPS fix without delaying the shutter',
    (tester) async {
      final updates = StreamController<CapturePosition>.broadcast();
      addTearDown(updates.close);
      location.updates = updates.stream;
      await openCamera(tester);
      updates.add(
        CapturePosition(
          latitude: 54.1,
          longitude: -2.1,
          accuracy: 3,
          measuredAt: DateTime.now(),
        ),
      );
      await waitFor(tester, find.text('GPS accuracy 3 m'));
      final requestsBeforeShutter = location.requests;
      await tester.runAsync(() => tester.tap(find.text('Take photograph')));
      await waitForLocation(tester);
      expect(location.requests, greaterThanOrEqualTo(requestsBeforeShutter));
      expect(repo.records.single.intent!.position!.latitude, 54.1);
    },
  );
  testWidgets('GPS failure stays visible and the shutter remains available', (
    tester,
  ) async {
    final updates = StreamController<CapturePosition>.broadcast();
    addTearDown(updates.close);
    location.updates = updates.stream;
    var now = DateTime.now();
    await openCamera(tester, now: () => now);
    now = now.add(const Duration(seconds: 31));
    updates.addError(const CaptureFailure('Location permission is required.'));
    await waitFor(tester, find.text('Location permission is required.'));
    expect(find.text('Open settings'), findsOneWidget);
    await tester.pump(const Duration(seconds: 31));
    expect(find.text('Location permission is required.'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Take photograph'),
          )
          .onPressed,
      isNotNull,
    );
    expect(camera.shutters, 0);
  });
  testWidgets('manual map placement stays fixed until Reset to GPS', (
    tester,
  ) async {
    final updates = StreamController<CapturePosition>.broadcast();
    addTearDown(updates.close);
    location.updates = updates.stream;
    await openCamera(tester);
    await tester.runAsync(() => tester.tap(find.text('Take photograph')));
    await waitForLocation(tester);
    await tester.pump(const Duration(milliseconds: 400));
    final pin = find.byKey(const ValueKey('selected-location-pin'));
    expect(pin, findsOneWidget);
    final pinCentre = tester.getCenter(pin);
    expect(
      tester.widget<FlutterMap>(find.byType(FlutterMap)).options.onTap,
      isNull,
    );
    await tester.tapAt(const Offset(100, 220));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Pin placed by you'), findsNothing);
    final gesture = await tester.startGesture(const Offset(320, 270));
    await gesture.moveBy(const Offset(50, 0));
    await tester.pump(const Duration(milliseconds: 50));
    await gesture.moveBy(const Offset(50, 0));
    await tester.pump(const Duration(milliseconds: 50));
    await gesture.moveBy(const Offset(50, 0));
    await gesture.up();
    await tester.pump();
    expect((tester.getCenter(pin) - pinCentre).distance, lessThan(1));
    expect(find.text('Pin placed by you'), findsOneWidget);
    final placedCenter = MapCamera.of(tester.element(find.byType(MarkerLayer)))
        .center;
    expect(placedCenter, isNot(const LatLng(54, -2)));
    updates.add(
      CapturePosition(
        latitude: 55,
        longitude: -3,
        accuracy: 1,
        measuredAt: DateTime.now(),
      ),
    );
    await tester.pump();
    expect(find.text('Pin placed by you'), findsOneWidget);
    expect(
      MapCamera.of(tester.element(find.byType(MarkerLayer))).center,
      placedCenter,
    );
    await tester.tap(find.text('Reset to GPS'));
    await tester.pump();
    expect(find.text('Following accurate GPS'), findsOneWidget);
    expect((tester.getCenter(pin) - pinCentre).distance, lessThan(1));
    expect(
      MapCamera.of(tester.element(find.byType(MarkerLayer))).center,
      const LatLng(55, -3),
    );
  });
  testWidgets('GPS pin opens with roughly 50 metres across the map', (
    tester,
  ) async {
    await openCamera(tester);
    await tester.runAsync(() => tester.tap(find.text('Take photograph')));
    await waitForLocation(tester);
    await tester.pump(const Duration(milliseconds: 400));

    final map = find.byType(FlutterMap);
    final camera = MapCamera.of(tester.element(find.byType(MarkerLayer)));
    final size = tester.getSize(map);
    final west = camera.screenOffsetToLatLng(Offset(0, size.height / 2));
    final east = camera.screenOffsetToLatLng(
      Offset(size.width, size.height / 2),
    );
    final widthMetres = const Distance().as(LengthUnit.Meter, west, east);
    expect(widthMetres, inInclusiveRange(30, 80));
  });
  testWidgets('pin stays local while GPS has no reading', (tester) async {
    location.pending = Completer<CapturePosition>();
    await openCamera(tester);
    await tester.runAsync(() => tester.tap(find.text('Take photograph')));
    await waitForLocation(tester);
    await tester.pump(const Duration(milliseconds: 400));

    final map = find.byType(FlutterMap);
    final camera = MapCamera.of(tester.element(find.byType(MarkerLayer)));
    final size = tester.getSize(map);
    final west = camera.screenOffsetToLatLng(Offset(0, size.height / 2));
    final east = camera.screenOffsetToLatLng(
      Offset(size.width, size.height / 2),
    );
    final widthMetres = const Distance().as(LengthUnit.Meter, west, east);
    expect(widthMetres, inInclusiveRange(150, 350));
  });
  testWidgets('location map controls fit a landscape phone with large text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await openCamera(tester, textScale: 2);
    await tester.runAsync(() => tester.tap(find.text('Take photograph')));
    await waitForLocation(tester);
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
    expect(find.textContaining('Continue with this location'), findsWidgets);
  });
  for (final orientation in [
    CaptureOrientation.portraitUp,
    CaptureOrientation.landscapeLeft,
  ]) {
    testWidgets(
      '$orientation original and destination are saved before success',
      (tester) async {
        camera.orientation = orientation;
        await openCamera(tester);
        expect(find.textContaining('Meadow'), findsWidgets);
        await tester.runAsync(() => tester.tap(find.text('Take photograph')));
        await waitForLocation(tester);
        final saved = repo.records.single;
        expect(saved.state, CaptureState.awaitingLocation);
        expect(saved.intent!.settings.orientation, orientation);
        expect(saved.intent!.projectId, captureProject.installationId);
        expect(saved.intent!.baseUrl, 'https://meadow.example');
        expect(
          await tester.runAsync(
            () => repo.files.file(saved.relativePath!).readAsBytes(),
          ),
          File('test/fixtures/map_tile.png').readAsBytesSync(),
        );
      },
    );
  }
  testWidgets(
    'double tap and background during shutter do not duplicate capture',
    (tester) async {
      camera.shutterGate = Completer<void>();
      await openCamera(tester);
      await tester.runAsync(() => tester.tap(find.text('Take photograph')));
      await waitFor(tester, find.text('Hold still'));
      for (var i = 0; i < 100 && repo.records.isEmpty; i++) {
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      await tester.pump();
      expect(repo.records, hasLength(1));
      expect(find.text('Hold still'), findsOneWidget);
      expect(find.byType(AppBar), findsNothing);
      expect(
        tester.getSize(find.byKey(const ValueKey('live-camera'))),
        tester.view.physicalSize / tester.view.devicePixelRatio,
      );
      expect(find.byKey(const ValueKey('capture-hold-still')), findsOneWidget);
      await tester.tap(find.text('Hold still'));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      camera.shutterGate!.complete();
      await waitForLocation(tester);
      expect(camera.shutters, 1);
      expect(repo.records, hasLength(1));
    },
  );
  testWidgets('saved frame stays full screen until review opens', (
    tester,
  ) async {
    camera.closeGate = Completer<void>();
    await openCamera(tester);
    await tester.runAsync(() => tester.tap(find.text('Take photograph')));
    for (
      var i = 0;
      i < 100 &&
          (repo.records.isEmpty ||
              repo.records.single.state != CaptureState.review);
      i++
    ) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    await tester.pump();
    expect(find.byType(AppBar), findsNothing);
    expect(find.text('Saving photograph…'), findsOneWidget);
    expect(
      tester.getSize(find.byType(Image).first),
      tester.view.physicalSize / tester.view.devicePixelRatio,
    );
    camera.closeGate!.complete();
    await waitFor(tester, find.text('Review photograph'));
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets(
    'camera interruption remains an incomplete entry without false success',
    (tester) async {
      camera.fail = true;
      await openCamera(tester);
      await tester.runAsync(() => tester.tap(find.text('Take photograph')));
      await waitFor(tester, find.textContaining('Camera was interrupted'));
      expect(find.text('Saved on this phone — not uploaded'), findsNothing);
      expect(repo.records.single.state, CaptureState.attention);
    },
  );
  testWidgets('failed intent commit never invokes the shutter', (tester) async {
    await tester.runAsync(
      () => repo.store.database.execute(
        "CREATE TRIGGER fail_intent BEFORE INSERT ON captures BEGIN SELECT RAISE(ABORT, 'disk full'); END",
      ),
    );
    await openCamera(tester);
    await tester.runAsync(() => tester.tap(find.text('Take photograph')));
    await waitFor(tester, find.textContaining('Could not complete capture'));
    expect(camera.shutters, 0);
    expect(repo.records, isEmpty);
    expect(find.text('Saved on this phone — not uploaded'), findsNothing);
  });
  testWidgets('failed completion keeps the original and never claims success', (
    tester,
  ) async {
    await tester.runAsync(
      () => repo.store.database.execute(
        "CREATE TRIGGER fail_completion BEFORE UPDATE OF state ON captures WHEN NEW.state = 'review' BEGIN SELECT RAISE(ABORT, 'disk full'); END",
      ),
    );
    await openCamera(tester);
    await tester.runAsync(() => tester.tap(find.text('Take photograph')));
    await waitFor(tester, find.textContaining('Could not save the photograph'));
    expect(repo.records.single.state, CaptureState.attention);
    expect(await tester.runAsync(() => camera.source.exists()), true);
    expect(find.text('Saved on this phone — not uploaded'), findsNothing);
  });
  testWidgets(
    'saved and unassociated recovered originals can be viewed offline',
    (tester) async {
      await tester.runAsync(() async {
        await camera.takePicture();
        await repo.reconcile();
      });
      await tester.pumpWidget(
        MaterialApp(home: SavedCapturesScreen(library: library)),
      );
      await tester.pump();
      expect(find.text('Recovered image — needs attention'), findsOneWidget);
      await tester.tap(find.text('Recovered image — needs attention'));
      await waitFor(tester, find.byType(Image));
      expect(find.textContaining('not assigned to a project'), findsOneWidget);
      expect(find.text('Saved on this phone — not uploaded'), findsNothing);
    },
  );
  testWidgets('landscape permission recovery controls remain reachable', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 360);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    camera.denyPermission = true;
    await openCamera(tester);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.textContaining('Camera permission is required'),
      80,
      scrollable: find.byType(Scrollable).first,
    );
    expect(tester.takeException(), isNull);
    await tester.scrollUntilVisible(
      find.text('Open settings'),
      80,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(find.text('Open settings').hitTestable(), findsOneWidget);
    expect(find.text('Meadow').hitTestable(), findsOneWidget);
    expect(find.text('https://meadow.example').hitTestable(), findsOneWidget);
  });
  testWidgets('landscape name entry scrolls when the keyboard reduces space', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 360);
    tester.view.devicePixelRatio = 1;
    tester.view.viewInsets = const FakeViewPadding(bottom: 150);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpWidget(
      MaterialApp(
        home: CaptureScreen(project: captureProject, library: library),
      ),
    );
    await tester.enterText(find.byKey(const ValueKey('spot-name')), 'Old oak');
    await tester.pump();
    expect(tester.takeException(), isNull);
    await tester.scrollUntilVisible(
      find.text('Open camera'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(find.text('Open camera').hitTestable(), findsOneWidget);
  });
  testWidgets('rotate view changes display without rewriting the original', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await camera.takePicture();
      await repo.reconcile();
    });
    await tester.pumpWidget(
      MaterialApp(home: SavedCapturesScreen(library: library)),
    );
    await tester.tap(find.text('Recovered photograph'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Rotate view'), findsOneWidget);
    await tester.runAsync(() => tester.tap(find.byTooltip('Rotate view')));
    await waitFor(
      tester,
      find.text('View rotated 90° counterclockwise'),
      attempts: 500,
    );
    final displayed = tester.widget<RotatedBox>(find.byType(RotatedBox));
    expect(displayed.quarterTurns, 3);
    expect(
      await tester.runAsync(
        () => repo.files.file(repo.records.single.relativePath!).readAsBytes(),
      ),
      File('test/fixtures/map_tile.png').readAsBytesSync(),
    );
  });
}
