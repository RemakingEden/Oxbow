import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:sqflite/sqflite.dart';

import '../captures/capture_record.dart';
import '../captures/capture_upload.dart';
import '../projects/project.dart';

class Community {
  Community._(
    this._database,
    this._key,
    this._settings,
    this._onGuidelinesAccepted,
    this._captures,
  );
  final void Function()? _onGuidelinesAccepted;
  final Iterable<CaptureRecord> Function()? _captures;
  final Database _database;
  final List<int> _key;
  final Set<String> _settings;
  static const _guidelinesVersion = 'guidelines-v1';

  static Future<Community> open(
    Database db, {
    void Function()? onGuidelinesAccepted,
    Iterable<CaptureRecord> Function()? captures,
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
    return Community._(
      db,
      key,
      {for (final row in settings) row['key'] as String},
      onGuidelinesAccepted,
      captures,
    );
  }

  String token(Project project) =>
      _token(project.baseUrl, project.installationId);

  // The installation seed gives each project stable pseudorandom UUID bytes.
  String _token(String baseUrl, String installationId) => uuidV4FromBytes(
    Hmac(
      sha256,
      _key,
    ).convert(utf8.encode('contributor-v4|$baseUrl|$installationId')).bytes,
  );

  String contributorId(String baseUrl, String installationId) =>
      sha256.convert(utf8.encode(_token(baseUrl, installationId))).toString();

  bool ownsPhoto(Project project, String id, String? contributorId) {
    if (contributorId != null) {
      if (contributorId ==
          this.contributorId(project.baseUrl, project.installationId)) {
        return true;
      }
      // Recognise photos from pre-UUID test builds on this installation.
      final previous = Hmac(
        sha256,
        _key,
      ).convert(utf8.encode(_scope(project))).toString();
      return contributorId == sha256.convert(utf8.encode(previous)).toString();
    }
    // Older servers omitted contributor IDs, but a completed upload has the same observation ID.
    return _captures?.call().any(
          (record) =>
              record.id == id &&
              record.upload?.state == UploadState.uploaded &&
              record.intent?.projectId == project.installationId &&
              record.intent?.baseUrl == project.baseUrl,
        ) ??
        false;
  }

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

  List<String> hiddenContributorIds(Project project) =>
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

  Future<void> unhideContributor(Project project, String contributorId) =>
      _forget('block:${_scope(project)}:$contributorId');

  bool get guidelinesAccepted => _settings.contains(_guidelinesVersion);
  Future<void> acceptGuidelines() async {
    if (guidelinesAccepted) return;
    await _remember(_guidelinesVersion);
    _onGuidelinesAccepted?.call();
  }
}
