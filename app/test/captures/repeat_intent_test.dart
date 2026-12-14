import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:rewilding_app/captures/capture_record.dart';
import 'package:rewilding_app/captures/capture_store.dart';

import 'fixtures.dart';

void main() {
  sqfliteFfiInit();
  test('repeat without GPS keeps fixed spot separate and survives reopen with immutable outbox', () async {
    final root = await Directory.systemTemp.createTemp('repeat-intent-');
    var store = await CaptureStore.open(
      databaseFactoryFfi,
      '${root.path}/captures.sqlite',
    );
    try {
      final original = intent();
      final repeated = CaptureIntent(
        id: original.id,
        spotId: original.spotId,
        projectId: original.projectId,
        projectName: original.projectName,
        baseUrl: original.baseUrl,
        spotName: original.spotName,
        capturedAt: original.capturedAt,
        timezoneOffsetMinutes: 0,
        position: null,
        settings: original.settings,
        cacheInventory: [],
        reference: CaptureReference(
          observationId: 'dddddddd-dddd-4ddd-8ddd-dddddddddddd',
          latitude: 54,
          longitude: -2,
        ),
      );
      await store.insertIntent(repeated);
      await store.recordImage(
        repeated.id,
        const ImageFacts(
          checksum: 'checksum',
          length: 99,
          mediaType: 'image/jpeg',
        ),
      );
      await store.complete(repeated.id, '${repeated.id}.original');
      await store.queueUploads();
      final raw = (await store.database.query('captures')).single['intent'];
      final metadata = (await store.get(repeated.id))!.upload!.metadataJson;
      await store.database.close();
      store = await CaptureStore.open(
        databaseFactoryFfi,
        '${root.path}/captures.sqlite',
      );
      await store.queueUploads();
      final saved = (await store.get(repeated.id))!;
      expect(saved.intent!.isRepeat, isTrue);
      expect(saved.intent!.position, isNull);
      expect(saved.intent!.reference!.latitude, 54);
      expect(saved.intent!.spotId, original.spotId);
      expect(saved.upload!.metadataJson, metadata);
      final manifest = jsonDecode(metadata) as Map;
      expect(manifest['position'], isNull);
      expect(manifest['locationStatus'], 'unavailable');
      expect(manifest['spotPosition'], {'latitude': 54.0, 'longitude': -2.0});
      expect(
        manifest['referenceObservationId'],
        repeated.reference!.observationId,
      );
      expect(manifest.containsKey('cacheInventory'), isFalse);
      expect((await store.database.query('captures')).single['intent'], raw);
    } finally {
      await store.database.close();
      await root.delete(recursive: true);
    }
  });
  test(
    'old first intent has identical JSON and cannot omit required location',
    () {
      final first = intent();
      final raw = first.toJson();
      expect(raw.containsKey('kind'), isFalse);
      expect(CaptureIntent.fromJson(raw).toJson(), raw);
      expect(
        () => CaptureIntent.fromJson({...raw, 'position': null}),
        throwsA(isA<CaptureFailure>()),
      );
      expect(
        () => CaptureIntent.fromJson({...raw, 'kind': 'unknown'}),
        throwsA(isA<CaptureFailure>()),
      );
    },
  );
}
