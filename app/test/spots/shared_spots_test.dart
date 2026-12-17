import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:rewilding_app/projects/project.dart';
import 'package:rewilding_app/spots/shared_spot.dart';
import 'package:rewilding_app/spots/shared_spots.dart';
import 'package:rewilding_app/spots/spot_cache.dart';
import 'package:rewilding_app/spots/spot_api.dart';
import 'package:rewilding_app/spots/spot_description.dart';
import 'package:rewilding_app/spots/stabilisation_status.dart';

import 'fixtures.dart';
import 'history_fixtures.dart' show observation, repeatId;

import 'package:rewilding_app/spots/published_observation.dart';

class _DelayedReferenceCache extends SpotCache {
  _DelayedReferenceCache(super.database, super.root);

  final started = Completer<void>();
  final resume = Completer<void>();
  final events = <String>[];

  @override
  Future<File> saveReference(
    Project project,
    PublishedSpot spot,
    List<int> bytes,
  ) async {
    started.complete();
    try {
      await resume.future;
      return await super.saveReference(project, spot, bytes);
    } finally {
      events.add('write settled');
    }
  }

  @override
  Future<void> close() {
    events.add('cache closed');
    return super.close();
  }
}

class FakeSpotApi implements SpotApi {
  @override
  void setAdministratorSecret(Project project, String? secret) {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
  @override
  Future<({List<int> bytes, String checksum})> displayImage(
    Project project,
    PublishedObservation observation,
  ) async => throw const SpotReadFailure(SpotFailureKind.unsupported);
  @override
  Future<SpotDescription> description(Project project, String spotId) async =>
      const SpotDescription(markdown: '', revision: 0);
  @override
  Future<SpotDescription> updateDescription(
    Project project,
    String spotId,
    SpotDescription current,
    String markdown,
    String secret,
  ) async =>
      SpotDescription(markdown: markdown, revision: current.revision + 1);

  final calls = <String>[];
  int referenceCalls = 0;
  Completer<List<int>>? referenceGate;
  List<int>? derivedBytes;
  int derivedCalls = 0;
  Future<List<PublishedSpot>> Function(Project)? handler;
  void Function()? onClose;
  @override
  Future<List<PublishedSpot>> list(Project project) async {
    calls.add(spotScope(project));
    return handler == null
        ? [PublishedSpot.fromJson(summary(name: '${project.name} oak'))]
        : await handler!(project);
  }

  @override
  Future<List<int>> reference(Project project, PublishedSpot spot) async {
    referenceCalls++;
    return referenceGate?.future ?? referenceBytes;
  }

  @override
  Future<List<PublishedObservation>> history(
    Project project,
    PublishedSpot spot,
  ) async => [];
  @override
  Future<List<int>> image(
    Project project,
    PublishedObservation observation,
  ) async => throw const SpotReadFailure(SpotFailureKind.unavailable);
  @override
  Future<StabilisationStatus> stabilisation(
    Project project,
    PublishedSpot spot,
  ) async => StabilisationStatus.disabled;
  @override
  Future<List<int>> stabilisedImage(
    Project project,
    PublishedObservation observation,
    String method,
    MethodStatus status,
  ) async {
    derivedCalls++;
    return derivedBytes ??
        (throw const SpotReadFailure(SpotFailureKind.unsupported));
  }

  @override
  void close() {
    onClose?.call();
  }
}

void main() {
  sqfliteFfiInit();
  late Directory root;
  late SpotCache cache;
  late FakeSpotApi api;
  SharedSpots? library;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('shared-spots-');
    cache = await SpotCache.open(
      databaseFactoryFfi,
      '${root.path}/spots.sqlite',
      Directory('${root.path}/references'),
    );
    api = FakeSpotApi();
    library = null;
  });
  tearDown(() async {
    if (library != null) {
      await library!.close();
    } else {
      await cache.close();
    }
    await root.delete(recursive: true);
  });
  test('a slow or failed project does not block another result', () async {
    final slow = Completer<List<PublishedSpot>>(), started = Completer<void>();
    api.handler = (p) async {
      if (p == forest) {
        started.complete();
        return slow.future;
      }
      return [PublishedSpot.fromJson(summary())];
    };
    library = SharedSpots(openCache: () => Future.value(cache), api: api);
    final pending = library!.updateProjects([meadow, forest]);
    await started.future;
    while (library!.spots.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    expect(library!.spots.single.project, meadow);
    slow.completeError(const SpotReadFailure(SpotFailureKind.unavailable));
    await pending;
    expect(library!.errorFor(forest), isNotNull);
    expect(library!.spots, hasLength(1));
  });
  test('cached spots and opened reference survive offline restart', () async {
    library = SharedSpots(openCache: () => Future.value(cache), api: api);
    await library!.updateProjects([meadow]);
    final selected = library!.spots.single;
    await library!.reference(selected);
    expect(api.referenceCalls, 1);
    await library!.close();
    cache = await SpotCache.open(
      databaseFactoryFfi,
      '${root.path}/spots.sqlite',
      Directory('${root.path}/references'),
    );
    api = FakeSpotApi()
      ..handler = (_) async =>
          throw const SpotReadFailure(SpotFailureKind.unavailable);
    library = SharedSpots(openCache: () => Future.value(cache), api: api);
    await library!.updateProjects([meadow]);
    expect(library!.spots.single.spot.name, 'Meadow oak');
    expect(library!.errorFor(meadow), isNotNull);
    expect(
      await (await library!.reference(library!.spots.single)).readAsBytes(),
      referenceBytes,
    );
    expect(api.referenceCalls, 0);
  });
  test('concurrent reference and timeline reads share one download', () async {
    api.referenceGate = Completer<List<int>>();
    library = SharedSpots(openCache: () => Future.value(cache), api: api);
    await library!.updateProjects([meadow]);
    final selected = library!.spots.single;
    final reference = PublishedObservation.fromJson(observation());
    await cache.mergeHistory(selected, [reference]);

    final detailRead = library!.reference(selected);
    final timelineRead = library!.observationImage(selected, reference);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    try {
      expect(api.referenceCalls, 1);
    } finally {
      api.referenceGate!.complete(referenceBytes);
    }
    final files = await Future.wait([detailRead, timelineRead]);
    expect(files[0].path, files[1].path);
    expect(await files[0].readAsBytes(), referenceBytes);
    expect(api.referenceCalls, 1);
  });
  test(
    'WebP aligned images survive cache reuse and recover from corruption',
    () async {
      final webp = base64Decode(
        'UklGRlgAAABXRUJQVlA4WAoAAAAQAAAAAQAAAQAAQUxQSAUAAAAAgICAgABWUDggLAAAAJABAJ0BKgIAAgAAwBIlmAJ0ugADmAD+/N6V9CjZRNeP/ow//DD/8MP8PYAA',
      );
      api.derivedBytes = webp;
      library = SharedSpots(openCache: () => Future.value(cache), api: api);
      await library!.updateProjects([meadow]);
      final selected = library!.spots.single;
      final repeat = PublishedObservation.fromJson(observation(id: repeatId));
      final status = MethodStatus(
        state: 'ready',
        version: 2,
        generation: 1,
        checksum: List.filled(64, 'a').join(),
      );
      final file = await library!.stabilisedImage(
        selected,
        repeat,
        'sift_similarity',
        status,
      );
      expect(file.path, endsWith('.webp'));
      expect(file.path, contains(sha256.convert(webp).toString()));
      expect(await file.readAsBytes(), webp);
      expect(api.derivedCalls, 1);
      expect(
        (await library!.stabilisedImage(
          selected,
          repeat,
          'sift_similarity',
          status,
        )).path,
        file.path,
      );
      expect(api.derivedCalls, 1);
      await file.writeAsBytes([1, 2, 3], flush: true);
      expect(
        await (await library!.stabilisedImage(
          selected,
          repeat,
          'sift_similarity',
          status,
        )).readAsBytes(),
        webp,
      );
      expect(api.derivedCalls, 2);
    },
  );
  test('connecting a project warms its first spot photo', () async {
    library = SharedSpots(openCache: () => Future.value(cache), api: api);
    await library!.updateProjects([meadow]);
    final selected = library!.spots.single;

    for (var attempt = 0; attempt < 50; attempt++) {
      if (await cache.cachedReference(selected.project, selected.spot) !=
          null) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }

    expect(api.referenceCalls, 1);
    expect(
      await cache.cachedReference(selected.project, selected.spot),
      isNotNull,
    );
  });
  test('project refresh bounds background reference downloads', () async {
    api.referenceGate = Completer<List<int>>();
    api.handler = (_) async => List.generate(10, (index) {
      final id =
          '11111111-1111-4111-8111-${(index + 1).toString().padLeft(12, '0')}';
      return PublishedSpot.fromJson(summary(id: id));
    });
    library = SharedSpots(openCache: () => Future.value(cache), api: api);
    await library!.updateProjects([meadow]);
    for (var attempt = 0; attempt < 50 && api.referenceCalls < 8; attempt++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(api.referenceCalls, 8);
    api.referenceGate!.complete(referenceBytes);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(api.referenceCalls, 8);
  });
  test(
    'late old address response cannot populate a reconnected scope',
    () async {
      final old = Completer<List<PublishedSpot>>(), started = Completer<void>();
      final moved = Project(
        installationId: meadow.installationId,
        name: 'Moved Meadow',
        baseUrl: 'https://moved.example',
        allowVisitorSpotCreation: false,
        tileUrl: meadow.tileUrl,
        attribution: 'OSM',
      );
      api.handler = (p) async {
        if (p.baseUrl == meadow.baseUrl) {
          started.complete();
          return old.future;
        }
        return [PublishedSpot.fromJson(summary(name: 'Moved oak'))];
      };
      library = SharedSpots(openCache: () => Future.value(cache), api: api);
      final before = library!.updateProjects([meadow]);
      await started.future;
      await library!.updateProjects([moved]);
      old.complete([PublishedSpot.fromJson(summary(name: 'Old address oak'))]);
      await before;
      expect(library!.spots.single.project.baseUrl, moved.baseUrl);
      expect(library!.spots.single.spot.name, 'Moved oak');
    },
  );
  test(
    'refresh requested during a fetch runs again to pick up a new upload',
    () async {
      final first = Completer<List<PublishedSpot>>(),
          started = Completer<void>();
      var count = 0;
      api.handler = (_) {
        count++;
        if (count == 1) {
          started.complete();
          return first.future;
        }
        return Future.value([
          PublishedSpot.fromJson(summary()),
          PublishedSpot.fromJson(
            summary(id: '33333333-3333-4333-8333-333333333333'),
          ),
        ]);
      };
      library = SharedSpots(openCache: () => Future.value(cache), api: api);
      final initial = library!.updateProjects([meadow]);
      await started.future;
      final refresh = library!.refreshAll();
      first.complete([PublishedSpot.fromJson(summary())]);
      await initial;
      await refresh;
      expect(count, 2);
      expect(library!.spots, hasLength(2));
    },
  );
  test(
    'read-cache failure is explicit and can be retried independently',
    () async {
      var fail = true;
      library = SharedSpots(
        openCache: () async {
          if (fail) throw const FileSystemException('full');
          return cache;
        },
        api: api,
      );
      await library!.updateProjects([meadow]);
      expect(library!.error, isNotNull);
      expect(api.calls, isEmpty);
      fail = false;
      await library!.refreshAll();
      expect(library!.spots, hasLength(1));
      expect(library!.error, isNull);
    },
  );
  for (final fail in [false, true]) {
    test('close drains pending reference writes (failure: $fail)', () async {
      final delayed = _DelayedReferenceCache(cache.database, cache.root);
      library = SharedSpots(openCache: () async => delayed, api: api);
      await library!.updateProjects([meadow]);
      await delayed.started.future;
      final closing = library!.close();
      await Future<void>.delayed(Duration.zero);
      if (fail) {
        delayed.resume.completeError(const FileSystemException('full'));
      } else {
        delayed.resume.complete();
      }
      await closing;
      expect(delayed.events, ['write settled', 'cache closed']);
    });
  }
  test('close rejects late network results without cache writes', () async {
    final gate = Completer<List<PublishedSpot>>(), started = Completer<void>();
    api.handler = (_) {
      started.complete();
      return gate.future;
    };
    api.onClose = () =>
        gate.completeError(const SpotReadFailure(SpotFailureKind.cancelled));
    library = SharedSpots(openCache: () => Future.value(cache), api: api);
    final pending = library!.updateProjects([meadow]);
    await started.future;
    await library!.close();
    await pending;
    expect(library!.spots, isEmpty);
  });
  test(
    'retry opening cache while offline restores already saved markers',
    () async {
      await cache.merge(meadow, [PublishedSpot.fromJson(summary())]);
      var fail = true;
      api.handler = (_) async =>
          throw const SpotReadFailure(SpotFailureKind.unavailable);
      library = SharedSpots(
        openCache: () async {
          if (fail) throw const FileSystemException('full');
          return cache;
        },
        api: api,
      );
      await library!.updateProjects([meadow]);
      fail = false;
      await library!.refreshAll();
      expect(library!.spots, hasLength(1));
      expect(library!.errorFor(meadow), isNotNull);
    },
  );
  for (final addProject in [false, true]) {
    test(
      'repeated project binding recovers cached scopes after opening failure (add=$addProject)',
      () async {
        await cache.merge(meadow, [PublishedSpot.fromJson(summary())]);
        var fail = true;
        api.handler = (_) async =>
            throw const SpotReadFailure(SpotFailureKind.unavailable);
        library = SharedSpots(
          openCache: () async {
            if (fail) throw const FileSystemException('full');
            return cache;
          },
          api: api,
        );
        await library!.updateProjects([meadow]);
        expect(library!.error, isNotNull);
        fail = false;
        await library!.updateProjects([meadow, if (addProject) forest]);
        expect(
          library!.spots.where(
            (s) => s.project.installationId == meadow.installationId,
          ),
          hasLength(1),
        );
        expect(library!.errorFor(meadow), isNotNull);
      },
    );
  }
}
