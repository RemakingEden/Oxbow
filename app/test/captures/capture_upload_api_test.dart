import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:rewilding_app/access/administrator_secret_format.dart';
import 'package:rewilding_app/captures/capture_files.dart';
import 'package:rewilding_app/captures/capture_record.dart';
import 'package:rewilding_app/captures/capture_upload.dart';
import 'package:rewilding_app/captures/capture_upload_api.dart';
import 'package:rewilding_app/captures/upload_image.dart';
import 'package:rewilding_app/projects/project.dart';

import '../access/test_secrets.dart';
import 'fixtures.dart';

class TrackedClient extends MockClient {
  TrackedClient(super.fn);
  bool closed = false;
  @override
  void close() {
    closed = true;
    super.close();
  }
}

class DelayedSecrets extends TestSecrets {
  final started = Completer<void>();
  final gate = Completer<String?>();
  @override
  Future<String?> read(Project project) {
    started.complete();
    return gate.future;
  }
}

void main() {
  late Directory root;
  late CaptureFiles files;
  late CaptureRecord record;
  late TestSecrets secrets;
  late Map<String, dynamic> discovery;
  late Map<String, dynamic> receipt;
  late TrackedClient client;
  late CaptureUploadApi api;
  final bytes = [255, 216, 255, 224, 1, 2, 3, 255, 217];
  final calls = <http.Request>[];
  Future<http.Response> respond(http.Request request) async {
    calls.add(request);
    if (request.method == 'GET') {
      return http.Response(jsonEncode(discovery), 200);
    }
    return http.Response(jsonEncode(receipt), 200);
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('upload-api-');
    files = CaptureFiles(root, root);
    secrets = TestSecrets();
    calls.clear();
    final capture = intent();
    final image = ImageFacts(
      checksum: sha256.convert(bytes).toString(),
      length: bytes.length,
      mediaType: 'image/jpeg',
    );
    await File('${root.path}/${capture.id}.original').writeAsBytes(bytes);
    final raw = capture.toJson();
    final metadata = {
      'observationId': capture.id,
      'name': capture.spotName,
      for (final key in [
        'capturedAt',
        'timezoneOffsetMinutes',
        'position',
        'settings',
        'heading',
        'tilt',
        'sensorStatus',
      ])
        key: raw[key],
      'image': image.toJson(),
    };
    record = CaptureRecord(
      id: capture.id,
      state: CaptureState.complete,
      intent: capture,
      image: image,
      relativePath: '${capture.id}.original',
      upload: CaptureUpload(
        state: UploadState.pending,
        metadataJson: jsonEncode(metadata),
      ),
    );
    discovery = {
      'installationId': capture.projectId,
      'name': 'Meadow',
      'apiVersion': 1,
      'allowVisitorSpotCreation': true,
      'map': {
        'tileUrl': 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
        'attribution': 'OSM',
      },
    };
    receipt = {
      'installationId': capture.projectId,
      'spotId': capture.spotId,
      'observationId': capture.id,
      ...image.toJson(),
      'receivedAt': '2026-11-02T12:00:00.000Z',
      'state': 'complete',
    };
    client = TrackedClient(respond);
    api = CaptureUploadApi(
      contributorToken: (project) => 'token-${project.installationId}',
      createClient: () => client,
      secrets: secrets,
      allowLocalHttp: false,
    );
  });
  tearDown(() async {
    api.close();
    await root.delete(recursive: true);
  });
  test('visitor upload sends exact immutable metadata and JPEG with no credential or redirects', () async {
    final result = await api.upload(record, files);
    expect(result.toJson(), receipt);
    expect(client.closed, isTrue);
    expect(calls.length, 2);
    expect(calls.every((r) => !r.followRedirects), isTrue);
    expect(calls.every((r) => !r.headers.containsKey('authorization')), isTrue);
    final put = calls.last;
    expect(
      put.url.toString(),
      'https://meadow.example/api/v1/spots/${record.intent!.spotId}',
    );
    expect(
      put.headers['x-oxbow-contributor'],
      'token-${record.intent!.projectId}',
    );
    expect(put.headers['x-rewilding-installation'], record.intent!.projectId);
    final content = latin1.decode(put.bodyBytes);
    expect(content, contains(record.upload!.metadataJson));
    expect(content, contains('content-type: image/jpeg'));
    expect(
      content.indexOf('name="metadata"'),
      lessThan(content.indexOf('name="image"')),
    );
    expect(content, contains(latin1.decode(bytes)));
    expect(content, isNot(contains('cacheInventory')));
  });
  test(
    'final upload uses variant bytes and checks receipt against variant',
    () async {
      final variantBytes = [255, 216, 7, 8, 9, 255, 217];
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
        upload: CaptureUpload(
          state: UploadState.pending,
          metadataJson: jsonEncode({
            ...jsonDecode(record.upload!.metadataJson) as Map<String, dynamic>,
            'image': variant.image.toJson(),
          }),
        ),
      );
      receipt.addAll(variant.image.toJson());
      final result = await api.upload(record, files);
      expect(result.checksum, variant.image.checksum);
      expect(
        latin1.decode(calls.last.bodyBytes),
        contains(latin1.decode(variantBytes)),
      );
      expect(
        latin1.decode(calls.last.bodyBytes),
        isNot(contains(latin1.decode(bytes))),
      );
    },
  );
  test('confirmed review promotes the staged original without uploading JPEG again', () async {
    final capture = intent(reviewId: 'dddddddd-dddd-4ddd-8ddd-dddddddddddd');
    record = CaptureRecord(
      id: record.id,
      state: CaptureState.complete,
      intent: capture,
      image: record.image,
      relativePath: record.relativePath,
      upload: record.upload,
    );
    final result = await api.upload(record, files);
    expect(result.toJson(), receipt);
    expect(calls.map((call) => call.method), ['GET', 'POST']);
    final post = calls.last;
    expect(post.url.path, '/api/v1/staged-photos/${capture.reviewId}/confirm');
    expect(post.headers['x-oxbow-contributor'], 'token-${capture.projectId}');
    expect(post.headers.containsKey('authorization'), false);
    expect(post.body, contains('"spotId":"${capture.spotId}"'));
    expect(post.bodyBytes, isNot(containsAllInOrder(bytes)));
  });

  test(
    'missing review stage falls back to the existing immutable JPEG upload',
    () async {
      final capture = intent(reviewId: 'dddddddd-dddd-4ddd-8ddd-dddddddddddd');
      record = CaptureRecord(
        id: record.id,
        state: CaptureState.complete,
        intent: capture,
        image: record.image,
        relativePath: record.relativePath,
        upload: record.upload,
      );
      client = TrackedClient((request) async {
        calls.add(request);
        if (request.url.path == '/api/v1/project') {
          return http.Response(jsonEncode(discovery), 200);
        }
        if (request.method == 'POST') return http.Response('', 404);
        return http.Response(jsonEncode(receipt), 200);
      });
      final result = await api.upload(record, files);
      expect(result.toJson(), receipt);
      expect(calls.map((call) => call.method), ['GET', 'POST', 'PUT']);
      expect(
        latin1.decode(calls.last.bodyBytes),
        contains(latin1.decode(bytes)),
      );
    },
  );
  test(
    'a processing receipt confirms upload without claiming timeline visibility',
    () async {
      receipt['publicationState'] = 'processing';
      final result = await api.upload(record, files);
      expect(result.publicationState, 'processing');
      expect(result.toJson()['publicationState'], 'processing');
    },
  );
  test(
    'publication polling verifies project identity and current server state',
    () async {
      api.close();
      client = TrackedClient((request) async {
        if (request.url.path.endsWith('/project')) {
          return http.Response(jsonEncode(discovery), 200);
        }
        return http.Response(
          jsonEncode({
            'installationId': record.intent!.projectId,
            'observationId': record.id,
            'publicationState': 'visible',
          }),
          200,
        );
      });
      api = CaptureUploadApi(
        createClient: () => client,
        secrets: secrets,
        allowLocalHttp: false,
      );
      expect(await api.publicationState(record), 'visible');
      discovery['installationId'] = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
      api.close();
      api = CaptureUploadApi(
        createClient: () => TrackedClient((request) async {
          if (request.url.path.endsWith('/project')) {
            return http.Response(jsonEncode(discovery), 200);
          }
          fail('Publication must not be requested after identity changed');
        }),
        secrets: secrets,
        allowLocalHttp: false,
      );
      await expectLater(
        api.publicationState(record),
        throwsA(isA<CaptureUploadFailure>()),
      );
    },
  );
  test(
    'administrator secret is scoped and only sent after matching discovery',
    () async {
      discovery['allowVisitorSpotCreation'] = false;
      secrets.values['${record.intent!.projectId}|https://forest.example'] =
          'b' * 64;
      await expectLater(
        api.upload(record, files),
        throwsA(
          isA<CaptureUploadFailure>().having(
            (e) => e.kind,
            'kind',
            UploadFailureKind.credentials,
          ),
        ),
      );
      expect(calls.length, 1);
      calls.clear();
      secrets.values['${record.intent!.projectId}|https://meadow.example'] =
          'a' * 64;
      await api.upload(record, files);
      expect(calls.first.headers.containsKey('authorization'), isFalse);
      expect(
        calls.last.headers['authorization'],
        administratorAuthorization('a' * 64),
      );
    },
  );
  test('changed installation never receives credentials or image', () async {
    discovery['installationId'] = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
    await expectLater(
      api.upload(record, files),
      throwsA(
        isA<CaptureUploadFailure>().having(
          (e) => e.kind,
          'kind',
          UploadFailureKind.identity,
        ),
      ),
    );
    expect(calls.length, 1);
    expect(calls.single.headers.containsKey('authorization'), isFalse);
  });
  test(
    'blocked uploads explain the project restriction and keep the original',
    () async {
      client = TrackedClient((request) async {
        if (request.method == 'GET') {
          return http.Response(jsonEncode(discovery), 200);
        }
        return http.Response(jsonEncode({'code': 'contributor_blocked'}), 403);
      });
      api = CaptureUploadApi(
        createClient: () => client,
        secrets: secrets,
        allowLocalHttp: false,
      );
      await expectLater(
        api.upload(record, files),
        throwsA(
          isA<CaptureUploadFailure>()
              .having(
                (error) => error.message,
                'message',
                contains('installation of Oxbow has been blocked'),
              )
              .having((error) => error.retryable, 'retryable', false),
        ),
      );
      expect(await files.file(record.relativePath!).readAsBytes(), bytes);
    },
  );
  test(
    'daily upload limit is shown as retryable while preserving the original',
    () async {
      client = TrackedClient((request) async {
        if (request.method == 'GET') {
          return http.Response(jsonEncode(discovery), 200);
        }
        return http.Response('', 429, headers: {'retry-after': '3600'});
      });
      api = CaptureUploadApi(
        createClient: () => client,
        secrets: secrets,
        allowLocalHttp: false,
      );
      await expectLater(
        api.upload(record, files),
        throwsA(
          isA<CaptureUploadFailure>()
              .having((error) => error.kind, 'kind', UploadFailureKind.quota)
              .having((error) => error.retryable, 'retryable', true),
        ),
      );
      expect(await files.file(record.relativePath!).readAsBytes(), bytes);
    },
  );
  test(
    'spot cooldown has its own retryable message and keeps the original',
    () async {
      client = TrackedClient((request) async {
        if (request.method == 'GET') {
          return http.Response(jsonEncode(discovery), 200);
        }
        return http.Response(
          jsonEncode({
            'code': 'spot_cooldown',
            'error': 'Wait before uploading again',
          }),
          429,
          headers: {'retry-after': '3600'},
        );
      });
      api = CaptureUploadApi(
        createClient: () => client,
        secrets: secrets,
        allowLocalHttp: false,
      );
      await expectLater(
        api.upload(record, files),
        throwsA(
          isA<CaptureUploadFailure>()
              .having((error) => error.kind, 'kind', UploadFailureKind.cooldown)
              .having((error) => error.retryable, 'retryable', true),
        ),
      );
      expect(await files.file(record.relativePath!).readAsBytes(), bytes);
    },
  );
  test('corrupt original blocks all network calls', () async {
    await files.file(record.relativePath!).writeAsString('corrupt');
    await expectLater(
      api.upload(record, files),
      throwsA(
        isA<CaptureUploadFailure>().having(
          (e) => e.kind,
          'kind',
          UploadFailureKind.original,
        ),
      ),
    );
    expect(calls, isEmpty);
  });
  for (final key in [
    'installationId',
    'spotId',
    'observationId',
    'checksum',
    'length',
    'mediaType',
    'receivedAt',
    'state',
  ]) {
    test('mismatched receipt $key never counts as uploaded', () async {
      receipt[key] = key == 'length' ? 99 : 'wrong';
      await expectLater(
        api.upload(record, files),
        throwsA(
          isA<CaptureUploadFailure>().having(
            (e) => e.kind,
            'kind',
            UploadFailureKind.receipt,
          ),
        ),
      );
    });
  }
  test(
    'oversized acknowledgement and redirect are rejected without following',
    () async {
      client = TrackedClient((r) async {
        if (r.method == 'GET') return respond(r);
        return http.Response('a' * 17000, 200);
      });
      api.close();
      api = CaptureUploadApi(
        createClient: () => client,
        secrets: secrets,
        allowLocalHttp: false,
      );
      await expectLater(
        api.upload(record, files),
        throwsA(isA<CaptureUploadFailure>()),
      );
      client = TrackedClient((r) async {
        if (r.method == 'GET') return respond(r);
        return http.Response(
          '',
          307,
          headers: {'location': 'https://foreign.example'},
        );
      });
      api.close();
      api = CaptureUploadApi(
        createClient: () => client,
        secrets: secrets,
        allowLocalHttp: false,
      );
      await expectLater(
        api.upload(record, files),
        throwsA(isA<CaptureUploadFailure>()),
      );
      expect(calls.every((r) => r.url.host == 'meadow.example'), isTrue);
    },
  );
  test(
    'timeout closes transport and late secure read cannot send a photo',
    () async {
      final delayed = DelayedSecrets();
      discovery['allowVisitorSpotCreation'] = false;
      api.close();
      api = CaptureUploadApi(
        createClient: () => client,
        secrets: delayed,
        allowLocalHttp: false,
        deadline: const Duration(milliseconds: 200),
      );
      final result = expectLater(
        api.upload(record, files),
        throwsA(isA<CaptureUploadFailure>()),
      );
      await delayed.started.future;
      await result;
      expect(client.closed, isTrue);
      delayed.gate.complete('a' * 64);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(calls.length, 1);
    },
  );
  test('disposal cancels an attempt and ignores late discovery', () async {
    final gate = Completer<http.Response>();
    client = TrackedClient((r) async {
      calls.add(r);
      return gate.future;
    });
    api.close();
    api = CaptureUploadApi(
      createClient: () => client,
      secrets: secrets,
      allowLocalHttp: false,
    );
    final future = expectLater(
      api.upload(record, files),
      throwsA(isA<CaptureUploadFailure>()),
    );
    while (calls.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    api.close();
    await future;
    gate.complete(http.Response(jsonEncode(discovery), 200));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(calls.length, 1);
    expect(client.closed, isTrue);
  });
  test('cancelUpload aborts only the selected active capture', () async {
    final gate = Completer<http.Response>();
    final firstClient = TrackedClient((request) async {
      calls.add(request);
      return gate.future;
    });
    api.close();
    api = CaptureUploadApi(
      createClient: () => firstClient,
      secrets: secrets,
      allowLocalHttp: false,
    );
    final future = expectLater(
      api.upload(record, files),
      throwsA(isA<CaptureUploadFailure>()),
    );
    while (calls.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    api.cancelUpload('22222222-2222-4222-8222-222222222222');
    expect(firstClient.closed, isFalse);
    api.cancelUpload(record.id);
    await future;
    expect(firstClient.closed, isTrue);
    gate.complete(http.Response(jsonEncode(discovery), 200));
  });
  test('visitor repeat uses existing spot endpoint without reading an administrator credential', () async {
    discovery['allowVisitorSpotCreation'] = false;
    secrets.failRead = true;
    final original = record.intent!;
    final raw = {
      ...original.toJson(),
      'kind': 'repeat',
      'referenceObservationId': 'dddddddd-dddd-4ddd-8ddd-dddddddddddd',
      'spotPosition': {'latitude': 54.0, 'longitude': -2.0},
      'position': null,
      'locationStatus': 'unavailable',
    };
    final repeated = CaptureIntent.fromJson(raw);
    final metadata = {
      ...jsonDecode(record.upload!.metadataJson) as Map<String, dynamic>,
      'position': null,
      'referenceObservationId': raw['referenceObservationId'],
      'spotPosition': raw['spotPosition'],
      'locationStatus': 'unavailable',
    };
    final next = CaptureRecord(
      id: record.id,
      state: CaptureState.complete,
      intent: repeated,
      image: record.image,
      relativePath: record.relativePath,
      upload: CaptureUpload(
        state: UploadState.pending,
        metadataJson: jsonEncode(metadata),
      ),
    );
    await api.upload(next, files);
    expect(
      calls.last.url.path,
      '/api/v1/spots/${original.spotId}/observations/${original.id}',
    );
    expect(calls.every((r) => !r.headers.containsKey('authorization')), isTrue);
    expect(latin1.decode(calls.last.bodyBytes), contains('"position":null'));
    expect(
      latin1.decode(calls.last.bodyBytes),
      contains('"referenceObservationId"'),
    );
  });
}
