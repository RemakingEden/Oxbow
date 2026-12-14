import 'dart:io';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:rewilding_app/captures/capture_files.dart';
import 'package:rewilding_app/captures/capture_gallery.dart';
import 'package:rewilding_app/captures/capture_record.dart';
import 'package:rewilding_app/captures/capture_repository.dart';
import 'package:rewilding_app/captures/capture_store.dart';
import 'package:rewilding_app/api_contract_limits.dart';
import 'package:rewilding_app/projects/project.dart';

import 'fixtures.dart';

class InterruptedFiles extends CaptureFiles {
  InterruptedFiles(super.root, super.cache);
  bool failCopy = false;
  bool failRename = false;
  @override
  Future<void> copyIntoStaging(String source, String target) async {
    if (failCopy) {
      await File(target).writeAsBytes([1, 2, 3], flush: true);
      throw const FileSystemException('No space left on device');
    }
    await super.copyIntoStaging(source, target);
  }

  @override
  Future<void> promote(String staging, String target) async {
    if (failRename) throw const FileSystemException('Interrupted rename');
    await super.promote(staging, target);
  }
}

class TestCaptureGallery implements CaptureGallery {
  TestCaptureGallery(this.directory);
  final Directory directory;
  bool fail = false;

  @override
  Future<void> publish(String id, File original, ImageFacts image) async {
    if (fail) throw const FileSystemException('Gallery unavailable');
    await directory.create(recursive: true);
    await original.copy(
      '${directory.path}/$id.${image.mediaType == 'image/png' ? 'png' : 'jpg'}',
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  late Directory dir;
  late Directory cache;
  late CaptureStore store;
  late InterruptedFiles files;
  late CaptureRepository repository;
  late File source;
  late TestCaptureGallery gallery;
  final original = File('test/fixtures/map_tile.png').readAsBytesSync();
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('capture-files-');
    cache = await Directory('${dir.path}/cache').create();
    source = await File('${cache.path}/CAP123.jpg')
        .writeAsBytes(original, flush: true);
    store = await CaptureStore.open(
      databaseFactoryFfi,
      '${dir.path}/captures.sqlite',
    );
    files = InterruptedFiles(Directory('${dir.path}/originals'), cache);
    gallery = TestCaptureGallery(Directory('${dir.path}/gallery'));
    repository = CaptureRepository(store, files, gallery: gallery);
  });
  tearDown(() async {
    await repository.close();
    await dir.delete(recursive: true);
  });
  test('no-GPS photo stays resumable until one chosen pin is frozen', () async {
    final baseline = intent();
    final draft = CaptureIntent(
      id: baseline.id,
      spotId: baseline.spotId,
      projectId: baseline.projectId,
      projectName: baseline.projectName,
      baseUrl: baseline.baseUrl,
      spotName: baseline.spotName,
      capturedAt: baseline.capturedAt,
      timezoneOffsetMinutes: baseline.timezoneOffsetMinutes,
      position: null,
      settings: baseline.settings,
      cacheInventory: baseline.cacheInventory,
      awaitingLocation: true,
    );
    await repository.prepare(draft);
    await repository.save(draft.id, source.path);
    expect(repository.records.single.state, CaptureState.awaitingLocation);
    await repository.queueUploads();
    expect(repository.records.single.upload, isNull);
    expect(await files.file('${draft.id}.original').readAsBytes(), original);
    await repository.close();
    store = await CaptureStore.open(
      databaseFactoryFfi,
      '${dir.path}/captures.sqlite',
    );
    repository = CaptureRepository(store, files, gallery: gallery);
    await repository.reconcile();
    expect(repository.records.single.state, CaptureState.awaitingLocation);
    await repository.confirmSpotLocation(
      draft.id,
      52.5,
      -1.25,
      'userConfirmed',
      null,
    );
    final completed = repository.records.single;
    expect(completed.state, CaptureState.complete);
    expect(jsonDecode(completed.upload!.metadataJson)['spotPosition'], {
      'latitude': 52.5,
      'longitude': -1.25,
    });
    await repository.confirmSpotLocation(
      draft.id,
      52.5,
      -1.25,
      'userConfirmed',
      null,
    );
    await expectLater(
      repository.confirmSpotLocation(
        draft.id,
        53,
        -1.25,
        'userConfirmed',
        null,
      ),
      throwsA(isA<CaptureFailure>()),
    );
    expect(
      repository.records.single.upload!.metadataJson,
      completed.upload!.metadataJson,
    );
  });
  test(
    'saved capture also reaches gallery with exact original bytes',
    () async {
      await repository.prepare(intent());
      await repository.save(intent().id, source.path);
      final saved = repository.records.single;
      expect(saved.state, CaptureState.complete);
      expect(
        await File('${gallery.directory.path}/${saved.id}.png').readAsBytes(),
        original,
      );
      expect(await files.file(saved.relativePath!).readAsBytes(), original);
    },
  );
  test(
    'upload variant and policy survive restart without changing original',
    () async {
      final policy = const UploadImagePolicy(maxEdge: 320, quality: 70);
      final prepared = CaptureIntent.fromJson({
        ...intent().toJson(),
        'uploadImagePolicy': policy.toJson(),
      });
      await repository.prepare(prepared);
      await repository.save(prepared.id, source.path);
      final first = repository.records.single.uploadImage!;
      await repository.queueUploads();
      expect(
        (jsonDecode(repository.records.single.upload!.metadataJson)
            as Map<String, dynamic>)['image'],
        first.image.toJson(),
      );
      final bytes = await files.uploadFile(first.relativePath).readAsBytes();
      expect(
        await files.file('${prepared.id}.original').readAsBytes(),
        original,
      );
      await repository.close();
      store = await CaptureStore.open(
        databaseFactoryFfi,
        '${dir.path}/captures.sqlite',
      );
      repository = CaptureRepository(store, files, gallery: gallery);
      await repository.reconcile();
      final reopened = repository.records.single;
      expect(reopened.uploadImage!.image.matches(first.image), isTrue);
      expect(await files.uploadFile(first.relativePath).readAsBytes(), bytes);
      expect(
        await files.file('${prepared.id}.original').readAsBytes(),
        original,
      );
    },
  );
  test('gallery failure retains original and retries after restart', () async {
    await repository.prepare(intent());
    gallery.fail = true;
    await expectLater(
      repository.save(intent().id, source.path),
      throwsA(isA<CaptureFailure>()),
    );
    expect(repository.records.single.state, CaptureState.attention);
    expect(await files.file('${intent().id}.original').readAsBytes(), original);
    await source.delete();
    await repository.close();
    store = await CaptureStore.open(
      databaseFactoryFfi,
      '${dir.path}/captures.sqlite',
    );
    repository = CaptureRepository(store, files, gallery: gallery);
    gallery.fail = false;
    await repository.reconcile();
    expect(repository.records.single.state, CaptureState.complete);
    expect(
      await File('${gallery.directory.path}/${intent().id}.png').readAsBytes(),
      original,
    );
  });
  test(
    'camera source above local inspection limit remains intact for recovery',
    () async {
      final oversized = await source.open(mode: FileMode.write);
      await oversized.truncate(64 * 1024 * 1024 + 1);
      await oversized.close();
      await repository.prepare(intent());
      await expectLater(
        repository.save(intent().id, source.path),
        throwsA(
          isA<CaptureFailure>().having(
            (failure) => failure.message,
            'message',
            contains('64 MiB'),
          ),
        ),
      );
      expect(await source.length(), 64 * 1024 * 1024 + 1);
      expect(repository.records.single.state, CaptureState.attention);
    },
  );
  test(
    'camera original above upload limit still becomes a durable local capture',
    () async {
      final largeSource = await source.open(mode: FileMode.append);
      await largeSource.truncate(maxImageBytes + 1);
      await largeSource.close();
      await repository.prepare(intent());
      await repository.save(intent().id, source.path);
      final saved = repository.records.single;
      expect(saved.state, CaptureState.complete);
      expect(saved.image!.length, maxImageBytes + 1);
      expect(await files.file(saved.relativePath!).length(), maxImageBytes + 1);
      expect(await source.length(), maxImageBytes + 1);
    },
  );
  test(
    'previously saved original above current intake limit still verifies',
    () async {
      await repository.prepare(intent());
      await repository.save(intent().id, source.path);
      final saved = repository.records.single;
      final originalFile = files.file(saved.relativePath!);
      final previousOriginal = await originalFile.open(mode: FileMode.append);
      await previousOriginal.truncate(64 * 1024 * 1024 + 1);
      await previousOriginal.close();
      final checksum = (await sha256.bind(originalFile.openRead()).first)
          .toString();
      await store.database.update(
        'captures',
        {
          'image': jsonEncode({
            'checksum': checksum,
            'length': await originalFile.length(),
            'mediaType': 'image/png',
          }),
        },
        where: 'id = ?',
        whereArgs: [intent().id],
      );
      await repository.close();
      store = await CaptureStore.open(
        databaseFactoryFfi,
        '${dir.path}/captures.sqlite',
      );
      repository = CaptureRepository(store, files);
      await repository.reconcile();
      expect(repository.records.single.state, CaptureState.complete);
      expect(repository.records.single.image!.length, 64 * 1024 * 1024 + 1);
      expect(await originalFile.length(), 64 * 1024 * 1024 + 1);
      final resumedId = '33333333-3333-4333-8333-333333333333';
      final resumedPath = await files.save(
        resumedId,
        originalFile.path,
        repository.records.single.image!,
      );
      expect(await files.file(resumedPath).length(), 64 * 1024 * 1024 + 1);
      await store.database.update(
        'captures',
        {
          'image': jsonEncode({
            'checksum': checksum,
            'length': await originalFile.length(),
            'mediaType': 'image/jpeg',
          }),
        },
        where: 'id = ?',
        whereArgs: [intent().id],
      );
      await repository.reconcile();
      expect(repository.records.single.state, CaptureState.attention);
      expect(
        (await sha256.bind(originalFile.openRead()).first).toString(),
        checksum,
      );
    },
  );
  test('malformed saved metadata leaves its original and healthy captures available', () async {
    await repository.prepare(intent());
    await repository.save(intent().id, source.path);
    final damagedOriginal = repository.records.single.relativePath!;
    final second = intent(id: '22222222-2222-4222-8222-222222222222');
    final secondSource = await File('${cache.path}/CAP456.jpg')
        .writeAsBytes(original, flush: true);
    await repository.prepare(second);
    await repository.save(second.id, secondSource.path);
    await store.database.update(
      'captures',
      {'intent': '{broken'},
      where: 'id = ?',
      whereArgs: [intent().id],
    );
    await repository.close();
    store = await CaptureStore.open(
      databaseFactoryFfi,
      '${dir.path}/captures.sqlite',
    );
    repository = CaptureRepository(store, files);
    await repository.reconcile();
    final damaged = repository.records.singleWhere(
      (record) => record.id == intent().id,
    );
    expect(damaged.state, CaptureState.attention);
    expect(damaged.error, contains('metadata'));
    await expectLater(
      repository.retry(damaged.id),
      throwsA(isA<CaptureFailure>()),
    );
    expect(
      repository.records.singleWhere((record) => record.id == second.id).state,
      CaptureState.complete,
    );
    expect(await files.file(damagedOriginal).readAsBytes(), original);
    expect(
      (await store.database.query(
        'captures',
        where: 'id = ?',
        whereArgs: [intent().id],
      )).single['intent'],
      '{broken',
    );
    await repository.queueUploads();
    expect(
      repository.records.singleWhere((record) => record.id == second.id).upload,
      isNotNull,
    );
  });
  test(
    'save keeps original bytes and destination through database reopen',
    () async {
      await repository.prepare(intent());
      await repository.save(intent().id, source.path);
      final saved = repository.records.single;
      expect(saved.state, CaptureState.complete);
      expect(saved.intent!.baseUrl, 'https://meadow.example');
      expect(await files.file(saved.relativePath!).readAsBytes(), original);
      expect(saved.image!.length, original.length);
      expect(saved.image!.mediaType, 'image/png');
      expect(await source.readAsBytes(), original);
      await repository.close();
      store = await CaptureStore.open(
        databaseFactoryFfi,
        '${dir.path}/captures.sqlite',
      );
      repository = CaptureRepository(store, files);
      await repository.reconcile();
      expect(repository.records.single.image!.checksum, saved.image!.checksum);
      expect(repository.records.single.state, CaptureState.complete);
    },
  );
  test(
    'interrupted partial copy preserves source and retry keeps one capture',
    () async {
      await repository.prepare(intent());
      files.failCopy = true;
      await expectLater(
        repository.save(intent().id, source.path),
        throwsA(isA<CaptureFailure>()),
      );
      expect(repository.records.single.state, CaptureState.attention);
      expect(await source.readAsBytes(), original);
      files.failCopy = false;
      await repository.retry(intent().id);
      expect(repository.records, hasLength(1));
      expect(repository.records.single.state, CaptureState.complete);
      expect(
        (await files.root.list().toList()).where(
          (f) => f.path.contains('.failed-'),
        ),
        isNotEmpty,
      );
    },
  );
  test('full staging image survives interrupted rename and retry', () async {
    await repository.prepare(intent());
    files.failRename = true;
    await expectLater(
      repository.save(intent().id, source.path),
      throwsA(isA<CaptureFailure>()),
    );
    files.failRename = false;
    await source.delete();
    await repository.reconcile();
    expect(repository.records.single.state, CaptureState.complete);
    expect(
      await files.file(repository.records.single.relativePath!).readAsBytes(),
      original,
    );
  });
  test(
    'final commit failure recovers after source disappears with same IDs',
    () async {
      await repository.prepare(intent());
      await store.database.execute(
        "CREATE TRIGGER fail_completion BEFORE UPDATE OF state ON captures WHEN NEW.state = 'complete' BEGIN SELECT RAISE(ABORT, 'disk full'); END",
      );
      await expectLater(
        repository.save(intent().id, source.path),
        throwsA(isA<CaptureFailure>()),
      );
      expect(repository.records.single.state, CaptureState.attention);
      await source.delete();
      await store.database.execute('DROP TRIGGER fail_completion');
      await repository.reconcile();
      final saved = repository.records.single;
      expect(saved.id, '11111111-1111-4111-8111-111111111111');
      expect(saved.intent!.spotId, 'cccccccc-cccc-4ccc-8ccc-cccccccccccc');
      expect(saved.state, CaptureState.complete);
      expect(await files.file(saved.relativePath!).readAsBytes(), original);
    },
  );
  test('a conflicting final image is never overwritten', () async {
    await repository.prepare(intent());
    await files.root.create(recursive: true);
    final conflict = files.file('${intent().id}.original');
    await conflict.writeAsBytes([7, 8, 9], flush: true);
    await expectLater(
      repository.save(intent().id, source.path),
      throwsA(isA<CaptureFailure>()),
    );
    expect(await conflict.readAsBytes(), [7, 8, 9]);
    expect(await source.readAsBytes(), original);
    expect(repository.records.single.state, CaptureState.attention);
  });
  test(
    'missing source or invalid image never reports a completed spot',
    () async {
      await repository.prepare(intent());
      await source.writeAsBytes([1, 2, 3]);
      await expectLater(
        repository.save(intent().id, source.path),
        throwsA(isA<CaptureFailure>()),
      );
      expect(repository.records.single.state, CaptureState.attention);
      await source.delete();
      await repository.reconcile();
      expect(repository.records.single.state, CaptureState.attention);
      expect(repository.records.single.relativePath, isNull);
    },
  );
  test(
    'cache-only native result is preserved without inventing a project',
    () async {
      await repository.prepare(intent());
      await repository.reconcile();
      final recovered = repository.records.singleWhere(
        (r) => r.state == CaptureState.recovered,
      );
      expect(recovered.intent, isNull);
      expect(await files.file(recovered.relativePath!).readAsBytes(), original);
      expect(
        repository.records.singleWhere((r) => r.intent != null).state,
        CaptureState.attention,
      );
      await repository.reconcile();
      expect(repository.records, hasLength(2));
      expect(await source.readAsBytes(), original);
    },
  );
  test(
    'cache discovery ignores symlinks, unrelated files and nested storage',
    () async {
      await Link('${cache.path}/CAP-link.jpg').create(source.path);
      await File('${cache.path}/other.jpg').writeAsBytes(original);
      await Directory('${cache.path}/nested').create();
      await File('${cache.path}/nested/CAP456.jpg').writeAsBytes(original);
      expect(await files.cameraSources(), [source.path]);
    },
  );
  test(
    'one damaged capture leaves another available after reconciliation',
    () async {
      await repository.prepare(intent());
      await repository.save(intent().id, source.path);
      final second = intent(
        id: '22222222-2222-4222-8222-222222222222',
        baseUrl: 'https://forest.example',
      );
      final source2 = await File('${cache.path}/CAP456.jpg')
          .writeAsBytes(original);
      await repository.prepare(second);
      await repository.save(second.id, source2.path);
      await files.file('${intent().id}.original').writeAsBytes([0]);
      await repository.reconcile();
      expect(
        repository.records.singleWhere((r) => r.id == second.id).state,
        CaptureState.complete,
      );
      expect(
        repository.records.singleWhere((r) => r.id == intent().id).state,
        CaptureState.attention,
      );
    },
  );
  test(
    'changed source bytes cannot replace an already verified capture',
    () async {
      await repository.prepare(intent());
      files.failRename = true;
      await expectLater(
        repository.save(intent().id, source.path),
        throwsA(isA<CaptureFailure>()),
      );
      files.failRename = false;
      await source.writeAsBytes([...original, 0]);
      await repository.retry(intent().id);
      expect(repository.records.single.state, CaptureState.complete);
      expect(
        await files.file(repository.records.single.relativePath!).readAsBytes(),
        original,
      );
    },
  );
  test(
    'failed attention write cannot hide a verified damaged original',
    () async {
      await repository.prepare(intent());
      await repository.save(intent().id, source.path);
      await files.file('${intent().id}.original').writeAsBytes([0]);
      await store.database.execute(
        "CREATE TRIGGER fail_attention BEFORE UPDATE OF state ON captures WHEN NEW.state = 'attention' BEGIN SELECT RAISE(ABORT, 'disk full'); END",
      );
      await repository.reconcile();
      expect(repository.records.single.state, CaptureState.attention);
      expect(repository.records.single.error, isNotEmpty);
      final second = intent(id: '22222222-2222-4222-8222-222222222222');
      await repository.prepare(second);
      expect(
        repository.records.singleWhere((r) => r.id == intent().id).state,
        CaptureState.attention,
      );
      await store.database.execute('DROP TRIGGER fail_attention');
      await files
          .file('${intent().id}.original')
          .writeAsBytes(original, flush: true);
      await repository.reconcile();
      expect(
        repository.records.singleWhere((r) => r.id == intent().id).state,
        CaptureState.complete,
      );
    },
  );
  test(
    'view rotation persists without changing original bytes or metadata',
    () async {
      await repository.prepare(intent());
      await repository.save(intent().id, source.path);
      final originalMetadata = repository.records.single.intent!.toJson();
      final originalChecksum = repository.records.single.image!.checksum;
      await repository.rotateView(intent().id);
      expect(repository.records.single.viewQuarterTurns, 3);
      await repository.close();
      store = await CaptureStore.open(
        databaseFactoryFfi,
        '${dir.path}/captures.sqlite',
      );
      repository = CaptureRepository(store, files);
      await repository.reconcile();
      expect(repository.records.single.viewQuarterTurns, 3);
      expect(repository.records.single.intent!.toJson(), originalMetadata);
      expect(repository.records.single.image!.checksum, originalChecksum);
      expect(
        await files.file(repository.records.single.relativePath!).readAsBytes(),
        original,
      );
      for (var i = 0; i < 3; i++) {
        await repository.rotateView(intent().id);
      }
      expect(repository.records.single.viewQuarterTurns, 0);
    },
  );
}
