import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite/sqflite.dart';
import 'package:rewilding_app/projects/project.dart';
import 'package:rewilding_app/projects/project_store.dart';

import '../test/support/legacy_database.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'device SQLite upgrade preserves every project and its assigned colour',
    (tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      final file = path.join(
        await getDatabasesPath(),
        'persistence-integration.sqlite',
      );
      await deleteDatabase(file);
      await createLegacyDatabase(databaseFactory, file);
      var store = await ProjectStore.open(databaseFactory, file);
      try {
        expect((await store.list()).map((p) => p.name), ['Forest', 'Meadow']);
        final colours = await store.colours();
        expect(colours.values.toSet(), hasLength(2));
        expect(
          (await store.database.rawQuery('PRAGMA user_version'))
              .single
              .values
              .single,
          2,
        );
        await store.save(
          const Project(
            installationId: '11111111-1111-4111-8111-111111111111',
            name: 'Meadow Survey',
            baseUrl: 'https://a.example',
            allowVisitorSpotCreation: false,
            tileUrl: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
            attribution: '© OpenStreetMap contributors',
          ),
        );
        await store.database.close();
        store = await ProjectStore.open(databaseFactory, file);
        expect((await store.list()).map((p) => p.name), [
          'Forest',
          'Meadow Survey',
        ]);
        expect(await store.colours(), colours);
      } finally {
        await store.database.close();
        await deleteDatabase(file);
      }
    },
  );
}
