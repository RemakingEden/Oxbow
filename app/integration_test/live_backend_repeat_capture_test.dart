import 'dart:convert';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:rewilding_app/captures/capture_camera.dart';
import 'package:rewilding_app/captures/capture_files.dart';
import 'package:rewilding_app/captures/capture_library.dart';
import 'package:rewilding_app/captures/capture_location.dart';
import 'package:rewilding_app/captures/capture_record.dart';
import 'package:rewilding_app/captures/capture_repository.dart';
import 'package:rewilding_app/captures/capture_screen.dart';
import 'package:rewilding_app/captures/capture_store.dart';
import 'package:rewilding_app/captures/capture_upload.dart';
import 'package:rewilding_app/captures/capture_upload_api.dart';
import 'package:rewilding_app/captures/capture_uploads.dart';
import 'package:rewilding_app/captures/repeat_capture.dart';
import 'package:rewilding_app/projects/project_api.dart';

import '../test/access/test_secrets.dart';

class LiveBackendTestLocation extends CaptureLocation {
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
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const baseUrl = String.fromEnvironment('CAMERA_E2E_BASE_URL');

  testWidgets('native first and repeat photos reach the real project backend', (
    tester,
  ) async {
    final client = http.Client();
    final project = await ProjectApi(
      client,
      allowLocalHttp: true,
    ).discover(baseUrl);
    expect(project.allowVisitorSpotCreation, isTrue);

    final support = await getApplicationSupportDirectory();
    final root = await support.createTemp('live-backend-capture-');
    final cache = await Directory('${root.path}/cache').create();
    final repository = CaptureRepository(
      await CaptureStore.open(databaseFactory, '${root.path}/captures.sqlite'),
      CaptureFiles(Directory('${root.path}/originals'), cache),
    );
    final cameras = <DeviceCaptureCamera>[];
    final library = CaptureLibrary(
      openRepository: () async => repository,
      createCamera: () {
        final camera = DeviceCaptureCamera();
        cameras.add(camera);
        return camera;
      },
      location: LiveBackendTestLocation(),
    );
    final secrets = TestSecrets();
    final uploads = CaptureUploads(
      repository,
      CaptureUploadApi(
        createClient: http.Client.new,
        secrets: secrets,
        allowLocalHttp: true,
      ),
    );

    Future<void> waitFor(Finder finder) async {
      final deadline = DateTime.now().add(const Duration(seconds: 25));
      while (finder.evaluate().isEmpty && DateTime.now().isBefore(deadline)) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(finder, findsWidgets);
    }

    Future<void> takePhoto() async {
      await waitFor(find.byType(CameraPreview));
      await waitFor(find.text('Take photograph').hitTestable());
      await tester.tap(find.text('Take photograph'));
      await waitFor(find.text('Done'));
    }

    Future<void> checkOriginal(CaptureRecord record) async {
      final response = await client.get(
        Uri.parse('$baseUrl/api/v1/observations/${record.id}/image'),
        headers: {'X-Rewilding-Installation': project.installationId},
      );
      expect(response.statusCode, 200);
      expect(
        response.bodyBytes,
        await repository.files.file(record.relativePath!).readAsBytes(),
      );
    }

    await library.open();
    try {
      await tester.pumpWidget(
        MaterialApp(
          home: CaptureScreen(project: project, library: library),
        ),
      );
      await tester.enterText(
        find.byKey(const ValueKey('spot-name')),
        'Docker camera round trip',
      );
      await tester.tap(find.text('Open camera'));
      await takePhoto();
      final first = repository.records.single;
      expect(first.state, CaptureState.complete);
      await uploads.sync();
      expect(repository.records.single.upload?.state, UploadState.uploaded);
      await checkOriginal(first);

      await tester.pumpWidget(const SizedBox());
      await cameras.last.close();
      final position = first.intent!.position!;
      final target = await RepeatCaptureTarget.open(
        project: project,
        spotId: first.intent!.spotId,
        name: first.intent!.spotName,
        reference: CaptureReference(
          observationId: first.id,
          latitude: position.latitude,
          longitude: position.longitude,
        ),
        file: repository.files.file(first.relativePath!),
        image: first.image!,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: CaptureScreen.repeat(library: library, target: target),
        ),
      );
      await takePhoto();
      final repeat = repository.records
          .where((record) => record.id != first.id)
          .single;
      expect(repeat.intent!.reference!.observationId, first.id);
      await uploads.sync();
      expect(
        repository.records
            .firstWhere((record) => record.id == repeat.id)
            .upload
            ?.state,
        UploadState.uploaded,
      );
      await checkOriginal(repeat);

      final history = await client.get(
        Uri.parse('$baseUrl/api/v1/spots/${first.intent!.spotId}/observations'),
        headers: {'X-Rewilding-Installation': project.installationId},
      );
      expect(history.statusCode, 200);
      final result = jsonDecode(history.body) as Map<String, dynamic>;
      expect(result['referenceObservationId'], first.id);
      expect(
        (result['observations'] as List<dynamic>)
            .map((item) => (item as Map<String, dynamic>)['observationId'])
            .toSet(),
        {first.id, repeat.id},
      );
    } finally {
      await tester.pumpWidget(const SizedBox());
      for (final camera in cameras) {
        await camera.close();
      }
      await uploads.close();
      await library.close();
      secrets.dispose();
      client.close();
      await root.delete(recursive: true);
    }
  }, skip: baseUrl.isEmpty);
}
