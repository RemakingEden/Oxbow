import 'dart:io';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:rewilding_app/access/project_access_api.dart';
import 'package:rewilding_app/projects/project_api.dart';
import 'package:rewilding_app/captures/capture_library.dart';
import 'package:rewilding_app/captures/capture_repository.dart';
import 'package:rewilding_app/captures/capture_store.dart';
import 'package:rewilding_app/captures/capture_files.dart';
import 'package:rewilding_app/captures/capture_screen.dart';
import 'package:rewilding_app/captures/capture_record.dart';
import 'package:rewilding_app/captures/capture_upload.dart';
import 'package:rewilding_app/spots/spot_api.dart';
import 'package:rewilding_app/spots/spot_description.dart';
import 'package:rewilding_app/spots/shared_spot.dart';
import 'package:rewilding_app/spots/shared_spots.dart';
import 'package:rewilding_app/spots/spot_cache.dart';
import 'package:rewilding_app/spots/spot_detail_screen.dart';
import 'package:rewilding_app/spots/removed_spot.dart';
import 'package:rewilding_app/spots/stabilisation_status.dart';
import 'package:rewilding_app/projects/project.dart';

import '../captures/capture_screen_test.dart'
    show TestCamera, TestLocation, waitFor;
import '../captures/capture_uploads_test.dart' show FakeUploadApi;
import 'fixtures.dart';
import '../access/test_secrets.dart';

import 'package:rewilding_app/spots/published_observation.dart';

class EntryApi implements SpotApi {
  RemovedSpot? removed;
  int retryAfterSeconds = 0;
  bool blocked = false;
  @override
  Future<int> captureAvailability(
    Project project,
    String spotId, {
    String? administratorSecret,
  }) async {
    if (blocked) {
      throw const SpotReadFailure(SpotFailureKind.contributorBlocked);
    }
    return retryAfterSeconds;
  }

  @override
  Future<List<RemovedSpot>> removedSpots(
    Project project,
    String secret,
  ) async => [?removed];
  @override
  Future<RemovedSpot> markRemoved(
    Project project,
    String spotId,
    String secret,
  ) async {
    removed = RemovedSpot.fromJson({
      ...summary(),
      'recycledAt': '2026-12-10T12:00:00.000Z',
      'purgeAfter': '2027-01-09T12:00:00.000Z',
    });
    return removed!;
  }

  @override
  Future<void> restore(Project project, String spotId, String secret) async {
    removed = null;
  }

  @override
  Future<void> permanentlyRemove(
    Project project,
    String spotId,
    String secret,
  ) async {
    removed = null;
  }

  @override
  void setAdministratorSecret(Project project, String? secret) {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
  @override
  Future<({List<int> bytes, String checksum})> displayImage(
    Project project,
    PublishedObservation observation,
  ) async => throw const SpotReadFailure(SpotFailureKind.unsupported);
  @override
  Future<SpotDescription> description(Project project, String spotId) async =>
      const SpotDescription(markdown: '', revision: 0);
  @override
  Future<SpotDescription> updateDescription(
    Project project,
    String spotId,
    SpotDescription current,
    String markdown,
    String secret,
  ) async =>
      SpotDescription(markdown: markdown, revision: current.revision + 1);

  bool includeHistory = false;
  bool repeatDeleted = false;
  bool failHistory = false;
  StabilisationStatus status = StabilisationStatus.disabled;
  final bytes = File('test/fixtures/reference.jpg').readAsBytesSync();
  @override
  Future<List<PublishedSpot>> list(Project project) async => [
    PublishedSpot.fromJson({
      ...summary(),
      'image': {
        'checksum': sha256.convert(bytes).toString(),
        'length': bytes.length,
        'mediaType': 'image/jpeg',
      },
    }),
  ];
  @override
  Future<List<int>> reference(Project project, PublishedSpot spot) async =>
      bytes;
  @override
  Future<List<PublishedObservation>> history(
    Project project,
    PublishedSpot spot,
  ) async {
    if (failHistory) throw const SpotReadFailure(SpotFailureKind.unavailable);
    return includeHistory
        ? [
            for (final id in [
              '22222222-2222-4222-8222-222222222222',
              if (!repeatDeleted) '33333333-3333-4333-8333-333333333333',
            ])
              PublishedObservation.fromJson({
                'observationId': id,
                'capturedAt': id.startsWith('2')
                    ? summary()['capturedAt']
                    : '2027-11-03T12:00:00Z',
                'receivedAt': '2027-11-03T12:00:00Z',
                'image': {
                  'checksum': sha256.convert(bytes).toString(),
                  'length': bytes.length,
                  'mediaType': 'image/jpeg',
                },
              }),
          ]
        : [];
  }

  @override
  Future<void> deletePhotograph(
    Project project,
    String spotId,
    String observationId,
    String secret,
  ) async {
    expect(observationId, '33333333-3333-4333-8333-333333333333');
    repeatDeleted = true;
  }

  @override
  Future<List<int>> image(
    Project project,
    PublishedObservation observation,
  ) async => includeHistory
      ? bytes
      : throw const SpotReadFailure(SpotFailureKind.unavailable);
  @override
  Future<StabilisationStatus> stabilisation(
    Project project,
    PublishedSpot spot,
  ) async => status;
  @override
  Future<List<int>> stabilisedImage(
    Project project,
    PublishedObservation observation,
    String method,
    MethodStatus status,
  ) async => throw const SpotReadFailure(SpotFailureKind.unsupported);
  @override
  void close() {}
}

void main() {
  sqfliteFfiInit();
  late Directory root;
  late SharedSpots shared;
  late CaptureLibrary captures;
  late EntryApi api;
  late FakeUploadApi uploadApi;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('repeat-entry-');
    final cache = await Directory('${root.path}/cache').create();
    api = EntryApi();
    shared = SharedSpots(
      openCache: () => SpotCache.open(
        databaseFactoryFfi,
        '${root.path}/spots.sqlite',
        Directory('${root.path}/references'),
      ),
      api: api,
    );
    await shared.updateProjects([meadow]);
    await shared.reference(shared.spots.single);
    final repository = CaptureRepository(
      await CaptureStore.open(
        databaseFactoryFfi,
        '${root.path}/captures.sqlite',
      ),
      CaptureFiles(Directory('${root.path}/originals'), cache),
    );
    uploadApi = FakeUploadApi()
      ..handler = (_) async =>
          throw const CaptureUploadFailure(UploadFailureKind.network);
    captures = CaptureLibrary(
      openRepository: () => Future.value(repository),
      createCamera: () => TestCamera(File('${cache.path}/CAP.jpg')),
      location: TestLocation(),
      uploadApi: uploadApi,
    );
    await captures.open();
  });
  testWidgets('existing spot shows Retry and Cancel for a failed repeat', (
    tester,
  ) async {
    final selected = shared.spots.single;
    api.status = const StabilisationStatus(
      methods: ['sift_similarity'],
      defaultMethod: 'sift_similarity',
      observations: {},
    );
    final recordIntent = CaptureIntent(
      id: '44444444-4444-4444-8444-444444444444',
      spotId: selected.spot.spotId,
      projectId: meadow.installationId,
      projectName: meadow.name,
      baseUrl: meadow.baseUrl,
      spotName: selected.spot.name,
      capturedAt: DateTime.utc(2026, 12, 2),
      timezoneOffsetMinutes: 0,
      position: null,
      settings: const CaptureSettings(
        cameraName: 'rear',
        orientation: CaptureOrientation.portraitUp,
      ),
      cacheInventory: const [],
      reference: CaptureReference(
        observationId: selected.spot.observationId,
        latitude: selected.spot.latitude,
        longitude: selected.spot.longitude,
      ),
    );
    await tester.runAsync(() async {
      final source = await File('${root.path}/cache/repeat.jpg')
          .writeAsBytes(File('test/fixtures/reference.jpg').readAsBytesSync());
      await captures.repository!.prepare(recordIntent);
      await captures.repository!.save(recordIntent.id, source.path);
      await captures.uploads!.sync();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: SpotDetailScreen(
          library: shared,
          selected: selected,
          colour: 0xff123456,
          captureLibrary: captures,
        ),
      ),
    );
    await waitFor(tester, find.text('2 of 2 photos'));
    expect(
      tester
          .widget<Slider>(find.byKey(const ValueKey('photo-timeline-slider')))
          .value,
      1,
    );
    expect(find.text('Image upload failed'), findsOneWidget);
    final failureCard = find.ancestor(
      of: find.text('Image upload failed'),
      matching: find.byType(Card),
    );
    expect(failureCard, findsOneWidget);
    expect(
      tester.widget<Card>(failureCard).color,
      Theme.of(tester.element(failureCard)).colorScheme.errorContainer,
    );
    expect(
      find.text(const CaptureUploadFailure(UploadFailureKind.network).message),
      findsOneWidget,
    );
    expect(find.text('Retry'), findsOneWidget);
    expect(find.text('Cancel'), findsOneWidget);
    expect(find.byKey(const ValueKey('stabilisation-method')), findsNothing);
    tester
        .widget<Slider>(find.byKey(const ValueKey('photo-timeline-slider')))
        .onChanged!(0);
    await tester.pump();
    await waitFor(tester, find.byKey(const ValueKey('stabilisation-method')));
    await waitFor(tester, find.byKey(const ValueKey('timeline-earlier-image')));
    expect(find.text('Retry'), findsNothing);
    expect(find.text('Cancel'), findsNothing);
    tester
        .widget<Slider>(find.byKey(const ValueKey('photo-timeline-slider')))
        .onChanged!(1);
    await tester.pump();
    expect(find.byKey(const ValueKey('stabilisation-method')), findsNothing);
    await tester.ensureVisible(find.text('Cancel'));
    await tester.pump();
    await tester.runAsync(() async {
      await tester.tap(find.text('Cancel'));
      final deadline = DateTime.now().add(const Duration(seconds: 2));
      while (captures.repository!.records.single.upload!.cancelled != true &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    });
    await tester.pump();
    expect(find.text('Image upload failed'), findsNothing);
    expect(find.text('Retry'), findsNothing);
    expect(
      await tester.runAsync(
        () => captures.repository!.files
            .file(captures.repository!.records.single.relativePath!)
            .exists(),
      ),
      isTrue,
    );
    expect(find.byType(SpotDetailScreen), findsOneWidget);
    await tester.runAsync(() => shared.refreshHistory(selected));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('opening a spot selects the first of multiple failed uploads', (
    tester,
  ) async {
    final selected = shared.spots.single;
    api.failHistory = true;
    await tester.runAsync(() async {
      for (final (id, day) in [
        ('44444444-4444-4444-8444-444444444444', 2),
        ('55555555-5555-4555-8555-555555555555', 3),
      ]) {
        final intent = CaptureIntent(
          id: id,
          spotId: selected.spot.spotId,
          projectId: meadow.installationId,
          projectName: meadow.name,
          baseUrl: meadow.baseUrl,
          spotName: selected.spot.name,
          capturedAt: DateTime.utc(2026, 12, day),
          timezoneOffsetMinutes: 0,
          position: null,
          settings: const CaptureSettings(
            cameraName: 'rear',
            orientation: CaptureOrientation.portraitUp,
          ),
          cacheInventory: const [],
          reference: CaptureReference(
            observationId: selected.spot.observationId,
            latitude: selected.spot.latitude,
            longitude: selected.spot.longitude,
          ),
        );
        final source = await File(
          '${root.path}/cache/$id.jpg',
        ).writeAsBytes(File('test/fixtures/reference.jpg').readAsBytesSync());
        await captures.repository!.prepare(intent);
        await captures.repository!.save(id, source.path);
        await captures.uploads!.sync();
      }
    });
    await tester.pumpWidget(
      MaterialApp(
        home: SpotDetailScreen(
          library: shared,
          selected: selected,
          colour: 0xff123456,
          captureLibrary: captures,
        ),
      ),
    );
    await waitFor(tester, find.text('2 of 3 photos'));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pump();
    expect(
      tester
          .widget<Slider>(find.byKey(const ValueKey('photo-timeline-slider')))
          .value,
      1,
    );
    expect(find.text('Image upload failed'), findsOneWidget);
    expect(find.textContaining('Could not refresh timeline'), findsNothing);
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('empty history can show the reference with similarity enabled', (
    tester,
  ) async {
    api.status = const StabilisationStatus(
      methods: ['sift_similarity'],
      defaultMethod: 'sift_similarity',
      observations: {},
    );
    await tester.pumpWidget(
      MaterialApp(
        home: SpotDetailScreen(
          library: shared,
          selected: shared.spots.single,
          colour: 0xff123456,
          captureLibrary: captures,
        ),
      ),
    );
    await waitFor(tester, find.byKey(const ValueKey('stabilisation-method')));
    await waitFor(tester, find.byKey(const ValueKey('reference-photo-image')));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
  tearDown(() async {
    await shared.close();
    await captures.close();
    await root.delete(recursive: true);
  });
  testWidgets(
    'visitor opens repeat capture on an administrator-only spot without a project chooser',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: SpotDetailScreen(
            library: shared,
            selected: shared.spots.single,
            colour: 0xff123456,
            captureLibrary: captures,
          ),
        ),
      );
      final takePhoto = find.byTooltip('Take another photo');
      await waitFor(tester, takePhoto);
      await tester.runAsync(() async {
        await tester.tap(takePhoto);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();
      expect(find.byType(CaptureScreen), findsOneWidget);
      expect(find.byKey(const ValueKey('spot-name')), findsNothing);
      expect(find.text('Choose a project'), findsNothing);
      expect(find.text('Administrator access'), findsNothing);
      await waitFor(tester, find.byKey(const ValueKey('live-camera')));
      expect(find.text('Open camera'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'a blocked installation sees support details before the camera opens',
    (tester) async {
      api.blocked = true;
      await tester.pumpWidget(
        MaterialApp(
          home: SpotDetailScreen(
            library: shared,
            selected: shared.spots.single,
            colour: 0xff123456,
            captureLibrary: captures,
          ),
        ),
      );
      final takePhoto = find.byTooltip('Take another photo');
      await waitFor(tester, takePhoto);
      await tester.runAsync(() => tester.tap(takePhoto));
      await waitFor(tester, find.textContaining('support@oxbowapp.io'));
      expect(find.textContaining('blocked from taking photos'), findsOneWidget);
      expect(find.byType(CaptureScreen), findsNothing);
      expect(find.textContaining('sift similarity'), findsNothing);
      await tester.tap(find.text('OK'));
      await tester.pump(const Duration(milliseconds: 300));

      // The dialog animation can finish before the timeline's SQLite write.
      final loading = find.byKey(const ValueKey('timeline-preload-progress'));
      for (var i = 0; i < 200 && loading.evaluate().isNotEmpty; i++) {
        const step = Duration(milliseconds: 10);
        await tester.runAsync(() => Future<void>.delayed(step));
        await tester.pump(step);
      }
      expect(loading, findsNothing);
      expect(find.byType(CaptureScreen), findsNothing);
    },
  );
  testWidgets('cooldown shows a dialog before the camera opens', (
    tester,
  ) async {
    api.retryAfterSeconds = 3540;
    await tester.pumpWidget(
      MaterialApp(
        home: SpotDetailScreen(
          library: shared,
          selected: shared.spots.single,
          colour: 0xff123456,
          captureLibrary: captures,
        ),
      ),
    );
    final takePhoto = find.byTooltip('Take another photo');
    await waitFor(tester, takePhoto);
    await tester.runAsync(() => tester.tap(takePhoto));
    await waitFor(tester, find.text('A little time between photos'));
    expect(find.text('A little time between photos'), findsOneWidget);
    expect(
      find.text(
        'This project spaces out photos at each spot to keep the timeline useful and avoid too many uploads at once. You can take another photo here in about 59 minutes.',
      ),
      findsOneWidget,
    );
    expect(find.byType(CaptureScreen), findsNothing);
    await tester.tap(find.text('OK'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(CaptureScreen), findsNothing);
  });
  testWidgets(
    'scrubbing to the latest photograph keeps repeat capture anchored to the original',
    (tester) async {
      api.includeHistory = true;
      await tester.pumpWidget(
        MaterialApp(
          home: SpotDetailScreen(
            library: shared,
            selected: shared.spots.single,
            colour: 0xff123456,
            captureLibrary: captures,
          ),
        ),
      );
      final slider = find.byKey(const ValueKey('photo-timeline-slider'));
      await waitFor(
        tester,
        find.byWidgetPredicate(
          (widget) =>
              widget is Slider &&
              widget.key == const ValueKey('photo-timeline-slider') &&
              widget.onChanged != null,
        ),
      );
      await tester.runAsync(() async {
        tester.widget<Slider>(slider).onChanged!(1);
      });
      await waitFor(
        tester,
        find.byKey(const ValueKey('timeline-earlier-image')),
      );
      final takePhoto = find.byTooltip('Take another photo');
      await tester.ensureVisible(takePhoto);
      await tester.pump();
      await tester.runAsync(() => tester.tap(takePhoto));
      await waitFor(tester, find.byType(CaptureScreen));
      final target = tester
          .widget<CaptureScreen>(find.byType(CaptureScreen))
          .repeatTarget!;
      expect(
        target.reference.observationId,
        '22222222-2222-4222-8222-222222222222',
      );
      expect(
        target.file.path,
        contains('22222222-2222-4222-8222-222222222222'),
      );
      expect(target.project.installationId, meadow.installationId);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'administrator confirms deletion and restoration from the spot page',
    (tester) async {
      final secrets = TestSecrets();
      await secrets.write(meadow, 'a' * 64);
      final client = MockClient((request) async {
        if (request.url.path.endsWith('/project')) {
          return http.Response(jsonEncode(meadow.toJson()), 200);
        }
        return http.Response(
          jsonEncode({
            'installationId': meadow.installationId,
            'isAdministrator': true,
            'canCreateSpots': true,
          }),
          200,
        );
      });
      final access = ProjectAccessApi(
        ProjectApi(client, allowLocalHttp: false),
        client,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => SpotDetailScreen(
                      library: shared,
                      selected:
                          shared.removedSpots.firstOrNull ??
                          shared.spots.single,
                      colour: 0xff123456,
                      administratorSecrets: secrets,
                      accessApi: access,
                      captureLibrary: captures,
                    ),
                  ),
                ),
                child: const Text('Open map spot'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open map spot'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await waitFor(tester, find.byKey(const ValueKey('delete-spot')));
      await tester.tap(find.byKey(const ValueKey('delete-spot')));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Delete this spot?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('This spot is being deleted'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('delete-spot')));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('Delete spot').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.runAsync(() async {
        for (
          var attempt = 0;
          attempt < 100 && shared.removedSpots.isEmpty;
          attempt++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      expect(find.text('This spot is being deleted'), findsNothing);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(SpotDetailScreen), findsNothing);
      expect(find.text('This spot is being deleted'), findsNothing);
      expect(shared.removedSpots, hasLength(1));
      await tester.tap(find.text('Open map spot'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await waitFor(tester, find.text('This spot is being deleted'));
      expect(find.byKey(const ValueKey('delete-spot')), findsNothing);
      await tester.tap(find.text('Restore'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Restore this spot?'), findsOneWidget);
      await tester.runAsync(() async {
        await tester.tap(find.text('Restore').last);
        await Future<void>.delayed(const Duration(milliseconds: 150));
      });
      await waitFor(tester, find.byKey(const ValueKey('delete-spot')));
      expect(find.text('This spot is being deleted'), findsNothing);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets('administrator confirms permanent deletion of a later photo', (
    tester,
  ) async {
    api.includeHistory = true;
    final secrets = TestSecrets();
    await secrets.write(meadow, 'a' * 64);
    final client = MockClient((request) async {
      if (request.url.path.endsWith('/project')) {
        return http.Response(jsonEncode(meadow.toJson()), 200);
      }
      return http.Response(
        jsonEncode({
          'installationId': meadow.installationId,
          'isAdministrator': true,
          'canCreateSpots': true,
        }),
        200,
      );
    });
    final access = ProjectAccessApi(
      ProjectApi(client, allowLocalHttp: false),
      client,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: SpotDetailScreen(
          library: shared,
          selected: shared.spots.single,
          colour: 0xff123456,
          administratorSecrets: secrets,
          accessApi: access,
          captureLibrary: captures,
        ),
      ),
    );
    await waitFor(tester, find.byKey(const ValueKey('delete-spot')));
    await waitFor(
      tester,
      find.byWidgetPredicate(
        (widget) =>
            widget is Slider &&
            widget.key == const ValueKey('photo-timeline-slider') &&
            widget.onChanged != null,
      ),
    );
    expect(find.byKey(const ValueKey('delete-spot-photo')), findsNothing);
    tester
        .widget<Slider>(find.byKey(const ValueKey('photo-timeline-slider')))
        .onChanged!(1);
    await waitFor(tester, find.byKey(const ValueKey('delete-spot-photo')));
    await tester.tap(find.byKey(const ValueKey('delete-spot-photo')));
    await tester.pump();
    expect(find.text('Permanently delete this photo?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pump();
    expect(api.repeatDeleted, isFalse);
    await tester.tap(find.byKey(const ValueKey('delete-spot-photo')));
    await tester.pump();
    await tester.runAsync(() => tester.tap(find.text('Delete permanently')));
    await waitFor(tester, find.text('1 of 1 photos'));
    await tester.runAsync(() => shared.refreshHistory(shared.spots.single));
    await tester.pump();
    expect(api.repeatDeleted, isTrue);
    expect(find.byKey(const ValueKey('delete-spot-photo')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
