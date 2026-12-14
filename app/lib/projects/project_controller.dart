import 'package:flutter/foundation.dart';

import 'project.dart';
import 'project_api.dart';
import 'project_store.dart';

enum ConnectionChange { identity, address }

enum ProjectConnectionStatus { unchecked, checking, available, unavailable }

class ProjectController extends ChangeNotifier {
  ProjectController(this._api, this._store);
  final ProjectApi _api;
  final ProjectStore _store;
  List<Project> _projects = [];
  Map<String, int> _colours = {};
  Map<String, bool> _enabled = {};
  final _statuses = <String, ProjectConnectionStatus>{};
  final _projectErrors = <String, String>{};
  final _refreshing = <String>{};
  bool _busy = false;
  bool _disposed = false;
  int _loadRevision = 0;
  String? _error;

  List<Project> get projects => List.unmodifiable(_projects);
  List<Project> get enabledProjects =>
      List.unmodifiable(_projects.where(isEnabled));
  bool isEnabled(Project project) => _enabled[project.installationId] ?? true;
  bool get busy => _busy;
  String? get error => _error;
  int colourFor(String installationId) =>
      _colours[installationId] ??
      (throw StateError('Project colour is not loaded'));
  ProjectConnectionStatus statusFor(Project project) =>
      _statuses[_scope(project)] ?? ProjectConnectionStatus.unchecked;
  String? errorFor(Project project) => _projectErrors[_scope(project)];
  String _scope(Project project) => project.connectionScope;
  bool _isCurrent(Project project) =>
      !_disposed && _projects.any((saved) => _scope(saved) == _scope(project));

  Future<void> load() => _run(_reload);

  Future<Project> preview(String address) => _api.discover(address);

  Future<void> connect(
    String input, {
    Future<bool> Function(ConnectionChange)? confirm,
    bool allowInsecureHttp = false,
  }) => _run(() async {
    final project = await _api.discover(
      input,
      allowInsecureHttp: allowInsecureHttp,
    );
    if (_disposed) return;
    for (final existing in _projects) {
      if (existing.baseUrl == project.baseUrl &&
          existing.installationId != project.installationId) {
        if (confirm == null || !await confirm(ConnectionChange.identity)) {
          return;
        }
      }
      if (existing.installationId == project.installationId &&
          existing.baseUrl != project.baseUrl) {
        if (confirm == null || !await confirm(ConnectionChange.address)) return;
      }
    }
    if (_disposed) return;
    await _store.save(project);
    await _reload();
    _statuses[_scope(project)] = ProjectConnectionStatus.available;
    _projectErrors.remove(_scope(project));
  });

  Future<void> refreshAll() async {
    await Future.wait(_projects.toList().map(refreshProject));
  }

  Future<void> setEnabled(Project project, bool enabled) => _run(() async {
    if (!_isCurrent(project)) return;
    if (await _store.setEnabled(project, enabled)) {
      _enabled[project.installationId] = enabled;
    }
  });

  Future<bool> remove(Project project) async {
    var removed = false;
    await _run(() async {
      if (!_isCurrent(project)) return;
      removed = await _store.remove(project);
      if (!removed) return;
      ++_loadRevision;
      _projects = _projects
          .where((saved) => _scope(saved) != _scope(project))
          .toList();
      _colours = Map.of(_colours)..remove(project.installationId);
      _enabled = Map.of(_enabled)..remove(project.installationId);
      _statuses.remove(_scope(project));
      _projectErrors.remove(_scope(project));
    });
    return removed;
  }

  Future<void> refreshProject(Project project) async {
    final scope = _scope(project);
    if (!_isCurrent(project) || !_refreshing.add(scope)) return;
    _statuses[scope] = ProjectConnectionStatus.checking;
    _projectErrors.remove(scope);
    notifyListeners();
    try {
      final refreshed = await _api.discover(
        project.baseUrl,
        allowInsecureHttp: project.baseUrl.startsWith('http://'),
      );
      if (!_isCurrent(project)) return;
      if (refreshed.installationId != project.installationId) {
        _statuses[scope] = ProjectConnectionStatus.unavailable;
        _projectErrors[scope] =
            'Project identity changed. Join this address again to confirm.';
      } else if (await _store.updateDetails(refreshed)) {
        await _reload();
        if (_isCurrent(project)) {
          _statuses[scope] = ProjectConnectionStatus.available;
        }
      }
    } on ProjectFailure catch (failure) {
      if (_isCurrent(project)) {
        _statuses[scope] = ProjectConnectionStatus.unavailable;
        _projectErrors[scope] = failure.message;
      }
    } catch (_) {
      if (_isCurrent(project)) {
        _statuses[scope] = ProjectConnectionStatus.unavailable;
        _projectErrors[scope] =
            'Could not update saved project details. Retry.';
      }
    } finally {
      _refreshing.remove(scope);
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> _reload() async {
    final revision = ++_loadRevision;
    final projects = await _store.list();
    final colours = await _store.colours();
    final enabled = await _store.enabled();
    if (_disposed || revision != _loadRevision) return;
    _projects = projects;
    _colours = colours;
    _enabled = enabled;
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy || _disposed) return;
    _busy = true;
    _error = null;
    notifyListeners();
    try {
      await action();
    } on ProjectFailure catch (failure) {
      _error = failure.message;
    } catch (_) {
      _error = 'Could not save project connection changes on this phone. Free some storage and retry.';
    } finally {
      _busy = false;
      if (!_disposed) notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
