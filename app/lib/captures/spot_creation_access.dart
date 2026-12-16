import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../access/administrator_secret_format.dart';
import '../access/administrator_secrets.dart';
import '../projects/project.dart';

class SpotCreationAccess extends ChangeNotifier {
  SpotCreationAccess(this._secrets) {
    _secrets.addListener(_credentialsChanged);
  }
  final AdministratorSecrets _secrets;
  List<Project> _projects = [];
  List<Project> get projects => List.unmodifiable(_projects);
  final Set<String> _administrators = {};
  final Set<String> _readErrors = {};
  int _pending = 0;
  int _revision = 0;
  bool _disposed = false;
  String? _fingerprint;
  bool get checking => _pending > 0;
  bool get hasReadError => _readErrors.isNotEmpty;
  bool get canCreateAnywhere => _projects.any(canCreate);
  String _scope(Project project) => project.connectionScope;

  bool canCreate(Project project) => _projects.any(
    (current) =>
        _scope(current) == _scope(project) &&
        (current.allowVisitorSpotCreation ||
            _administrators.contains(_scope(current))),
  );

  Future<void> updateProjects(List<Project> projects) {
    final fingerprint = jsonEncode(
      projects
          .map(
            (project) => [
              project.installationId,
              project.baseUrl,
              project.name,
              project.allowVisitorSpotCreation,
            ],
          )
          .toList(),
    );
    if (_disposed || fingerprint == _fingerprint) return Future.value();
    _fingerprint = fingerprint;
    _projects = List.unmodifiable(projects);
    return refresh();
  }

  void _credentialsChanged() {
    refresh();
  }

  Future<void> refresh() async {
    if (_disposed) return;
    final revision = ++_revision;
    _administrators.clear();
    _readErrors.clear();
    final restricted = _projects
        .where((project) => !project.allowVisitorSpotCreation)
        .toList();
    _pending = restricted.length;
    notifyListeners();
    await Future.wait(
      restricted.map((project) async {
        try {
          final secret = await _secrets.read(project);
          if (_disposed || revision != _revision) return;
          if (secret != null && isAdministratorSecret(secret)) {
            _administrators.add(_scope(project));
          }
        } catch (_) {
          if (!_disposed && revision == _revision) {
            _readErrors.add(_scope(project));
          }
        } finally {
          if (!_disposed && revision == _revision) {
            _pending--;
            notifyListeners();
          }
        }
      }),
    );
  }

  @override
  void dispose() {
    _disposed = true;
    _revision++;
    _secrets.removeListener(_credentialsChanged);
    super.dispose();
  }
}
