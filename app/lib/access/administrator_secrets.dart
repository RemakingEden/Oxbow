import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../projects/project.dart';

abstract interface class AdministratorSecrets implements Listenable {
  Future<String?> read(Project project);
  Future<void> write(Project project, String secret);
  Future<void> delete(Project project);
}

class SecureAdministratorSecrets extends ChangeNotifier
    implements AdministratorSecrets {
  SecureAdministratorSecrets(this._storage);

  factory SecureAdministratorSecrets.device() => SecureAdministratorSecrets(
    const FlutterSecureStorage(
      aOptions: AndroidOptions(resetOnError: false, migrateWithBackup: true),
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.first_unlock_this_device,
        synchronizable: false,
      ),
    ),
  );
  final FlutterSecureStorage _storage;
  bool _disposed = false;
  String _key(Project project) =>
      'administrator:${project.installationId}:${Uri.encodeComponent(project.baseUrl)}';
  @override
  Future<String?> read(Project project) => _storage.read(key: _key(project));
  @override
  Future<void> write(Project project, String secret) async {
    await _storage.write(key: _key(project), value: secret);
    if (!_disposed) notifyListeners();
  }

  @override
  Future<void> delete(Project project) async {
    await _storage.delete(key: _key(project));
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
