import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import 'capture_record.dart';
import 'capture_upload.dart';
import 'upload_image.dart';

class CaptureStore {
  CaptureStore(this.database);
  final Database database;

  static Future<CaptureStore> open(
    DatabaseFactory factory,
    String path,
  ) async => CaptureStore(
    await factory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 7,
        onConfigure: (db) async {
          await db.execute('PRAGMA synchronous = FULL');
          await db.execute('PRAGMA foreign_keys = ON');
        },
        onCreate: (db, _) async {
          await db.execute(
            'CREATE TABLE captures (id TEXT PRIMARY KEY, intent TEXT, state TEXT NOT NULL, source_path TEXT UNIQUE, image TEXT, relative_path TEXT, upload_image TEXT, error TEXT, review_decision TEXT CHECK (review_decision IN (\'pending\',\'confirmed\',\'discarded\')), review_cleanup_done INTEGER NOT NULL DEFAULT 0)',
          );
          await _createViews(db);
          await _createUploads(db);
        },
        onUpgrade: (db, oldVersion, _) async {
          if (oldVersion < 2) await _createViews(db);
          if (oldVersion < 3) await _createUploads(db);
          if (oldVersion < 4) {
            await db.execute(
              "ALTER TABLE captures ADD COLUMN review_decision TEXT CHECK (review_decision IN ('pending','confirmed','discarded'))",
            );
          }
          if (oldVersion < 5) {
            await db.execute(
              'ALTER TABLE captures ADD COLUMN review_cleanup_done INTEGER NOT NULL DEFAULT 0',
            );
          }
          if (oldVersion >= 3 && oldVersion < 6) {
            await db.execute(
              'ALTER TABLE capture_uploads ADD COLUMN cancelled INTEGER NOT NULL DEFAULT 0',
            );
          }
          if (oldVersion < 7) {
            await db.execute(
              'ALTER TABLE captures ADD COLUMN upload_image TEXT',
            );
          }
        },
      ),
    ),
  );

  static Future<void> _createViews(DatabaseExecutor db) => db.execute(
    'CREATE TABLE capture_views (capture_id TEXT PRIMARY KEY REFERENCES captures(id), quarter_turns INTEGER NOT NULL CHECK (quarter_turns BETWEEN 0 AND 3))',
  );
  static Future<void> _createUploads(DatabaseExecutor db) => db.execute(
    "CREATE TABLE capture_uploads (capture_id TEXT PRIMARY KEY REFERENCES captures(id), metadata TEXT NOT NULL, state TEXT NOT NULL CHECK (state IN ('pending','uploading','uploaded','failed')), error TEXT, kind TEXT, retryable INTEGER NOT NULL DEFAULT 0, receipt TEXT, cancelled INTEGER NOT NULL DEFAULT 0, CHECK (state != 'uploaded' OR receipt IS NOT NULL))",
  );
  static const _selection =
      'SELECT captures.*, COALESCE(capture_views.quarter_turns, 0) AS view_quarter_turns, capture_uploads.metadata AS upload_metadata, capture_uploads.state AS upload_state, capture_uploads.error AS upload_error, capture_uploads.kind AS upload_kind, capture_uploads.retryable AS upload_retryable, capture_uploads.receipt AS upload_receipt, capture_uploads.cancelled AS upload_cancelled FROM captures LEFT JOIN capture_views ON capture_views.capture_id = captures.id LEFT JOIN capture_uploads ON capture_uploads.capture_id = captures.id';

  Future<List<CaptureRecord>> list() async =>
      (await database.rawQuery('$_selection ORDER BY captures.rowid DESC'))
          .map(_read)
          .toList();
  Future<CaptureRecord?> get(String id) async {
    final rows = await database.rawQuery('$_selection WHERE captures.id = ?', [
      id,
    ]);
    return rows.isEmpty ? null : _read(rows.single);
  }

  Future<List<CaptureIntent>> pendingReviewCleanup() async {
    final rows = await database.rawQuery('''
      SELECT captures.intent FROM captures
      LEFT JOIN capture_uploads ON capture_uploads.capture_id = captures.id
      WHERE captures.review_cleanup_done = 0 AND
        (captures.review_decision = 'discarded' OR
         (captures.review_decision = 'confirmed' AND
          (capture_uploads.state = 'uploaded' OR capture_uploads.cancelled = 1)))
    ''');
    final intents = <CaptureIntent>[];
    for (final row in rows) {
      try {
        final intent = CaptureIntent.fromJson(
          jsonDecode(row['intent']! as String) as Map<String, dynamic>,
        );
        if (intent.reviewId != null) intents.add(intent);
      } catch (_) {
        // Damaged metadata and its original remain for manual recovery.
      }
    }
    return intents;
  }

  Future<void> markReviewCleanup(String captureId) async {
    await database.update(
      'captures',
      {'review_cleanup_done': 1},
      where: "id = ? AND review_decision IN ('confirmed','discarded')",
      whereArgs: [captureId],
    );
  }

  Future<void> queueUploads() => database.transaction((tx) async {
    await tx.update('capture_uploads', {
      'state': 'pending',
    }, where: "state = 'uploading'");
    final captures = await tx.query(
      'captures',
      where: "state = 'complete' AND intent IS NOT NULL AND image IS NOT NULL AND relative_path IS NOT NULL",
    );
    for (final capture in captures) {
      late final Map<String, dynamic> intent;
      try {
        intent =
            jsonDecode(capture['intent']! as String) as Map<String, dynamic>;
        if (CaptureIntent.fromJson(intent).id != capture['id']) {
          continue;
        }
        ImageFacts.fromJson(
          jsonDecode(capture['image']! as String) as Map<String, dynamic>,
        );
      } catch (_) {
        // Keep malformed rows and their originals for local recovery.
        continue;
      }
      final metadata = <String, dynamic>{
        'observationId': intent['id'],
        'name': intent['spotName'],
      };
      for (final key in [
        'capturedAt',
        'timezoneOffsetMinutes',
        'position',
        'settings',
        'heading',
        'tilt',
        'sensorStatus',
      ]) {
        metadata[key] = intent[key];
      }
      if (intent['kind'] == 'repeat') {
        for (final key in [
          'referenceObservationId',
          'spotPosition',
          'locationStatus',
        ]) {
          metadata[key] = intent[key];
        }
      }
      if (intent['kind'] != 'repeat' && intent['spotPosition'] != null) {
        metadata['spotPosition'] = intent['spotPosition'];
        metadata['spotPositionSelection'] = intent['spotPositionSelection'];
        if (intent['spotGps'] != null) metadata['spotGps'] = intent['spotGps'];
      }
      if (intent['kind'] != 'repeat' && intent['descriptionMarkdown'] != null) {
        metadata['descriptionMarkdown'] = intent['descriptionMarkdown'];
      }
      if (capture['upload_image'] != null) {
        try {
          final variant = UploadImage.fromJson(
            jsonDecode(capture['upload_image']! as String)
                as Map<String, dynamic>,
          );
          if (variant.relativePath != '${capture['id']}.upload.jpg') continue;
          metadata['image'] = variant.image.toJson();
        } catch (_) {
          continue;
        }
      } else {
        if (intent['uploadImagePolicy'] != null) continue;
        metadata['image'] = jsonDecode(capture['image']! as String);
      }
      await tx.insert('capture_uploads', {
        'capture_id': capture['id'],
        'metadata': jsonEncode(metadata),
        'state': 'pending',
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
    }
  });

  Future<void> updateUpload(
    String id,
    UploadState state, {
    String? error,
    UploadFailureKind? kind,
    bool retryable = false,
    String? receiptJson,
  }) async {
    final count = await database.update(
      'capture_uploads',
      {
        'state': state.name,
        'error': error,
        'kind': kind?.name,
        'retryable': retryable ? 1 : 0,
        'receipt': receiptJson,
      },
      where: "capture_id = ? AND state != 'uploaded' AND cancelled = 0",
      whereArgs: [id],
    );
    final existing = count == 0 ? (await get(id))?.upload : null;
    if (count == 0 &&
        existing?.state != UploadState.uploaded &&
        existing?.cancelled != true) {
      throw const CaptureFailure('The upload queue record is missing.');
    }
  }

  Future<void> cancelUpload(String id, {bool spotRemoved = false}) async {
    final count = await database.update(
      'capture_uploads',
      {
        'cancelled': 1,
        if (spotRemoved) 'kind': UploadFailureKind.spotRemoved.name,
        if (spotRemoved)
          'error': const CaptureUploadFailure(UploadFailureKind.spotRemoved)
              .message,
      },
      where: "capture_id = ? AND state != 'uploaded'",
      whereArgs: [id],
    );
    if (count == 0 && (await get(id))?.upload?.state != UploadState.uploaded) {
      throw const CaptureFailure('The upload queue record is missing.');
    }
  }

  Future<void> markPublished(
    String id,
    String previousReceipt,
    String updatedReceipt,
  ) async {
    await database.update(
      'capture_uploads',
      {'receipt': updatedReceipt},
      where: "capture_id = ? AND state = 'uploaded' AND receipt = ?",
      whereArgs: [id, previousReceipt],
    );
  }

  Future<void> rotateView(String id) => database.transaction((tx) async {
    final rows = await tx.query(
      'capture_views',
      where: 'capture_id = ?',
      whereArgs: [id],
    );
    final turns =
        ((rows.isEmpty ? 0 : rows.single['quarter_turns']! as int) + 3) % 4;
    if (rows.isEmpty) {
      await tx.insert('capture_views', {
        'capture_id': id,
        'quarter_turns': turns,
      });
    } else {
      await tx.update(
        'capture_views',
        {'quarter_turns': turns},
        where: 'capture_id = ?',
        whereArgs: [id],
      );
    }
  });

  Future<void> insertIntent(CaptureIntent intent) async {
    await database.insert('captures', {
      'id': intent.id,
      'intent': jsonEncode(intent.toJson()),
      'state': CaptureState.capturing.name,
      'review_decision': intent.reviewId == null ? null : 'pending',
    });
  }

  Future<void> insertRecovered(String id, String source) async {
    await database.insert('captures', {
      'id': id,
      'source_path': source,
      'state': CaptureState.saving.name,
    });
  }

  Future<void> recordSource(String id, String source) => _update(id, {
    'source_path': source,
    'state': CaptureState.saving.name,
    'error': null,
  });
  Future<void> recordImage(String id, ImageFacts image) => _update(id, {
    'image': jsonEncode(image.toJson()),
    'state': CaptureState.saving.name,
  });
  Future<void> recordUploadImage(String id, UploadImage image) =>
      _update(id, {'upload_image': jsonEncode(image.toJson())});
  Future<void> complete(String id, String relativePath) async {
    final record = await get(id);
    if (record?.image == null) {
      throw const CaptureFailure(
        'Image verification is incomplete. Retry save.',
      );
    }
    if (record!.intent?.uploadImagePolicy != null &&
        record.uploadImage == null) {
      throw const CaptureFailure('The upload image is not ready. Retry save.');
    }
    final decision = (await database.query(
      'captures',
      columns: ['review_decision'],
      where: 'id = ?',
      whereArgs: [id],
    )).single['review_decision'];
    final state = record.intent == null
        ? CaptureState.recovered
        : decision == 'pending'
        ? CaptureState.review
        : decision == 'discarded'
        ? CaptureState.discarded
        : record.intent!.awaitingLocation && record.intent!.spotLatitude == null
        ? CaptureState.awaitingLocation
        : CaptureState.complete;
    await _update(id, {
      'relative_path': relativePath,
      'state': state.name,
      'error': null,
    });
  }

  Future<void> confirmReview(String id) => database.transaction((tx) async {
    final rows = await tx.query(
      'captures',
      columns: ['intent', 'state', 'review_decision', 'image', 'relative_path'],
      where: 'id = ?',
      whereArgs: [id],
    );
    if (rows.length != 1 ||
        rows.single['review_decision'] != 'pending' ||
        rows.single['state'] != CaptureState.review.name ||
        rows.single['image'] == null ||
        rows.single['relative_path'] == null) {
      throw const CaptureFailure(
        'The photograph is not ready for review confirmation.',
      );
    }
    final intent = CaptureIntent.fromJson(
      jsonDecode(rows.single['intent']! as String) as Map<String, dynamic>,
    );
    await tx.update(
      'captures',
      {
        'review_decision': 'confirmed',
        'state': intent.awaitingLocation
            ? CaptureState.awaitingLocation.name
            : CaptureState.complete.name,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
  });

  Future<void> discardReview(String id) => database.transaction((tx) async {
    final rows = await tx.query(
      'captures',
      columns: ['state', 'review_decision'],
      where: 'id = ?',
      whereArgs: [id],
    );
    if (rows.length != 1 ||
        rows.single['review_decision'] != 'pending' ||
        rows.single['state'] != CaptureState.review.name) {
      throw const CaptureFailure('The photograph is not awaiting review.');
    }
    await tx.update(
      'captures',
      {'review_decision': 'discarded', 'state': CaptureState.discarded.name},
      where: 'id = ?',
      whereArgs: [id],
    );
  });

  Future<void> confirmSpotLocation(
    String id,
    double latitude,
    double longitude,
    String selection,
    CapturePosition? gps,
  ) => database.transaction((tx) async {
    if (!latitude.isFinite ||
        latitude.abs() > 90 ||
        !longitude.isFinite ||
        longitude.abs() > 180 ||
        !['accurateGps', 'userConfirmed'].contains(selection) ||
        (selection == 'accurateGps' &&
            (gps == null ||
                gps.latitude != latitude ||
                gps.longitude != longitude ||
                gps.accuracy > 25)) ||
        (selection == 'userConfirmed' && gps != null)) {
      throw const CaptureFailure('The chosen spot location is invalid.');
    }
    final rows = await tx.query(
      'captures',
      columns: ['intent', 'state', 'relative_path', 'image'],
      where: 'id = ?',
      whereArgs: [id],
    );
    if (rows.length != 1 ||
        rows.single['intent'] == null ||
        rows.single['image'] == null ||
        rows.single['relative_path'] == null) {
      throw const CaptureFailure(
        'The saved photograph is not ready for location.',
      );
    }
    final intent =
        jsonDecode(rows.single['intent']! as String) as Map<String, dynamic>;
    if (intent['kind'] == 'repeat' || intent['awaitingLocation'] != true) {
      throw const CaptureFailure(
        'This photograph does not need a spot location.',
      );
    }
    final chosen = {'latitude': latitude, 'longitude': longitude};
    if (rows.single['state'] == CaptureState.complete.name) {
      if (jsonEncode(intent['spotPosition']) == jsonEncode(chosen) &&
          intent['spotPositionSelection'] == selection &&
          jsonEncode(intent['spotGps']) == jsonEncode(gps?.toJson())) {
        return;
      }
      throw const CaptureFailure('This spot location was already confirmed.');
    }
    if (rows.single['state'] != CaptureState.awaitingLocation.name) {
      throw const CaptureFailure(
        'The saved photograph needs attention before location can be set.',
      );
    }
    if (gps != null) gps.validateReading(DateTime.now());
    intent['spotPosition'] = chosen;
    intent['spotPositionSelection'] = selection;
    if (gps != null) intent['spotGps'] = gps.toJson();
    await tx.update(
      'captures',
      {'intent': jsonEncode(intent), 'state': CaptureState.complete.name},
      where: 'id = ?',
      whereArgs: [id],
    );
  });

  Future<void> needsAttention(String id, String error) =>
      _update(id, {'state': CaptureState.attention.name, 'error': error});

  Future<void> _update(String id, Map<String, Object?> values) async {
    final updated = await database.update(
      'captures',
      values,
      where: 'id = ?',
      whereArgs: [id],
    );
    if (updated != 1) {
      throw const CaptureFailure('The saved capture record is missing.');
    }
  }

  CaptureRecord _read(Map<String, Object?> row) {
    try {
      final record = _readValid(row);
      if ((record.intent != null && record.intent!.id != record.id) ||
          (record.relativePath != null &&
              record.relativePath != '${record.id}.original') ||
          (record.uploadImage != null &&
              record.uploadImage!.relativePath != '${record.id}.upload.jpg')) {
        throw const FormatException('Capture identifiers do not match');
      }
      return record;
    } catch (_) {
      final id = row['id'] is String ? row['id']! as String : '';
      final relativePath = row['relative_path'] is String
          ? row['relative_path']! as String
          : null;
      return CaptureRecord(
        id: id,
        state: CaptureState.attention,
        sourcePath: row['source_path'] is String
            ? row['source_path']! as String
            : null,
        relativePath: isCaptureId(id) && relativePath == '$id.original'
            ? relativePath
            : null,
        error: 'Saved capture metadata is damaged. The original and database record were retained; check phone storage or recover this capture.',
        isCorrupt: true,
      );
    }
  }

  CaptureRecord _readValid(Map<String, Object?> row) => CaptureRecord(
    id: row['id']! as String,
    state: CaptureState.values.byName(row['state']! as String),
    intent: row['intent'] == null
        ? null
        : CaptureIntent.fromJson(
            jsonDecode(row['intent']! as String) as Map<String, dynamic>,
          ),
    sourcePath: row['source_path'] as String?,
    image: row['image'] == null
        ? null
        : ImageFacts.fromJson(
            jsonDecode(row['image']! as String) as Map<String, dynamic>,
          ),
    uploadImage: row['upload_image'] == null
        ? null
        : UploadImage.fromJson(
            jsonDecode(row['upload_image']! as String) as Map<String, dynamic>,
          ),
    relativePath: row['relative_path'] as String?,
    error: row['error'] as String?,
    viewQuarterTurns: row['view_quarter_turns']! as int,
    upload: row['upload_state'] == null
        ? null
        : CaptureUpload(
            state: UploadState.values.byName(row['upload_state']! as String),
            metadataJson: row['upload_metadata']! as String,
            error: row['upload_error'] as String?,
            kind: row['upload_kind'] == null
                ? null
                : UploadFailureKind.values.byName(
                    row['upload_kind']! as String,
                  ),
            retryable: row['upload_retryable'] == 1,
            receiptJson: row['upload_receipt'] as String?,
            cancelled: row['upload_cancelled'] == 1,
          ),
  );
}
