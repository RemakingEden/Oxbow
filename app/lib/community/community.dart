import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart';

import '../projects/project.dart';

class Community {
  Community._(this.db, this._key, this._settings);
  final Database db;
  final List<int> _key;
  final Set<String> _settings;
  static Community? current;

  static Future<Community> open(Database db) async {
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
    });
  }

  String token(Project p) => Hmac(
    sha256,
    _key,
  ).convert(utf8.encode('${p.baseUrl}|${p.installationId}')).toString();
  Future<void> _remember(String key) async {
    await db.insert('app_preferences', {
      'key': key,
      'value': 1,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    _settings.add(key);
  }

  String _scope(Project p) => '${p.baseUrl}|${p.installationId}';
  bool hidden(Project p, String id, String? author) =>
      _settings.contains('hide:${_scope(p)}:$id') ||
      (author != null && _settings.contains('block:${_scope(p)}:$author'));
  Future<void> hide(Project p, String id, String? author) async {
    await _remember('hide:${_scope(p)}:$id');
    if (author != null) await _remember('block:${_scope(p)}:$author');
  }

  Future<bool> accept(BuildContext context) async {
    const version = 'guidelines-v1';
    if (_settings.contains(version)) return true;
    final agreed = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Community guidelines'),
        scrollable: true,
        content: const Text(
          'Only share photos and descriptions relevant to the project. Respect privacy, get permission and only share material you have the right to use.\n\nNo harassment, hate, exploitation, sexual or violent content, illegal material or spam. Administrators can remove posts and block contributors.\n\nThe project receives a copy of your photo before you confirm publication. Some projects use automated screening. Published photos and spot locations may be public. A project-specific identifier lets people block contributions from this installation.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Accept and continue'),
          ),
        ],
      ),
    );
    if (agreed != true) return false;
    try {
      await _remember(version);
      return true;
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not save your choice. Please try again.'),
          ),
        );
      }
      return false;
    }
  }
}
