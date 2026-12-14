import 'dart:async';

import 'package:flutter/foundation.dart';

import 'capture_files.dart';
import 'capture_gallery.dart';
import 'capture_record.dart';
import 'capture_store.dart';
import 'capture_upload.dart';

class CaptureRepository extends ChangeNotifier {
  CaptureRepository(this.store, this.files, {this.gallery});
  final CaptureStore store;
  final CaptureFiles files;
  final CaptureGallery? gallery;
  List<CaptureRecord> _records = [];
  final Map<String, String> _verificationFailures = {};
  List<CaptureRecord> get records => List.unmodifiable(
    _records.map((record) {
      final failure = _verificationFailures[record.id];
      return failure == null
          ? record
          : CaptureRecord(
              id: record.id,
              state: CaptureState.attention,
              intent: record.intent,
              sourcePath: record.sourcePath,
              image: record.image,
              relativePath: record.relativePath,
              error: failure,
              viewQuarterTurns: record.viewQuarterTurns,
              upload: record.upload,
              uploadImage: record.uploadImage,
              isCorrupt: record.isCorrupt,
            );
    }),
  );
  Future<void> _pending = Future.value();
  bool _closed = false;

  Future<void> _serial(Future<void> Function() action) {
    if (_closed) {
      return Future.error(const CaptureFailure('Capture storage is closed.'));
    }
    final next = _pending.then((_) async {
      try {
        await action();
      } finally {
        try {
          _records = await store.list();
        } finally {
          if (!_closed) notifyListeners();
        }
      }
    });
    _pending = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  Future<void> queueUploads() => _serial(store.queueUploads);
  Future<void> confirmReview(String id) => _serial(() async {
    await store.confirmReview(id);
    await store.queueUploads();
  });
  Future<void> discardReview(String id) =>
      _serial(() => store.discardReview(id));
  Future<void> confirmSpotLocation(
    String id,
    double latitude,
    double longitude,
    String selection,
    CapturePosition? gps,
  ) => _serial(() async {
    await store.confirmSpotLocation(id, latitude, longitude, selection, gps);
    await store.queueUploads();
  });
  Future<void> updateUpload(
    String id,
    UploadState state, {
    String? error,
    UploadFailureKind? kind,
    bool retryable = false,
    String? receiptJson,
  }) => _serial(
    () => store.updateUpload(
      id,
      state,
      error: error,
      kind: kind,
      retryable: retryable,
      receiptJson: receiptJson,
    ),
  );

  Future<void> cancelUpload(String id, {bool spotRemoved = false}) =>
      _serial(() => store.cancelUpload(id, spotRemoved: spotRemoved));

  Future<void> rotateView(String id) => _serial(() => store.rotateView(id));

  Future<void> markPublished(
    String id,
    String previousReceipt,
    String updatedReceipt,
  ) => _serial(() => store.markPublished(id, previousReceipt, updatedReceipt));

  Future<void> prepare(CaptureIntent intent) =>
      _serial(() => store.insertIntent(intent));

  Future<void> save(String id, String source) => _serial(() async {
    final record = await store.get(id);
    if (record == null) {
      throw const CaptureFailure('The capture intent was not saved.');
    }
    if (record.isCorrupt) {
      throw const CaptureFailure(
        'Saved capture metadata is damaged. Original files and the database record were retained.',
      );
    }
    if (record.sourcePath != null && record.sourcePath != source) {
      throw const CaptureFailure(
        'This capture already belongs to a different image.',
      );
    }
    try {
      await store.recordSource(id, source);
      await _finish(id);
    } catch (error) {
      await _attention(id, error);
      throw _failure(error);
    }
  });

  Future<void> interrupted(String id, Object error) =>
      _serial(() => _attention(id, error));

  Future<void> retry(String id) => _serial(() async {
    final record = await store.get(id);
    if (record?.isCorrupt == true) {
      throw const CaptureFailure(
        'Saved capture metadata is damaged. Original files and the database record were retained.',
      );
    }
    try {
      await _finish(id);
    } catch (error) {
      await _attention(id, error);
      throw _failure(error);
    }
  });

  Future<void> _finish(String id) async {
    final record = await store.get(id);
    if (record == null) {
      throw const CaptureFailure('The capture record is missing.');
    }
    if (record.isCorrupt) {
      throw const CaptureFailure(
        'Saved capture metadata is damaged. Original files and the database record were retained.',
      );
    }
    final source = record.sourcePath;
    if (source == null) {
      throw const CaptureFailure(
        'The camera did not return a saved photograph. Check recovered images below.',
      );
    }
    final image = record.image ?? await files.inspect(source);
    if (record.image == null) await store.recordImage(id, image);
    final relativePath = await files.save(id, source, image);
    await _ensureUploadImage(record, image);
    await store.complete(id, relativePath);
    await gallery?.publish(id, files.file(relativePath), image);
    _verificationFailures.remove(id);
  }

  Future<void> _ensureUploadImage(
    CaptureRecord record,
    ImageFacts image,
  ) async {
    final policy = record.intent?.uploadImagePolicy;
    if (policy == null) return;
    final variant = await files.prepareUploadImage(
      record.id,
      image,
      policy,
      existing: record.uploadImage,
    );
    if (record.uploadImage == null) {
      await store.recordUploadImage(record.id, variant);
    }
  }

  Future<void> reconcile() => _serial(() async {
    final records = await store.list();
    for (final record in records) {
      if (record.isCorrupt) continue;
      try {
        if (record.relativePath != null && record.image != null) {
          await files.verify(record.relativePath!, record.image!);
          await _ensureUploadImage(record, record.image!);
          await gallery?.publish(
            record.id,
            files.file(record.relativePath!),
            record.image!,
          );
          if (record.state == CaptureState.attention) {
            await store.complete(record.id, record.relativePath!);
          }
          _verificationFailures.remove(record.id);
        } else {
          await _finish(record.id);
        }
      } catch (error) {
        await _attention(record.id, error);
      }
    }
    final known = (await store.list())
        .map((record) => record.sourcePath)
        .toSet();
    for (final source in await files.cameraSources()) {
      if (known.contains(source)) continue;
      final recoveredCaptureId = captureId();
      await store.insertRecovered(recoveredCaptureId, source);
      try {
        await _finish(recoveredCaptureId);
      } catch (error) {
        await _attention(recoveredCaptureId, error);
      }
    }
  });

  CaptureFailure _failure(Object error) => error is CaptureFailure
      ? error
      : const CaptureFailure(
          'Could not save the photograph. Check phone storage and retry. Original files were retained.',
        );
  Future<void> _attention(String id, Object error) async {
    final message = _failure(error).message;
    _verificationFailures[id] = message;
    try {
      await store.needsAttention(id, message);
    } catch (_) {
      _verificationFailures[id] =
          '$message Could not save this status. Check phone storage.';
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _pending;
    await store.database.close();
    super.dispose();
  }
}
