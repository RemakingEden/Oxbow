import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite/sqflite.dart';

import '../captures/capture_record.dart';
import '../api_contract_limits.dart';
import '../projects/project.dart';
import 'shared_spot.dart';
import 'published_observation.dart';
import 'spot_description.dart';

class SpotCache {
  SpotCache(this.database, this.root);
  final Database database;
  final Directory root;
  static Future<SpotCache> open(
    DatabaseFactory factory,
    String filename,
    Directory root,
  ) async => SpotCache(
    await factory.openDatabase(
      filename,
      options: OpenDatabaseOptions(
        version: 5,
        onCreate: (db, _) async {
          await db.execute(
            'CREATE TABLE shared_spots (scope TEXT NOT NULL, spot_id TEXT NOT NULL, payload TEXT NOT NULL, PRIMARY KEY(scope,spot_id))',
          );
          await _createHistory(db);
          await _createQuarantine(db);
          await _createSpotQuarantine(db);
          await _createDescriptions(db);
        },
        onUpgrade: (db, oldVersion, _) async {
          if (oldVersion < 2) await _createHistory(db);
          if (oldVersion < 3) await _createQuarantine(db);
          if (oldVersion < 4) await _createSpotQuarantine(db);
          if (oldVersion < 5) await _createDescriptions(db);
        },
      ),
    ),
    root,
  );
  static Future<void> _createHistory(DatabaseExecutor db) => db.execute(
    'CREATE TABLE shared_observations (scope TEXT NOT NULL, spot_id TEXT NOT NULL, observation_id TEXT NOT NULL, payload TEXT NOT NULL, PRIMARY KEY(scope,spot_id,observation_id))',
  );

  static Future<void> _createQuarantine(DatabaseExecutor db) => db.execute(
    'CREATE TABLE history_cache_quarantine (scope TEXT NOT NULL, spot_id TEXT NOT NULL, observation_id TEXT NOT NULL, payload TEXT NOT NULL, PRIMARY KEY(scope,spot_id,observation_id,payload))',
  );

  static Future<void> _createSpotQuarantine(DatabaseExecutor db) => db.execute(
    'CREATE TABLE spot_cache_quarantine (scope TEXT NOT NULL, spot_id TEXT NOT NULL, payload TEXT NOT NULL, PRIMARY KEY(scope,spot_id,payload))',
  );

  static Future<void> _createDescriptions(DatabaseExecutor db) => db.execute(
    'CREATE TABLE spot_descriptions (scope TEXT NOT NULL, spot_id TEXT NOT NULL, markdown TEXT NOT NULL, revision INTEGER NOT NULL, PRIMARY KEY(scope,spot_id))',
  );

  Future<SpotDescription?> description(ScopedSpot selected) async {
    final rows = await database.query(
      'spot_descriptions',
      where: 'scope = ? AND spot_id = ?',
      whereArgs: [spotScope(selected.project), selected.spot.spotId],
    );
    if (rows.isEmpty) return null;
    final row = rows.single;
    final markdown = row['markdown'];
    final revision = row['revision'];
    if (markdown is String &&
        revision is int &&
        revision >= 0 &&
        markdown.length <= maxSpotDescriptionLength) {
      return SpotDescription(markdown: markdown, revision: revision);
    }
    await database.delete(
      'spot_descriptions',
      where: 'scope = ? AND spot_id = ?',
      whereArgs: [spotScope(selected.project), selected.spot.spotId],
    );
    return null;
  }

  Future<SpotDescription> saveDescription(
    ScopedSpot selected,
    SpotDescription description,
  ) async {
    await database.transaction((tx) async {
      final rows = await tx.query(
        'spot_descriptions',
        where: 'scope = ? AND spot_id = ?',
        whereArgs: [spotScope(selected.project), selected.spot.spotId],
      );
      if (rows.isNotEmpty &&
          (rows.single['revision'] as int) > description.revision) {
        return;
      }
      await tx.insert('spot_descriptions', {
        'scope': spotScope(selected.project),
        'spot_id': selected.spot.spotId,
        'markdown': description.markdown,
        'revision': description.revision,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    });
    return (await this.description(selected))!;
  }

  PublishedObservation? _readHistoryRow(Map<String, Object?> row) {
    try {
      final observation = PublishedObservation.fromJson(
        jsonDecode(row['payload']! as String) as Map<String, dynamic>,
      );
      return observation.observationId == row['observation_id']
          ? observation
          : null;
    } catch (_) {
      return null;
    }
  }

  PublishedSpot? _readSpotRow(Map<String, Object?> row) {
    try {
      final spot = PublishedSpot.fromJson(
        jsonDecode(row['payload']! as String) as Map<String, dynamic>,
      );
      return spot.spotId == row['spot_id'] ? spot : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> _quarantineHistoryRow(
    DatabaseExecutor db,
    Map<String, Object?> row,
  ) async {
    final current = await db.query(
      'shared_observations',
      where: 'scope = ? AND spot_id = ? AND observation_id = ? AND payload = ?',
      whereArgs: [
        row['scope'],
        row['spot_id'],
        row['observation_id'],
        row['payload'],
      ],
    );
    if (current.isEmpty) return;
    await db.insert(
      'history_cache_quarantine',
      row,
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
    await db.delete(
      'shared_observations',
      where: 'scope = ? AND spot_id = ? AND observation_id = ? AND payload = ?',
      whereArgs: [
        row['scope'],
        row['spot_id'],
        row['observation_id'],
        row['payload'],
      ],
    );
  }

  Future<void> _quarantineSpotRow(
    DatabaseExecutor db,
    Map<String, Object?> row,
  ) async {
    final current = await db.query(
      'shared_spots',
      where: 'scope = ? AND spot_id = ? AND payload = ?',
      whereArgs: [row['scope'], row['spot_id'], row['payload']],
    );
    if (current.isEmpty) return;
    await db.insert(
      'spot_cache_quarantine',
      row,
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
    await db.delete(
      'shared_spots',
      where: 'scope = ? AND spot_id = ? AND payload = ?',
      whereArgs: [row['scope'], row['spot_id'], row['payload']],
    );
  }

  Future<List<PublishedObservation>> history(ScopedSpot selected) async {
    final rows = await database.query(
      'shared_observations',
      where: 'scope = ? AND spot_id = ?',
      whereArgs: [spotScope(selected.project), selected.spot.spotId],
    );
    final observations = <PublishedObservation>[];
    final invalid = <Map<String, Object?>>[];
    for (final row in rows) {
      final observation = _readHistoryRow(row);
      if (observation == null) {
        invalid.add(row);
      } else {
        observations.add(observation);
      }
    }
    if (invalid.isNotEmpty) {
      await database.transaction((tx) async {
        for (final row in invalid) {
          await _quarantineHistoryRow(tx, row);
        }
      });
    }
    return observations..sort(compareObservations);
  }

  // Earlier clients stored the same immutable photo facts without a contributor.
  void _checkEnrichment(Object? saved, Map<String, Object> incoming) {
    if (incoming.remove('contributorId') == null ||
        jsonEncode(incoming) != saved) {
      throw const SpotReadFailure(SpotFailureKind.malformed);
    }
  }

  Future<void> removeObservation(ScopedSpot selected, String id) async {
    await database.delete(
      'shared_observations',
      where: 'scope = ? AND spot_id = ? AND observation_id = ?',
      whereArgs: [spotScope(selected.project), selected.spot.spotId, id],
    );
    await _removeCachedPhotograph(selected.project, id);
  }

  Future<void> mergeHistory(
    ScopedSpot selected,
    List<PublishedObservation> observations, {
    bool removeMissing = false,
  }) async {
    final removed = <String>[];
    await database.transaction((tx) async {
      final saved = await tx.query(
        'shared_observations',
        where: 'scope = ? AND spot_id = ?',
        whereArgs: [spotScope(selected.project), selected.spot.spotId],
      );
      for (final row in saved.where((row) => _readHistoryRow(row) == null)) {
        await _quarantineHistoryRow(tx, row);
      }
      if (removeMissing) {
        final incoming = observations.map((row) => row.observationId).toSet();
        for (final row in saved) {
          final id = row['observation_id'];
          if (id is! String || incoming.contains(id)) continue;
          await tx.delete(
            'shared_observations',
            where: 'scope = ? AND spot_id = ? AND observation_id = ?',
            whereArgs: [spotScope(selected.project), selected.spot.spotId, id],
          );
          removed.add(id);
        }
      }
      for (final observation in observations) {
        if (observation.observationId == selected.spot.observationId &&
            !observation.matchesReference(selected.spot)) {
          throw const SpotReadFailure(SpotFailureKind.malformed);
        }
        final payload = jsonEncode(observation.toJson()),
            scope = spotScope(selected.project);
        final existing = await tx.query(
          'shared_observations',
          where: 'scope = ? AND spot_id = ? AND observation_id = ?',
          whereArgs: [scope, selected.spot.spotId, observation.observationId],
        );
        if (existing.isEmpty) {
          await tx.insert('shared_observations', {
            'scope': scope,
            'spot_id': selected.spot.spotId,
            'observation_id': observation.observationId,
            'payload': payload,
          });
        } else if (existing.single['payload'] != payload) {
          _checkEnrichment(existing.single['payload'], observation.toJson());
          await tx.update(
            'shared_observations',
            {'payload': payload},
            where: 'scope = ? AND spot_id = ? AND observation_id = ?',
            whereArgs: [scope, selected.spot.spotId, observation.observationId],
          );
        }
      }
    });
    for (final id in removed) {
      await _removeCachedPhotograph(selected.project, id);
    }
  }

  Future<void> _removeCachedPhotograph(Project project, String id) async {
    final scope = sha256.convert(utf8.encode(spotScope(project))).toString();
    for (final directory in [
      Directory(path.join(root.path, scope)),
      Directory(path.join(root.path, 'stabilised', scope)),
    ]) {
      if (!await directory.exists()) continue;
      await for (final entity in directory.list(followLinks: false)) {
        if (entity is File && path.basename(entity.path).startsWith('$id-')) {
          await entity.delete();
        }
      }
    }
  }

  Future<List<PublishedSpot>> list(Project project) async {
    final rows = await database.query(
      'shared_spots',
      where: 'scope = ?',
      whereArgs: [spotScope(project)],
      orderBy: 'spot_id',
    );
    final spots = <PublishedSpot>[];
    final invalid = <Map<String, Object?>>[];
    for (final row in rows) {
      final spot = _readSpotRow(row);
      if (spot == null) {
        invalid.add(row);
      } else {
        spots.add(spot);
      }
    }
    if (invalid.isNotEmpty) {
      await database.transaction((tx) async {
        for (final row in invalid) {
          await _quarantineSpotRow(tx, row);
        }
      });
    }
    return spots;
  }

  Future<void> merge(Project project, List<PublishedSpot> spots) =>
      database.transaction((tx) async {
        final scope = spotScope(project);
        final current = await tx.query(
          'shared_spots',
          where: 'scope = ?',
          whereArgs: [scope],
        );
        final incoming = spots.map((spot) => spot.spotId).toSet();
        for (final row in current) {
          final spotId = row['spot_id'];
          if (spotId is! String || incoming.contains(spotId)) continue;
          final observations = await tx.query(
            'shared_observations',
            columns: ['observation_id'],
            where: 'scope = ? AND spot_id = ?',
            whereArgs: [scope, spotId],
          );
          final imageIds = <String>{
            if (_readSpotRow(row) case final saved?) saved.observationId,
            for (final observation in observations)
              if (observation['observation_id'] case final String id) id,
          };
          final directory = Directory(
            path.join(root.path, sha256.convert(utf8.encode(scope)).toString()),
          );
          if (await directory.exists()) {
            await for (final entity in directory.list(followLinks: false)) {
              if (entity is File &&
                  imageIds.any(
                    (id) => path.basename(entity.path).startsWith('$id-'),
                  )) {
                await entity.delete();
              }
            }
          }
          await tx.delete(
            'shared_observations',
            where: 'scope = ? AND spot_id = ?',
            whereArgs: [scope, spotId],
          );
          await tx.delete(
            'spot_descriptions',
            where: 'scope = ? AND spot_id = ?',
            whereArgs: [scope, spotId],
          );
          await tx.delete(
            'shared_spots',
            where: 'scope = ? AND spot_id = ?',
            whereArgs: [scope, spotId],
          );
        }
        for (final spot in spots) {
          final payload = jsonEncode(spot.toJson());
          final rows = await tx.query(
            'shared_spots',
            where: 'scope = ? AND spot_id = ?',
            whereArgs: [spotScope(project), spot.spotId],
          );
          final savedSpot = rows.isEmpty ? null : _readSpotRow(rows.single);
          if (rows.isNotEmpty && savedSpot == null) {
            await _quarantineSpotRow(tx, rows.single);
          }
          if (savedSpot == null) {
            await tx.insert('shared_spots', {
              'scope': spotScope(project),
              'spot_id': spot.spotId,
              'payload': payload,
            });
          } else if (rows.single['payload'] != payload) {
            _checkEnrichment(rows.single['payload'], spot.toJson());
            await tx.update(
              'shared_spots',
              {'payload': payload},
              where: 'scope = ? AND spot_id = ?',
              whereArgs: [scope, spot.spotId],
            );
          }
        }
      });
  File _file(Project project, String observationId, ImageFacts image) => File(
    path.join(
      root.path,
      sha256.convert(utf8.encode(spotScope(project))).toString(),
      '$observationId-${image.checksum}.jpg',
    ),
  );
  Future<File?> _cachedImage(
    Project project,
    String observationId,
    ImageFacts image,
  ) async {
    final file = _file(project, observationId, image);
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file ||
        await file.length() != image.length) {
      return null;
    }
    return publishedImageMatches(await file.readAsBytes(), image) ? file : null;
  }

  Future<File> _saveImage(
    Project project,
    String observationId,
    ImageFacts image,
    List<int> bytes,
  ) async {
    if (!publishedImageMatches(bytes, image)) {
      throw const SpotReadFailure(SpotFailureKind.malformed);
    }
    final file = _file(project, observationId, image);
    await file.parent.create(recursive: true);
    final stage = File('${file.path}.${captureId()}.part');
    try {
      await stage.writeAsBytes(bytes, flush: true);
      await stage.rename(file.path);
    } catch (error, stack) {
      try {
        if (await stage.exists()) await stage.delete();
      } catch (_) {
        // Keep the publish failure; a leftover stage is never used as a reference.
      }
      Error.throwWithStackTrace(error, stack);
    }
    final verified = await _cachedImage(project, observationId, image);
    if (verified == null) throw const SpotReadFailure(SpotFailureKind.storage);
    return verified;
  }

  Future<File?> cachedReference(Project project, PublishedSpot spot) =>
      _cachedImage(project, spot.observationId, spot.image);
  Future<File> saveReference(
    Project project,
    PublishedSpot spot,
    List<int> bytes,
  ) => _saveImage(project, spot.observationId, spot.image, bytes);
  Future<File?> cachedImage(
    Project project,
    PublishedObservation observation,
  ) => _cachedImage(project, observation.observationId, observation.image);
  Future<File> saveImage(
    Project project,
    PublishedObservation observation,
    List<int> bytes,
  ) => _saveImage(project, observation.observationId, observation.image, bytes);

  Future<File?> cachedDisplay(
    Project project,
    PublishedObservation observation,
  ) async {
    final original = _file(
      project,
      observation.observationId,
      observation.image,
    );
    if (!await original.parent.exists()) return null;
    final prefix =
        '${observation.observationId}-${observation.image.checksum}-display-';
    await for (final entity in original.parent.list(followLinks: false)) {
      if (entity is! File || !path.basename(entity.path).startsWith(prefix)) {
        continue;
      }
      final name = path.basename(entity.path);
      final checksum = name.substring(prefix.length, name.length - 4);
      if (!name.endsWith('.jpg') ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(checksum)) {
        continue;
      }
      final bytes = await entity.readAsBytes();
      if (bytes.length >= 5 &&
          bytes.length <= maxImageBytes &&
          bytes[0] == 255 &&
          bytes[1] == 216 &&
          bytes[2] == 255 &&
          bytes[bytes.length - 2] == 255 &&
          bytes.last == 217 &&
          sha256.convert(bytes).toString() == checksum) {
        return entity;
      }
    }
    return null;
  }

  Future<File> saveDisplay(
    Project project,
    PublishedObservation observation,
    List<int> bytes,
    String checksum,
  ) async {
    if (bytes.length < 5 ||
        bytes.length > maxImageBytes ||
        bytes[0] != 255 ||
        bytes[1] != 216 ||
        bytes[2] != 255 ||
        bytes[bytes.length - 2] != 255 ||
        bytes.last != 217 ||
        sha256.convert(bytes).toString() != checksum) {
      throw const SpotReadFailure(SpotFailureKind.malformed);
    }
    final original = _file(
      project,
      observation.observationId,
      observation.image,
    );
    final target = File(
      '${original.path.substring(0, original.path.length - 4)}-display-$checksum.jpg',
    );
    await target.parent.create(recursive: true);
    final stage = File('${target.path}.${captureId()}.part');
    try {
      await stage.writeAsBytes(bytes, flush: true);
      await stage.rename(target.path);
      return target;
    } catch (error, stack) {
      try {
        if (await stage.exists()) await stage.delete();
      } catch (cleanupError) {
        // Preserve the failed write as the primary error, but expose cleanup failure.
        debugPrint('Could not remove an incomplete spot image: $cleanupError');
      }
      Error.throwWithStackTrace(error, stack);
    }
  }

  Future<void> close() => database.close();
}
