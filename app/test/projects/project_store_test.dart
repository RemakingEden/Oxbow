import 'dart:io';

import 'package:rewilding_app/captures/capture_record.dart' show isCaptureId;

import 'dart:convert';

import 'package:rewilding_app/community/community.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:rewilding_app/projects/project.dart';
import 'package:rewilding_app/projects/project_store.dart';

import '../support/legacy_database.dart';
import 'fixtures.dart';

void main() {
  sqfliteFfiInit();
  late Directory directory;
  late ProjectStore store;
  late String file;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('rewilding-colours-');
    file = '${directory.path}/projects.sqlite';
    store = await ProjectStore.open(databaseFactoryFfi, file);
  });
  tearDown(() async {
    await store.database.close();
    await directory.delete(recursive: true);
  });
  test(
    'local hiding and restoring are scoped and independent of blocking',
    () async {
      final a = Project.fromJson(discovery(), 'https://a.example');
      final b = Project.fromJson(discovery(), 'https://b.example');
      final community = await Community.open(store.database);
      await community.hide(a, 'one', null);
      await community.hide(a, 'two', 'author');
      await community.hide(b, 'one', null);
      expect(community.hiddenPhotoIds(a), ['one']);
      expect(community.hiddenContributorIds(b), isEmpty);
      await community.unhide(a, 'one');
      expect(community.hidden(a, 'one', 'author'), isTrue);
      await community.unhideContributor(a, 'author');
      final reopened = await Community.open(store.database);
      expect(reopened.hiddenPhotoIds(a), isEmpty);
      expect(reopened.hiddenContributorIds(a), isEmpty);
      expect(reopened.hiddenPhotoIds(b), ['one']);
    },
  );
  test(
    'a missing photo stays hidden after restart until explicitly restored',
    () async {
      final project = Project.fromJson(discovery(), 'https://a.example');
      final community = await Community.open(store.database);
      await community.hide(project, 'one', null);
      await community.setPhotoMissing(project, 'one', true);
      final reopened = await Community.open(store.database);
      expect(reopened.photoMissing(project, 'one'), isTrue);
      expect(reopened.hidden(project, 'one', null), isTrue);
      await reopened.setPhotoMissing(project, 'one', false);
      expect(reopened.photoMissing(project, 'one'), isFalse);
      expect(reopened.hidden(project, 'one', null), isTrue);
    },
  );
  test('guidelines acceptance applies across projects and restarts', () async {
    final community = await Community.open(store.database);
    expect(community.guidelinesAccepted, isFalse);
    await community.acceptGuidelines();
    await store.database.close();
    store = await ProjectStore.open(databaseFactoryFfi, file);
    expect((await Community.open(store.database)).guidelinesAccepted, isTrue);
  });
  test('contributor identity and blocking survive restart and stay project specific', () async {
    final a = Project.fromJson(discovery(), 'https://a.example');
    final b = Project.fromJson(discovery(), 'https://b.example');
    final first = await Community.open(store.database);
    expect(isCaptureId(first.token(a)), isTrue);
    expect(first.token(a), isNot(first.token(b)));
    await first.hide(a, 'photo', 'author');
    await store.database.close();
    store = await ProjectStore.open(databaseFactoryFfi, file);
    final next = await Community.open(store.database);
    expect(next.token(a), first.token(a));
    expect(next.hidden(a, 'another', 'author'), isTrue);
    expect(next.hidden(a, 'photo', 'author'), isTrue);
    expect(next.hiddenPhotoIds(a), isEmpty);
    expect(next.hiddenContributorIds(a), ['author']);
    await next.unhideContributor(a, 'author');
    expect(next.hidden(a, 'photo', 'author'), isFalse);
    expect(next.hidden(b, 'photo', 'author'), isFalse);
    expect(next.hidden(a, 'another', null), isFalse);
  });
  test(
    'version-one upgrade preserves all projects and persists distinct colours',
    () async {
      await store.database.close();
      await databaseFactoryFfi.deleteDatabase(file);
      await createLegacyDatabase(databaseFactoryFfi, file);
      store = await ProjectStore.open(databaseFactoryFfi, file);
      expect((await store.list()).map((p) => p.name), ['Forest', 'Meadow']);
      final colours = await store.colours();
      expect(colours, hasLength(2));
      expect(colours.values.toSet(), hasLength(2));
      expect(
        (await store.database.rawQuery('PRAGMA user_version'))
            .single
            .values
            .single,
        4,
      );
      await store.database.close();
      store = await ProjectStore.open(databaseFactoryFfi, file);
      expect(await store.colours(), colours);
      await store.save(
        Project.fromJson(
          discovery(name: 'Renamed Meadow'),
          'https://a.example',
        ),
      );
      expect(await store.colours(), colours);
      expect((await store.list()).map((p) => p.name), [
        'Forest',
        'Renamed Meadow',
      ]);
    },
  );
  test('colour assignment remains distinct beyond the initial palette and survives reopen', () async {
    for (var i = 1; i <= 16; i++) {
      final id =
          '${i.toRadixString(16).padLeft(8, '0')}-1111-4111-8111-111111111111';
      await store.save(
        Project.fromJson(discovery(id: id), 'https://project$i.example'),
      );
    }
    final colours = await store.colours();
    expect(colours, hasLength(16));
    expect(colours.values.toSet(), hasLength(16));
    expect(colours.values.every((c) => (c >> 24) == 255), true);
    await store.database.close();
    store = await ProjectStore.open(databaseFactoryFfi, file);
    expect(await store.colours(), colours);
  });
  test('project enabled setting survives reopen and detail refresh', () async {
    final project = Project.fromJson(discovery(), 'https://a.example');
    await store.save(project);
    expect((await store.enabled())[project.installationId], true);

    expect(await store.setEnabled(project, false), true);
    await store.updateDetails(
      Project.fromJson(discovery(name: 'Renamed Meadow'), project.baseUrl),
    );
    await store.database.close();
    store = await ProjectStore.open(databaseFactoryFfi, file);

    expect((await store.enabled())[project.installationId], false);
    expect((await store.list()).single.name, 'Renamed Meadow');
    expect(
      await store.setEnabled(
        Project.fromJson(discovery(), 'https://other.example'),
        true,
      ),
      false,
    );
  });
  test('photo filter choice is global and survives reopen', () async {
    expect(await store.onlyStabilisedPhotos(), isNull);
    await store.setOnlyStabilisedPhotos(true);
    await store.database.close();
    store = await ProjectStore.open(databaseFactoryFfi, file);
    expect(await store.onlyStabilisedPhotos(), isTrue);
    await store.setOnlyStabilisedPhotos(false);
    expect(await store.onlyStabilisedPhotos(), isFalse);
  });
  test(
    'version-two upgrade enables saved projects without changing colours',
    () async {
      await store.database.close();
      await databaseFactoryFfi.deleteDatabase(file);
      final oldDatabase = await databaseFactoryFfi.openDatabase(file);
      await oldDatabase.execute(
        'CREATE TABLE projects (id TEXT PRIMARY KEY, base_url TEXT NOT NULL UNIQUE, details TEXT NOT NULL, colour INTEGER NOT NULL)',
      );
      final project = Project.fromJson(discovery(), 'https://a.example');
      await oldDatabase.insert('projects', {
        'id': project.installationId,
        'base_url': project.baseUrl,
        'details': jsonEncode(project.toJson()),
        'colour': 0xff123456,
      });
      await oldDatabase.execute('PRAGMA user_version = 2');
      await oldDatabase.close();

      store = await ProjectStore.open(databaseFactoryFfi, file);
      expect(
        (await store.list()).single.installationId,
        project.installationId,
      );
      expect((await store.colours())[project.installationId], 0xff123456);
      expect((await store.enabled())[project.installationId], true);
    },
  );
  test('refresh cannot restore an obsolete address', () async {
    final original = Project.fromJson(discovery(), 'https://a.example');
    await store.save(original);
    final colours = await store.colours();
    await store.save(Project.fromJson(discovery(), 'https://new.example'));
    expect(await store.updateDetails(original), false);
    expect((await store.list()).single.baseUrl, 'https://new.example');
    expect(await store.colours(), colours);
  });
  test('removing a connection leaves other projects intact', () async {
    final meadow = Project.fromJson(discovery(), 'https://a.example');
    final forest = Project.fromJson(
      discovery(id: '22222222-2222-4222-8222-222222222222'),
      'https://b.example',
    );
    await store.save(meadow);
    await store.save(forest);
    final forestColour = (await store.colours())[forest.installationId];

    expect(await store.remove(meadow), true);
    expect((await store.list()).single.installationId, forest.installationId);
    expect((await store.colours())[forest.installationId], forestColour);
    expect(await store.remove(meadow), false);
  });
  test(
    'a failed replacement transaction preserves project and colour',
    () async {
      await store.save(Project.fromJson(discovery(), 'https://a.example'));
      final colours = await store.colours();
      await store.database.execute('PRAGMA query_only = ON');
      await expectLater(
        store.save(
          Project.fromJson(
            discovery(id: '22222222-2222-4222-8222-222222222222'),
            'https://a.example',
          ),
        ),
        throwsA(isA<DatabaseException>()),
      );
      expect(
        (await store.list()).single.installationId,
        '11111111-1111-4111-8111-111111111111',
      );
      expect(await store.colours(), colours);
    },
  );
}
