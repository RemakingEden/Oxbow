import 'dart:io';

import 'package:rewilding_app/community/community_scope.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:rewilding_app/captures/capture_library.dart';
import 'package:rewilding_app/captures/capture_location.dart';
import 'package:rewilding_app/captures/capture_record.dart';
import 'package:rewilding_app/captures/capture_repository.dart';
import 'package:rewilding_app/captures/capture_store.dart';
import 'package:rewilding_app/captures/capture_files.dart';
import 'package:rewilding_app/captures/capture_screen.dart';
import 'package:rewilding_app/captures/repeat_capture.dart';
import 'package:rewilding_app/captures/capture_review_api.dart';
import 'package:rewilding_app/captures/capture_review_screen.dart';
import 'package:rewilding_app/projects/project.dart';

import '../spots/fixtures.dart' show meadow;
import 'capture_screen_test.dart'
    show TestCamera, waitFor, BlockedSpots, TestCommunity;

class MissingLocation extends CaptureLocation {
  int readingRequests = 0;
  @override
  Future<CapturePosition> current() async {
    readingRequests++;
    throw const CaptureFailure('Location permission is denied.');
  }

  @override
  Future<void> openSettings() async {}
}

void main() {
  sqfliteFfiInit();
  late Directory root;
  late CaptureLibrary library;
  late CaptureRepository repository;
  late TestCamera camera;
  late MissingLocation location;
  late RepeatCaptureTarget target;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('repeat-camera-');
    final cache = await Directory('${root.path}/cache').create();
    final reference = await File('${root.path}/reference.png')
        .writeAsBytes(File('test/fixtures/map_tile.png').readAsBytesSync());
    repository = CaptureRepository(
      await CaptureStore.open(
        databaseFactoryFfi,
        '${root.path}/captures.sqlite',
      ),
      CaptureFiles(Directory('${root.path}/originals'), cache),
    );
    camera = TestCamera(File('${cache.path}/CAPrepeat.jpg'));
    location = MissingLocation();
    library = CaptureLibrary(
      openRepository: () => Future.value(repository),
      createCamera: () => camera,
      location: location,
    );
    await library.open();
    target = await RepeatCaptureTarget.open(
      project: meadow,
      spotId: 'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
      name: 'Old oak',
      reference: CaptureReference(
        observationId: 'dddddddd-dddd-4ddd-8ddd-dddddddddddd',
        latitude: 54,
        longitude: -2,
      ),
      file: reference,
      image: await repository.files.inspect(reference.path),
    );
  });
  tearDown(() async {
    await library.close();
    await root.delete(recursive: true);
  });
  testWidgets('a saved repeat checks the block before opening the camera', (
    tester,
  ) async {
    await tester.pumpWidget(
      CommunityScope(
        community: TestCommunity(),
        spots: BlockedSpots(),
        child: MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) =>
                      CaptureScreen.repeat(library: library, target: target),
                ),
              ),
              child: const Text('Retake'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Retake'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(camera.openings, 0);
    expect(find.text('support@oxbowapp.io'), findsOneWidget);
    await tester.tap(find.text('OK'));
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 400));
    }
    expect(find.text('Retake'), findsOneWidget);
  });
  Future<void> mount(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: CaptureScreen.repeat(library: library, target: target),
      ),
    );
    await waitFor(tester, find.byKey(const ValueKey('capture-top-bar')));
  }

  testWidgets('repeat capture opens the viewfinder without an introduction', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: CaptureScreen.repeat(library: library, target: target),
      ),
    );
    expect(find.text('Open camera'), findsNothing);
    await waitFor(tester, find.byKey(const ValueKey('live-camera')));
    expect(camera.openings, 1);
    await tester.pumpWidget(const SizedBox());
  });

  Future<void> takePhoto(WidgetTester tester) async {
    await tester.runAsync(() => tester.tap(find.text('Take photograph')));
    await waitFor(tester, find.text('Review photograph'));
    expect(repository.records.single.state, CaptureState.review);
    await tester.pump(const Duration(seconds: 15));
    await tester.runAsync(() => tester.tap(find.text('Confirm photo')));
    await waitFor(tester, find.text('Saved on this phone — pending upload'));
  }

  testWidgets('review slider moves from the spot reference to the new photo', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await mount(tester);
    await tester.runAsync(() => tester.tap(find.text('Take photograph')));
    await waitFor(tester, find.text('Review photograph'));
    expect(find.text('Existing spot photo'), findsOneWidget);
    expect(find.text('Your new photo'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('review-reference-photo')),
      findsOneWidget,
    );
    final overlay = find.byKey(const ValueKey('review-new-photo-overlay'));
    expect(overlay, findsOneWidget);
    expect(tester.widget<Opacity>(overlay).opacity, 0.5);
    expect(
      find.descendant(
        of: overlay,
        matching: find.byKey(const ValueKey('review-photo')),
      ),
      findsOneWidget,
    );
    await tester.drag(
      find.byKey(const ValueKey('review-reference-slider')),
      const Offset(100, 0),
    );
    await tester.pump();
    expect(tester.widget<Opacity>(overlay).opacity, greaterThan(0.5));
    expect(
      tester.widget<Image>(find.byKey(const ValueKey('review-photo'))).fit,
      BoxFit.contain,
    );
    await tester.tap(find.byKey(const ValueKey('review-open-fullscreen')));
    await waitFor(
      tester,
      find.byKey(const ValueKey('fullscreen-photo-viewer')),
    );
    await tester.pump(const Duration(milliseconds: 400));
    expect(
      tester.getSize(find.byKey(const ValueKey('fullscreen-photo-viewer'))),
      const Size(400, 900),
    );
    await tester.tap(find.byTooltip('Next photograph'));
    await tester.pump();
    expect(
      tester
          .widget<Slider>(find.byKey(const ValueKey('fullscreen-photo-slider')))
          .value,
      1,
    );
    await tester.tap(find.byTooltip('Previous photograph'));
    await tester.pump();
    expect(
      tester
          .widget<Slider>(find.byKey(const ValueKey('fullscreen-photo-slider')))
          .value,
      0,
    );
    await tester.drag(
      find.byKey(const ValueKey('fullscreen-photo-slider')),
      const Offset(100, 0),
    );
    await tester.pump();
    final fullscreenValue = tester
        .widget<Slider>(find.byKey(const ValueKey('fullscreen-photo-slider')))
        .value;
    expect(fullscreenValue, greaterThan(0));
    expect(fullscreenValue, lessThan(1));
    await tester.tap(find.byTooltip('Close fullscreen'));
    await waitFor(tester, overlay);
    await tester.pumpAndSettle();
    expect(tester.widget<Opacity>(overlay).opacity, fullscreenValue);
    await tester.runAsync(() => tester.tap(find.text('Cancel')));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('retake review displays the second photograph', (tester) async {
    Future<ui.Image> renderedReviewPhoto() async {
      final photo = find.descendant(
        of: find.byKey(const ValueKey('review-photo')),
        matching: find.byType(RawImage),
      );
      for (var i = 0; i < 100; i++) {
        await tester.pump();
        if (photo.evaluate().isNotEmpty) {
          final image = tester.widget<RawImage>(photo).image;
          if (image != null) return image;
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      fail('Review photograph did not render');
    }

    final firstBytes = File('test/fixtures/map_tile.png').readAsBytesSync();
    final secondBytes = await tester.runAsync(() async {
      final pictureRecorder = ui.PictureRecorder();
      ui.Canvas(pictureRecorder)
          .drawColor(const ui.Color(0xff448844), ui.BlendMode.src);
      final picture = pictureRecorder.endRecording();
      final secondImage = await picture.toImage(1, 1);
      final secondData = await secondImage.toByteData(
        format: ui.ImageByteFormat.png,
      );
      secondImage.dispose();
      picture.dispose();
      return secondData!.buffer.asUint8List();
    });
    camera.captureBytes = firstBytes;
    await mount(tester);
    await tester.runAsync(() => tester.tap(find.text('Take photograph')));
    await waitFor(tester, find.text('Review photograph'));
    final firstRecord = repository.records.single;
    final firstImage = tester.widget<Image>(
      find.byKey(const ValueKey('review-photo')),
    );
    expect(
      (firstImage.image as FileImage).file.path,
      repository.files.file(firstRecord.relativePath!).path,
    );
    final firstRenderedImage = await renderedReviewPhoto();
    final firstRenderedPixels = await tester.runAsync(
      () => firstRenderedImage.toByteData(format: ui.ImageByteFormat.rawRgba),
    );

    await tester.runAsync(() => tester.tap(find.text('Retake')));
    await waitFor(tester, find.text('Take photograph'));
    await tester.pump(const Duration(milliseconds: 400));
    camera.captureBytes = secondBytes;
    camera.source = File('${root.path}/cache/CAPsecond.jpg');
    await tester.runAsync(() => tester.tap(find.text('Take photograph')));
    await waitFor(tester, find.text('Review photograph'));

    final secondRecord = repository.records.singleWhere(
      (record) => record.state == CaptureState.review,
    );
    expect(secondRecord.id, isNot(firstRecord.id));
    expect(
      await tester.runAsync(
        () => repository.files.file(secondRecord.relativePath!).readAsBytes(),
      ),
      secondBytes,
    );
    final displayedImage = tester.widget<Image>(
      find.byKey(const ValueKey('review-photo')),
    );
    expect(
      (displayedImage.image as FileImage).file.path,
      repository.files.file(secondRecord.relativePath!).path,
    );
    final secondRenderedImage = await renderedReviewPhoto();
    final secondRenderedPixels = await tester.runAsync(
      () => secondRenderedImage.toByteData(format: ui.ImageByteFormat.rawRgba),
    );
    expect(
      secondRenderedPixels!.buffer.asUint8List(),
      isNot(firstRenderedPixels!.buffer.asUint8List()),
    );
    await tester.runAsync(() => tester.tap(find.text('Cancel')));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('review locks portrait and releases it on exit', (tester) async {
    final orientations = <List<Object?>>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'SystemChrome.setPreferredOrientations') {
          orientations.add(List<Object?>.from(call.arguments as List));
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await mount(tester);
    await tester.runAsync(() => tester.tap(find.text('Take photograph')));
    await waitFor(tester, find.text('Review photograph'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(orientations, contains(equals(['DeviceOrientation.portraitUp'])));
    await tester.tap(find.byKey(const ValueKey('review-open-fullscreen')));
    await waitFor(
      tester,
      find.byKey(const ValueKey('fullscreen-photo-viewer')),
    );
    expect(orientations.last, isEmpty);
    tester.view.physicalSize = const Size(900, 400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pump(const Duration(milliseconds: 400));
    expect(
      tester.getSize(find.byKey(const ValueKey('fullscreen-photo-viewer'))),
      const Size(900, 400),
    );
    await tester.tap(find.byTooltip('Close fullscreen'));
    await tester.pumpAndSettle();
    expect(orientations.last, equals(['DeviceOrientation.portraitUp']));
    tester.view.physicalSize = const Size(400, 900);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('review-open-fullscreen')));
    await waitFor(
      tester,
      find.byKey(const ValueKey('fullscreen-photo-viewer')),
    );
    expect(orientations.last, isEmpty);
    Navigator.of(
      tester.element(find.byKey(const ValueKey('fullscreen-photo-viewer'))),
    ).pop();
    await tester.pumpAndSettle();
    expect(orientations.last, equals(['DeviceOrientation.portraitUp']));
    await tester.runAsync(() => tester.tap(find.text('Cancel')));
    for (
      var i = 0;
      i < 100 && find.byType(CaptureReviewScreen).evaluate().isNotEmpty;
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 10));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(CaptureReviewScreen), findsNothing);
    expect(orientations, contains(equals(<Object?>[])));
    await tester.pumpWidget(const SizedBox());
  });

  group('pending review checks', () {
    late Completer<http.Response> stageReply;
    var projectOffline = false;
    late CaptureLibrary reviewLibrary;
    late RepeatCaptureTarget configuredTarget;
    final project = Project(
      installationId: meadow.installationId,
      name: meadow.name,
      baseUrl: meadow.baseUrl,
      allowVisitorSpotCreation: meadow.allowVisitorSpotCreation,
      tileUrl: meadow.tileUrl,
      attribution: meadow.attribution,
      stabilisation: const StabilisationConfiguration(
        enabled: true,
        methods: ['sift_similarity', 'ecc_rigid'],
        defaultMethod: 'sift_similarity',
      ),
    );
    setUp(() async {
      stageReply = Completer<http.Response>();
      projectOffline = false;
      camera.captureBytes = File('test/fixtures/reference.jpg')
          .readAsBytesSync();
      reviewLibrary = CaptureLibrary(
        openRepository: () async => repository,
        createCamera: () => camera,
        location: location,
        reviewApi: CaptureReviewApi(
          createClient: () => MockClient((request) async {
            if (request.url.path == '/api/v1/project') {
              if (projectOffline) {
                throw const SocketException('Server disconnected');
              }
              return http.Response(jsonEncode(project.toJson()), 200);
            }
            if (request.method == 'PUT') return stageReply.future;
            if (request.method == 'DELETE') return http.Response('', 204);
            return http.Response(
              jsonEncode({'state': 'processing', 'methods': <Object>[]}),
              200,
            );
          }),
          allowLocalHttp: false,
        ),
      );
      await reviewLibrary.open();
      final reference = target.file;
      configuredTarget = await RepeatCaptureTarget.open(
        project: project,
        spotId: target.spotId,
        name: target.name,
        reference: target.reference,
        file: reference,
        image: await repository.files.inspect(reference.path),
      );
    });

    testWidgets('enabled similarity checks spin before staging responds', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: CaptureScreen.repeat(
            library: reviewLibrary,
            target: configuredTarget,
          ),
        ),
      );
      await waitFor(tester, find.text('Take photograph'));
      await tester.runAsync(() => tester.tap(find.text('Take photograph')));
      await waitFor(tester, find.text('Review photograph'));
      expect(find.text('sift similarity: processing'), findsOneWidget);
      expect(find.text('ecc rigid: processing'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(CaptureReviewScreen),
          matching: find.byType(CircularProgressIndicator),
        ),
        findsNWidgets(2),
      );
      tester.view.physicalSize = const Size(900, 400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pump();
      expect(tester.takeException(), isNull);
      stageReply.complete(
        http.Response(
          jsonEncode({
            'state': 'processing',
            'methods': [
              {'method': 'sift_similarity', 'status': 'processing'},
              {'method': 'ecc_rigid', 'status': 'processing'},
            ],
          }),
          200,
        ),
      );
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('blocked photo staging explains the project restriction', (
      tester,
    ) async {
      stageReply.complete(
        http.Response(jsonEncode({'code': 'contributor_blocked'}), 403),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: CaptureScreen.repeat(
            library: reviewLibrary,
            target: configuredTarget,
          ),
        ),
      );
      await waitFor(tester, find.text('Take photograph'));
      await tester.runAsync(() => tester.tap(find.text('Take photograph')));
      await waitFor(tester, find.textContaining('support@oxbowapp.io'));
      expect(
        find.textContaining('installation of Oxbow has been blocked'),
        findsOneWidget,
      );
      expect(find.textContaining('sift similarity'), findsNothing);
      expect(find.textContaining('ecc rigid'), findsNothing);
      expect(find.text('Retry upload'), findsNothing);
      expect(find.text('Confirm photo'), findsNothing);
      expect(find.text('Retake'), findsNothing);
      expect(find.byType(Slider), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('offline photo staging blocks confirmation until retry', (
      tester,
    ) async {
      projectOffline = true;
      await tester.pumpWidget(
        MaterialApp(
          home: CaptureScreen.repeat(
            library: reviewLibrary,
            target: configuredTarget,
          ),
        ),
      );
      await waitFor(tester, find.text('Take photograph'));
      await tester.runAsync(() => tester.tap(find.text('Take photograph')));
      await waitFor(tester, find.text('Review photograph'));
      final confirm = find.widgetWithText(FilledButton, 'Confirm photo');
      expect(tester.widget<FilledButton>(confirm).onPressed, isNull);

      await waitFor(
        tester,
        find.text('Could not send the photo to the project. Try again.'),
      );
      expect(
        find.text('Could not send the photo to the project. Try again.'),
        findsOneWidget,
      );
      expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
      projectOffline = false;
      stageReply.complete(
        http.Response(
          jsonEncode({'state': 'ready', 'methods': <Object>[]}),
          200,
        ),
      );
      await tester.runAsync(() => tester.tap(find.text('Retry upload')));
      await waitFor(
        tester,
        find.text(
          'No comparison checks are enabled. Compare the photos yourself.',
        ),
      );
      expect(tester.widget<FilledButton>(confirm).onPressed, isNotNull);
      await tester.runAsync(() => tester.tap(confirm));
      await waitFor(tester, find.text('Saved on this phone — pending upload'));
      expect(repository.records.single.state, CaptureState.complete);
      await tester.pumpWidget(const SizedBox());
    });
  });

  Future<void> setReferenceSize(int width, int height) async {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawColor(const ui.Color(0xff448844), ui.BlendMode.src);
    final picture = recorder.endRecording();
    final image = await picture.toImage(width, height);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    picture.dispose();
    final file = await File('${root.path}/shaped-reference.png')
        .writeAsBytes(data!.buffer.asUint8List());
    target = await RepeatCaptureTarget.open(
      project: target.project,
      spotId: target.spotId,
      name: target.name,
      reference: target.reference,
      file: file,
      image: await repository.files.inspect(file.path),
    );
  }

  testWidgets('denied sensors keep camera closed and permit retry', (
    tester,
  ) async {
    camera.denySensors = true;
    await tester.pumpWidget(
      MaterialApp(
        home: CaptureScreen.repeat(library: library, target: target),
      ),
    );
    await waitFor(tester, find.textContaining('Allow Sensors for Oxbow'));
    expect(find.byKey(const ValueKey('live-camera')), findsNothing);
    expect(find.text('Open app settings'), findsOneWidget);
    expect(camera.shutters, 0);

    camera.denySensors = false;
    await tester.tap(find.text('Retry camera'));
    await waitFor(tester, find.text('Take photograph'));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'landscape repeat preview fills the screen beyond the reference frame',
    (tester) async {
      tester.view.physicalSize = const Size(900, 400);
      tester.view.devicePixelRatio = 1;
      tester.view.padding = const FakeViewPadding(left: 64);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPadding);
      await tester.runAsync(() => setReferenceSize(6, 4));
      camera.orientation = CaptureOrientation.landscapeLeft;
      await mount(tester);
      expect(
        tester.getSize(find.byKey(const ValueKey('live-camera'))),
        const Size(900, 400),
      );
      expect(
        tester.getSize(find.byKey(const ValueKey('reference-overlay'))),
        const Size(900, 400),
      );
      expect(
        tester
            .widget<Image>(
              find.descendant(
                of: find.byKey(const ValueKey('reference-overlay')),
                matching: find.byType(Image),
              ),
            )
            .fit,
        BoxFit.cover,
      );
      expect(
        tester.getSize(find.byKey(const ValueKey('capture-top-bar'))).width,
        900,
      );
      expect(
        tester
            .widget<Container>(find.byKey(const ValueKey('capture-top-bar')))
            .color,
        Colors.transparent,
      );
      expect(
        tester
            .widget<Container>(
              find.byKey(const ValueKey('capture-bottom-controls')),
            )
            .color,
        Colors.transparent,
      );
      expect(find.text('Take photograph').hitTestable(), findsOneWidget);
      expect(
        tester
            .getCenter(
              find.ancestor(
                of: find.text('Take photograph'),
                matching: find.byType(FilledButton),
              ),
            )
            .dx,
        450,
      );
    },
  );

  testWidgets('unknown orientation keeps the repeat camera hidden', (
    tester,
  ) async {
    await tester.runAsync(() => setReferenceSize(4, 6));
    camera.orientationValue.value = null;
    await mount(tester);
    expect(find.byKey(const ValueKey('live-camera')), findsNothing);
    expect(find.text('Take photograph'), findsNothing);
    expect(find.text('Turn your phone to portrait'), findsOneWidget);

    camera.orientation = CaptureOrientation.portraitUp;
    await tester.pump();
    expect(find.byKey(const ValueKey('live-camera')), findsOneWidget);
    expect(find.text('Take photograph'), findsOneWidget);
  });

  for (final landscape in [false, true]) {
    testWidgets(
      '${landscape ? 'landscape' : 'portrait'} reference blocks opposite orientation before shutter and permits matching retry',
      (tester) async {
        await tester.runAsync(
          () => setReferenceSize(landscape ? 6 : 4, landscape ? 4 : 6),
        );
        camera.orientation = landscape
            ? CaptureOrientation.portraitUp
            : CaptureOrientation.landscapeLeft;
        await mount(tester);
        expect(
          find.text(
            'Turn your phone to ${landscape ? 'landscape' : 'portrait'}',
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('turn-phone-animation')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('live-camera')), findsNothing);
        expect(find.text('Take photograph'), findsNothing);
        expect(camera.shutters, 0);
        expect(repository.records, isEmpty);
        camera.orientation = landscape
            ? CaptureOrientation.landscapeRight
            : CaptureOrientation.portraitUp;
        await tester.pump();
        expect(find.byKey(const ValueKey('live-camera')), findsOneWidget);
        expect(find.text('Take photograph'), findsOneWidget);
        camera.orientation = landscape
            ? CaptureOrientation.portraitUp
            : CaptureOrientation.landscapeLeft;
        await tester.pump();
        expect(find.byKey(const ValueKey('live-camera')), findsNothing);
        expect(find.text('Take photograph'), findsNothing);
        camera.orientation = landscape
            ? CaptureOrientation.landscapeRight
            : CaptureOrientation.portraitUp;
        await tester.pump();
        await takePhoto(tester);
        expect(camera.shutters, 1);
        expect(
          repository.records.single.intent!.settings.orientation,
          camera.orientation,
        );
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
  testWidgets(
    'visitor repeat has fixed target, adjustable overlay and no GPS requirement',
    (tester) async {
      await mount(tester);
      expect(find.byKey(const ValueKey('spot-name')), findsNothing);
      expect(find.textContaining('Old oak'), findsWidgets);
      final overlay = find.byKey(const ValueKey('reference-overlay'));
      expect(tester.widget<Opacity>(overlay).opacity, 0.5);
      expect(
        tester
            .widget<Image>(
              find.descendant(of: overlay, matching: find.byType(Image)),
            )
            .fit,
        BoxFit.cover,
      );
      final slider = tester.widget<Slider>(find.byType(Slider));
      slider.onChanged!(0.8);
      await tester.pump();
      expect(tester.widget<Opacity>(overlay).opacity, closeTo(0.2, 0.001));
      await takePhoto(tester);
      final record = repository.records.single;
      expect(record.intent!.spotId, target.spotId);
      expect(record.intent!.projectId, meadow.installationId);
      expect(record.intent!.isRepeat, isTrue);
      expect(record.intent!.position, isNull);
      expect(
        record.intent!.reference!.observationId,
        target.reference.observationId,
      );
      await tester.runAsync(() async {
        expect(
          await repository.files.file(record.relativePath!).readAsBytes(),
          File('test/fixtures/map_tile.png').readAsBytesSync(),
        );
        expect(
          await target.file.readAsBytes(),
          File('test/fixtures/map_tile.png').readAsBytesSync(),
        );
      });
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'unavailable guidance does not repeatedly request permission and camera resumes safely',
    (tester) async {
      await mount(tester);
      await tester.pump(const Duration(seconds: 15));
      expect(location.readingRequests, 1);
      expect(find.byTooltip('Retry location guidance'), findsOneWidget);
      await tester.tap(find.byTooltip('Retry location guidance'));
      await tester.pump();
      expect(location.readingRequests, 2);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await waitFor(tester, find.text('Take photograph'));
      expect(location.readingRequests, 2);
      camera.orientation = CaptureOrientation.landscapeLeft;
      await takePhoto(tester);
      expect(
        repository.records.single.intent!.settings.orientation,
        CaptureOrientation.landscapeLeft,
      );
      await tester.pumpWidget(const SizedBox());
    },
  );
  test('distance guidance derives only from actual fresh readings', () {
    expect(
      repeatDistance(
        CapturePosition(
          latitude: 54,
          longitude: -2,
          accuracy: 5,
          measuredAt: DateTime.now(),
        ),
        target.reference,
      ),
      0,
    );
    expect(
      usableRepeatPosition(
        CapturePosition(
          latitude: 54,
          longitude: -2,
          accuracy: 5,
          measuredAt: DateTime.now().subtract(const Duration(minutes: 1)),
        ),
      ),
      isNull,
    );
  });
  testWidgets(
    'short landscape keeps an alignment preview with unavailable GPS',
    (tester) async {
      tester.view.physicalSize = const Size(760, 340);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await mount(tester);
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(
        tester.getSize(find.byKey(const ValueKey('reference-overlay'))).height,
        greaterThan(80),
      );
      expect(
        tester.getRect(find.text('Take photograph')).bottom,
        lessThanOrEqualTo(340),
      );
      await tester.pumpWidget(const SizedBox());
    },
  );
}
