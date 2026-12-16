import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:rewilding_app/api_contract_limits.dart';
import 'package:rewilding_app/projects/project_api.dart';

import 'fixtures.dart';

void main() {
  test('rejects an oversized streamed discovery response before reading all chunks', () async {
    var chunksRead = 0;
    final client = _StreamingClient(
      () => http.StreamedResponse(
        Stream.fromIterable([
          Uint8List(maxProjectDetailsBytes + 1),
          Uint8List.fromList(utf8.encode(jsonEncode(discovery()))),
        ]).map((chunk) {
          chunksRead++;
          return chunk;
        }),
        200,
      ),
    );
    final api = ProjectApi(client, allowLocalHttp: false);
    await expectLater(
      api.discover('https://example.org'),
      throwsA(
        isA<ProjectFailure>().having(
          (failure) => failure.kind,
          'kind',
          ProjectFailureKind.malformed,
        ),
      ),
    );
    expect(chunksRead, 1);
  });
  test(
    'discovers a project while preserving deployment path prefixes',
    () async {
      final api = ProjectApi(
        MockClient((request) async {
          expect(
            request.url.toString(),
            'https://example.org/survey/api/v1/project',
          );
          expect(request.followRedirects, false);
          return http.Response(jsonEncode(discovery()), 200);
        }),
        allowLocalHttp: false,
      );
      final project = await api.discover('  https://example.org/survey/  ');
      expect(project.baseUrl, 'https://example.org/survey');
      expect(
        project.connectionScope,
        '11111111-1111-4111-8111-111111111111|https://example.org/survey',
      );
      expect(project.name, 'Meadow');
      expect(project.installationId, '11111111-1111-4111-8111-111111111111');
    },
  );

  test('old discovery defaults to disabled stabilisation', () async {
    final api = ProjectApi(
      MockClient((_) async => http.Response(jsonEncode(discovery()), 200)),
      allowLocalHttp: false,
    );
    final project = await api.discover('https://example.org');
    expect(project.toJson()['stabilisation'], {
      'enabled': false,
      'methods': <String>[],
      'defaultMethod': 'original',
      'showOnlyReadyDefault': false,
    });
    expect(project.uploadImage, isNull);
  });

  test(
    'discovery preserves upload JPEG limits and rejects malformed policy',
    () async {
      final details = {
        ...discovery(),
        'uploadImage': {'maxEdge': 1000, 'quality': 85, 'maxBytes': 5242880},
      };
      final api = ProjectApi(
        MockClient((_) async => http.Response(jsonEncode(details), 200)),
        allowLocalHttp: false,
      );
      final project = await api.discover('https://example.org');
      expect(project.uploadImage?.maxEdge, 1000);
      expect(project.uploadImage?.quality, 85);
      expect(project.uploadImage?.maxBytes, 5242880);
      expect(project.toJson()['uploadImage'], details['uploadImage']);
      for (final invalid in [
        {'maxEdge': 0, 'quality': 85},
        {'maxEdge': 2560, 'quality': 101},
        {'maxEdge': '2560', 'quality': 85},
        {'maxEdge': 1000, 'quality': 85, 'maxBytes': 0},
        {'maxEdge': 1000, 'quality': 85, 'maxBytes': '5242880'},
      ]) {
        final bad = ProjectApi(
          MockClient(
            (_) async => http.Response(
              jsonEncode({...discovery(), 'uploadImage': invalid}),
              200,
            ),
          ),
          allowLocalHttp: false,
        );
        await expectLater(
          bad.discover('https://example.org'),
          throwsA(isA<ProjectFailure>()),
        );
      }
    },
  );

  test('discovery preserves enabled methods and the team default', () async {
    final details = {
      ...discovery(),
      'stabilisation': {
        'enabled': true,
        'methods': ['sift_similarity', 'ecc_rigid'],
        'defaultMethod': 'sift_similarity',
      },
    };
    final api = ProjectApi(
      MockClient((_) async => http.Response(jsonEncode(details), 200)),
      allowLocalHttp: false,
    );
    final project = await api.discover('https://example.org');
    expect(project.stabilisation.showOnlyReadyDefault, isFalse);
    expect(project.toJson()['stabilisation'], {
      ...details['stabilisation'] as Map<String, Object?>,
      'showOnlyReadyDefault': false,
    });
  });

  test('rejects a present but malformed stabilisation configuration', () async {
    final api = ProjectApi(
      MockClient(
        (_) async => http.Response(
          jsonEncode({...discovery(), 'stabilisation': null}),
          200,
        ),
      ),
      allowLocalHttp: false,
    );
    await expectLater(
      api.discover('https://example.org'),
      throwsA(
        isA<ProjectFailure>().having(
          (failure) => failure.kind,
          'kind',
          ProjectFailureKind.malformed,
        ),
      ),
    );
  });

  for (final url in [
    'example.org',
    'ftp://example.org',
    'https://u:p@example.org',
    'https://example.org?token=secret',
    'https://example.org#x',
    'https://',
    'https://bad host.org',
    'http://example.org',
    'http://127.0.0.1',
  ]) {
    test('rejects invalid or insecure project URL $url', () async {
      final api = ProjectApi(
        MockClient((_) async => http.Response(jsonEncode(discovery()), 200)),
        allowLocalHttp: false,
      );
      await expectLater(
        api.discover(url),
        throwsA(
          isA<ProjectFailure>().having(
            (e) => e.kind,
            'kind',
            ProjectFailureKind.invalidUrl,
          ),
        ),
      );
    });
  }
  for (final url in [
    'https://survey.example.org',
    'https://sites.example.org:8443/project',
    'http://localhost:3000',
  ]) {
    test('accepts valid hostnames containing s: $url', () async {
      final api = ProjectApi(
        MockClient((_) async => http.Response(jsonEncode(discovery()), 200)),
        allowLocalHttp: true,
      );
      expect((await api.discover(url)).baseUrl, url);
    });
  }

  test('allows emulator HTTP only with explicit development opt-in', () async {
    final api = ProjectApi(
      MockClient((_) async => http.Response(jsonEncode(discovery()), 200)),
      allowLocalHttp: true,
    );
    expect(
      (await api.discover('http://10.0.2.2:3000')).baseUrl,
      'http://10.0.2.2:3000',
    );
    await expectLater(
      api.discover('http://remote.example'),
      throwsA(isA<ProjectFailure>()),
    );
  });

  test('allows a remote HTTP project only for an explicit join', () async {
    final api = ProjectApi(
      MockClient((_) async => http.Response(jsonEncode(discovery()), 200)),
      allowLocalHttp: false,
    );
    await expectLater(
      api.discover('http://survey.example.org'),
      throwsA(isA<ProjectFailure>()),
    );
    expect(
      (await api.discover(
        'http://survey.example.org',
        allowInsecureHttp: true,
      )).baseUrl,
      'http://survey.example.org',
    );
    for (final url in [
      'http://user:pass@survey.example.org',
      'http://survey.example.org?token=secret',
      'http://survey.example.org#fragment',
    ]) {
      await expectLater(
        api.discover(url, allowInsecureHttp: true),
        throwsA(isA<ProjectFailure>()),
      );
    }
  });

  test('reads the project default for stabilised-only photos', () async {
    final api = ProjectApi(
      MockClient(
        (_) async => http.Response(
          jsonEncode({
            ...discovery(),
            'stabilisation': {
              'enabled': true,
              'methods': ['sift_similarity'],
              'defaultMethod': 'sift_similarity',
              'showOnlyReadyDefault': true,
            },
          }),
          200,
        ),
      ),
      allowLocalHttp: false,
    );
    expect(
      (await api.discover('https://example.org'))
          .stabilisation
          .showOnlyReadyDefault,
      isTrue,
    );
  });

  final invalid = <Map<String, Object?>>[
    {...discovery(), 'name': ''},
    {...discovery(), 'installationId': 'invalid'},
    {...discovery()}..remove('installationId'),
    {...discovery(), 'allowVisitorSpotCreation': 'true'},
    {...discovery(), 'map': null},
    {
      ...discovery(),
      'map': {'tileUrl': 'http://unsafe/{z}/{x}/{y}', 'attribution': 'OSM'},
    },
  ];
  for (var index = 0; index < invalid.length; index++) {
    test('rejects malformed discovery fields $index', () async {
      final api = ProjectApi(
        MockClient((_) async => http.Response(jsonEncode(invalid[index]), 200)),
        allowLocalHttp: false,
      );
      await expectLater(
        api.discover('https://example.org'),
        throwsA(
          isA<ProjectFailure>().having(
            (e) => e.kind,
            'kind',
            ProjectFailureKind.malformed,
          ),
        ),
      );
    });
  }
  test('distinguishes incompatible APIs from malformed responses', () async {
    final api = ProjectApi(
      MockClient(
        (_) async =>
            http.Response(jsonEncode({...discovery(), 'apiVersion': 2}), 200),
      ),
      allowLocalHttp: false,
    );
    await expectLater(
      api.discover('https://example.org'),
      throwsA(
        isA<ProjectFailure>().having(
          (e) => e.kind,
          'kind',
          ProjectFailureKind.incompatible,
        ),
      ),
    );
  });
  for (final status in [301, 401, 404, 503]) {
    test('rejects HTTP status $status without saving a project', () async {
      final api = ProjectApi(
        MockClient((_) async => http.Response('{}', status)),
        allowLocalHttp: false,
      );
      await expectLater(
        api.discover('https://example.org'),
        throwsA(
          isA<ProjectFailure>().having(
            (e) => e.kind,
            'kind',
            ProjectFailureKind.unavailable,
          ),
        ),
      );
    });
  }
  test('rejects invalid JSON', () async {
    final api = ProjectApi(
      MockClient((_) async => http.Response('<html>', 200)),
      allowLocalHttp: false,
    );
    await expectLater(
      api.discover('https://example.org'),
      throwsA(
        isA<ProjectFailure>().having(
          (e) => e.kind,
          'kind',
          ProjectFailureKind.malformed,
        ),
      ),
    );
  });
  test(
    'reports a bounded request timeout for an unresponsive server',
    () async {
      final response = Completer<http.Response>();
      final api = ProjectApi(
        MockClient((_) => response.future),
        allowLocalHttp: false,
      );
      await expectLater(
        api.discover('https://example.org'),
        throwsA(
          isA<ProjectFailure>().having(
            (e) => e.kind,
            'kind',
            ProjectFailureKind.unavailable,
          ),
        ),
      );
    },
    timeout: const Timeout(Duration(seconds: 12)),
  );
}

class _StreamingClient extends http.BaseClient {
  _StreamingClient(this.response);
  final http.StreamedResponse Function() response;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async =>
      response();
}
