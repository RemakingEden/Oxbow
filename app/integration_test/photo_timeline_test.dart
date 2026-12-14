import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:rewilding_app/spots/published_observation.dart';
import 'package:rewilding_app/spots/shared_spots.dart';
import 'package:rewilding_app/spots/spot_cache.dart';
import 'package:rewilding_app/spots/spot_detail_screen.dart';

import '../test/spots/fixtures.dart' show meadow;
import '../test/spots/history_fixtures.dart' show observation, repeatId;
import '../test/spots/spot_photo_timeline_test.dart' show TimelineApi;

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'manual timeline blends, retains history and reopens cached photos offline',
    (tester) async {
      final support = await getApplicationSupportDirectory();
      final root = await support.createTemp('photo-timeline-');
      final evidence = await Directory(
        '${support.path}/photo-timeline-evidence',
      ).create();
      final api = TimelineApi(
        base64Decode(
          '/9j/2wBDAAEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQH/wAALCAABAAEBAREA/8QAJgABAAAAAAAAAAAAAAAAAAAAABABAAAAAAAAAAAAAAAAAAAAAP/aAAgBAQAAPwA//9k=',
        ),
      );
      const lastId = '44444444-4444-4444-8444-444444444444';
      api.rows = [
        PublishedObservation.fromJson({
          ...observation(),
          'image': api.imageFacts,
        }),
        PublishedObservation.fromJson({
          ...observation(id: repeatId, at: '2026-11-03T12:00:00Z'),
          'image': api.imageFacts,
        }),
        PublishedObservation.fromJson({
          ...observation(id: lastId, at: '2027-11-03T12:00:00Z'),
          'image': api.imageFacts,
        }),
      ];
      final cache = await SpotCache.open(
        databaseFactory,
        '${root.path}/spots.sqlite',
        Directory('${root.path}/originals'),
      );
      final shared = SharedSpots(openCache: () async => cache, api: api);
      await shared.updateProjects([meadow]);
      final selected = shared.spots.single;
      final slider = find.byKey(const ValueKey('photo-timeline-slider'));
      Future<void> waitFor(Finder finder) async {
        final end = DateTime.now().add(const Duration(seconds: 15));
        while (finder.evaluate().isEmpty && DateTime.now().isBefore(end)) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(finder, findsWidgets);
      }

      Future<void> screenshot(String name) async {
        await tester.pump(const Duration(milliseconds: 200));
        await tester.pumpAndSettle();
        await File('${evidence.path}/$name.png')
            .writeAsBytes(await binding.takeScreenshot(name));
      }

      Future<void> show(double value) async {
        tester.widget<Slider>(slider).onChanged!(value);
        await waitFor(find.byKey(const ValueKey('timeline-earlier-image')));
        await tester.ensureVisible(slider);
        await tester.pumpAndSettle();
      }

      Widget page(Key key) => MaterialApp(
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff365c3b)),
          useMaterial3: true,
        ),
        home: SpotDetailScreen(
          key: key,
          library: shared,
          selected: selected,
          colour: 0xff0072b2,
        ),
      );
      try {
        await tester.pumpWidget(page(const ValueKey('online')));
        await waitFor(slider);
        await waitFor(find.byKey(const ValueKey('timeline-earlier-image')));
        await tester.pumpAndSettle();
        await binding.convertFlutterSurfaceToImage();
        await tester.ensureVisible(slider);
        await tester.pumpAndSettle();
        expect(tester.widget<Slider>(slider).max, 2);
        await screenshot('timeline-start');
        await show(.5);
        expect(
          tester
              .widget<Opacity>(find.byKey(const ValueKey('timeline-blend')))
              .opacity,
          .5,
        );
        final dates = tester
            .widget<Semantics>(find.byKey(const ValueKey('timeline-dates')))
            .properties
            .label!;
        expect(dates, contains('2026-11-02'));
        expect(dates, contains('2026-11-03'));
        await screenshot('timeline-blend');
        await show(2);
        expect(
          tester
              .widget<Semantics>(find.byKey(const ValueKey('timeline-dates')))
              .properties
              .label,
          contains('2027-11-03'),
        );
        await screenshot('timeline-end');
        await SystemChrome.setPreferredOrientations([
          DeviceOrientation.landscapeLeft,
        ]);
        await tester.pumpAndSettle();
        await tester.ensureVisible(slider);
        await tester.pumpAndSettle();
        expect(slider.hitTestable(), findsOneWidget);
        await screenshot('timeline-landscape');
        await SystemChrome.setPreferredOrientations([
          DeviceOrientation.portraitUp,
        ]);
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('About this spot'));
        expect(find.text('Photo history'), findsNothing);
        await screenshot('timeline-about');
        final reads = api.imageReads.length;
        api.offline = true;
        await tester.pumpWidget(page(const ValueKey('offline')));
        await waitFor(find.text('Retry timeline'));
        await show(.5);
        await show(2);
        expect(api.imageReads.length, reads);
        await screenshot('timeline-offline');
        expect(tester.takeException(), isNull);
      } finally {
        await SystemChrome.setPreferredOrientations([]);
        await tester.pumpWidget(const SizedBox());
        await shared.close();
        await root.delete(recursive: true);
      }
    },
    skip: !const bool.fromEnvironment('RUN_TIMELINE_SMOKE'),
  );
}
