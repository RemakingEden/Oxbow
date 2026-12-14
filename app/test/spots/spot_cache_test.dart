import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:rewilding_app/spots/shared_spot.dart';
import 'package:rewilding_app/spots/spot_cache.dart';
import 'package:rewilding_app/spots/spot_description.dart';

import 'fixtures.dart';

void main() {
  sqfliteFfiInit();
  late Directory root;
  late SpotCache cache;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('spot-cache-');
    cache = await SpotCache.open(
      databaseFactoryFfi,
      '${root.path}/spots.sqlite',
      Directory('${root.path}/references'),
    );
  });
  tearDown(() async {
    await cache.close();
    await root.delete(recursive: true);
  });
  test(
    'same IDs on different backends remain scoped and survive reopen',
    () async {
      final a = PublishedSpot.fromJson(summary()),
          b = PublishedSpot.fromJson(summary(name: 'Forest oak'));
      await cache.merge(meadow, [a]);
      await cache.merge(forest, [b]);
      await cache.close();
      cache = await SpotCache.open(
        databaseFactoryFfi,
        '${root.path}/spots.sqlite',
        Directory('${root.path}/references'),
      );
      expect((await cache.list(meadow)).single.name, 'Old oak');
      expect((await cache.list(forest)).single.name, 'Forest oak');
    },
  );
  test('version 4 spot cache upgrades without losing saved spots', () async {
    final filename = '${root.path}/legacy.sqlite';
    final legacy = await databaseFactoryFfi.openDatabase(
      filename,
      options: OpenDatabaseOptions(
        version: 4,
        onCreate: (db, _) async {
          await db.execute(
            'CREATE TABLE shared_spots (scope TEXT NOT NULL, spot_id TEXT NOT NULL, payload TEXT NOT NULL, PRIMARY KEY(scope,spot_id))',
          );
        },
      ),
    );
    final spot = PublishedSpot.fromJson(summary());
    await legacy.insert('shared_spots', {
      'scope': spotScope(meadow),
      'spot_id': spot.spotId,
      'payload': jsonEncode(spot.toJson()),
    });
    await legacy.close();
    final upgraded = await SpotCache.open(
      databaseFactoryFfi,
      filename,
      Directory('${root.path}/legacy-references'),
    );
    try {
      expect((await upgraded.list(meadow)).single.spotId, spot.spotId);
      final selected = ScopedSpot(meadow, spot);
      expect(await upgraded.description(selected), isNull);
      await upgraded.saveDescription(
        selected,
        const SpotDescription(markdown: 'Old oak', revision: 0),
      );
      expect((await upgraded.description(selected))!.markdown, 'Old oak');
    } finally {
      await upgraded.close();
    }
  });
  test('complete empty feed prunes public read cache and conflicting merge is atomic', () async {
    final original = PublishedSpot.fromJson(summary());
    await cache.merge(meadow, [original]);
    final saved = await cache.saveReference(meadow, original, referenceBytes);
    await cache.merge(forest, [original]);
    await cache.merge(meadow, []);
    expect(await cache.list(meadow), isEmpty);
    expect(await saved.exists(), isFalse);
    expect(await cache.list(forest), hasLength(1));
    await cache.merge(meadow, [original]);
    expect(await cache.list(meadow), hasLength(1));
    await expectLater(
      cache.merge(meadow, [
        PublishedSpot.fromJson(
          summary(id: '33333333-3333-4333-8333-333333333333'),
        ),
        PublishedSpot.fromJson(summary(name: 'changed')),
      ]),
      throwsA(isA<SpotReadFailure>()),
    );
    expect(await cache.list(meadow), hasLength(1));
    expect((await cache.list(meadow)).single.name, 'Old oak');
  });
  test('reference survives reopen; corrupt cache is detected without crossing scopes', () async {
    final spot = PublishedSpot.fromJson(summary());
    await cache.merge(meadow, [spot]);
    final file = await cache.saveReference(meadow, spot, referenceBytes);
    expect(await file.readAsBytes(), referenceBytes);
    expect(await cache.cachedReference(forest, spot), isNull);
    await cache.close();
    cache = await SpotCache.open(
      databaseFactoryFfi,
      '${root.path}/spots.sqlite',
      Directory('${root.path}/references'),
    );
    expect((await cache.cachedReference(meadow, spot))!.path, file.path);
    await file.writeAsString('corrupt');
    expect(await cache.cachedReference(meadow, spot), isNull);
    await cache.saveReference(meadow, spot, referenceBytes);
    expect(await file.readAsBytes(), referenceBytes);
  });
  test('invalid reference bytes never become a cached reference', () async {
    final spot = PublishedSpot.fromJson(summary());
    await expectLater(
      cache.saveReference(meadow, spot, [1, 2, 3]),
      throwsA(isA<SpotReadFailure>()),
    );
    expect(await cache.cachedReference(meadow, spot), isNull);
  });
  test(
    'description cache is scoped and older refreshes cannot replace edits',
    () async {
      final selected = ScopedSpot(meadow, PublishedSpot.fromJson(summary()));
      final other = ScopedSpot(forest, PublishedSpot.fromJson(summary()));
      expect(await cache.description(selected), isNull);
      await cache.saveDescription(
        selected,
        const SpotDescription(markdown: 'New text', revision: 2),
      );
      await cache.saveDescription(
        selected,
        const SpotDescription(markdown: 'Old text', revision: 1),
      );
      expect((await cache.description(selected))!.markdown, 'New text');
      expect(await cache.description(other), isNull);
      await cache.close();
      cache = await SpotCache.open(
        databaseFactoryFfi,
        '${root.path}/spots.sqlite',
        Directory('${root.path}/references'),
      );
      expect((await cache.description(selected))!.revision, 2);
    },
  );
  test('offline listing quarantines malformed and mismatched rows while retaining healthy spots', () async {
    final healthy = PublishedSpot.fromJson(summary());
    await cache.merge(meadow, [healthy]);
    await cache.database.insert('shared_spots', {
      'scope': spotScope(meadow),
      'spot_id': '33333333-3333-4333-8333-333333333333',
      'payload': jsonEncode(healthy.toJson()),
    });
    await cache.database.insert('shared_spots', {
      'scope': spotScope(meadow),
      'spot_id': '44444444-4444-4444-8444-444444444444',
      'payload': '{broken',
    });
    expect((await cache.list(meadow)).map((spot) => spot.spotId), [
      healthy.spotId,
    ]);
    final quarantine = await cache.database.query('spot_cache_quarantine');
    expect(
      quarantine.map((row) => row['payload']),
      containsAll([jsonEncode(healthy.toJson()), '{broken']),
    );
    expect(await cache.database.query('shared_spots'), hasLength(1));
  });
  test('failed image publish removes its stage without deleting the target', () async {
    final spot = PublishedSpot.fromJson(summary());
    final published = await cache.saveReference(forest, spot, referenceBytes);
    final scopeDirectory = sha256.convert(utf8.encode(spotScope(meadow)));
    final destination = Directory(
      '${root.path}/references/$scopeDirectory/${spot.observationId}-${spot.image.checksum}.jpg',
    );
    await destination.create(recursive: true);
    await expectLater(
      cache.saveReference(meadow, spot, referenceBytes),
      throwsA(isA<FileSystemException>()),
    );
    expect(await destination.exists(), isTrue);
    expect(
      await destination.parent
          .list()
          .where((entity) => entity.path.endsWith('.part'))
          .toList(),
      isEmpty,
    );
    expect(await published.readAsBytes(), referenceBytes);
  });
}
