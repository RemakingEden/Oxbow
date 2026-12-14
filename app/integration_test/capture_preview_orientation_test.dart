import 'dart:io';
import 'dart:ui' as ui;

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:rewilding_app/captures/capture_files.dart';
import 'package:rewilding_app/captures/capture_library.dart';
import 'package:rewilding_app/captures/capture_location.dart';
import 'package:rewilding_app/captures/capture_record.dart';
import 'package:rewilding_app/captures/capture_repository.dart';
import 'package:rewilding_app/captures/capture_screen.dart';
import 'package:rewilding_app/captures/capture_store.dart';
import 'package:rewilding_app/captures/repeat_capture.dart';

import '../test/captures/capture_screen_test.dart' show captureProject;

class PreviewTestLocation extends CaptureLocation {
  @override
  Future<CapturePosition> current() async => CapturePosition(
    latitude: 54,
    longitude: -2,
    accuracy: 5,
    measuredAt: DateTime.now(),
  );

  @override
  Future<void> openSettings() async {}
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  for (final repeat in [false, true]) {
    testWidgets(
      '${repeat ? 'repeat' : 'new spot'} native preview tracks both landscape sides',
      (tester) async {
        final support = await getApplicationSupportDirectory();
        final root = await support.createTemp('preview-orientation-');
        final cache = await Directory('${root.path}/cache').create();
        final repository = CaptureRepository(
          await CaptureStore.open(
            databaseFactory,
            '${root.path}/captures.sqlite',
          ),
          CaptureFiles(Directory('${root.path}/originals'), cache),
        );
        final library = CaptureLibrary(
          openRepository: () async => repository,
          location: PreviewTestLocation(),
        );
        await library.open();
        final evidence = await Directory(
          '${support.path}/capture-preview-orientation',
        ).create();
        try {
          RepeatCaptureTarget? target;
          if (repeat) {
            final recorder = ui.PictureRecorder();
            ui.Canvas(recorder)
                .drawColor(const ui.Color(0xff448844), ui.BlendMode.src);
            final picture = recorder.endRecording();
            // A square reference permits either orientation while checking the
            // native preview. Portrait and landscape gating has widget tests.
            final image = await picture.toImage(6, 6);
            final bytes = await image.toByteData(
              format: ui.ImageByteFormat.png,
            );
            image.dispose();
            picture.dispose();
            final file = await File('${root.path}/reference.png')
                .writeAsBytes(bytes!.buffer.asUint8List());
            target = await RepeatCaptureTarget.open(
              project: captureProject,
              spotId: captureId(),
              name: 'Orientation reference',
              reference: CaptureReference(
                observationId: captureId(),
                latitude: 54,
                longitude: -2,
              ),
              file: file,
              image: await repository.files.inspect(file.path),
            );
          }
          await tester.pumpWidget(
            MaterialApp(
              home: repeat
                  ? CaptureScreen.repeat(library: library, target: target!)
                  : CaptureScreen(project: captureProject, library: library),
            ),
          );
          await binding.convertFlutterSurfaceToImage();
          if (!repeat) {
            await tester.enterText(
              find.byKey(const ValueKey('spot-name')),
              'Orientation check',
            );
          }
          if (!repeat) {
            await tester.tap(find.text('Open camera'));
          }
          final deadline = DateTime.now().add(const Duration(seconds: 20));
          while (find.byType(CameraPreview).evaluate().isEmpty &&
              DateTime.now().isBefore(deadline)) {
            await tester.pump(const Duration(milliseconds: 100));
          }
          expect(find.byType(CameraPreview), findsOneWidget);
          for (final orientation in [
            DeviceOrientation.portraitUp,
            DeviceOrientation.landscapeLeft,
            DeviceOrientation.landscapeRight,
          ]) {
            await SystemChrome.setPreferredOrientations([orientation]);
            await tester.pump(const Duration(milliseconds: 500));
            final resumeDeadline = DateTime.now().add(
              const Duration(seconds: 15),
            );
            while (find.byType(CameraPreview).evaluate().isEmpty &&
                DateTime.now().isBefore(resumeDeadline)) {
              await tester.pump(const Duration(milliseconds: 100));
            }
            expect(find.byType(CameraPreview), findsOneWidget);
            expect(find.text('Take photograph').hitTestable(), findsOneWidget);
            final preview = tester.widget<CameraPreview>(
              find.byType(CameraPreview),
            );
            expect(preview.controller.value.isInitialized, isTrue);
            final name = '${repeat ? 'repeat' : 'new'}-${orientation.name}';
            await File('${evidence.path}/$name.png')
                .writeAsBytes(await binding.takeScreenshot(name));
          }
        } finally {
          await SystemChrome.setPreferredOrientations([]);
          await tester.pumpWidget(const SizedBox());
          await library.close();
          await root.delete(recursive: true);
        }
      },
      skip: !const bool.fromEnvironment('RUN_CAMERA_SMOKE'),
    );
  }
}
