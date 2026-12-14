import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:rewilding_app/access/project_access_api.dart';
import 'package:rewilding_app/captures/capture_camera.dart';
import 'package:rewilding_app/captures/capture_files.dart';
import 'package:rewilding_app/captures/capture_library.dart';
import 'package:rewilding_app/captures/capture_location.dart';
import 'package:rewilding_app/captures/capture_record.dart';
import 'package:rewilding_app/captures/capture_repository.dart';
import 'package:rewilding_app/captures/capture_store.dart';
import 'package:rewilding_app/projects/project_api.dart';
import 'package:rewilding_app/projects/project_controller.dart';
import 'package:rewilding_app/projects/project_screen.dart';
import 'package:rewilding_app/projects/project_store.dart';

import '../test/access/test_secrets.dart';
import '../test/captures/capture_screen_test.dart' show captureProject;

class CaptureFeedbackTiles extends TileProvider {
  @override
  ImageProvider<Object> getImage(
    TileCoordinates coordinates,
    TileLayer options,
  ) => MemoryImage(
    base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGN49f7ZfwAJRQO/bnifiwAAAABJRU5ErkJggg==',
    ),
  );
}

class CaptureFeedbackLocation extends CaptureLocation {
  StreamController<CapturePosition>? pending;
  @override
  Future<CapturePosition> current() async => CapturePosition(
    latitude: 54,
    longitude: -2,
    accuracy: 5,
    measuredAt: DateTime.now(),
  );
  @override
  Stream<CapturePosition> readings() => pending?.stream ?? super.readings();
  @override
  Future<void> openSettings() async {}
}

class CaptureFeedbackCamera extends DeviceCaptureCamera {
  final sources = <String>[];
  @override
  Future<String> takePicture() async {
    final source = await super.takePicture();
    sources.add(source);
    return source;
  }
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'GPS progress, native camera and map geometry survive new spot creation',
    (tester) async {
      final support = await getApplicationSupportDirectory();
      final root = await support.createTemp('capture-feedback-');
      final evidence = await Directory(
        '${support.path}/capture-feedback-evidence',
      ).create();
      final cache = await Directory('${root.path}/cache').create();
      final repository = CaptureRepository(
        await CaptureStore.open(
          databaseFactory,
          '${root.path}/captures.sqlite',
        ),
        CaptureFiles(Directory('${root.path}/originals'), cache),
      );
      final camera = CaptureFeedbackCamera();
      final location = CaptureFeedbackLocation();
      final library = CaptureLibrary(
        openRepository: () async => repository,
        createCamera: () => camera,
        location: location,
      );
      final store = await ProjectStore.open(
        databaseFactory,
        '${root.path}/projects.sqlite',
      );
      await store.save(captureProject);
      final client = MockClient((_) async => http.Response('{}', 503));
      final discovery = ProjectApi(client, allowLocalHttp: false);
      final controller = ProjectController(discovery, store);
      final secrets = TestSecrets();
      await controller.load();
      await library.open();
      Future<void> waitFor(Finder finder) async {
        final end = DateTime.now().add(const Duration(seconds: 15));
        while (finder.evaluate().isEmpty && DateTime.now().isBefore(end)) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(finder, findsWidgets);
      }

      Future<void> screenshot(String name) async {
        await tester.pump();
        await File('${evidence.path}/$name.png')
            .writeAsBytes(await binding.takeScreenshot(name));
      }

      try {
        await tester.pumpWidget(
          MaterialApp(
            home: ProjectScreen(
              controller: controller,
              accessApi: ProjectAccessApi(discovery, client),
              administratorSecrets: secrets,
              captureLibrary: library,
              createTileProvider: CaptureFeedbackTiles.new,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await binding.convertFlutterSurfaceToImage();
        await tester.pumpAndSettle();
        final mapFinder = find.byType(FlutterMap);
        final before = tester.getRect(mapFinder);
        final mapController = tester
            .widget<FlutterMap>(mapFinder)
            .mapController!;
        final center = mapController.camera.center;
        final zoom = mapController.camera.zoom;
        await screenshot('map-before');
        await tester.tap(find.text('New spot'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Meadow'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('spot-name')),
          'Native viewport check',
        );
        location.pending = StreamController<CapturePosition>();
        await tester.tap(find.text('Open camera'));
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        await screenshot('gps-waiting');
        var updates = location.pending!;
        await tester.binding.handlePopRoute();
        updates.add(await location.current());
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('spot-name')), findsOneWidget);
        expect(repository.records, isEmpty);
        expect(camera.sources, isEmpty);
        await updates.close();
        location.pending = StreamController<CapturePosition>();
        updates = location.pending!;
        await tester.tap(find.text('Open camera'));
        await tester.pump(const Duration(milliseconds: 400));
        updates.add(
          CapturePosition(
            latitude: 54,
            longitude: -2,
            accuracy: 80,
            measuredAt: DateTime.now(),
          ),
        );
        await tester.pump();
        expect(find.text('Reported accuracy: 80.0 metres'), findsOneWidget);
        await screenshot('gps-poor');
        location.pending = null;
        updates.add(await location.current());
        await waitFor(find.byType(CameraPreview));
        await tester.pumpAndSettle();
        expect(find.text('Take photograph').hitTestable(), findsOneWidget);
        await screenshot('camera-preview');
        await SystemChrome.setPreferredOrientations([
          DeviceOrientation.landscapeLeft,
        ]);
        await tester.pumpAndSettle();
        expect(find.text('Take photograph').hitTestable(), findsOneWidget);
        await screenshot('camera-landscape');
        await SystemChrome.setPreferredOrientations([
          DeviceOrientation.portraitUp,
        ]);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Take photograph'));
        await waitFor(find.text('Saved on this phone — not uploaded'));
        expect(repository.records.single.state, CaptureState.complete);
        expect(camera.sources, hasLength(1));
        await screenshot('saved');
        await tester.tap(find.text('Done'));
        await tester.pumpAndSettle();
        expect(find.text('Choose a project'), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(tester.getRect(mapFinder), before);
        expect(mapController.camera.nonRotatedSize, before.size);
        expect(mapController.camera.center, center);
        expect(mapController.camera.zoom, zoom);
        await screenshot('map-after');
        await File('${evidence.path}/geometry.json').writeAsString(
          jsonEncode({
            'before': before.toString(),
            'after': tester.getRect(mapFinder).toString(),
            'cameraSize': mapController.camera.nonRotatedSize.toString(),
            'viewInsets': MediaQuery.viewInsetsOf(tester.element(mapFinder))
                .toString(),
          }),
        );
        expect(tester.takeException(), isNull);
        await updates.close();
      } finally {
        await SystemChrome.setPreferredOrientations([]);
        await tester.pumpWidget(const SizedBox());
        await camera.close();
        await library.close();
        controller.dispose();
        secrets.dispose();
        client.close();
        await store.database.close();
        for (final source in camera.sources) {
          if (await File(source).exists()) await File(source).delete();
        }
        await root.delete(recursive: true);
      }
    },
    skip: !const bool.fromEnvironment('RUN_CAMERA_SMOKE'),
  );
  testWidgets(
    'native foreground GPS stream produces a reading without changing saved projects',
    (tester) async {
      final position = await DeviceCaptureLocation().readings().first.timeout(
        const Duration(seconds: 25),
      );
      expect(position.latitude.isFinite, isTrue);
      expect(position.longitude.isFinite, isTrue);
      expect(position.accuracy.isFinite, isTrue);
      expect(position.accuracy, greaterThanOrEqualTo(0));
      expect(
        DateTime.now().difference(position.measuredAt).abs(),
        lessThan(const Duration(seconds: 30)),
      );
    },
    skip: !const bool.fromEnvironment('RUN_CAMERA_SMOKE'),
  );
}
