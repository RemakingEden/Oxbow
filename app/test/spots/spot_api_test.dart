import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:rewilding_app/access/administrator_secret_format.dart';
import 'package:rewilding_app/spots/shared_spot.dart';
import 'package:rewilding_app/spots/spot_api.dart';
import 'package:rewilding_app/spots/published_observation.dart';

import 'fixtures.dart';

void main() {
  late SpotApi api;
  late Map<String, dynamic> discovery;
  late List<Map<String, dynamic>> pages;
  final calls = <http.Request>[];
  late Future<http.Response> Function(http.Request) handler;
  setUp(() {
    calls.clear();
    discovery = Map<String, dynamic>.from(meadow.toJson());
    pages = [
      {
        'installationId': meadow.installationId,
        'spots': [summary()],
        'nextCursor': null,
      },
    ];
    handler = (request) async {
      calls.add(request);
      if (request.url.path.endsWith('/project')) {
        return http.Response(jsonEncode(discovery), 200);
      }
      if (request.url.path == '/api/v1/spots') {
        return http.Response(
          jsonEncode(
            pages[request.url.queryParameters.containsKey('after') ? 1 : 0],
          ),
          200,
        );
      }
      if (request.url.path.endsWith('/image')) {
        return http.Response.bytes(
          referenceBytes,
          200,
          headers: {'content-type': 'image/jpeg'},
        );
      }
      final s = summary();
      return http.Response(
        jsonEncode({
          'metadata': {
            'observationId': s['observationId'],
            'name': s['name'],
            'position': s['position'],
            'capturedAt': s['capturedAt'],
            'image': s['image'],
          },
          'receipt': {
            'installationId': meadow.installationId,
            'spotId': s['spotId'],
            'observationId': s['observationId'],
            ...s['image'] as Map,
            'state': 'complete',
          },
        }),
        200,
      );
    };
    api = SpotApi(
      createClient: () => MockClient((r) => handler(r)),
      allowLocalHttp: false,
    );
  });
  tearDown(() => api.close());
  test('only scoped camera checks send contributor identity and distinguish blocks from permission errors', () async {
    const token = '11111111-1111-4111-8111-111111111111';
    api.close();
    api = SpotApi(
      createClient: () => MockClient((r) => handler(r)),
      allowLocalHttp: false,
      contributorToken: (_) => token,
    );
    var blocked = true;
    handler = (request) async {
      calls.add(request);
      if (request.url.path.endsWith('/project')) {
        return http.Response(jsonEncode(discovery), 200);
      }
      return http.Response(
        jsonEncode({'code': blocked ? 'contributor_blocked' : 'access_denied'}),
        403,
      );
    };
    for (final check in [
      () => api.captureAvailability(meadow, summary()['spotId'] as String),
      () => api.checkCaptureAccess(meadow),
    ]) {
      await expectLater(
        check(),
        throwsA(
          isA<SpotReadFailure>().having(
            (e) => e.kind,
            'kind',
            SpotFailureKind.contributorBlocked,
          ),
        ),
      );
      expect(calls.first.headers.containsKey('X-Oxbow-Contributor'), isFalse);
      expect(calls.last.headers['X-Oxbow-Contributor'], token);
      expect(calls.last.followRedirects, isFalse);
      calls.clear();
    }
    blocked = false;
    await expectLater(
      api.checkCaptureAccess(meadow),
      throwsA(
        isA<SpotReadFailure>().having(
          (e) => e.kind,
          'kind',
          SpotFailureKind.access,
        ),
      ),
    );
  });
  test(
    'capture availability reads the wait and sends administrator access',
    () async {
      handler = (request) async {
        calls.add(request);
        if (request.url.path.endsWith('/project')) {
          return http.Response(jsonEncode(discovery), 200);
        }
        expect(
          request.url.path,
          '/api/v1/spots/11111111-1111-4111-8111-111111111111/capture-availability',
        );
        expect(
          request.headers['X-Rewilding-Installation'],
          meadow.installationId,
        );
        expect(
          request.headers['Authorization'],
          administratorAuthorization('a' * 64),
        );
        return http.Response(jsonEncode({'retryAfterSeconds': 3510}), 200);
      };
      expect(
        await api.captureAvailability(
          meadow,
          '11111111-1111-4111-8111-111111111111',
          administratorSecret: 'a' * 64,
        ),
        3510,
      );
    },
  );
  test(
    'administrator photo deletion sends the scoped permanent-delete request',
    () async {
      handler = (request) async {
        calls.add(request);
        if (request.url.path.endsWith('/project')) {
          return http.Response(jsonEncode(discovery), 200);
        }
        expect(request.method, 'DELETE');
        expect(
          request.headers['Authorization'],
          administratorAuthorization('a' * 64),
        );
        expect(
          request.headers['X-Rewilding-Installation'],
          meadow.installationId,
        );
        expect(
          request.url.path,
          '/api/v1/admin/spots/11111111-1111-4111-8111-111111111111/observations/22222222-2222-4222-8222-222222222222',
        );
        return http.Response('', 204);
      };
      await api.deletePhotograph(
        meadow,
        '11111111-1111-4111-8111-111111111111',
        '22222222-2222-4222-8222-222222222222',
        'a' * 64,
      );
    },
  );
  test('removed spots and actions use verified installation scope and administrator header', () async {
    final removed = {
      ...summary(),
      'recycledAt': '2026-12-10T12:00:00.000Z',
      'purgeAfter': '2027-01-09T12:00:00.000Z',
    };
    handler = (request) async {
      calls.add(request);
      if (request.url.path.endsWith('/project')) {
        return http.Response(jsonEncode(discovery), 200);
      }
      expect(
        request.headers['Authorization'],
        administratorAuthorization('a' * 64),
      );
      if (request.url.path.endsWith('/removed-spots')) {
        return http.Response(
          jsonEncode({
            'installationId': meadow.installationId,
            'spots': [removed],
            'nextCursor': null,
          }),
          200,
        );
      }
      if (request.url.path.endsWith('/remove')) {
        return http.Response(jsonEncode(removed), 200);
      }
      if (request.url.path.endsWith('/restore')) {
        return http.Response(
          jsonEncode({'spotId': removed['spotId'], 'restored': true}),
          200,
        );
      }
      return http.Response(
        jsonEncode({'spotId': removed['spotId'], 'purging': true}),
        200,
      );
    };
    final secret = 'a' * 64;
    final listed = await api.removedSpots(meadow, secret);
    expect(listed.single.spot.spotId, summary()['spotId']);
    expect(
      (await api.markRemoved(
        meadow,
        listed.single.spot.spotId,
        secret,
      )).purgeAfter,
      listed.single.purgeAfter,
    );
    await api.restore(meadow, listed.single.spot.spotId, secret);
    await api.permanentlyRemove(meadow, listed.single.spot.spotId, secret);
    expect(calls.where((call) => call.url.path.contains('/admin/')).length, 4);
  });
  test('display JPEG checks the declared checksum and length', () async {
    final observation = PublishedObservation.fromJson({
      'observationId': summary()['observationId'],
      'capturedAt': summary()['capturedAt'],
      'receivedAt': summary()['capturedAt'],
      'image': summary()['image'],
    });
    final expected = sha256.convert(referenceBytes).toString();
    handler = (request) async {
      if (request.url.path.endsWith('/project')) {
        return http.Response(jsonEncode(discovery), 200);
      }
      return http.Response.bytes(
        referenceBytes,
        200,
        headers: {
          'content-type': 'image/jpeg',
          'content-length': '${referenceBytes.length}',
          'x-arta-image-sha256': expected,
        },
      );
    };
    final display = await api.displayImage(meadow, observation);
    expect(display.bytes, referenceBytes);
    expect(display.checksum, expected);
    handler = (request) async {
      if (request.url.path.endsWith('/project')) {
        return http.Response(jsonEncode(discovery), 200);
      }
      return http.Response.bytes(
        referenceBytes,
        200,
        headers: {
          'content-type': 'image/jpeg',
          'content-length': '${referenceBytes.length}',
          'x-arta-image-sha256': '0' * 64,
        },
      );
    };
    await expectLater(
      api.displayImage(meadow, observation),
      throwsA(isA<SpotReadFailure>()),
    );
  });
  test(
    'all pages stay on their project without credentials or redirects',
    () async {
      pages[0]['nextCursor'] = summary()['spotId'];
      pages.add({
        'installationId': meadow.installationId,
        'spots': [summary(id: '33333333-3333-4333-8333-333333333333')],
        'nextCursor': null,
      });
      final spots = await api.list(meadow);
      expect(spots, hasLength(2));
      expect(calls, hasLength(3));
      expect(
        calls.every(
          (r) =>
              r.url.host == 'meadow.example' &&
              !r.followRedirects &&
              !r.headers.containsKey('authorization'),
        ),
        isTrue,
      );
      expect(
        calls.last.headers['x-rewilding-installation'],
        meadow.installationId,
      );
      expect(calls.last.url.queryParameters['after'], summary()['spotId']);
    },
  );
  test('changed installation stops before project data', () async {
    discovery['installationId'] = forest.installationId;
    await expectLater(
      api.list(meadow),
      throwsA(
        isA<SpotReadFailure>().having(
          (e) => e.kind,
          'kind',
          SpotFailureKind.identity,
        ),
      ),
    );
    expect(calls, hasLength(1));
  });
  test('bad later page, looping cursor and changed receipt never produce accepted data', () async {
    pages[0]['nextCursor'] = summary()['spotId'];
    pages.add({
      'installationId': forest.installationId,
      'spots': <Map<String, dynamic>>[],
      'nextCursor': null,
    });
    await expectLater(api.list(meadow), throwsA(isA<SpotReadFailure>()));
    pages[1] = {
      'installationId': meadow.installationId,
      'spots': [summary()],
      'nextCursor': summary()['spotId'],
    };
    await expectLater(api.list(meadow), throwsA(isA<SpotReadFailure>()));
  });
  test(
    'reference accepts a contributor ID supplied only in the feed',
    () async {
      final spot = PublishedSpot.fromJson({
        ...summary(),
        'contributorId': 'a' * 64,
      });
      expect(await api.reference(meadow, spot), referenceBytes);
    },
  );
  test('reference checks detail receipt and exact bytes', () async {
    final spot = PublishedSpot.fromJson(summary());
    expect(await api.reference(meadow, spot), referenceBytes);
    expect(calls.every((r) => !r.headers.containsKey('authorization')), isTrue);
    final previous = handler;
    handler = (r) async {
      if (r.url.path.endsWith('/image')) {
        return http.Response.bytes(
          [1, 2, 3],
          200,
          headers: {'content-type': 'image/jpeg'},
        );
      }
      return previous(r);
    };
    await expectLater(
      api.reference(meadow, spot),
      throwsA(isA<SpotReadFailure>()),
    );
  });
  test('wrong detail ownership prevents image download', () async {
    final previous = handler;
    handler = (r) async {
      final response = await previous(r);
      if (r.url.path.contains('/spots/')) {
        final json = jsonDecode(response.body);
        json['receipt']['installationId'] = forest.installationId;
        return http.Response(jsonEncode(json), 200);
      }
      return response;
    };
    await expectLater(
      api.reference(meadow, PublishedSpot.fromJson(summary())),
      throwsA(isA<SpotReadFailure>()),
    );
    expect(calls.any((r) => r.url.path.endsWith('/image')), isFalse);
  });
  test('oversized JSON and redirects fail without following', () async {
    final previous = handler;
    handler = (r) async {
      if (r.url.path == '/api/v1/spots') {
        return http.Response('x' * (256 * 1024 + 1), 200);
      }
      return previous(r);
    };
    await expectLater(api.list(meadow), throwsA(isA<SpotReadFailure>()));
    handler = (r) async {
      if (r.url.path == '/api/v1/spots') {
        return http.Response(
          '',
          302,
          headers: {'location': 'https://foreign.example'},
        );
      }
      return previous(r);
    };
    await expectLater(api.list(meadow), throwsA(isA<SpotReadFailure>()));
    expect(calls.every((r) => r.url.host == 'meadow.example'), isTrue);
  });
  test(
    'status refresh reads newly enabled methods and verifies preview bytes',
    () async {
      final spot = PublishedSpot.fromJson(summary());
      final image = List<int>.from([
        137,
        80,
        78,
        71,
        13,
        10,
        26,
        10,
        ...List<int>.filled(30, 0),
      ]);
      final checksum = sha256.convert(image).toString();
      final previous = handler;
      handler = (request) async {
        if (request.url.path.endsWith('/stabilisation')) {
          return http.Response(
            jsonEncode({
              'installationId': meadow.installationId,
              'spotId': spot.spotId,
              'methods': ['sift_similarity'],
              'defaultMethod': 'sift_similarity',
              'observations': [
                {
                  'observationId': spot.observationId,
                  'methods': {
                    'sift_similarity': {
                      'state': 'ready',
                      'version': 1,
                      'generation': 1,
                      'checksum': checksum,
                      'failureCode': null,
                    },
                  },
                },
              ],
              'nextCursor': null,
            }),
            200,
          );
        }
        if (request.url.path.contains('/stabilised/')) {
          expect(request.url.queryParameters['format'], 'webp');
          return http.Response.bytes(
            image,
            200,
            headers: {'content-type': 'image/png'},
          );
        }
        return previous(request);
      };
      final status = await api.stabilisation(meadow, spot);
      expect(status.defaultMethod, 'sift_similarity');
      final observation = PublishedObservation.fromJson({
        'observationId': spot.observationId,
        'capturedAt': spot.capturedAt,
        'receivedAt': '2026-11-02T12:00:00Z',
        'image': spot.image.toJson(),
      });
      final method = status.forObservation(
        spot.observationId,
        'sift_similarity',
      )!;
      expect(
        await api.stabilisedImage(
          meadow,
          observation,
          'sift_similarity',
          method,
        ),
        image,
      );
      final webp = base64Decode(
        'UklGRlgAAABXRUJQVlA4WAoAAAAQAAAAAQAAAQAAQUxQSAUAAAAAgICAgABWUDggLAAAAJABAJ0BKgIAAgAAwBIlmAJ0ugADmAD+/N6V9CjZRNeP/ow//DD/8MP8PYAA',
      );
      final webpChecksum = sha256.convert(webp).toString();
      handler = (request) async {
        if (request.url.path.contains('/stabilised/')) {
          return http.Response.bytes(
            webp,
            200,
            headers: {
              'content-type': 'image/webp',
              'x-arta-image-sha256': webpChecksum,
            },
          );
        }
        return previous(request);
      };
      expect(
        await api.stabilisedImage(
          meadow,
          observation,
          'sift_similarity',
          method,
        ),
        webp,
      );
      handler = (request) async {
        if (request.url.path.contains('/stabilised/')) {
          return http.Response.bytes(
            webp,
            200,
            headers: {
              'content-type': 'image/webp',
              'x-arta-image-sha256': checksum,
            },
          );
        }
        return previous(request);
      };
      await expectLater(
        api.stabilisedImage(meadow, observation, 'sift_similarity', method),
        throwsA(isA<SpotReadFailure>()),
      );
      handler = (request) async {
        if (request.url.path.contains('/stabilised/')) {
          return http.Response.bytes(
            [1, 2, 3],
            200,
            headers: {'content-type': 'image/png'},
          );
        }
        return previous(request);
      };
      await expectLater(
        api.stabilisedImage(meadow, observation, 'sift_similarity', method),
        throwsA(isA<SpotReadFailure>()),
      );
    },
  );
  test(
    'close cancels a slow read and late discovery cannot request a feed',
    () async {
      final gate = Completer<http.Response>();
      handler = (r) {
        calls.add(r);
        return gate.future;
      };
      final result = expectLater(
        api.list(meadow),
        throwsA(isA<SpotReadFailure>()),
      );
      while (calls.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      api.close();
      await result;
      gate.complete(http.Response(jsonEncode(discovery), 200));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(calls, hasLength(1));
    },
  );
  test(
    'missing cursor and duplicate observation IDs invalidate the whole refresh',
    () async {
      pages[0].remove('nextCursor');
      await expectLater(api.list(meadow), throwsA(isA<SpotReadFailure>()));
      pages[0]['nextCursor'] = null;
      pages[0]['spots'] = [
        summary(),
        summary(
          id: '33333333-3333-4333-8333-333333333333',
          observationId: '22222222-2222-4222-8222-222222222222',
        ),
      ];
      await expectLater(api.list(meadow), throwsA(isA<SpotReadFailure>()));
    },
  );
}
