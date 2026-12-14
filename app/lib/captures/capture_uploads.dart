import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'capture_record.dart';
import 'capture_repository.dart';
import 'capture_upload.dart';
import 'capture_upload_api.dart';

class CaptureUploads extends ChangeNotifier {
  CaptureUploads(this._repository, this._api, {this.canSync}) {
    _completed = _completeIds();
    _repository.addListener(_capturesChanged);
    _publicationTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (_repository.records.any(
        (record) => _processingReceipt(record.upload?.receiptJson),
      )) {
        unawaited(sync());
      }
    });
  }
  final CaptureRepository _repository;
  final CaptureUploadApi _api;
  final bool Function(CaptureRecord)? canSync;
  late final Timer _publicationTimer;
  late Set<String> _completed;
  final _retryIds = <String>{};
  bool _forceAll = false;
  bool _rescan = false;
  bool _closed = false;
  Future<void>? _flight;
  String? _error;
  String? get error => _error;
  bool get busy => _flight != null;
  Future<void> cancel(String captureId, {bool spotRemoved = false}) async {
    await _repository.cancelUpload(captureId, spotRemoved: spotRemoved);
    _retryIds.remove(captureId);
    _api.cancelUpload(captureId);
  }

  Set<String> _completeIds() => _repository.records
      .where(
        (record) =>
            record.state == CaptureState.complete && record.intent != null,
      )
      .map((record) => record.id)
      .toSet();
  void _capturesChanged() {
    final ids = _completeIds();
    if (!setEquals(ids, _completed)) {
      _completed = ids;
      _rescan = true;
      unawaited(sync());
    }
  }

  Future<void> sync({
    String? retryId,
    bool force = false,
    bool rescan = false,
  }) {
    if (_closed) return Future.value();
    if (retryId != null) _retryIds.add(retryId);
    _forceAll |= force;
    if (_flight != null) {
      if (retryId != null || force || rescan) _rescan = true;
      return _flight!;
    }
    _rescan = true;
    late final Future<void> flight;
    flight = _drain().whenComplete(() {
      if (identical(_flight, flight)) _flight = null;
      if (!_closed) notifyListeners();
    });
    _flight = flight;
    notifyListeners();
    return flight;
  }

  Future<void> _drain() async {
    _error = null;
    try {
      do {
        _rescan = false;
        await _repository.queueUploads();
        final forced = Set<String>.of(_retryIds);
        _retryIds.clear();
        final forceAll = _forceAll;
        _forceAll = false;
        final records = _repository.records;
        for (final record in records) {
          if (_closed) return;
          if (canSync?.call(record) == false) continue;
          final upload = record.upload;
          if (upload?.state == UploadState.uploaded &&
              _processingReceipt(upload?.receiptJson)) {
            try {
              if (await _api.publicationState(record) == 'visible' &&
                  !_closed) {
                final receipt =
                    jsonDecode(upload!.receiptJson!) as Map<String, dynamic>;
                receipt.remove('publicationState');
                await _repository.markPublished(
                  record.id,
                  upload.receiptJson!,
                  jsonEncode(receipt),
                );
              }
            } catch (_) {
              // A later status refresh can resolve an unavailable project.
            }
          }
          if (record.state != CaptureState.complete ||
              upload == null ||
              upload.state == UploadState.uploaded ||
              upload.cancelled) {
            continue;
          }
          if (upload.state == UploadState.pending ||
              (upload.state == UploadState.failed &&
                  (upload.retryable ||
                      forceAll ||
                      forced.contains(record.id)))) {
            await _send(record);
          }
        }
      } while (_rescan && !_closed);
    } catch (_) {
      if (!_closed) _storageError();
    }
  }

  void _storageError() {
    _error = const CaptureUploadFailure(UploadFailureKind.storage).message;
    if (!_closed) notifyListeners();
  }

  Future<void> _send(CaptureRecord record) async {
    try {
      await _repository.updateUpload(record.id, UploadState.uploading);
    } catch (_) {
      _storageError();
      return;
    }
    if (_closed) return;
    if (_repository.records.any(
      (current) => current.id == record.id && current.upload?.cancelled == true,
    )) {
      return;
    }
    late UploadReceipt receipt;
    try {
      receipt = await _api.upload(record, _repository.files);
    } catch (error) {
      if (_closed) return;
      final failure = error is CaptureUploadFailure
          ? error
          : const CaptureUploadFailure(UploadFailureKind.network);
      try {
        await _repository.updateUpload(
          record.id,
          UploadState.failed,
          error: failure.message,
          kind: failure.kind,
          retryable: failure.retryable,
        );
        if (failure.kind == UploadFailureKind.spotRemoved) {
          await cancel(record.id);
        }
      } catch (_) {
        _storageError();
      }
      return;
    }
    if (_closed) return;
    try {
      await _repository.updateUpload(
        record.id,
        UploadState.uploaded,
        receiptJson: jsonEncode(receipt.toJson()),
      );
    } catch (_) {
      _storageError();
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _publicationTimer.cancel();
    _repository.removeListener(_capturesChanged);
    _api.close();
    await _flight;
    super.dispose();
  }
}

bool _processingReceipt(String? receiptJson) {
  if (receiptJson == null) return false;
  try {
    final receipt = jsonDecode(receiptJson);
    return receipt is Map<String, dynamic> &&
        receipt['publicationState'] == 'processing';
  } catch (_) {
    return false;
  }
}
