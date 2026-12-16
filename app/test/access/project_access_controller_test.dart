import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:rewilding_app/access/administrator_secret_format.dart';
import 'package:rewilding_app/access/project_access_api.dart';
import 'package:rewilding_app/access/project_access_controller.dart';
import 'package:rewilding_app/projects/project_api.dart';

import '../projects/fixtures.dart';
import 'fixtures.dart';
import 'test_secrets.dart';

void main() {
  late TestSecrets secrets;
  late ProjectAccessController controller;
  var online = true, revoked = false, policy = false;
  setUp(() {
    online = true;
    revoked = false;
    policy = false;
    secrets = TestSecrets();
    final client = MockClient((request) async {
      if (!online) throw http.ClientException('offline');
      if (request.url.path.endsWith('/project')) {
        return http.Response(jsonEncode(discovery()), 200);
      }
      final token = request.headers['Authorization'];
      if (token != null &&
          (token != administratorAuthorization(secret) || revoked)) {
        return http.Response('{}', 401);
      }
      return http.Response(
        jsonEncode(
          access(admin: token != null, create: token != null || policy),
        ),
        200,
      );
    });
    controller = ProjectAccessController(
      project(),
      ProjectAccessApi(ProjectApi(client, allowLocalHttp: false), client),
      secrets,
    );
  });
  tearDown(() => controller.dispose());
  test('remembers a verified secret and restores verified access', () async {
    await controller.unlock(secret);
    expect(controller.access?.isAdministrator, true);
    expect(await secrets.read(project()), secret);
    expect(controller.hasSavedSecret, true);
    await controller.refresh();
    expect(controller.access?.isAdministrator, true);
  });
  test(
    'invalid candidate does not overwrite a previously saved credential',
    () async {
      await secrets.write(project(), secret);
      await controller.unlock(otherSecret);
      expect(await secrets.read(project()), secret);
      expect(controller.access, isNull);
      expect(controller.error, contains('invalid'));
    },
  );
  test('revocation removes the rejected stored credential', () async {
    await controller.unlock(secret);
    revoked = true;
    await controller.refresh();
    expect(controller.access, isNull);
    expect(await secrets.read(project()), isNull);
    expect(controller.hasSavedSecret, false);
    expect(controller.error, contains('revoked'));
  });
  test(
    'network failure keeps the saved credential but makes access unverified',
    () async {
      await controller.unlock(secret);
      online = false;
      await controller.refresh();
      expect(controller.access, isNull);
      expect(await secrets.read(project()), secret);
      expect(controller.hasSavedSecret, true);
      expect(controller.error, contains('connection'));
    },
  );
  test(
    'storage write failure does not claim remembered administrator access',
    () async {
      secrets.failWrite = true;
      await controller.unlock(secret);
      expect(controller.access, isNull);
      expect(controller.hasSavedSecret, false);
      expect(controller.error, contains('phone'));
    },
  );
  test('forget works offline and failed deletion can be retried', () async {
    await controller.unlock(secret);
    online = false;
    secrets.failDelete = true;
    await controller.forget();
    expect(controller.hasSavedSecret, true);
    expect(await secrets.read(project()), secret);
    expect(controller.error, contains('phone'));
    secrets.failDelete = false;
    await controller.forget();
    expect(controller.hasSavedSecret, false);
    expect(await secrets.read(project()), isNull);
    expect(controller.access, isNull);
  });
  test('secure storage read errors remain visible', () async {
    secrets.failRead = true;
    await controller.refresh();
    expect(controller.access, isNull);
    expect(controller.error, contains('phone'));
  });
  test('visitor permissions refresh from the server', () async {
    await controller.refresh();
    expect(controller.access?.canCreateSpots, false);
    policy = true;
    await controller.refresh();
    expect(controller.access?.canCreateSpots, true);
  });
  test('repeated operations cannot race an in-flight verification', () async {
    final pending = Completer<http.Response>();
    final client = MockClient(
      (request) async => request.url.path.endsWith('/project')
          ? pending.future
          : http.Response(jsonEncode(access(admin: true, create: true)), 200),
    );
    final slow = ProjectAccessController(
      project(),
      ProjectAccessApi(ProjectApi(client, allowLocalHttp: false), client),
      secrets,
    );
    final first = slow.unlock(secret);
    await slow.forget();
    expect(slow.busy, true);
    slow.dispose();
    pending.complete(http.Response(jsonEncode(discovery()), 200));
    await first;
    expect(await secrets.read(project()), isNull);
  });
  for (final duringWrite in [false, true]) {
    test(
      'queued refresh supersedes unlock while ${duringWrite ? 'saving credentials' : 'checking access'}',
      () async {
        final pending = Completer<http.Response>();
        final started = Completer<void>();
        var revoked = false;
        var calls = 0;
        final scopedSecrets = TestSecrets();
        if (duringWrite) {
          scopedSecrets.writeGate = Completer<void>();
          scopedSecrets.writeStarted = Completer<void>();
        }
        final client = MockClient((request) async {
          if (request.url.path.endsWith('/project')) {
            return http.Response(jsonEncode(discovery()), 200);
          }
          calls++;
          if (calls == 1) {
            started.complete();
            if (!duringWrite) return pending.future;
          }
          if (revoked) return http.Response('{}', 401);
          return http.Response(
            jsonEncode(access(admin: true, create: true)),
            200,
          );
        });
        final scoped = ProjectAccessController(
          project(),
          ProjectAccessApi(ProjectApi(client, allowLocalHttp: false), client),
          scopedSecrets,
        );
        final unlock = scoped.unlock(secret);
        await started.future;
        if (duringWrite) await scopedSecrets.writeStarted!.future;
        revoked = true;
        await scoped.refresh();
        if (duringWrite) {
          scopedSecrets.writeGate!.complete();
        } else {
          pending.complete(
            http.Response(jsonEncode(access(admin: true, create: true)), 200),
          );
        }
        await unlock;
        expect(scoped.access, isNull);
        expect(await scopedSecrets.read(project()), isNull);
        expect(scoped.error, contains('revoked'));
        expect(calls, 2);
        scoped.dispose();
      },
    );
  }
}
