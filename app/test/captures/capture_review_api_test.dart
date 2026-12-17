import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:rewilding_app/captures/capture_files.dart';
import 'package:rewilding_app/captures/capture_record.dart';
import 'package:rewilding_app/captures/capture_review_api.dart';
import 'package:rewilding_app/captures/upload_image.dart';

import 'fixtures.dart';

void main() {
  const reviewId = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd';
  final bytes = [255, 216, 255, 224, 1, 2, 3, 255, 217];
  late Directory root;
  late CaptureFiles files;
  late CaptureRecord record;
  late CaptureReviewApi api;
  http.Response? stageFailure;
  final calls = <http.Request>[];

  setUp(() async {
    root = await Directory.systemTemp.createTemp('review-api-');
    files = CaptureFiles(root, root);
    final capture = intent(reviewId: reviewId);
    await File('${root.path}/${capture.id}.original').writeAsBytes(bytes);
    record = CaptureRecord(
      id: capture.id,
      state: CaptureState.review,
      intent: capture,
      image: ImageFacts(
        checksum: sha256.convert(bytes).toString(),
        length: bytes.length,
        mediaType: 'image/jpeg',
      ),
      relativePath: '${capture.id}.original',
    );
    calls.clear();
    stageFailure = null;
    api = CaptureReviewApi(
      contributorToken: (project) => 'token-${project.installationId}',
      createClient: () => MockClient((request) async {
        calls.add(request);
        if (request.url.path == '/api/v1/project') {
          return http.Response(
            jsonEncode({
              'installationId': capture.projectId,
              'name': 'Meadow',
              'apiVersion': 1,
              'allowVisitorSpotCreation': true,
              'map': {
                'tileUrl': 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                'attribution': 'OSM',
              },
            }),
            200,
          );
        }
        if (request.method == 'PUT' && stageFailure != null) {
          return stageFailure!;
        }
        if (request.method == 'DELETE') return http.Response('', 204);
        return http.Response(
          jsonEncode({
            'state': request.method == 'PUT' ? 'processing' : 'ready',
            'methods': [
              {
                'method': 'orb',
                'status': request.method == 'PUT' ? 'processing' : 'succeeded',
              },
            ],
          }),
          200,
        );
      }),
      allowLocalHttp: false,
    );
  });
  tearDown(() => root.delete(recursive: true));

  test(
    'stage uses UUID URL, installation scope, original JPEG and no bearer',
    () async {
      final status = await api.stage(record, files);
      expect(status.finished, false);
      final put = calls.last;
      expect(put.method, 'PUT');
      expect(put.url.path, '/api/v1/staged-photos/$reviewId');
      expect(
        put.headers['x-oxbow-contributor'],
        'token-${record.intent!.projectId}',
      );
      expect(put.headers['x-rewilding-installation'], record.intent!.projectId);
      expect(put.headers.containsKey('authorization'), false);
      expect(put.followRedirects, false);
      expect(latin1.decode(put.bodyBytes), contains(latin1.decode(bytes)));
      final finalStatus = await api.status(record.intent!);
      expect(finalStatus.finished, true);
      expect(calls.last.url.path, '/api/v1/staged-photos/$reviewId/status');
      await api.delete(record.intent!);
      expect(calls.last.method, 'DELETE');
      expect(calls.last.url.path, '/api/v1/staged-photos/$reviewId');
    },
  );

  test('changed original is never staged', () async {
    await File('${root.path}/${record.id}.original').writeAsBytes([1, 2, 3]);
    await expectLater(api.stage(record, files), throwsA(isA<CaptureFailure>()));
    expect(calls, isEmpty);
  });
  test('stage sends fixed upload JPEG and its facts', () async {
    final variantBytes = [255, 216, 9, 8, 7, 255, 217];
    final variant = UploadImage(
      relativePath: '${record.id}.upload.jpg',
      image: ImageFacts(
        checksum: sha256.convert(variantBytes).toString(),
        length: variantBytes.length,
        mediaType: 'image/jpeg',
      ),
    );
    await File('${root.path}/${variant.relativePath}')
        .writeAsBytes(variantBytes);
    record = CaptureRecord(
      id: record.id,
      state: record.state,
      intent: record.intent,
      image: record.image,
      relativePath: record.relativePath,
      uploadImage: variant,
    );
    await api.stage(record, files);
    final body = latin1.decode(calls.last.bodyBytes);
    expect(body, contains(latin1.decode(variantBytes)));
    expect(body, contains(variant.image.checksum));
    expect(body, isNot(contains(latin1.decode(bytes))));
  });

  test(
    'flagged stage returns a distinct failure for the review screen',
    () async {
      stageFailure = http.Response(jsonEncode({'code': 'photo_flagged'}), 422);
      await expectLater(
        api.stage(record, files),
        throwsA(isA<PhotoFlaggedFailure>()),
      );
    },
  );

  test('blocked contributors see the project upload restriction', () async {
    stageFailure = http.Response(
      jsonEncode({'code': 'contributor_blocked'}),
      403,
    );
    await expectLater(
      api.stage(record, files),
      throwsA(
        isA<CaptureFailure>().having(
          (failure) => failure.message,
          'message',
          contains('installation of Oxbow has been blocked'),
        ),
      ),
    );
  });
}
