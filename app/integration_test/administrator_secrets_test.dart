import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite/sqflite.dart';
import 'package:rewilding_app/access/administrator_secrets.dart';
import 'package:rewilding_app/projects/project.dart';
import 'package:rewilding_app/projects/project_store.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'device secure storage survives adapter recreation and stays out of SQLite',
    (tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      const project = Project(
        installationId: '33333333-3333-4333-8333-333333333333',
        name: 'Secure storage integration',
        baseUrl: 'https://integration-test.invalid',
        allowVisitorSpotCreation: false,
        tileUrl: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
        attribution: 'OSM',
      );
      const other = Project(
        installationId: '44444444-4444-4444-8444-444444444444',
        name: 'Other integration project',
        baseUrl: 'https://other.integration-test.invalid',
        allowVisitorSpotCreation: false,
        tileUrl: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
        attribution: 'OSM',
      );
      final secret = '0' * 64;
      final file = path.join(
        await getDatabasesPath(),
        'administrator-integration.sqlite',
      );
      final database = await ProjectStore.open(databaseFactory, file);
      var store = SecureAdministratorSecrets.device();
      try {
        await database.save(project);
        await store.write(project, secret);
        store = SecureAdministratorSecrets.device();
        expect(await store.read(project), secret);
        expect(await store.read(other), isNull);
        expect(
          jsonEncode(await database.database.query('projects')),
          isNot(contains(secret)),
        );
        await store.delete(project);
        expect(await store.read(project), isNull);
        expect(
          (await database.list()).single.installationId,
          project.installationId,
        );
      } finally {
        await store.delete(project);
        await store.delete(other);
        await database.database.close();
        await deleteDatabase(file);
      }
    },
  );
}
