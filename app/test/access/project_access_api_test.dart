import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:rewilding_app/access/administrator_secret_format.dart';
import 'package:rewilding_app/access/project_access_api.dart';
import 'package:rewilding_app/projects/project_api.dart';

import '../projects/fixtures.dart';
import 'fixtures.dart';

void main() {
  test('rejects an oversized access response before accepting its JSON', () async {
    final client = MockClient(
      (request) async => http.Response(
        request.url.path.endsWith('/project')
            ? jsonEncode(discovery())
            : '${jsonEncode(access(admin: true, create: true))}${' ' * (16 * 1024)}',
        200,
      ),
    );
    final api = ProjectAccessApi(
      ProjectApi(client, allowLocalHttp: false),
      client,
    );
    await expectLater(
      api.check(
        project(url: 'https://meadow.example.org/survey'),
        secret: secret,
      ),
      throwsA(
        isA<AccessFailure>().having(
          (failure) => failure.kind,
          'kind',
          AccessFailureKind.malformed,
        ),
      ),
    );
  });
  test(
    'verifies identity without credentials before checking scoped access',
    () async {
      final client = MockClient((request) async {
        expect(request.followRedirects, false);
        expect(request.body, isEmpty);
        expect(request.url.toString(), isNot(contains(secret)));
        if (request.url.path == '/survey/api/v1/project') {
          expect(request.headers['Authorization'], isNull);
          return http.Response(jsonEncode(discovery()), 200);
        }
        expect(
          request.url.toString(),
          'https://meadow.example.org/survey/api/v1/access',
        );
        expect(
          request.headers['Authorization'],
          administratorAuthorization(secret),
        );
        expect(request.headers['X-Rewilding-Installation'], id);
        return http.Response(
          jsonEncode(access(admin: true, create: true)),
          200,
        );
      });
      final api = ProjectAccessApi(
        ProjectApi(client, allowLocalHttp: false),
        client,
      );
      expect(
        (await api.check(
          project(url: 'https://meadow.example.org/survey'),
          secret: secret,
        )).isAdministrator,
        true,
      );
    },
  );
  test('saved HTTP project can verify administrator access', () async {
    final client = MockClient(
      (request) async => http.Response(
        request.url.path.endsWith('/project')
            ? jsonEncode(discovery())
            : jsonEncode(access(admin: true, create: true)),
        200,
      ),
    );
    final api = ProjectAccessApi(
      ProjectApi(client, allowLocalHttp: false),
      client,
    );
    expect(
      (await api.check(
        project(url: 'http://meadow.example.org/survey'),
        secret: secret,
      )).isAdministrator,
      isTrue,
    );
  });
  test('replacement installation never receives a saved credential', () async {
    final client = MockClient((request) async {
      expect(request.headers['Authorization'], isNull);
      return http.Response(
        jsonEncode(discovery(id: '22222222-2222-4222-8222-222222222222')),
        200,
      );
    });
    final api = ProjectAccessApi(
      ProjectApi(client, allowLocalHttp: false),
      client,
    );
    await expectLater(
      api.check(project(), secret: secret),
      throwsA(
        isA<AccessFailure>().having(
          (e) => e.kind,
          'kind',
          AccessFailureKind.identity,
        ),
      ),
    );
  });
  for (final status in [301, 401, 409, 503]) {
    test(
      'handles access response $status without trusting server text',
      () async {
        final client = MockClient(
          (request) async => request.url.path.endsWith('/project')
              ? http.Response(jsonEncode(discovery()), 200)
              : http.Response(secret, status),
        );
        final api = ProjectAccessApi(
          ProjectApi(client, allowLocalHttp: false),
          client,
        );
        final kind = status == 401
            ? AccessFailureKind.credentials
            : status == 409
            ? AccessFailureKind.identity
            : AccessFailureKind.unavailable;
        await expectLater(
          api.check(project(), secret: secret),
          throwsA(
            isA<AccessFailure>()
                .having((e) => e.kind, 'kind', kind)
                .having((e) => e.message, 'message', isNot(contains(secret))),
          ),
        );
      },
    );
  }
  for (final body in [
    <String, Object?>{},
    {...access(), 'canCreateSpots': 'true'},
    access(installationId: 'wrong'),
    access(admin: true, create: false),
  ]) {
    test('rejects malformed or inconsistent access response $body', () async {
      final client = MockClient(
        (request) async => http.Response(
          jsonEncode(
            request.url.path.endsWith('/project') ? discovery() : body,
          ),
          200,
        ),
      );
      final api = ProjectAccessApi(
        ProjectApi(client, allowLocalHttp: false),
        client,
      );
      await expectLater(api.check(project()), throwsA(isA<AccessFailure>()));
    });
  }
  test('reports network timeout without including credentials', () async {
    final client = MockClient(
      (_) async => throw TimeoutException('external error with $secret'),
    );
    final api = ProjectAccessApi(
      ProjectApi(client, allowLocalHttp: false),
      client,
    );
    await expectLater(
      api.check(project(), secret: secret),
      throwsA(
        isA<AccessFailure>().having(
          (e) => e.kind,
          'kind',
          AccessFailureKind.unavailable,
        ),
      ),
    );
  });
  test(
    'bounds access verification for an unresponsive access endpoint',
    () async {
      final pending = Completer<http.Response>();
      final client = MockClient(
        (request) async => request.url.path.endsWith('/project')
            ? http.Response(jsonEncode(discovery()), 200)
            : pending.future,
      );
      final api = ProjectAccessApi(
        ProjectApi(client, allowLocalHttp: false),
        client,
      );
      await expectLater(
        api.check(project(), secret: secret),
        throwsA(
          isA<AccessFailure>().having(
            (e) => e.kind,
            'kind',
            AccessFailureKind.unavailable,
          ),
        ),
      );
    },
    timeout: const Timeout(Duration(seconds: 12)),
  );
}
