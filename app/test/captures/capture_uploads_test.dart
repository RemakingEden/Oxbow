import 'dart:async';
import 'dart:io';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:rewilding_app/captures/capture_files.dart';
import 'package:rewilding_app/captures/capture_record.dart';
import 'package:rewilding_app/captures/capture_store.dart';
import 'package:rewilding_app/captures/capture_repository.dart';
import 'package:rewilding_app/captures/capture_upload.dart';
import 'package:rewilding_app/captures/capture_upload_api.dart';
import 'package:rewilding_app/captures/capture_uploads.dart';

import 'fixtures.dart';

class FakeUploadApi implements CaptureUploadApi {
  final calls = <CaptureRecord>[];
  Future<UploadReceipt> Function(CaptureRecord)? handler;
  String publication = 'processing';
  void Function()? onClose;
  void Function(String)? onCancelUpload;
  @override
  Future<UploadReceipt> upload(CaptureRecord record, CaptureFiles files) async {
    calls.add(record);
    return handler == null ? receipt(record) : await handler!(record);
  }

  @override
  Future<String> publicationState(CaptureRecord record) async => publication;

  @override
  void cancelUpload(String captureId) => onCancelUpload?.call(captureId);

  @override
  void close() {
    onClose?.call();
  }
}

UploadReceipt receipt(CaptureRecord record) => UploadReceipt(
  installationId: record.intent!.projectId,
  spotId: record.intent!.spotId,
  observationId: record.id,
  checksum: record.image!.checksum,
  length: record.image!.length,
  mediaType: record.image!.mediaType,
  receivedAt: '2026-11-02T12:00:00.000Z',
);
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  late Directory root;
  late CaptureRepository repository;
  late FakeUploadApi api;
  CaptureUploads? uploads;
  Future<void> capture({
    String id = '11111111-1111-4111-8111-111111111111',
    String projectId = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    String baseUrl = 'https://meadow.example',
  }) async {
    final original = File('test/fixtures/map_tile.png').readAsBytesSync();
    final source = await File('${root.path}/cache/CAP$id.jpg')
        .writeAsBytes(original);
    final facts = intent(
      id: id,
      projectId: projectId,
      baseUrl: baseUrl,
    ).toJson();
    facts['spotId'] = id;
    await repository.prepare(CaptureIntent.fromJson(facts));
    await repository.save(id, source.path);
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('upload-worker-');
    final cache = await Directory('${root.path}/cache').create();
    repository = CaptureRepository(
      await CaptureStore.open(
        databaseFactoryFfi,
        '${root.path}/captures.sqlite',
      ),
      CaptureFiles(Directory('${root.path}/originals'), cache),
    );
    api = FakeUploadApi();
    uploads = null;
  });
  tearDown(() async {
    await uploads?.close();
    await repository.close();
    await root.delete(recursive: true);
  });
  test('lost response remains retryable and later attempt retains IDs and originals', () async {
    await capture();
    final before = await repository.store.database.query('captures');
    api.handler = (_) async =>
        throw const CaptureUploadFailure(UploadFailureKind.network);
    uploads = CaptureUploads(repository, api);
    await uploads!.sync();
    expect(repository.records.single.upload!.state, UploadState.failed);
    expect(repository.records.single.upload!.retryable, isTrue);
    api.handler = null;
    await uploads!.sync();
    expect(repository.records.single.upload!.state, UploadState.uploaded);
    expect(api.calls.map((r) => r.id).toSet(), {intent().id});
    expect(await repository.store.database.query('captures'), before);
    await uploads!.sync();
    expect(api.calls.length, 2);
  });
  test(
    'cancel stops an active upload and leaves the original intact',
    () async {
      await capture();
      final started = Completer<void>();
      final gate = Completer<UploadReceipt>();
      api.handler = (_) {
        started.complete();
        return gate.future;
      };
      api.onCancelUpload = (_) => gate.completeError(
        const CaptureUploadFailure(UploadFailureKind.cancelled),
      );
      uploads = CaptureUploads(repository, api);
      final flight = uploads!.sync();
      await started.future;
      await uploads!.cancel(intent().id);
      await flight;
      expect(repository.records.single.upload!.cancelled, isTrue);
      await uploads!.sync(force: true);
      expect(api.calls.length, 1);
      expect(
        await repository.files
            .file(repository.records.single.relativePath!)
            .exists(),
        isTrue,
      );
    },
  );
  test(
    'cancelled pending photo stays local while another photo uploads',
    () async {
      await capture();
      await capture(id: '22222222-2222-4222-8222-222222222222');
      uploads = CaptureUploads(repository, api);
      await repository.queueUploads();
      await uploads!.cancel(intent().id);
      await uploads!.sync(force: true);
      expect(api.calls.map((record) => record.id).toList(), [
        '22222222-2222-4222-8222-222222222222',
      ]);
      expect(
        repository.records
            .singleWhere((record) => record.id == intent().id)
            .upload!
            .cancelled,
        isTrue,
      );
    },
  );
  test('removed spot stops retries while keeping its original', () async {
    await capture();
    api.handler = (_) async =>
        throw const CaptureUploadFailure(UploadFailureKind.spotRemoved);
    uploads = CaptureUploads(repository, api);
    await uploads!.sync();
    final record = repository.records.single;
    expect(record.upload?.kind, UploadFailureKind.spotRemoved);
    expect(record.upload?.cancelled, isTrue);
    expect(await repository.files.file(record.relativePath!).exists(), isTrue);
    await uploads!.sync(force: true);
    expect(api.calls, hasLength(1));
  });
  test('disconnected project stays pending until it is rejoined', () async {
    await capture();
    var connected = false;
    uploads = CaptureUploads(repository, api, canSync: (record) => connected);

    await uploads!.sync();
    expect(api.calls, isEmpty);
    expect(repository.records.single.upload!.state, UploadState.pending);

    connected = true;
    await uploads!.sync();
    expect(api.calls, hasLength(1));
    expect(repository.records.single.upload!.state, UploadState.uploaded);
  });
  test('rejoining during an active scan requests another scan', () async {
    await capture();
    await capture(
      id: '22222222-2222-4222-8222-222222222222',
      projectId: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
      baseUrl: 'https://forest.example',
    );
    var meadowConnected = false;
    final started = Completer<void>();
    final gate = Completer<void>();
    api.handler = (record) async {
      if (record.intent!.baseUrl == 'https://forest.example') {
        started.complete();
        await gate.future;
      }
      return receipt(record);
    };
    uploads = CaptureUploads(
      repository,
      api,
      canSync: (record) =>
          record.intent!.baseUrl != 'https://meadow.example' || meadowConnected,
    );

    final firstScan = uploads!.sync();
    await started.future;
    meadowConnected = true;
    final rejoinedScan = uploads!.sync(rescan: true);
    gate.complete();
    await firstScan;
    await rejoinedScan;

    expect(api.calls, hasLength(2));
    expect(
      repository.records.every(
        (record) => record.upload!.state == UploadState.uploaded,
      ),
      isTrue,
    );
  });
  test(
    'a processing receipt clears only after the project reports publication',
    () async {
      await capture();
      api.handler = (record) async => UploadReceipt(
        installationId: record.intent!.projectId,
        spotId: record.intent!.spotId,
        observationId: record.id,
        checksum: record.image!.checksum,
        length: record.image!.length,
        mediaType: record.image!.mediaType,
        receivedAt: '2026-11-02T12:00:00.000Z',
        publicationState: 'processing',
      );
      uploads = CaptureUploads(repository, api);
      await uploads!.sync();
      expect(
        jsonDecode(
          repository.records.single.upload!.receiptJson!,
        )['publicationState'],
        'processing',
      );
      api.publication = 'visible';
      await uploads!.sync();
      expect(
        jsonDecode(repository.records.single.upload!.receiptJson!)
            .containsKey('publicationState'),
        isFalse,
      );
      expect(api.calls, hasLength(1));
    },
  );
  test(
    'one project failure does not prevent another project uploading',
    () async {
      await capture();
      await capture(
        id: '22222222-2222-4222-8222-222222222222',
        projectId: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
        baseUrl: 'https://forest.example',
      );
      api.handler = (r) async {
        if (r.intent!.baseUrl == 'https://forest.example') {
          throw const CaptureUploadFailure(UploadFailureKind.permission);
        }
        return receipt(r);
      };
      uploads = CaptureUploads(repository, api);
      await uploads!.sync();
      expect(repository.records.first.upload!.state, UploadState.failed);
      expect(repository.records.last.upload!.state, UploadState.uploaded);
      expect(api.calls.length, 2);
      await uploads!.sync();
      expect(api.calls.length, 2);
      api.handler = null;
      await uploads!.sync(retryId: repository.records.first.id);
      expect(
        repository.records.every(
          (r) => r.upload!.state == UploadState.uploaded,
        ),
        isTrue,
      );
    },
  );
  test(
    'overlapping drains are single flight and new captures are picked up',
    () async {
      await capture();
      final gate = Completer<void>(), started = Completer<void>();
      api.handler = (r) async {
        if (api.calls.length == 1) {
          started.complete();
          await gate.future;
        }
        return receipt(r);
      };
      uploads = CaptureUploads(repository, api);
      final first = uploads!.sync();
      await started.future;
      final second = uploads!.sync();
      await capture(id: '22222222-2222-4222-8222-222222222222');
      gate.complete();
      await first;
      await second;
      expect(api.calls.length, 2);
      expect(api.calls.map((r) => r.id).toSet().length, 2);
      expect(
        repository.records.every(
          (r) => r.upload!.state == UploadState.uploaded,
        ),
        isTrue,
      );
    },
  );
  test('failed state persistence prevents network; retry works once storage recovers', () async {
    await capture();
    await repository.store.database.execute(
      "CREATE TRIGGER fail_upload BEFORE UPDATE ON capture_uploads WHEN NEW.state = 'uploading' BEGIN SELECT RAISE(ABORT, 'full'); END",
    );
    uploads = CaptureUploads(repository, api);
    await uploads!.sync();
    expect(api.calls, isEmpty);
    expect(uploads!.error, isNotNull);
    await repository.store.database.execute('DROP TRIGGER fail_upload');
    await uploads!.sync();
    expect(repository.records.single.upload!.state, UploadState.uploaded);
  });
  test('receipt persistence failure is retryable without restarting or changing IDs', () async {
    await capture();
    await repository.store.database.execute(
      "CREATE TRIGGER fail_receipt BEFORE UPDATE ON capture_uploads WHEN NEW.state = 'uploaded' BEGIN SELECT RAISE(ABORT, 'full'); END",
    );
    uploads = CaptureUploads(repository, api);
    await uploads!.sync();
    expect(repository.records.single.upload!.state, UploadState.uploading);
    expect(uploads!.error, isNotNull);
    await repository.store.database.execute('DROP TRIGGER fail_receipt');
    await uploads!.sync();
    expect(repository.records.single.upload!.state, UploadState.uploaded);
    expect(api.calls.length, 2);
  });
  test(
    'abandoned upload is retried after database and controller reopen',
    () async {
      await capture();
      await repository.queueUploads();
      await repository.updateUpload(intent().id, UploadState.uploading);
      final files = repository.files;
      await repository.close();
      repository = CaptureRepository(
        await CaptureStore.open(
          databaseFactoryFfi,
          '${root.path}/captures.sqlite',
        ),
        files,
      );
      await repository.reconcile();
      uploads = CaptureUploads(repository, api);
      await uploads!.sync();
      expect(repository.records.single.upload!.state, UploadState.uploaded);
      expect(api.calls.single.id, intent().id);
    },
  );
  test(
    'close cancels active transport and leaves a recoverable uploading record',
    () async {
      await capture();
      final gate = Completer<UploadReceipt>(), started = Completer<void>();
      api.handler = (_) {
        started.complete();
        return gate.future;
      };
      api.onClose = () => gate.completeError(
        const CaptureUploadFailure(UploadFailureKind.cancelled),
      );
      uploads = CaptureUploads(repository, api);
      final future = uploads!.sync();
      await started.future;
      await uploads!.close();
      await future;
      expect(repository.records.single.upload!.state, UploadState.uploading);
      expect(
        await repository.files
            .file(repository.records.single.relativePath!)
            .exists(),
        isTrue,
      );
    },
  );
}
