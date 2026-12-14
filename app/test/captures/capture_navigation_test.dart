import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:rewilding_app/captures/capture_files.dart';
import 'package:rewilding_app/captures/capture_library.dart';
import 'package:rewilding_app/captures/capture_project_screen.dart';
import 'package:rewilding_app/captures/capture_repository.dart';
import 'package:rewilding_app/captures/capture_screen.dart';
import 'package:rewilding_app/captures/capture_store.dart';
import 'package:rewilding_app/captures/spot_creation_access.dart';
import 'package:rewilding_app/projects/project.dart';

import '../access/test_secrets.dart';

void main() {
  sqfliteFfiInit();
  const meadow = Project(
    installationId: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    name: 'Meadow',
    baseUrl: 'https://meadow.example',
    allowVisitorSpotCreation: true,
    tileUrl: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
    attribution: 'OSM',
  );
  const forest = Project(
    installationId: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
    name: 'Forest',
    baseUrl: 'https://forest.example',
    allowVisitorSpotCreation: false,
    tileUrl: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
    attribution: 'OSM',
  );
  late Directory dir;
  late CaptureLibrary library;
  late TestSecrets secrets;
  late SpotCreationAccess access;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('capture-nav-');
    final repository = CaptureRepository(
      await CaptureStore.open(
        databaseFactoryFfi,
        '${dir.path}/captures.sqlite',
      ),
      CaptureFiles(
        Directory('${dir.path}/originals'),
        Directory('${dir.path}/cache'),
      ),
    );
    library = CaptureLibrary(openRepository: () async => repository);
    await library.open();
    secrets = TestSecrets();
    access = SpotCreationAccess(secrets);
    await access.updateProjects(const [meadow, forest]);
  });
  tearDown(() async {
    access.dispose();
    secrets.dispose();
    await library.close();
    await dir.delete(recursive: true);
  });
  Future<void> mount(WidgetTester tester) => tester.pumpWidget(
    MaterialApp(
      home: CaptureProjectScreen(creationAccess: access, library: library),
    ),
  );
  ListTile row(WidgetTester tester, String name) => tester.widget<ListTile>(
    find.ancestor(of: find.text(name), matching: find.byType(ListTile)),
  );
  testWidgets('visitor chooses an eligible destination directly', (
    tester,
  ) async {
    await mount(tester);
    await tester.tap(find.text('Meadow'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('spot-name')), findsOneWidget);
    expect(
      tester.widget<CaptureScreen>(find.byType(CaptureScreen)).project.baseUrl,
      meadow.baseUrl,
    );
  });
  testWidgets(
    'unavailable creation destinations are greyed out and cannot open admin or capture',
    (tester) async {
      await mount(tester);
      expect(row(tester, 'Forest').enabled, false);
      expect(row(tester, 'Forest').onTap, isNull);
      expect(row(tester, 'Meadow').enabled, true);
      await tester.tap(find.text('Forest'));
      await tester.pumpAndSettle();
      expect(find.text('Choose a project'), findsOneWidget);
      expect(find.text('Administrator access'), findsNothing);
      expect(find.byKey(const ValueKey('spot-name')), findsNothing);
    },
  );
  testWidgets(
    'saved administrator access enables its own destination offline',
    (tester) async {
      await secrets.write(forest, List.filled(64, 'a').join());
      await mount(tester);
      await tester.pumpAndSettle();
      expect(row(tester, 'Forest').enabled, true);
      await tester.tap(find.text('Forest'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('spot-name')), findsOneWidget);
      expect(
        tester
            .widget<CaptureScreen>(find.byType(CaptureScreen))
            .project
            .baseUrl,
        forest.baseUrl,
      );
    },
  );
  testWidgets(
    'forgetting or revoking a secret disables its open chooser row immediately',
    (tester) async {
      await secrets.write(forest, List.filled(64, 'a').join());
      await mount(tester);
      await tester.pumpAndSettle();
      expect(row(tester, 'Forest').enabled, true);
      await secrets.delete(forest);
      await tester.pumpAndSettle();
      expect(row(tester, 'Forest').enabled, false);
      expect(row(tester, 'Meadow').enabled, true);
    },
  );
  testWidgets(
    'choosing another allowed destination does not inherit administrator project selection',
    (tester) async {
      await secrets.write(forest, List.filled(64, 'a').join());
      await mount(tester);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Forest'));
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Meadow'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<CaptureScreen>(find.byType(CaptureScreen))
            .project
            .baseUrl,
        meadow.baseUrl,
      );
    },
  );
  testWidgets('capture storage failure leaves an explicit retry route', (
    tester,
  ) async {
    final failed = CaptureLibrary(
      openRepository: () async => throw const FileSystemException('disk full'),
    );
    await failed.open();
    await tester.pumpWidget(
      MaterialApp(
        home: CaptureProjectScreen(creationAccess: access, library: failed),
      ),
    );
    expect(
      find.textContaining('Could not open saved captures'),
      findsOneWidget,
    );
    expect(find.text('Retry capture storage'), findsOneWidget);
    await failed.close();
  });
}
