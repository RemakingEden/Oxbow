import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:rewilding_app/spots/published_observation.dart';
import 'package:rewilding_app/spots/shared_spot.dart';
import 'package:rewilding_app/spots/shared_spots.dart';
import 'package:rewilding_app/spots/spot_cache.dart';
import 'package:rewilding_app/spots/observation_screen.dart';

import 'fixtures.dart';
import 'history_fixtures.dart';
import 'history_service_test.dart' show HistoryApi;
import '../captures/capture_screen_test.dart' show waitFor;

void main() {
  sqfliteFfiInit();
  late Directory root;
  late SharedSpots shared;
  late HistoryApi api;
  late ScopedSpot selected;
  late List<PublishedObservation> rows;
  late List<int> bytes;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('history-widget-');
    bytes = File('test/fixtures/reference.jpg').readAsBytesSync();
    final image = {
      'checksum': sha256.convert(bytes).toString(),
      'length': bytes.length,
      'mediaType': 'image/jpeg',
    };
    api = HistoryApi()
      ..handler = (_) async => [
        PublishedSpot.fromJson({...summary(), 'image': image}),
      ];
    rows = [
      PublishedObservation.fromJson({...observation(), 'image': image}),
      PublishedObservation.fromJson({
        ...observation(id: repeatId, at: '2026-11-03T12:00:00Z'),
        'image': image,
      }),
    ];
    api.historyHandler = () async => rows;
    api.imageHandler = () async => bytes;
    shared = SharedSpots(
      openCache: () => SpotCache.open(
        databaseFactoryFfi,
        '${root.path}/spots.sqlite',
        Directory('${root.path}/references'),
      ),
      api: api,
    );
    await shared.updateProjects([meadow]);
    selected = shared.spots.single;
  });
  tearDown(() async {
    await shared.close();
    await root.delete(recursive: true);
  });
  testWidgets('original failure exposes retry in observation viewer', (
    tester,
  ) async {
    await tester.runAsync(() => shared.refreshHistory(selected));
    api.imageHandler = () async =>
        throw const SpotReadFailure(SpotFailureKind.unavailable);
    await tester.pumpWidget(
      MaterialApp(
        home: ObservationScreen(
          library: shared,
          selected: selected,
          observation: rows.last,
        ),
      ),
    );
    await waitFor(tester, find.text('Retry photograph'));
    api.imageHandler = () async => bytes;
    await tester.tap(find.text('Retry photograph'));
    await waitFor(
      tester,
      find.text('Photograph saved on this phone for offline viewing.'),
    );
    await tester.pumpWidget(const SizedBox());
  });
}
