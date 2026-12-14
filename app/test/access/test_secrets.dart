import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:rewilding_app/access/administrator_secrets.dart';
import 'package:rewilding_app/projects/project.dart';

class TestSecrets extends ChangeNotifier implements AdministratorSecrets {
  final values = <String, String>{};
  Completer<void>? writeGate;
  Completer<void>? writeStarted;
  bool failRead = false, failWrite = false, failDelete = false;
  String _key(Project p) => '${p.installationId}|${p.baseUrl}';
  @override
  Future<String?> read(Project project) async {
    if (failRead) throw StateError('read failed');
    return values[_key(project)];
  }

  @override
  Future<void> write(Project project, String secret) async {
    if (writeStarted != null && !writeStarted!.isCompleted) {
      writeStarted!.complete();
    }
    await writeGate?.future;
    if (failWrite) throw StateError('write failed');
    values[_key(project)] = secret;
    notifyListeners();
  }

  @override
  Future<void> delete(Project project) async {
    if (failDelete) throw StateError('delete failed');
    values.remove(_key(project));
    notifyListeners();
  }
}
