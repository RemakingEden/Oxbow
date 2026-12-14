import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../projects/fixtures.dart';

Future<void> createLegacyDatabase(DatabaseFactory factory, String path) async {
  final db = await factory.openDatabase(
    path,
    options: OpenDatabaseOptions(
      version: 1,
      onConfigure: (db) => db.execute('PRAGMA foreign_keys = ON'),
      onCreate: (db, version) async {
        await db.execute(
          'CREATE TABLE projects (id TEXT PRIMARY KEY, base_url TEXT NOT NULL UNIQUE, details TEXT NOT NULL)',
        );
        await db.execute(
          'CREATE TABLE preferences (singleton INTEGER PRIMARY KEY CHECK (singleton = 1), active_id TEXT REFERENCES projects(id))',
        );
        await db.insert('projects', {
          'id': '11111111-1111-4111-8111-111111111111',
          'base_url': 'https://a.example',
          'details': jsonEncode(discovery()),
        });
        await db.insert('projects', {
          'id': '22222222-2222-4222-8222-222222222222',
          'base_url': 'https://b.example',
          'details': jsonEncode(
            discovery(
              id: '22222222-2222-4222-8222-222222222222',
              name: 'Forest',
            ),
          ),
        });
        await db.insert('preferences', {
          'singleton': 1,
          'active_id': '11111111-1111-4111-8111-111111111111',
        });
      },
    ),
  );
  await db.close();
}
