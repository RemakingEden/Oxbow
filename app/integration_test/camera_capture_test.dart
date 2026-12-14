import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:rewilding_app/captures/capture_camera.dart';
import 'package:rewilding_app/captures/capture_files.dart';
import 'package:rewilding_app/captures/capture_record.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'Android CameraX result matches the recoverable private cache contract',
    (tester) async {
      final camera = DeviceCaptureCamera();
      final cache = await getTemporaryDirectory();
      final root = await Directory(
        '${(await getApplicationSupportDirectory()).path}/camera-contract-test',
      ).create(recursive: true);
      final files = CaptureFiles(root, cache);
      String? source;
      try {
        await camera.initialize();
        await tester.pumpWidget(
          MaterialApp(home: Scaffold(body: camera.preview())),
        );
        await tester.pumpAndSettle();
        final settings = await camera.prepare();
        expect(settings.cameraName, isNotEmpty);
        expect(CaptureOrientation.values, contains(settings.orientation));
        source = await camera.takePicture();
        expect(await files.cameraSources(), contains(source));
        final original = await files.inspect(source);
        expect(original.mediaType, 'image/jpeg');
        final relative = await files.save(captureId(), source, original);
        expect(
          await files.file(relative).readAsBytes(),
          await File(source).readAsBytes(),
        );
        expect(await File(source).exists(), true);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await camera.close();
        if (source != null) await File(source).delete();
        await root.delete(recursive: true);
      }
    },
    skip: !const bool.fromEnvironment('RUN_CAMERA_SMOKE'),
  );
}
