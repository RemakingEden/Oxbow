import 'dart:io';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:rewilding_app/captures/capture_record.dart';
import 'package:rewilding_app/captures/capture_store.dart';
import 'package:rewilding_app/captures/capture_upload.dart';

import 'fixtures.dart';

void main() {
  sqfliteFfiInit();
  final now = DateTime.utc(2026, 11, 1, 12);
  test('accepts fresh GPS at 25 metres and rejects unusable readings', () {
    position(now, accuracy: 25).validate(now);
    for (final p in [
      position(now, accuracy: 25.01),
      position(now, accuracy: -1),
      position(now, accuracy: double.nan),
      position(now, latitude: 91),
      position(now, longitude: double.infinity),
      position(now.subtract(const Duration(seconds: 31))),
      position(now.add(const Duration(seconds: 30))),
    ]) {
      expect(() => p.validate(now), throwsA(isA<CaptureFailure>()));
    }
  });
  test(
    'destinations and both orientations survive native database reopen',
    () async {
      final dir = await Directory.systemTemp.createTemp('capture-store-');
      final path = '${dir.path}/captures.sqlite';
      var store = await CaptureStore.open(databaseFactoryFfi, path);
      try {
        await store.insertIntent(intent());
        await store.insertIntent(
          intent(
            id: '22222222-2222-4222-8222-222222222222',
            projectId: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
            baseUrl: 'https://forest.example',
            orientation: CaptureOrientation.landscapeLeft,
          ),
        );
        await store.database.close();
        store = await CaptureStore.open(databaseFactoryFfi, path);
        final rows = await store.list();
        expect(rows, hasLength(2));
        final meadow = (await store.get(
          '11111111-1111-4111-8111-111111111111',
        ))!;
        expect(meadow.intent!.baseUrl, 'https://meadow.example');
        expect(meadow.intent!.position!.accuracy, 5);
        expect(
          meadow.intent!.settings.orientation,
          CaptureOrientation.portraitUp,
        );
        final forest = (await store.get(
          '22222222-2222-4222-8222-222222222222',
        ))!;
        expect(
          forest.intent!.projectId,
          'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
        );
        expect(
          forest.intent!.settings.orientation,
          CaptureOrientation.landscapeLeft,
        );
        expect(forest.intent!.toJson()['heading'], isNull);
        expect(forest.intent!.toJson()['tilt'], isNull);
        expect(forest.intent!.toJson().toString(), isNot(contains('secret')));
      } finally {
        await store.database.close();
        await dir.delete(recursive: true);
      }
    },
  );
  test(
    'duplicate capture IDs cannot replace their original destination',
    () async {
      final store = await CaptureStore.open(
        databaseFactoryFfi,
        inMemoryDatabasePath,
      );
      try {
        await store.insertIntent(intent());
        await expectLater(
          store.insertIntent(intent(baseUrl: 'https://changed.example')),
          throwsA(isA<DatabaseException>()),
        );
        expect(
          (await store.list()).single.intent!.baseUrl,
          'https://meadow.example',
        );
      } finally {
        await store.database.close();
      }
    },
  );
  test(
    'review stays out of upload queue until confirmed and discard stays local',
    () async {
      final store = await CaptureStore.open(
        databaseFactoryFfi,
        inMemoryDatabasePath,
      );
      const reviewId = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd';
      const discardedId = '22222222-2222-4222-8222-222222222222';
      const discardedReviewId = 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee';
      const image = ImageFacts(
        checksum: 'a',
        length: 9,
        mediaType: 'image/jpeg',
      );
      try {
        await store.insertIntent(intent(reviewId: reviewId));
        await store.recordImage(intent().id, image);
        await store.complete(intent().id, '${intent().id}.original');
        expect((await store.get(intent().id))!.state, CaptureState.review);
        await store.queueUploads();
        expect((await store.get(intent().id))!.upload, isNull);
        await store.confirmReview(intent().id);
        await store.queueUploads();
        expect((await store.get(intent().id))!.state, CaptureState.complete);
        expect((await store.get(intent().id))!.upload, isNotNull);

        await store.insertIntent(
          intent(id: discardedId, reviewId: discardedReviewId),
        );
        await store.recordImage(discardedId, image);
        await store.complete(discardedId, '$discardedId.original');
        await store.discardReview(discardedId);
        await store.queueUploads();
        expect((await store.get(discardedId))!.state, CaptureState.discarded);
        expect((await store.get(discardedId))!.upload, isNull);
        expect(
          (await store.pendingReviewCleanup()).map((item) => item.reviewId),
          [discardedReviewId],
        );
        await store.updateUpload(
          intent().id,
          UploadState.uploaded,
          receiptJson: '{}',
        );
        expect(
          (await store.pendingReviewCleanup()).map((item) => item.reviewId),
          containsAll([reviewId, discardedReviewId]),
        );
        await store.markReviewCleanup(intent().id);
        expect(
          (await store.pendingReviewCleanup()).map((item) => item.reviewId),
          [discardedReviewId],
        );
      } finally {
        await store.database.close();
      }
    },
  );
  test('cancelled confirmed capture queues staged review cleanup', () async {
    final store = await CaptureStore.open(
      databaseFactoryFfi,
      inMemoryDatabasePath,
    );
    const reviewId = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd';
    try {
      await store.insertIntent(intent(reviewId: reviewId));
      await store.recordImage(
        intent().id,
        const ImageFacts(checksum: 'a', length: 9, mediaType: 'image/jpeg'),
      );
      await store.complete(intent().id, '${intent().id}.original');
      await store.confirmReview(intent().id);
      await store.queueUploads();
      await store.cancelUpload(intent().id);
      expect(
        (await store.pendingReviewCleanup()).map((item) => item.reviewId),
        [reviewId],
      );
    } finally {
      await store.database.close();
    }
  });
  test('version1 upgrade preserves capture facts and adds separate view preferences', () async {
    final dir = await Directory.systemTemp.createTemp('capture-upgrade-');
    final path = '${dir.path}/legacy.sqlite';
    final old = await databaseFactoryFfi.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (db, _) => db.execute(
          'CREATE TABLE captures (id TEXT PRIMARY KEY, intent TEXT, state TEXT NOT NULL, source_path TEXT UNIQUE, image TEXT, relative_path TEXT, error TEXT)',
        ),
      ),
    );
    final legacyIntent = intent().toJson();
    (legacyIntent['settings']! as Map<String, Object?>).remove(
      'orientationSource',
    );
    await old.insert('captures', {
      'id': intent().id,
      'intent': jsonEncode(legacyIntent),
      'state': 'capturing',
    });
    await old.close();
    final store = await CaptureStore.open(databaseFactoryFfi, path);
    try {
      expect((await store.list()).single.viewQuarterTurns, 0);
      await store.rotateView(intent().id);
      expect((await store.list()).single.viewQuarterTurns, 3);
      expect((await store.list()).single.intent!.toJson(), intent().toJson());
      expect(
        (await store.database.query('captures')).single['intent'],
        jsonEncode(legacyIntent),
      );
    } finally {
      await store.database.close();
      await dir.delete(recursive: true);
    }
  });
}
