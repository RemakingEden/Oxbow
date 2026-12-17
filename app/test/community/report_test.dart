import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:rewilding_app/api_contract_limits.dart';
import 'package:rewilding_app/community/photo_report.dart';
import 'package:rewilding_app/spots/shared_spot.dart';
import 'package:rewilding_app/spots/shared_spots.dart';
import 'package:rewilding_app/spots/spot_api.dart';
import 'package:rewilding_app/spots/spot_cache.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../access/test_secrets.dart';
import '../spots/fixtures.dart';
import '../spots/history_fixtures.dart';

const spotId = '11111111-1111-4111-8111-111111111111';
const report = {
  'id': repeatId,
  'spot': spotId,
  'kind': 'repeat',
  'reasons': ['Privacy concern'],
  'blockable': true,
};

void main() {
  sqfliteFfiInit();
  final secret = 'a' * 64;
  final calls = <http.Request>[];
  late SharedSpots spots;
  late TestSecrets secrets;
  late Directory root;
  late SpotCache cache;
  late http.Response Function(http.Request) respond;
  late Map<String, dynamic> discovery;
  late bool removed;
  setUp(() async {
    removed = false;
    calls.clear();
    secrets = TestSecrets();
    await secrets.write(meadow, secret);
    discovery = meadow.toJson();
    root = await Directory.systemTemp.createTemp('reports-');
    cache = await SpotCache.open(
      databaseFactoryFfi,
      '${root.path}/spots.sqlite',
      Directory('${root.path}/references'),
    );
    respond = (request) => http.Response(jsonEncode([report]), 200);
    spots = SharedSpots(
      api: SpotApi(
        contributorToken: (_) => '11111111-1111-4111-8111-111111111111',
        allowLocalHttp: false,
        createClient: () => MockClient((request) async {
          calls.add(request);
          if (request.url.path == '/api/v1/project') {
            return http.Response(jsonEncode(discovery), 200);
          }
          if (request.url.path == '/api/v1/spots') {
            return http.Response(
              jsonEncode({
                'installationId': meadow.installationId,
                'spots': [if (!removed) summary()],
                'nextCursor': null,
              }),
              200,
            );
          }
          return respond(request);
        }),
      ),
      openCache: () async => cache,
      prewarmReferences: false,
    );
    await spots.updateProjects([meadow]);
    calls.clear();
  });
  tearDown(() async {
    await spots.close();
    secrets.dispose();
    await root.delete(recursive: true);
  });

  test('changed installation never receives administrator access', () async {
    discovery = forest.toJson();
    await expectLater(
      spots.reportQueue(meadow, secrets).load(),
      throwsA(isA<SpotReadFailure>()),
    );
    expect(calls.single.url.path, '/api/v1/project');
    expect(calls.single.headers.containsKey('Authorization'), isFalse);
    expect(calls.single.followRedirects, isFalse);
  });
  test(
    'reports send only the project token after identity verification',
    () async {
      respond = (_) => http.Response('', 204);
      await spots.reportPhoto(meadow, repeatId, ReportReason.privacy);
      expect(calls.first.headers.containsKey('X-Oxbow-Contributor'), isFalse);
      expect(
        calls.last.headers['X-Oxbow-Contributor'],
        '11111111-1111-4111-8111-111111111111',
      );
      expect(calls.last.method, 'POST');
      expect(calls.last.url.path, '/api/v1/observations/$repeatId/reports');
      expect(calls.last.headers.containsKey('Authorization'), isFalse);
      expect(jsonDecode(calls.last.body), {'reason': 'Privacy concern'});
    },
  );
  test('queue validates every report and bounds response bytes', () async {
    final queue = spots.reportQueue(meadow, secrets);
    for (final invalid in [
      {...report, 'kind': 'other'},
      {...report, 'id': '../other'},
      {...report, 'spot': null},
      {...report, 'blockable': 1},
      {...report, 'reasons': <String>[]},
      {
        ...report,
        'reasons': [123],
      },
      {
        ...report,
        'reasons': ['Unknown'],
      },
    ]) {
      respond = (_) => http.Response(jsonEncode([invalid]), 200);
      await expectLater(queue.load(), throwsA(isA<SpotReadFailure>()));
    }
    respond = (_) => http.Response('[]${" " * maxJsonPageBytes}', 200);
    await expectLater(queue.load(), throwsA(isA<SpotReadFailure>()));
  });
  test(
    'queue uses verified administrator requests and checks available actions',
    () async {
      final queue = spots.reportQueue(meadow, secrets);
      final row = (await queue.load()).single;
      expect(row.reasons, [ReportReason.privacy]);
      expect(row.actions, [
        ReportAction.dismiss,
        ReportAction.blockUploads,
        ReportAction.deletePhoto,
      ]);
      await expectLater(
        queue.resolve(row, ReportAction.removeSpot),
        throwsA(isA<SpotReadFailure>()),
      );
      respond = (_) => http.Response('', 204);
      await queue.resolve(row, ReportAction.blockUploads);
      await queue.resolve(row, ReportAction.dismiss);
      expect(
        calls
            .where((request) => !request.url.path.endsWith('/project'))
            .map((request) => '${request.method} ${request.url.path}'),
        [
          'GET /api/v1/admin/reports',
          'POST /api/v1/admin/reports/$repeatId/block',
          'DELETE /api/v1/admin/reports/$repeatId',
        ],
      );
      for (final request in calls) {
        expect(request.followRedirects, isFalse);
        if (request.url.path.endsWith('/project')) continue;
        expect(request.headers['Authorization'], 'Bearer $secret');
        expect(
          request.headers['X-Rewilding-Installation'],
          meadow.installationId,
        );
      }
      await secrets.delete(meadow);
      await expectLater(queue.load(), throwsA(isA<SpotReadFailure>()));
    },
  );
  test(
    'deleting a reported repeat updates the saved timeline even offline',
    () async {
      final selected = spots.spots.single;
      final queue = spots.reportQueue(meadow, secrets);
      final row = (await queue.load()).single;
      respond = (_) => http.Response(
        jsonEncode(
          historyPage([
            observation(),
            observation(id: repeatId, at: '2026-11-04T12:00:00.123456Z'),
          ]),
        ),
        200,
      );
      final rows = await spots.refreshHistory(selected);
      expect(rows, hasLength(2));
      final file = await cache.saveImage(meadow, rows.last, referenceBytes);
      respond = (request) => request.method == 'DELETE'
          ? http.Response('', 204)
          : http.Response('', 503);
      await queue.resolve(row, ReportAction.deletePhoto);
      expect(await file.exists(), isFalse);
      expect(
        calls.singleWhere((request) => request.method == 'DELETE').url.path,
        '/api/v1/admin/spots/$spotId/observations/$repeatId',
      );
      expect(
        (await spots.cachedHistory(selected)).single.observationId,
        referenceId,
      );
    },
  );

  test('removing a baseline updates active, saved and removed spots', () async {
    final queue = spots.reportQueue(meadow, secrets);
    respond = (_) => http.Response(
      jsonEncode([
        {...report, 'id': referenceId, 'kind': 'baseline', 'blockable': false},
      ]),
      200,
    );
    final row = (await queue.load()).single;
    expect(row.actions, [ReportAction.dismiss, ReportAction.removeSpot]);
    respond = (request) {
      removed =
          request.url.path == '/api/v1/admin/spots/$spotId/remove' &&
          request.method == 'POST';
      return http.Response(
        jsonEncode({
          ...summary(),
          'recycledAt': '2026-11-05T12:00:00.123456Z',
          'purgeAfter': '2026-12-05T12:00:00.123456Z',
        }),
        200,
      );
    };
    await queue.resolve(row, ReportAction.removeSpot);
    expect(spots.spots, isEmpty);
    expect(await cache.list(meadow), isEmpty);
    expect(spots.removedSpots.single.spot.spotId, spotId);
  });
  test('hidden preview uses public photo requests and validates IDs', () async {
    respond = (_) => http.Response.bytes(
      referenceBytes,
      200,
      headers: {'content-type': 'image/jpeg'},
    );
    expect(await spots.hiddenPhotoPreview(meadow, repeatId), referenceBytes);
    expect(calls.last.url.path, '/api/v1/observations/$repeatId/image');
    expect(calls.last.headers.containsKey('Authorization'), isFalse);
    calls.clear();
    await expectLater(
      spots.hiddenPhotoPreview(meadow, '../admin'),
      throwsA(isA<SpotReadFailure>()),
    );
    expect(calls, isEmpty);
  });
  test(
    'hidden previews distinguish missing photos from service failures',
    () async {
      for (final status in [404, 410, 403, 503]) {
        respond = (_) => http.Response('', status);
        await expectLater(
          spots.hiddenPhotoPreview(meadow, repeatId),
          throwsA(
            isA<SpotReadFailure>().having(
              (error) => error.kind,
              'kind',
              status == 404 || status == 410
                  ? SpotFailureKind.expired
                  : status == 403
                  ? SpotFailureKind.access
                  : SpotFailureKind.unavailable,
            ),
          ),
        );
      }
    },
  );
  test('preview rejects redirects and non-image responses', () async {
    final queue = spots.reportQueue(meadow, secrets);
    final row = (await queue.load()).single;
    respond = (_) => http.Response('', 302);
    await expectLater(queue.image(row), throwsA(isA<SpotReadFailure>()));
    respond = (_) => http.Response('invalid', 200);
    await expectLater(queue.image(row), throwsA(isA<SpotReadFailure>()));
    respond = (_) => http.Response.bytes(
      referenceBytes,
      200,
      headers: {'content-type': 'image/jpeg'},
    );
    expect(await queue.image(row), referenceBytes);
    expect(calls.last.url.path, '/api/v1/observations/$repeatId/image');
  });
}
