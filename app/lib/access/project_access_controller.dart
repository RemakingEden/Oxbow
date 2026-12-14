import 'package:flutter/foundation.dart';

import '../projects/project.dart';
import 'administrator_secrets.dart';
import 'project_access.dart';
import 'project_access_api.dart';

class ProjectAccessController extends ChangeNotifier {
  ProjectAccessController(this._project, this._api, this._secrets);
  final Project _project;
  final ProjectAccessApi _api;
  final AdministratorSecrets _secrets;
  ProjectAccess? _access;
  bool _hasSavedSecret = false;
  bool _busy = false;
  bool _disposed = false;
  bool _refreshPending = false;
  String? _error;

  ProjectAccess? get access => _access;
  bool get hasSavedSecret => _hasSavedSecret;
  bool get busy => _busy;
  String? get error => _error;

  Future<void> refresh() async {
    if (_disposed) return;
    if (_busy) {
      _refreshPending = true;
      _access = null;
      notifyListeners();
      return;
    }
    await _run(_refreshAccess);
  }

  Future<void> _refreshAccess() async {
    final secret = await _secrets.read(_project);
    if (_disposed) return;
    _hasSavedSecret = secret != null;
    try {
      final access = await _api.check(_project, secret: secret);
      if (!_disposed && !_refreshPending) _access = access;
    } on AccessFailure catch (failure) {
      if (failure.kind == AccessFailureKind.credentials &&
          secret != null &&
          !_disposed) {
        await _secrets.delete(_project);
        _hasSavedSecret = false;
      }
      rethrow;
    }
  }

  Future<void> unlock(String secret) => _run(() async {
    final candidate = secret.trim();
    final access = await _api.check(_project, secret: candidate);
    if (_disposed) return;
    await _secrets.write(_project, candidate);
    if (_disposed) return;
    _hasSavedSecret = true;
    if (!_refreshPending) _access = access;
  });

  Future<void> forget() => _run(() async {
    await _secrets.delete(_project);
    _hasSavedSecret = false;
  });

  Future<void> _run(Future<void> Function() action) async {
    if (_busy || _disposed) return;
    _busy = true;
    _access = null;
    _error = null;
    notifyListeners();
    try {
      await _attempt(action);
      while (_refreshPending && !_disposed) {
        _refreshPending = false;
        _access = null;
        _error = null;
        await _attempt(_refreshAccess);
      }
    } finally {
      _busy = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> _attempt(Future<void> Function() action) async {
    try {
      await action();
    } on AccessFailure catch (failure) {
      _error = failure.message;
    } catch (_) {
      _error =
          'Could not update saved administrator access on this phone. Retry.';
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
