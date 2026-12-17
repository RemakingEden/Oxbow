import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:rewilding_app/spots/published_observation.dart';
import 'package:rewilding_app/spots/shared_spot.dart';
import 'package:rewilding_app/spots/spot_cache.dart';

import 'fixtures.dart';
import 'history_fixtures.dart';

void main() {
  sqfliteFfiInit();
  late Directory root;
  late SpotCache cache;
  final selected = ScopedSpot(meadow, PublishedSpot.fromJson(summary()));
  setUp(() async {
    root = await Directory.systemTemp.createTemp('history-cache-');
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
    'legacy spot and history rows accept only one contributor enrichment',
    () async {
      final id = 'a' * 64;
      PublishedSpot spot(String contributor) =>
          PublishedSpot.fromJson({...summary(), 'contributorId': contributor});
      PublishedObservation photo(String contributor) =>
          PublishedObservation.fromJson({
            ...observation(),
            'contributorId': contributor,
          });
      await cache.merge(meadow, [selected.spot]);
      await cache.mergeHistory(selected, [
        PublishedObservation.fromJson(observation()),
      ]);
      await cache.merge(meadow, [spot(id)]);
      await cache.mergeHistory(selected, [photo(id)]);
      expect((await cache.list(meadow)).single.contributorId, id);
      expect((await cache.history(selected)).single.contributorId, id);
      await expectLater(
        cache.merge(meadow, [spot('b' * 64)]),
        throwsA(isA<SpotReadFailure>()),
      );
      await expectLater(
        cache.mergeHistory(selected, [photo('b' * 64)]),
        throwsA(isA<SpotReadFailure>()),
      );
    },
  );
  test(
    'display cache stays distinct from the exact original and project scope',
    () async {
      final observationRow = PublishedObservation.fromJson(observation());
      final checksum = sha256.convert(referenceBytes).toString();
      final original = await cache.saveImage(
        meadow,
        observationRow,
        referenceBytes,
      );
      final display = await cache.saveDisplay(
        meadow,
        observationRow,
        referenceBytes,
        checksum,
      );
      expect(display.path, isNot(original.path));
      expect(
        (await cache.cachedDisplay(meadow, observationRow))?.path,
        display.path,
      );
      expect(await cache.cachedDisplay(forest, observationRow), isNull);
      await cache.close();
      cache = await SpotCache.open(
        databaseFactoryFfi,
        '${root.path}/spots.sqlite',
        Directory('${root.path}/references'),
      );
      expect(
        (await cache.cachedDisplay(meadow, observationRow))?.path,
        display.path,
      );
      await display.writeAsBytes([1, 2, 3]);
      expect(await cache.cachedDisplay(meadow, observationRow), isNull);
      expect(await original.readAsBytes(), referenceBytes);
    },
  );
  test(
    'history merges preserve scope, order, originals and facts after reopen',
    () async {
      final reference = PublishedObservation.fromJson(observation()),
          later = PublishedObservation.fromJson(
            observation(id: repeatId, at: '2026-11-02T12:00:00.2Z'),
          );
      await cache.mergeHistory(selected, [later, reference]);
      await cache.mergeHistory(ScopedSpot(forest, selected.spot), [reference]);
      await cache.mergeHistory(selected, []);
      await expectLater(
        cache.mergeHistory(selected, [
          PublishedObservation.fromJson(
            observation(id: '44444444-4444-4444-8444-444444444444'),
          ),
          PublishedObservation.fromJson(
            observation(at: '2026-11-01T12:00:00Z'),
          ),
        ]),
        throwsA(isA<SpotReadFailure>()),
      );
      final file = await cache.saveReference(
        meadow,
        selected.spot,
        referenceBytes,
      );
      expect((await cache.cachedImage(meadow, reference))!.path, file.path);
      await cache.close();
      cache = await SpotCache.open(
        databaseFactoryFfi,
        '${root.path}/spots.sqlite',
        Directory('${root.path}/references'),
      );
      expect((await cache.history(selected)).map((o) => o.observationId), [
        referenceId,
        repeatId,
      ]);
      expect(
        await cache.history(ScopedSpot(forest, selected.spot)),
        hasLength(1),
      );
      expect(await cache.cachedImage(forest, reference), isNull);
      await file.writeAsString('bad');
      expect(await cache.cachedImage(meadow, reference), isNull);
      await cache.saveImage(meadow, reference, referenceBytes);
      expect(await file.readAsBytes(), referenceBytes);
      await expectLater(
        cache.saveImage(meadow, later, [1, 2, 3]),
        throwsA(isA<SpotReadFailure>()),
      );
      expect(await file.readAsBytes(), referenceBytes);
    },
  );
  test('schema1 upgrade preserves spot rows and existing reference files', () async {
    await cache.close();
    await File('${root.path}/spots.sqlite').delete();
    final db = await databaseFactoryFfi.openDatabase(
      '${root.path}/spots.sqlite',
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (db, _) => db.execute(
          'CREATE TABLE shared_spots (scope TEXT NOT NULL, spot_id TEXT NOT NULL, payload TEXT NOT NULL, PRIMARY KEY(scope,spot_id))',
        ),
      ),
    );
    await db.insert('shared_spots', {
      'scope': spotScope(meadow),
      'spot_id': selected.spot.spotId,
      'payload': jsonEncode(selected.spot.toJson()),
    });
    final oldFile = File(
      '${root.path}/references/${sha256.convert(utf8.encode(spotScope(meadow)))}/$referenceId-${summary()['image']['checksum']}.jpg',
    );
    await oldFile.parent.create(recursive: true);
    await oldFile.writeAsBytes(referenceBytes, flush: true);
    await db.close();
    cache = await SpotCache.open(
      databaseFactoryFfi,
      '${root.path}/spots.sqlite',
      Directory('${root.path}/references'),
    );
    expect((await cache.list(meadow)).single.name, 'Old oak');
    expect(
      (await cache.cachedReference(meadow, selected.spot))!.path,
      oldFile.path,
    );
    expect(await oldFile.readAsBytes(), referenceBytes);
    await cache.mergeHistory(selected, [
      PublishedObservation.fromJson(observation()),
    ]);
    expect(await cache.history(selected), hasLength(1));
  });
  test('validated refresh quarantines malformed rows and preserves other histories and originals', () async {
    final row = PublishedObservation.fromJson(observation());
    await cache.merge(meadow, [selected.spot]);
    await cache.mergeHistory(selected, [row]);
    await cache.mergeHistory(ScopedSpot(forest, selected.spot), [row]);
    final file = await cache.saveImage(meadow, row, referenceBytes);
    await cache.database.update(
      'shared_observations',
      {'payload': '{broken'},
      where: 'scope = ?',
      whereArgs: [spotScope(meadow)],
    );
    await cache.mergeHistory(selected, [row]);
    expect((await cache.history(selected)).single.observationId, referenceId);
    final quarantine = await cache.database.query('history_cache_quarantine');
    expect(quarantine.single['payload'], '{broken');
    expect(
      (await cache.history(ScopedSpot(forest, selected.spot)))
          .single
          .observationId,
      referenceId,
    );
    expect((await cache.list(meadow)).single.name, 'Old oak');
    expect(await file.readAsBytes(), referenceBytes);
  });
  test('offline history quarantines invalid keys and payloads while retaining healthy rows', () async {
    final healthy = PublishedObservation.fromJson(observation());
    await cache.mergeHistory(selected, [healthy]);
    await cache.database.insert('shared_observations', {
      'scope': spotScope(meadow),
      'spot_id': selected.spot.spotId,
      'observation_id': '44444444-4444-4444-8444-444444444444',
      'payload': jsonEncode(healthy.toJson()),
    });
    await cache.database.insert('shared_observations', {
      'scope': spotScope(meadow),
      'spot_id': selected.spot.spotId,
      'observation_id': '55555555-5555-4555-8555-555555555555',
      'payload': '{broken',
    });
    expect((await cache.history(selected)).map((row) => row.observationId), [
      healthy.observationId,
    ]);
    final quarantine = await cache.database.query('history_cache_quarantine');
    expect(quarantine, hasLength(2));
    expect(await cache.database.query('shared_observations'), hasLength(1));
  });
}
