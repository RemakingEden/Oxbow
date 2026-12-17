import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:rewilding_app/spots/spot_api.dart';
import 'package:rewilding_app/spots/shared_spot.dart';
import 'package:rewilding_app/spots/published_observation.dart';

import 'fixtures.dart';
import 'history_fixtures.dart';

void main() {
  test('contributor hashes round trip and malformed values fail safely', () {
    final hash = 'ab' * 32;
    expect(PublishedSpot.fromJson(summary()).contributorId, isNull);
    expect(PublishedObservation.fromJson(observation()).contributorId, isNull);
    expect(
      PublishedSpot.fromJson({...summary(), 'contributorId': hash})
          .toJson()['contributorId'],
      hash,
    );
    expect(
      PublishedObservation.fromJson({...observation(), 'contributorId': hash})
          .toJson()['contributorId'],
      hash,
    );
    final malformed = throwsA(
      isA<SpotReadFailure>().having(
        (error) => error.kind,
        'kind',
        SpotFailureKind.malformed,
      ),
    );
    for (final value in [12, '', 'a' * 63, 'a' * 65, 'z' * 64]) {
      expect(
        () => PublishedSpot.fromJson({...summary(), 'contributorId': value}),
        malformed,
      );
      expect(
        () => PublishedObservation.fromJson({
          ...observation(),
          'contributorId': value,
        }),
        malformed,
      );
    }
  });

  late SpotApi api;
  late List<Map<String, dynamic>> pages;
  late List<http.Request> calls;
  late Future<http.Response> Function(http.Request) handler;
  final spot = PublishedSpot.fromJson(summary());
  setUp(() {
    calls = [];
    pages = [
      historyPage([observation()]),
    ];
    handler = (r) async {
      calls.add(r);
      if (r.url.path.endsWith('/project')) {
        return http.Response(jsonEncode(meadow.toJson()), 200);
      }
      if (r.url.path.endsWith('/image')) {
        return http.Response.bytes(
          referenceBytes,
          200,
          headers: {'content-type': 'image/jpeg'},
        );
      }
      return http.Response(
        jsonEncode(pages[r.url.queryParameters.containsKey('after') ? 1 : 0]),
        200,
      );
    };
    api = SpotApi(
      createClient: () => MockClient((r) => handler(r)),
      allowLocalHttp: false,
    );
  });
  tearDown(() => api.close());
  test('history traverses pages without credentials and images load only on demand', () async {
    pages = [
      historyPage([observation()], cursor: referenceId),
      historyPage([observation(id: repeatId, at: '2026-11-03T12:00:00Z')]),
    ];
    final rows = await api.history(meadow, spot);
    expect(rows.map((r) => r.observationId), [referenceId, repeatId]);
    expect(calls.any((r) => r.url.path.endsWith('/image')), false);
    expect(
      calls.every(
        (r) =>
            !r.followRedirects &&
            !r.headers.containsKey('authorization') &&
            r.url.host == 'meadow.example',
      ),
      true,
    );
    expect(calls.last.url.queryParameters['after'], referenceId);
    expect(await api.image(meadow, rows.last), referenceBytes);
  });
  test(
    'chronology compares timestamps numerically with a UUID tie breaker',
    () {
      final rows = [
        PublishedObservation.fromJson(
          observation(id: repeatId, at: '2026-11-02T12:00:00.1Z'),
        ),
        PublishedObservation.fromJson(observation()),
        PublishedObservation.fromJson(
          observation(id: '11111111-1111-4111-8111-111111111111'),
        ),
      ];
      rows.sort(compareObservations);
      expect(rows.map((r) => r.observationId), [
        repeatId,
        '11111111-1111-4111-8111-111111111111',
        referenceId,
      ]);
    },
  );
  test('history rejects wrong scope, reference, altered baseline, ordering and non-progressing pages', () async {
    for (final patch in [
      {'installationId': forest.installationId},
      {'spotId': repeatId},
      {'referenceObservationId': repeatId},
      {
        'observations': [observation(at: '2026-11-01T12:00:00Z')],
      },
      {
        'observations': [
          observation(id: repeatId, at: '2026-11-03T12:00:00Z'),
          observation(),
        ],
      },
      {'observations': <Map<String, dynamic>>[]},
      {'nextCursor': repeatId},
      {
        'observations': [observation(), observation()],
      },
    ]) {
      pages = [
        {
          ...historyPage([observation()]),
          ...patch,
        },
      ];
      await expectLater(
        api.history(meadow, spot),
        throwsA(isA<SpotReadFailure>()),
      );
    }
  });
  test('a failed later page never returns a partial history', () async {
    pages = [
      historyPage([observation()], cursor: referenceId),
      {'error': 'failed'},
    ];
    await expectLater(
      api.history(meadow, spot),
      throwsA(isA<SpotReadFailure>()),
    );
  });
  test('malformed timestamps and image facts cannot enter history', () {
    for (final patch in [
      {'capturedAt': '2026-02-30T12:00:00Z'},
      {'receivedAt': null},
      {'observationId': '../bad'},
      {
        'image': {'checksum': 'bad', 'length': 9, 'mediaType': 'image/jpeg'},
      },
    ]) {
      expect(
        () => PublishedObservation.fromJson({...observation(), ...patch}),
        throwsA(isA<SpotReadFailure>()),
      );
    }
  });
  test('image verification rejects wrong bytes and redirects', () async {
    final row = PublishedObservation.fromJson(observation());
    for (final response in [
      http.Response.bytes(
        [1, 2, 3],
        200,
        headers: {'content-type': 'image/jpeg'},
      ),
      http.Response('', 302),
    ]) {
      handler = (r) async => r.url.path.endsWith('/project')
          ? http.Response(jsonEncode(meadow.toJson()), 200)
          : response;
      await expectLater(
        api.image(meadow, row),
        throwsA(isA<SpotReadFailure>()),
      );
    }
  });
  test('history timeout and close interrupt pending reads', () async {
    api.close();
    api = SpotApi(
      createClient: () => MockClient((_) => Completer<http.Response>().future),
      allowLocalHttp: false,
      deadline: const Duration(milliseconds: 10),
    );
    await expectLater(
      api.history(meadow, spot),
      throwsA(isA<SpotReadFailure>()),
    );
  });
  test('empty continuation cannot be accepted as complete history', () async {
    pages = [
      historyPage([observation()], cursor: referenceId),
      historyPage([]),
    ];
    await expectLater(
      api.history(meadow, spot),
      throwsA(isA<SpotReadFailure>()),
    );
  });
}
