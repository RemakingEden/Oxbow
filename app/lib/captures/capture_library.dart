import 'dart:io';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import 'capture_camera.dart';
import 'capture_record.dart';
import 'capture_files.dart';
import 'capture_gallery.dart';
import 'capture_location.dart';
import 'capture_repository.dart';
import 'capture_store.dart';
import 'capture_upload_api.dart';
import 'capture_uploads.dart';
import 'capture_review_api.dart';

class CaptureLibrary extends ChangeNotifier {
  CaptureLibrary({
    required this._openRepository,
    CaptureCamera Function()? createCamera,
    CaptureLocation? location,
    this._uploadApi,
    this.reviewApi,
    this.canSyncCapture,
  }) : createCamera = createCamera ?? DeviceCaptureCamera.new,
       location = location ?? DeviceCaptureLocation();
  final Future<CaptureRepository> Function() _openRepository;
  final CaptureCamera Function() createCamera;
  final CaptureLocation location;
  final CaptureUploadApi? _uploadApi;
  final CaptureReviewApi? reviewApi;
  final bool Function(CaptureRecord)? canSyncCapture;
  CaptureUploads? _uploads;
  CaptureUploads? get uploads => _uploads;
  CaptureRepository? _repository;
  CaptureRepository? get repository => _repository;
  bool _loading = false;
  bool get loading => _loading;
  String? _error;
  String? get error => _error;
  bool get ready => _repository != null;
  bool _closed = false;
  Future<void>? _cleanupRun;

  factory CaptureLibrary.device({
    CaptureUploadApi? uploadApi,
    CaptureReviewApi? reviewApi,
    bool Function(CaptureRecord)? canSyncCapture,
  }) => CaptureLibrary(
    uploadApi: uploadApi,
    reviewApi: reviewApi,
    canSyncCapture: canSyncCapture,
    openRepository: () async {
      final support = await getApplicationSupportDirectory();
      final root = await Directory(path.join(support.path, 'captures'))
          .create(recursive: true);
      final cache = Platform.isIOS
          ? Directory(
              path.join(Directory.systemTemp.path, 'camera', 'pictures'),
            )
          : await getTemporaryDirectory();
      final store = await CaptureStore.open(
        databaseFactory,
        path.join(root.path, 'captures.sqlite'),
      );
      return CaptureRepository(
        store,
        CaptureFiles(Directory(path.join(root.path, 'originals')), cache),
        gallery: Platform.isAndroid ? const AndroidCaptureGallery() : null,
      );
    },
  );

  Future<void> open() async {
    if (_loading || _closed || ready) return;
    _loading = true;
    _error = null;
    notifyListeners();
    CaptureRepository? candidate;
    try {
      candidate = await _openRepository();
      await candidate.reconcile();
      if (_closed) {
        await candidate.close();
        return;
      }
      _repository = candidate;
      candidate.addListener(_changed);
      if (reviewApi != null) unawaited(cleanupReviews());
      if (_uploadApi != null) {
        _uploads = CaptureUploads(
          candidate,
          _uploadApi,
          canSync: canSyncCapture,
        );
        _uploads!.addListener(_changed);
        unawaited(_uploads!.sync());
      }
    } catch (_) {
      try {
        await candidate?.close();
      } catch (_) {
        // The opening failure remains the actionable error for the user.
      }
      _error = 'Could not open saved captures. Check phone storage and retry. Existing files were retained.';
    } finally {
      _loading = false;
      if (!_closed) notifyListeners();
    }
  }

  void _changed() {
    if (reviewApi != null && !_closed) unawaited(cleanupReviews());
    if (!_closed) notifyListeners();
  }

  Future<void> cleanupReviews() {
    if (_cleanupRun != null) return _cleanupRun!;
    final run = _cleanupReviews();
    _cleanupRun = run;
    return run.whenComplete(() => _cleanupRun = null);
  }

  Future<void> _cleanupReviews() async {
    final repository = _repository;
    final api = reviewApi;
    if (repository == null || api == null || _closed) return;
    List<CaptureIntent> pending;
    try {
      pending = await repository.store.pendingReviewCleanup();
    } catch (_) {
      return;
    }
    for (final intent in pending) {
      if (_closed) return;
      try {
        await api.delete(intent);
        await repository.store.markReviewCleanup(intent.id);
      } catch (_) {
        // Retain the local cleanup request and retry on next app open/resume.
      }
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _repository?.removeListener(_changed);
    _uploads?.removeListener(_changed);
    if (_uploads != null) {
      await _uploads!.close();
    } else {
      _uploadApi?.close();
    }
    await _cleanupRun;
    await _repository?.close();
    super.dispose();
  }
}
