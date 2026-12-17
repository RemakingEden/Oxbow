import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:sqflite/sqflite.dart';

import '../projects/project.dart';

class Community {
  Community._(
    this._database,
    this._key,
    this._settings,
    this._onGuidelinesAccepted,
  );
  final void Function()? _onGuidelinesAccepted;
  final Database _database;
  final List<int> _key;
  final Set<String> _settings;
  static const _guidelinesVersion = 'guidelines-v1';

  static Future<Community> open(
    Database db, {
    void Function()? onGuidelinesAccepted,
  }) async {
    await db.execute(
      'CREATE TABLE IF NOT EXISTS community_identity (id INTEGER PRIMARY KEY CHECK (id=1), seed BLOB NOT NULL)',
    );
    final random = Random.secure();
    await db.rawInsert('INSERT OR IGNORE INTO community_identity VALUES(1,?)', [
      Uint8List.fromList(List<int>.generate(32, (_) => random.nextInt(256))),
    ]);
    final key =
        (await db.query('community_identity')).single['seed'] as List<int>;
    final settings = await db.query('app_preferences', where: 'value=1');
    return Community._(db, key, {
      for (final row in settings) row['key'] as String,
    }, onGuidelinesAccepted);
  }

  String token(Project project) =>
      Hmac(sha256, _key).convert(utf8.encode(_scope(project))).toString();
  Future<void> _remember(String key) async {
    await _database.insert('app_preferences', {
      'key': key,
      'value': 1,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    _settings.add(key);
  }

  String _scope(Project project) =>
      '${project.baseUrl}|${project.installationId}';
  bool hidden(Project project, String observationId, String? contributorId) =>
      _settings.contains('hide:${_scope(project)}:$observationId') ||
      (contributorId != null &&
          _settings.contains('block:${_scope(project)}:$contributorId'));
  Future<void> hide(
    Project project,
    String observationId,
    String? contributorId,
  ) async {
    await _remember(
      contributorId == null
          ? 'hide:${_scope(project)}:$observationId'
          : 'block:${_scope(project)}:$contributorId',
    );
  }

  List<String> _ids(String prefix) => [
    for (final key in _settings)
      if (key.startsWith(prefix)) key.substring(prefix.length),
  ];

  List<String> hiddenPhotoIds(Project project) =>
      _ids('hide:${_scope(project)}:');
  // A removed spot may be restored. Keep its hide choice separate from availability.
  bool photoMissing(Project project, String id) =>
      _settings.contains('missing:${_scope(project)}:$id');

  Future<void> setPhotoMissing(Project project, String id, bool missing) async {
    if (photoMissing(project, id) == missing) return;
    final key = 'missing:${_scope(project)}:$id';
    if (missing) {
      await _remember(key);
    } else {
      await _forget(key);
    }
  }

  List<String> blockedContributorIds(Project project) =>
      _ids('block:${_scope(project)}:');

  Future<void> _forget(String key) async {
    await _database.delete(
      'app_preferences',
      where: 'key = ?',
      whereArgs: [key],
    );
    _settings.remove(key);
  }

  Future<void> unhide(Project project, String observationId) =>
      _forget('hide:${_scope(project)}:$observationId');

  Future<void> unblock(Project project, String contributorId) =>
      _forget('block:${_scope(project)}:$contributorId');

  bool get guidelinesAccepted => _settings.contains(_guidelinesVersion);
  Future<void> acceptGuidelines() async {
    if (guidelinesAccepted) return;
    await _remember(_guidelinesVersion);
    _onGuidelinesAccepted?.call();
  }
}
