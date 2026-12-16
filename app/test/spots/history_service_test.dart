import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:rewilding_app/projects/project.dart';
import 'package:rewilding_app/spots/published_observation.dart';
import 'package:rewilding_app/spots/shared_spot.dart';
import 'package:rewilding_app/spots/shared_spots.dart';
import 'package:rewilding_app/spots/spot_cache.dart';

import 'fixtures.dart';
import 'history_fixtures.dart';
import 'shared_spots_test.dart' show FakeSpotApi;

class HistoryApi extends FakeSpotApi {
  Future<List<PublishedObservation>> Function()? historyHandler;
  Future<List<int>> Function()? imageHandler;
  @override
  Future<List<PublishedObservation>> history(
    Project project,
    PublishedSpot spot,
  ) async => historyHandler == null
      ? [PublishedObservation.fromJson(observation(id: repeatId))]
      : historyHandler!();
  @override
  Future<List<int>> image(
    Project project,
    PublishedObservation observation,
  ) async => imageHandler == null ? referenceBytes : imageHandler!();
}

class DelayedCache extends SpotCache {
  DelayedCache(super.database, super.root);
  Future<void> Function()? afterHistory,
      afterCached,
      afterSave,
      afterReferenceCached;
  @override
  Future<File?> cachedReference(Project project, PublishedSpot spot) async {
    final file = await super.cachedReference(project, spot);
    await afterReferenceCached?.call();
    return file;
  }

  @override
  Future<List<PublishedObservation>> history(ScopedSpot selected) async {
    final rows = await super.history(selected);
    await afterHistory?.call();
    return rows;
  }

  @override
  Future<File?> cachedImage(
    Project project,
    PublishedObservation observation,
  ) async {
    final file = await super.cachedImage(project, observation);
    await afterCached?.call();
    return file;
  }

  @override
  Future<File> saveImage(
    Project project,
    PublishedObservation observation,
    List<int> bytes,
  ) async {
    final file = await super.saveImage(project, observation, bytes);
    await afterSave?.call();
    return file;
  }
}

void main() {
  sqfliteFfiInit();
  late Directory root;
  late SpotCache cache;
  late SharedSpots shared;
  late HistoryApi api;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('history-service-');
    cache = await SpotCache.open(
      databaseFactoryFfi,
      '${root.path}/spots.sqlite',
      Directory('${root.path}/references'),
    );
    cache = DelayedCache(cache.database, cache.root);
    api = HistoryApi()
      ..handler = (_) async => [PublishedSpot.fromJson(summary())];
    shared = SharedSpots(
      openCache: () => Future.value(cache),
      api: api,
      prewarmReferences: false,
    );
    await shared.updateProjects([meadow, forest]);
  });
  tearDown(() async {
    await shared.close();
    await root.delete(recursive: true);
  });
  test('failed history refresh retains saved rows and opened images across restart', () async {
    final selected = shared.spots.first;
    final rows = await shared.refreshHistory(selected);
    final image = await shared.observationImage(selected, rows.single);
    expect(await image.readAsBytes(), referenceBytes);
    api.historyHandler = () async =>
        throw const SpotReadFailure(SpotFailureKind.unavailable);
    await expectLater(
      shared.refreshHistory(selected),
      throwsA(isA<SpotReadFailure>()),
    );
    expect(await shared.cachedHistory(selected), hasLength(1));
    await shared.close();
    cache = await SpotCache.open(
      databaseFactoryFfi,
      '${root.path}/spots.sqlite',
      Directory('${root.path}/references'),
    );
    shared = SharedSpots(
      openCache: () => Future.value(cache),
      api: api,
      prewarmReferences: false,
    );
    await shared.updateProjects([meadow]);
    expect(await shared.cachedHistory(selected), hasLength(1));
    api.imageHandler = () async =>
        throw const SpotReadFailure(SpotFailureKind.unavailable);
    expect(
      await (await shared.observationImage(
        selected,
        rows.single,
      )).readAsBytes(),
      referenceBytes,
    );
    await image.writeAsString('bad');
    await expectLater(
      shared.observationImage(selected, rows.single),
      throwsA(isA<SpotReadFailure>()),
    );
    api.imageHandler = null;
    expect(
      await (await shared.observationImage(
        selected,
        rows.single,
      )).readAsBytes(),
      referenceBytes,
    );
  });
  test(
    'successful history refresh removes a deleted repeat and its cached image',
    () async {
      final selected = shared.spots.first;
      final rows = await shared.refreshHistory(selected);
      final image = await shared.observationImage(selected, rows.single);
      expect(await image.exists(), isTrue);
      api.historyHandler = () async => [];
      expect(await shared.refreshHistory(selected), isEmpty);
      expect(await shared.cachedHistory(selected), isEmpty);
      expect(await image.exists(), isFalse);
    },
  );
  test('late disconnected history and image reads cannot publish into another scope', () async {
    final selected = shared.spots.first;
    final pending = Completer<List<PublishedObservation>>();
    api.historyHandler = () => pending.future;
    final flight = shared.refreshHistory(selected);
    final checked = expectLater(flight, throwsA(isA<SpotReadFailure>()));
    await Future<void>.delayed(const Duration(milliseconds: 10));
    await shared.updateProjects([forest]);
    pending.complete([PublishedObservation.fromJson(observation())]);
    await checked;
    expect(await cache.history(ScopedSpot(forest, selected.spot)), isEmpty);
    await shared.updateProjects([meadow]);
    api.historyHandler = null;
    final rows = await shared.refreshHistory(selected);
    final bytes = Completer<List<int>>();
    api.imageHandler = () => bytes.future;
    final image = shared.observationImage(selected, rows.single);
    final failed = expectLater(image, throwsA(isA<SpotReadFailure>()));
    await Future<void>.delayed(const Duration(milliseconds: 10));
    await shared.updateProjects([forest]);
    bytes.complete(referenceBytes);
    await failed;
    expect(await cache.cachedImage(forest, rows.single), isNull);
  });
  test(
    'concurrent refresh is shared and unlisted observations cannot be read',
    () async {
      final selected = shared.spots.first;
      final wait = Completer<List<PublishedObservation>>();
      var reads = 0;
      api.historyHandler = () {
        reads++;
        return wait.future;
      };
      final a = shared.refreshHistory(selected),
          b = shared.refreshHistory(selected);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      wait.complete([PublishedObservation.fromJson(observation())]);
      await Future.wait([a, b]);
      expect(reads, 1);
      await expectLater(
        shared.observationImage(
          selected,
          PublishedObservation.fromJson(observation(id: repeatId)),
        ),
        throwsA(isA<SpotReadFailure>()),
      );
    },
  );
  for (final boundary in [
    'cached history',
    'refreshed history',
    'cached image',
    'saved image',
  ]) {
    test('$boundary rejects removal during local IO', () async {
      final selected = shared.spots.first;
      final rows = await shared.refreshHistory(selected);
      final delayed = cache as DelayedCache;
      if (boundary == 'cached image') {
        await shared.observationImage(selected, rows.single);
      }
      Future<void> remove() => shared.updateProjects([forest]);
      if (boundary == 'cached history' || boundary == 'refreshed history') {
        delayed.afterHistory = remove;
      }
      if (boundary == 'cached image') delayed.afterCached = remove;
      if (boundary == 'saved image') delayed.afterSave = remove;
      final read = boundary == 'cached history'
          ? shared.cachedHistory(selected)
          : boundary == 'refreshed history'
          ? shared.refreshHistory(selected)
          : shared.observationImage(selected, rows.single);
      await expectLater(read, throwsA(isA<SpotReadFailure>()));
    });
  }
  test('removing and rejoining a scope invalidates its old flight', () async {
    final selected = shared.spots.first,
        old = Completer<List<PublishedObservation>>();
    api.historyHandler = () => old.future;
    final first = shared.refreshHistory(selected);
    final rejected = expectLater(first, throwsA(isA<SpotReadFailure>()));
    await Future<void>.delayed(const Duration(milliseconds: 10));
    await shared.updateProjects([forest]);
    await shared.updateProjects([meadow, forest]);
    api.historyHandler = () async => [
      PublishedObservation.fromJson(observation()),
      PublishedObservation.fromJson(
        observation(id: repeatId, at: '2026-11-03T12:00:00Z'),
      ),
    ];
    final second = shared.refreshHistory(selected);
    final reused = identical(first, second);
    old.complete([PublishedObservation.fromJson(observation())]);
    await rejected;
    expect(reused, isFalse);
    expect(await second, hasLength(2));
  });
  test('close waits for a history request removed with its project', () async {
    final selected = shared.spots.first;
    final pending = Completer<List<PublishedObservation>>();
    api.historyHandler = () => pending.future;
    final read = shared.refreshHistory(selected);
    final rejected = expectLater(read, throwsA(isA<SpotReadFailure>()));
    await Future<void>.delayed(const Duration(milliseconds: 10));
    await shared.updateProjects([forest]);
    var closed = false;
    final closing = shared.close().then((_) => closed = true);
    await Future<void>.delayed(Duration.zero);
    expect(closed, isFalse);
    pending.complete([PublishedObservation.fromJson(observation())]);
    await rejected;
    await closing;
    expect(closed, isTrue);
  });
  test('close waits for a pending reference cache read', () async {
    final selected = shared.spots.first;
    final pending = Completer<void>();
    final started = Completer<void>();
    (cache as DelayedCache).afterReferenceCached = () {
      started.complete();
      return pending.future;
    };
    final read = shared.reference(selected);
    final rejected = expectLater(read, throwsA(isA<SpotReadFailure>()));
    await started.future;
    var closed = false;
    final closing = shared.close().then((_) => closed = true);
    await Future<void>.delayed(Duration.zero);
    expect(closed, isFalse);
    pending.complete();
    await rejected;
    await closing;
    expect(closed, isTrue);
  });
  test('close waits for a pending observation image cache write', () async {
    final selected = shared.spots.first;
    final rows = await shared.refreshHistory(selected);
    final pending = Completer<void>();
    final started = Completer<void>();
    (cache as DelayedCache).afterSave = () {
      started.complete();
      return pending.future;
    };
    final read = shared.observationImage(selected, rows.single);
    final rejected = expectLater(read, throwsA(isA<SpotReadFailure>()));
    await started.future;
    var closed = false;
    final closing = shared.close().then((_) => closed = true);
    await Future<void>.delayed(Duration.zero);
    expect(closed, isFalse);
    pending.complete();
    await rejected;
    await closing;
    expect(closed, isTrue);
  });
  test('close does not wait for a pending image network response', () async {
    final selected = shared.spots.first;
    final rows = await shared.refreshHistory(selected);
    final pending = Completer<List<int>>();
    final started = Completer<void>();
    api.imageHandler = () {
      started.complete();
      return pending.future;
    };
    final read = shared.observationImage(selected, rows.single);
    final rejected = expectLater(read, throwsA(isA<SpotReadFailure>()));
    await started.future;
    await shared.close().timeout(const Duration(seconds: 2));
    pending.complete(referenceBytes);
    await rejected;
  });
}
