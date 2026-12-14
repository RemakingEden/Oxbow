import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:rewilding_app/projects/project_api.dart';
import 'package:rewilding_app/projects/project_controller.dart';
import 'package:rewilding_app/projects/project_store.dart';

import 'fixtures.dart';

void main() {
  sqfliteFfiInit();
  late ProjectStore store;
  late ProjectController controller;
  var response = discovery();
  var online = true;
  setUp(() async {
    response = discovery();
    online = true;
    store = await ProjectStore.open(databaseFactoryFfi, inMemoryDatabasePath);
    controller = ProjectController(
      ProjectApi(
        MockClient((_) async {
          if (!online) throw http.ClientException('offline');
          return http.Response(jsonEncode(response), 200);
        }),
        allowLocalHttp: false,
      ),
      store,
    );
    await controller.load();
  });
  tearDown(() async {
    controller.dispose();
    await store.database.close();
  });

  test('duplicate connection preserves one project and its colour', () async {
    await controller.connect('https://a.example');
    await controller.connect('https://a.example/');
    expect(controller.projects, hasLength(1));
    expect(controller.projects.single.name, 'Meadow');
  });
  test('saved HTTP project refreshes after the join switch resets', () async {
    await controller.connect('http://a.example', allowInsecureHttp: true);
    expect(controller.projects.single.baseUrl, 'http://a.example');
    response = discovery(name: 'Updated Meadow');
    await controller.refreshProject(controller.projects.single);
    expect(controller.projects.single.name, 'Updated Meadow');
    expect(controller.errorFor(controller.projects.single), isNull);
  });
  test(
    'removing a project updates the connected list without discovery',
    () async {
      await controller.connect('https://a.example');
      final project = controller.projects.single;
      online = false;

      expect(await controller.remove(project), true);

      expect(controller.projects, isEmpty);
      expect(controller.error, isNull);
      expect(await store.list(), isEmpty);
    },
  );
  test(
    'offline refresh retains saved project and reports unavailability',
    () async {
      await controller.connect('https://a.example');
      online = false;
      await controller.connect('https://a.example');
      expect(controller.projects.single.name, 'Meadow');
      expect(controller.error, contains('Could not reach'));
    },
  );
  test('changed identity requires explicit confirmation before replacing a saved URL', () async {
    await controller.connect('https://a.example');
    response = discovery(
      id: '22222222-2222-4222-8222-222222222222',
      name: 'Forest',
    );
    await controller.connect(
      'https://a.example',
      confirm: (change) async {
        expect(change, ConnectionChange.identity);
        return false;
      },
    );
    expect(controller.projects.single.name, 'Meadow');
    await controller.connect('https://a.example', confirm: (_) async => true);
    expect(controller.projects.single.name, 'Forest');
    expect(controller.projects, hasLength(1));
  });
  test('failed removal reports failure and keeps the connection', () async {
    await controller.connect('https://a.example');
    final project = controller.projects.single;
    await store.database.execute('PRAGMA query_only = ON');

    expect(await controller.remove(project), false);
    expect(controller.projects.single.installationId, project.installationId);
    expect(controller.error, contains('Could not save'));
  });
  test(
    'changed address requires confirmation and preserves identity',
    () async {
      await controller.connect('https://a.example');
      await controller.connect(
        'https://b.example',
        confirm: (change) async {
          expect(change, ConnectionChange.address);
          return false;
        },
      );
      expect(controller.projects.single.baseUrl, 'https://a.example');
      await controller.connect('https://b.example', confirm: (_) async => true);
      expect(controller.projects.single.baseUrl, 'https://b.example');
      expect(controller.projects, hasLength(1));
    },
  );
  test('failed local save does not report a successful connection', () async {
    await store.database.execute('PRAGMA query_only = ON');
    await controller.connect('https://a.example');
    expect(controller.projects, isEmpty);
    expect(controller.error, contains('save'));
    expect(controller.busy, false);
  });
  test('all saved projects remain available without selecting one', () async {
    await controller.connect('https://a.example');
    response = discovery(
      id: '22222222-2222-4222-8222-222222222222',
      name: 'Forest',
    );
    await controller.connect('https://b.example');
    online = false;
    await controller.load();
    expect(controller.projects.map((p) => p.name), ['Forest', 'Meadow']);
    expect(
      controller.colourFor('11111111-1111-4111-8111-111111111111'),
      isNot(controller.colourFor('22222222-2222-4222-8222-222222222222')),
    );
  });
  test('enabled projects can be toggled independently and persist', () async {
    await controller.connect('https://a.example');
    final meadow = controller.projects.single;
    response = discovery(
      id: '22222222-2222-4222-8222-222222222222',
      name: 'Forest',
    );
    await controller.connect('https://b.example');
    expect(controller.enabledProjects, hasLength(2));

    await controller.setEnabled(meadow, false);
    expect(controller.isEnabled(meadow), false);
    expect(controller.enabledProjects.single.name, 'Forest');
    expect(controller.projects, hasLength(2));

    await controller.load();
    expect(controller.isEnabled(meadow), false);
    await controller.setEnabled(meadow, true);
    expect(controller.enabledProjects, hasLength(2));
  });
  test('failed enabled change keeps the previous setting', () async {
    await controller.connect('https://a.example');
    final project = controller.projects.single;
    await store.database.execute('PRAGMA query_only = ON');

    await controller.setEnabled(project, false);

    expect(controller.isEnabled(project), true);
    expect(controller.error, contains('save'));
  });
  test('repeated taps cannot race two connection operations', () async {
    final gate = Completer<http.Response>();
    final slow = ProjectController(
      ProjectApi(MockClient((_) => gate.future), allowLocalHttp: false),
      store,
    );
    final first = slow.connect('https://a.example');
    await slow.connect('https://b.example');
    gate.complete(http.Response(jsonEncode(discovery()), 200));
    await first;
    expect(slow.projects.single.baseUrl, 'https://a.example');
    expect(slow.projects, hasLength(1));
    slow.dispose();
  });
  test(
    'failed refresh leaves other projects available and keeps colours',
    () async {
      var refreshing = false;
      final client = MockClient((request) async {
        if (refreshing && request.url.host == 'a.example') {
          return http.Response('{}', 503);
        }
        return http.Response(
          jsonEncode(
            request.url.host == 'a.example'
                ? discovery()
                : discovery(
                    id: '22222222-2222-4222-8222-222222222222',
                    name: 'Forest',
                  ),
          ),
          200,
        );
      });
      final combined = ProjectController(
        ProjectApi(client, allowLocalHttp: false),
        store,
      );
      await combined.load();
      await combined.connect('https://a.example');
      await combined.connect('https://b.example');
      final colours = await store.colours();
      refreshing = true;
      await combined.refreshAll();
      expect(combined.projects, hasLength(2));
      expect(await store.colours(), colours);
      final a = combined.projects.firstWhere(
        (p) => p.baseUrl == 'https://a.example',
      );
      final b = combined.projects.firstWhere(
        (p) => p.baseUrl == 'https://b.example',
      );
      expect(combined.statusFor(a), ProjectConnectionStatus.unavailable);
      expect(combined.statusFor(b), ProjectConnectionStatus.available);
      expect(combined.errorFor(a), contains('Could not reach'));
      expect(combined.errorFor(b), isNull);
      combined.dispose();
    },
  );
  test('a slow backend does not block joining another project', () async {
    var refreshing = false;
    final pending = Completer<http.Response>();
    final client = MockClient((request) async {
      if (refreshing && request.url.host == 'a.example') return pending.future;
      return http.Response(
        jsonEncode(
          request.url.host == 'a.example'
              ? discovery()
              : discovery(
                  id: '22222222-2222-4222-8222-222222222222',
                  name: 'Forest',
                ),
        ),
        200,
      );
    });
    final combined = ProjectController(
      ProjectApi(client, allowLocalHttp: false),
      store,
    );
    await combined.load();
    await combined.connect('https://a.example');
    refreshing = true;
    final refresh = combined.refreshProject(combined.projects.single);
    expect(combined.busy, false);
    await combined.connect('https://b.example');
    expect(combined.projects, hasLength(2));
    pending.complete(http.Response(jsonEncode(discovery()), 200));
    await refresh;
    expect(combined.projects, hasLength(2));
    combined.dispose();
  });
  for (final changeIdentity in [false, true]) {
    test(
      'stale refresh cannot restore ${changeIdentity ? 'a replaced identity' : 'an obsolete URL'}',
      () async {
        var refreshing = false;
        var replacing = false;
        final pending = Completer<http.Response>();
        final started = Completer<void>();
        final client = MockClient((request) async {
          if (refreshing && !replacing) {
            started.complete();
            return pending.future;
          }
          return http.Response(
            jsonEncode(
              replacing && changeIdentity
                  ? discovery(
                      id: '22222222-2222-4222-8222-222222222222',
                      name: 'Replacement',
                    )
                  : discovery(),
            ),
            200,
          );
        });
        final combined = ProjectController(
          ProjectApi(client, allowLocalHttp: false),
          store,
        );
        await combined.load();
        await combined.connect('https://a.example');
        refreshing = true;
        final original = combined.projects.single;
        final refresh = combined.refreshProject(original);
        expect(combined.statusFor(original), ProjectConnectionStatus.checking);
        await started.future;
        replacing = true;
        await combined.connect(
          changeIdentity ? 'https://a.example' : 'https://new.example',
          confirm: (_) async => true,
        );
        pending.complete(
          http.Response(jsonEncode(discovery(name: 'Stale response')), 200),
        );
        await refresh;
        expect(combined.projects, hasLength(1));
        expect(
          combined.projects.single.baseUrl,
          changeIdentity ? 'https://a.example' : 'https://new.example',
        );
        expect(
          combined.projects.single.installationId,
          changeIdentity
              ? '22222222-2222-4222-8222-222222222222'
              : '11111111-1111-4111-8111-111111111111',
        );
        expect(combined.projects.single.name, isNot('Stale response'));
        combined.dispose();
      },
    );
  }
}
