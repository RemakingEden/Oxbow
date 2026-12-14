import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import 'project.dart';
import 'project_colours.dart';

class ProjectStore {
  ProjectStore(this.database);
  final Database database;

  static Future<ProjectStore> open(DatabaseFactory factory, String path) async {
    final database = await factory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 4,
        onConfigure: (database) => database.execute('PRAGMA foreign_keys = ON'),
        onCreate: (database, version) async {
          await database.execute(
            'CREATE TABLE projects (id TEXT PRIMARY KEY, base_url TEXT NOT NULL UNIQUE, details TEXT NOT NULL, colour INTEGER NOT NULL, enabled INTEGER NOT NULL DEFAULT 1 CHECK (enabled IN (0, 1)))',
          );
          await database.execute(
            'CREATE TABLE app_preferences (key TEXT PRIMARY KEY, value INTEGER NOT NULL CHECK (value IN (0, 1)))',
          );
        },
        onUpgrade: (database, oldVersion, newVersion) async {
          if (oldVersion < 2) {
            await database.execute(
              'ALTER TABLE projects ADD COLUMN colour INTEGER NOT NULL DEFAULT 0',
            );
            final rows = await database.query('projects', orderBy: 'rowid');
            final assigned = <int>[];
            for (final row in rows) {
              final colour = ProjectColours.next(assigned);
              assigned.add(colour);
              await database.update(
                'projects',
                {'colour': colour},
                where: 'id = ?',
                whereArgs: [row['id']],
              );
            }
            await database.execute('DROP TABLE preferences');
          }
          if (oldVersion < 3) {
            await database.execute(
              'ALTER TABLE projects ADD COLUMN enabled INTEGER NOT NULL DEFAULT 1 CHECK (enabled IN (0, 1))',
            );
          }
          if (oldVersion < 4) {
            await database.execute(
              'CREATE TABLE app_preferences (key TEXT PRIMARY KEY, value INTEGER NOT NULL CHECK (value IN (0, 1)))',
            );
          }
        },
      ),
    );
    return ProjectStore(database);
  }

  Future<List<Project>> list() async {
    final rows = await database.query('projects');
    return rows.map(_read).toList()..sort((a, b) => a.name.compareTo(b.name));
  }

  Future<Map<String, int>> colours() async {
    final rows = await database.query('projects', columns: ['id', 'colour']);
    return {
      for (final row in rows) row['id']! as String: row['colour']! as int,
    };
  }

  Future<Map<String, bool>> enabled() async {
    final rows = await database.query('projects', columns: ['id', 'enabled']);
    return {for (final row in rows) row['id']! as String: row['enabled'] == 1};
  }

  Future<bool?> onlyStabilisedPhotos() async {
    final rows = await database.query(
      'app_preferences',
      columns: ['value'],
      where: 'key = ?',
      whereArgs: ['only_stabilised_photos'],
    );
    return rows.isEmpty ? null : rows.single['value'] == 1;
  }

  Future<void> setOnlyStabilisedPhotos(bool value) async {
    await database.insert('app_preferences', {
      'key': 'only_stabilised_photos',
      'value': value ? 1 : 0,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<bool> setEnabled(Project project, bool enabled) async =>
      await database.update(
        'projects',
        {'enabled': enabled ? 1 : 0},
        where: 'id = ? AND base_url = ?',
        whereArgs: [project.installationId, project.baseUrl],
      ) ==
      1;

  Future<void> save(Project project) async {
    await database.transaction((tx) async {
      final existing = await tx.query(
        'projects',
        columns: ['colour'],
        where: 'id = ?',
        whereArgs: [project.installationId],
      );
      final used = await tx.query('projects', columns: ['colour']);
      final colour = existing.isNotEmpty
          ? existing.single['colour']! as int
          : ProjectColours.next(used.map((row) => row['colour']! as int));
      await tx.delete(
        'projects',
        where: 'base_url = ? AND id != ?',
        whereArgs: [project.baseUrl, project.installationId],
      );
      final values = {
        'base_url': project.baseUrl,
        'details': jsonEncode(project.toJson()),
        'colour': colour,
      };
      final updated = await tx.update(
        'projects',
        values,
        where: 'id = ?',
        whereArgs: [project.installationId],
      );
      if (updated == 0) {
        await tx.insert('projects', {'id': project.installationId, ...values});
      }
    });
  }

  Future<bool> updateDetails(Project project) async {
    final updated = await database.update(
      'projects',
      {'details': jsonEncode(project.toJson())},
      where: 'id = ? AND base_url = ?',
      whereArgs: [project.installationId, project.baseUrl],
    );
    return updated == 1;
  }

  Future<bool> remove(Project project) async =>
      await database.delete(
        'projects',
        where: 'id = ? AND base_url = ?',
        whereArgs: [project.installationId, project.baseUrl],
      ) ==
      1;

  Project _read(Map<String, Object?> row) => Project.fromJson(
    jsonDecode(row['details']! as String) as Map<String, dynamic>,
    row['base_url']! as String,
  );
}
