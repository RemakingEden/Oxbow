import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:rewilding_app/captures/capture_record.dart';
import 'package:rewilding_app/captures/capture_store.dart';
import 'package:rewilding_app/captures/capture_upload.dart';

import 'fixtures.dart';

void main() {
  sqfliteFfiInit();
  late Directory root;
  late CaptureStore store;
  const image = ImageFacts(
    checksum: 'checksum',
    length: 100,
    mediaType: 'image/jpeg',
  );
  Future<void> complete() async {
    await store.insertIntent(intent());
    await store.recordImage(intent().id, image);
    await store.complete(intent().id, '${intent().id}.original');
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('upload-store-');
    store = await CaptureStore.open(
      databaseFactoryFfi,
      '${root.path}/captures.sqlite',
    );
  });
  tearDown(() async {
    await store.database.close();
    await root.delete(recursive: true);
  });
  test('only assigned complete captures enter immutable outbox without changing facts', () async {
    await complete();
    await store.insertRecovered(
      '22222222-2222-4222-8222-222222222222',
      '/cache/recovered',
    );
    final before = await store.database.query('captures');
    await store.queueUploads();
    final record = (await store.get(intent().id))!;
    expect(record.upload!.state, UploadState.pending);
    final metadata = jsonDecode(record.upload!.metadataJson) as Map;
    expect(metadata['observationId'], intent().id);
    expect(metadata['name'], intent().spotName);
    expect(metadata.containsKey('cacheInventory'), isFalse);
    expect(metadata.containsKey('baseUrl'), isFalse);
    expect(metadata['settings'], intent().settings.toJson());
    await store.queueUploads();
    expect(
      (await store.get(intent().id))!.upload!.metadataJson,
      record.upload!.metadataJson,
    );
    expect(
      (await store.get('22222222-2222-4222-8222-222222222222'))!.upload,
      isNull,
    );
    expect(await store.database.query('captures'), before);
  });
  test(
    'description survives capture reopen and remains frozen in upload metadata',
    () async {
      final capture = intent(descriptionMarkdown: 'An **old oak**.');
      await store.insertIntent(capture);
      await store.recordImage(capture.id, image);
      await store.complete(capture.id, '${capture.id}.original');
      await store.queueUploads();
      final first = (await store.get(capture.id))!;
      expect(first.intent!.descriptionMarkdown, 'An **old oak**.');
      expect(
        jsonDecode(first.upload!.metadataJson)['descriptionMarkdown'],
        'An **old oak**.',
      );
      await store.database.close();
      store = await CaptureStore.open(
        databaseFactoryFfi,
        '${root.path}/captures.sqlite',
      );
      await store.queueUploads();
      final reopened = (await store.get(capture.id))!;
      expect(reopened.upload!.metadataJson, first.upload!.metadataJson);
    },
  );
  test(
    'abandoned uploads reset; successful receipt is durable and terminal',
    () async {
      await complete();
      await store.queueUploads();
      await store.updateUpload(intent().id, UploadState.uploading);
      await store.queueUploads();
      expect(
        (await store.get(intent().id))!.upload!.state,
        UploadState.pending,
      );
      await store.updateUpload(
        intent().id,
        UploadState.uploaded,
        receiptJson: '{"state":"complete"}',
      );
      await store.updateUpload(
        intent().id,
        UploadState.failed,
        error: 'late failure',
        retryable: true,
      );
      await store.cancelUpload(intent().id);
      await store.database.close();
      store = await CaptureStore.open(
        databaseFactoryFfi,
        '${root.path}/captures.sqlite',
      );
      await store.queueUploads();
      expect(
        (await store.get(intent().id))!.upload!.state,
        UploadState.uploaded,
      );
      expect(
        (await store.get(intent().id))!.upload!.receiptJson,
        '{"state":"complete"}',
      );
    },
  );
  test('cancelled upload stays out of the queue after reopening', () async {
    await complete();
    await store.queueUploads();
    await store.cancelUpload(intent().id);
    await store.database.close();
    store = await CaptureStore.open(
      databaseFactoryFfi,
      '${root.path}/captures.sqlite',
    );
    await store.queueUploads();
    final record = (await store.get(intent().id))!;
    expect(record.upload!.cancelled, isTrue);
    expect(record.upload!.state, UploadState.pending);
  });
  test(
    'version 5 database gains durable cancellation without losing uploads',
    () async {
      final legacyPath = '${root.path}/legacy5.sqlite';
      final legacy = await databaseFactoryFfi.openDatabase(
        legacyPath,
        options: OpenDatabaseOptions(
          version: 5,
          onCreate: (database, _) async {
            await database.execute(
              'CREATE TABLE captures (id TEXT PRIMARY KEY, intent TEXT, state TEXT NOT NULL, source_path TEXT UNIQUE, image TEXT, relative_path TEXT, error TEXT, review_decision TEXT, review_cleanup_done INTEGER NOT NULL DEFAULT 0)',
            );
            await database.execute(
              'CREATE TABLE capture_views (capture_id TEXT PRIMARY KEY, quarter_turns INTEGER NOT NULL)',
            );
            await database.execute(
              "CREATE TABLE capture_uploads (capture_id TEXT PRIMARY KEY, metadata TEXT NOT NULL, state TEXT NOT NULL CHECK (state IN ('pending','uploading','uploaded','failed')), error TEXT, kind TEXT, retryable INTEGER NOT NULL DEFAULT 0, receipt TEXT)",
            );
            await database.insert('captures', {
              'id': intent().id,
              'state': CaptureState.complete.name,
              'intent': jsonEncode(intent().toJson()),
              'image': jsonEncode(image.toJson()),
              'relative_path': '${intent().id}.original',
            });
            await database.insert('capture_uploads', {
              'capture_id': intent().id,
              'metadata': '{}',
              'state': 'failed',
              'error': 'offline',
            });
          },
        ),
      );
      await legacy.close();
      final upgraded = await CaptureStore.open(databaseFactoryFfi, legacyPath);
      expect(
        (await upgraded.get(intent().id))!.upload!.state,
        UploadState.failed,
      );
      await upgraded.cancelUpload(intent().id);
      expect((await upgraded.get(intent().id))!.upload!.cancelled, isTrue);
      await upgraded.database.close();
    },
  );
  test('version2 upgrade preserves raw capture JSON and rotations', () async {
    await store.database.close();
    final legacy = '${root.path}/legacy.sqlite';
    final db = await databaseFactoryFfi.openDatabase(
      legacy,
      options: OpenDatabaseOptions(
        version: 2,
        onCreate: (db, _) async {
          await db.execute(
            'CREATE TABLE captures (id TEXT PRIMARY KEY, intent TEXT, state TEXT NOT NULL, source_path TEXT UNIQUE, image TEXT, relative_path TEXT, error TEXT)',
          );
          await db.execute(
            'CREATE TABLE capture_views (capture_id TEXT PRIMARY KEY REFERENCES captures(id), quarter_turns INTEGER NOT NULL)',
          );
        },
      ),
    );
    final raw = intent().toJson();
    (raw['settings'] as Map).remove('orientationSource');
    raw['capturedAt'] = '2026-11-01T12:00:00.123456Z';
    await db.insert('captures', {
      'id': intent().id,
      'intent': jsonEncode(raw),
      'state': 'complete',
      'image': jsonEncode(image.toJson()),
      'relative_path': '${intent().id}.original',
    });
    await db.insert('capture_views', {
      'capture_id': intent().id,
      'quarter_turns': 3,
    });
    await db.close();
    store = await CaptureStore.open(databaseFactoryFfi, legacy);
    await store.queueUploads();
    final saved = (await store.get(intent().id))!;
    expect(saved.viewQuarterTurns, 3);
    final metadata = jsonDecode(saved.upload!.metadataJson) as Map;
    expect(
      (metadata['settings'] as Map).containsKey('orientationSource'),
      isFalse,
    );
    expect(metadata['capturedAt'], '2026-11-01T12:00:00.123456Z');
    expect(
      (await store.database.query('captures')).single['intent'],
      jsonEncode(raw),
    );
  });
}
