import 'dart:io';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:rewilding_app/access/project_access_api.dart';
import 'package:rewilding_app/captures/capture_library.dart';
import 'package:rewilding_app/captures/capture_location.dart';
import 'package:rewilding_app/captures/capture_record.dart';
import 'package:rewilding_app/map/project_map.dart';
import 'package:rewilding_app/projects/project_api.dart';
import 'package:rewilding_app/projects/project_controller.dart';
import 'package:rewilding_app/projects/project_screen.dart';
import 'package:rewilding_app/projects/project_store.dart';
import 'package:rewilding_app/spots/shared_spot.dart';
import 'package:rewilding_app/spots/shared_spots.dart';
import 'package:rewilding_app/spots/spot_cache.dart';
import 'package:rewilding_app/spots/spot_detail_screen.dart';

import '../access/test_secrets.dart';
import '../support/test_tile_provider.dart';
import 'fixtures.dart';
import 'shared_spots_test.dart' show FakeSpotApi;
import 'timeline_test_helpers.dart';

class IdleLocation extends CaptureLocation {
  @override
  Stream<CapturePosition> readings() => const Stream.empty();

  @override
  Future<CapturePosition> current() => throw UnimplementedError();

  @override
  Future<void> openSettings() async {}
}

void main() {
  sqfliteFfiInit();
  testWidgets(
    'markers use each project colour and preserve map state on refresh',
    (tester) async {
      final selected = <ScopedSpot>[];
      final spots = [
        ScopedSpot(meadow, PublishedSpot.fromJson(summary())),
        ScopedSpot(
          forest,
          PublishedSpot.fromJson(summary(latitude: 54.1, longitude: -2.1)),
        ),
      ];
      Widget view(List<ScopedSpot> markers) => MaterialApp(
        home: Scaffold(
          body: ProjectMap(
            spots: markers,
            colourFor: (id) =>
                id == meadow.installationId ? 0xff123456 : 0xff654321,
            onSelect: (group) => selected.addAll(group),
            createTileProvider: () => TestTileProvider(),
          ),
        ),
      );
      await tester.pumpWidget(view(spots));
      await tester.pumpAndSettle();
      expect(find.byType(MarkerLayer), findsOneWidget);
      final icons = tester.widgetList<Icon>(find.byIcon(Icons.location_on));
      expect(icons.map((i) => i.color).toSet(), {
        const Color(0xff123456),
        const Color(0xff654321),
      });
      final state = tester.state(find.byType(FlutterMap));
      await tester.tap(find.byTooltip('Old oak — Meadow'));
      expect(selected.single.project, meadow);
      await tester.pumpWidget(view(spots));
      await tester.pumpAndSettle();
      expect(tester.state(find.byType(FlutterMap)), same(state));
    },
  );
  testWidgets(
    'coincident spots offer all owners and open their reference detail',
    (tester) async {
      late Directory root;
      late ProjectStore store;
      late http.Client client;
      late ProjectController controller;
      late SharedSpots shared;
      late FakeSpotApi spotApi;
      late TestSecrets secrets;
      late CaptureLibrary captures;
      await tester.runAsync(() async {
        root = await Directory.systemTemp.createTemp('spot-widget-');
        store = await ProjectStore.open(
          databaseFactoryFfi,
          '${root.path}/projects.sqlite',
        );
        client = MockClient(
          (r) async => http.Response(
            r.url.host == 'meadow.example'
                ? jsonEncode(meadow.toJson())
                : jsonEncode(forest.toJson()),
            200,
          ),
        );
        controller = ProjectController(
          ProjectApi(client, allowLocalHttp: false),
          store,
        );
        await controller.load();
        await controller.connect(meadow.baseUrl);
        await controller.connect(forest.baseUrl);
        final cache = await SpotCache.open(
          databaseFactoryFfi,
          '${root.path}/spots.sqlite',
          Directory('${root.path}/references'),
        );
        spotApi = FakeSpotApi();
        shared = SharedSpots(
          openCache: () => Future.value(cache),
          api: spotApi,
        );
        await shared.updateProjects(controller.projects);
        secrets = TestSecrets();
        captures = CaptureLibrary(
          openRepository: () async => throw StateError('unavailable'),
          location: IdleLocation(),
        );
      });
      await tester.pumpWidget(
        MaterialApp(
          home: ProjectScreen(
            controller: controller,
            accessApi: ProjectAccessApi(
              ProjectApi(client, allowLocalHttp: false),
              client,
            ),
            administratorSecrets: secrets,
            captureLibrary: captures,
            sharedSpots: shared,
            createTileProvider: () => TestTileProvider(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('2 shared spots'), findsOneWidget);
      await tester.runAsync(() => controller.setEnabled(forest, false));
      await tester.pumpAndSettle();
      expect(find.text('1 shared spots'), findsOneWidget);
      expect(
        tester
            .widget<ProjectMap>(find.byType(ProjectMap))
            .spots
            .single
            .project
            .installationId,
        meadow.installationId,
      );
      expect(shared.spots, hasLength(2));
      spotApi.handler = (_) async =>
          throw const SpotReadFailure(SpotFailureKind.unavailable);
      await tester.runAsync(
        () => shared.refreshProject(
          controller.projects.firstWhere(
            (project) => project.installationId == meadow.installationId,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('needs attention'), findsOneWidget);
      await tester.runAsync(() => controller.setEnabled(forest, true));
      await tester.pumpAndSettle();
      expect(find.text('2 shared spots'), findsOneWidget);
      await tester.tap(find.byTooltip('2 spots at this location'));
      await tester.pumpAndSettle();
      expect(find.text('Meadow oak'), findsOneWidget);
      expect(find.text('Forest oak'), findsOneWidget);
      await tester.tap(find.text('Forest oak'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byType(SpotDetailScreen), findsOneWidget);
      expect(find.text('Forest'), findsOneWidget);
      expect(find.text('2 Nov 2026'), findsOneWidget);
      await waitForTimelineRefresh(tester);
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() async {
        await shared.close();
        await captures.close();
        controller.dispose();
        secrets.dispose();
        await store.database.close();
        await root.delete(recursive: true);
      });
    },
  );
  testWidgets(
    'reference failure keeps the spot page and shows one error card',
    (tester) async {
      final api = FakeSpotApi();
      final shared = SharedSpots(
        openCache: () async => throw const FileSystemException('full'),
        api: api,
      );
      await tester.runAsync(() => shared.updateProjects([meadow]));
      await tester.pumpWidget(
        MaterialApp(
          home: SpotDetailScreen(
            library: shared,
            selected: ScopedSpot(meadow, PublishedSpot.fromJson(summary())),
            colour: 0xff123456,
          ),
        ),
      );
      for (var i = 0; i < 8; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(find.text('Meadow'), findsOneWidget);
      expect(find.text('2 Nov 2026'), findsOneWidget);
      expect(find.text('Photo unavailable.'), findsOneWidget);
      expect(find.text('Retry reference'), findsNothing);
      expect(
        find.ancestor(
          of: find.text('Photo unavailable.'),
          matching: find.byType(Card),
        ),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(shared.close);
    },
  );
}
