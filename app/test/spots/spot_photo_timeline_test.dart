import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:rewilding_app/projects/project.dart';
import 'package:rewilding_app/projects/project_store.dart';
import 'package:rewilding_app/community/community.dart';
import 'package:rewilding_app/community/community_scope.dart';
import 'package:rewilding_app/community/reports.dart';
import 'package:rewilding_app/captures/capture_library.dart';
import 'package:rewilding_app/captures/capture_repository.dart';
import 'package:rewilding_app/captures/capture_store.dart';
import 'package:rewilding_app/captures/capture_files.dart';
import 'package:rewilding_app/captures/capture_screen.dart';
import 'package:rewilding_app/spots/spot_photo_timeline.dart';
import 'package:rewilding_app/spots/observation_screen.dart' show photoTime;
import 'package:rewilding_app/spots/published_observation.dart';
import 'package:rewilding_app/spots/shared_spot.dart';
import 'package:rewilding_app/spots/shared_spots.dart';
import 'package:rewilding_app/spots/spot_api.dart';
import 'package:rewilding_app/spots/spot_description.dart';
import 'package:rewilding_app/spots/spot_cache.dart';
import 'package:rewilding_app/spots/spot_detail_screen.dart';
import 'package:rewilding_app/spots/stabilisation_status.dart';

import '../captures/capture_screen_test.dart' show waitFor;
import 'fixtures.dart';
import 'history_fixtures.dart';
import 'timeline_test_helpers.dart';

// Keep disk work in the setup zone so it can finish during teardown,
// after the widget test stops pumping its fake clock.
class _TimelineSpots extends SharedSpots {
  _TimelineSpots({
    required super.openCache,
    required super.api,
    required super.prewarmReferences,
  });
  final _ioZone = Zone.current;

  @override
  Future<File> reference(ScopedSpot selected) {
    // Forward errors in the caller's zone, where the widget handles them.
    final result = Completer<File>();
    _ioZone.run(
      () => super
          .reference(selected)
          .then(result.complete, onError: result.completeError),
    );
    return result.future;
  }
}

class TimelineApi implements SpotApi {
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
  Future<SpotDescription> description(Project project, String spotId) async {
    if (offline) throw const SpotReadFailure(SpotFailureKind.unavailable);
    return const SpotDescription(markdown: '', revision: 0);
  }

  @override
  Future<SpotDescription> updateDescription(
    Project project,
    String spotId,
    SpotDescription current,
    String markdown,
    String secret,
  ) async =>
      SpotDescription(markdown: markdown, revision: current.revision + 1);

  TimelineApi(this.bytes);
  final List<int> bytes;
  late List<PublishedObservation> rows;
  final imageReads = <String>[];
  final stabilisedReads = <String>[];
  final stabilisedGates = <String, Completer<List<int>>>{};
  StabilisationStatus status = StabilisationStatus.disabled;
  final imagePayloads = <String, List<int>>{};
  final imageGates = <String, Completer<List<int>>>{};
  Completer<List<PublishedObservation>>? historyGate;
  Completer<List<int>>? referenceGate;
  bool offline = false;
  bool failReference = false;
  final failedImageIds = <String>{};
  int active = 0, peak = 0;
  Map<String, Object> get imageFacts => {
    'checksum': sha256.convert(bytes).toString(),
    'length': bytes.length,
    'mediaType': 'image/jpeg',
  };
  PublishedSpot get spot =>
      PublishedSpot.fromJson({...summary(), 'image': imageFacts});
  @override
  Future<List<PublishedSpot>> list(Project project) async => [spot];
  @override
  Future<List<int>> reference(Project project, PublishedSpot spot) async {
    if (offline || failReference) {
      throw const SpotReadFailure(SpotFailureKind.unavailable);
    }
    return referenceGate?.future ?? bytes;
  }

  @override
  Future<List<PublishedObservation>> history(
    Project project,
    PublishedSpot spot,
  ) async {
    if (offline) throw const SpotReadFailure(SpotFailureKind.unavailable);
    return historyGate?.future ?? rows;
  }

  @override
  Future<List<int>> image(
    Project project,
    PublishedObservation observation,
  ) async {
    imageReads.add(observation.observationId);
    active++;
    if (active > peak) peak = active;
    try {
      if (offline || failedImageIds.contains(observation.observationId)) {
        throw const SpotReadFailure(SpotFailureKind.unavailable);
      }
      return await (imageGates[observation.observationId]?.future ??
          Future.value(imagePayloads[observation.observationId] ?? bytes));
    } finally {
      active--;
    }
  }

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
  ) async {
    stabilisedReads.add(observation.observationId);
    return stabilisedGates[observation.observationId]?.future ?? bytes;
  }

  @override
  void close() {}
}

void main() {
  sqfliteFfiInit();
  late Directory root;
  late TimelineApi api;
  late SharedSpots shared;
  late ScopedSpot selected;
  late SpotCache cache;
  const thirdId = '44444444-4444-4444-8444-444444444444';
  setUp(() async {
    root = await Directory.systemTemp.createTemp('photo-timeline-');
    api = TimelineApi(File('test/fixtures/reference.jpg').readAsBytesSync());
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
        ...observation(id: thirdId, at: '2027-11-03T12:00:00Z'),
        'image': api.imageFacts,
      }),
    ];
    cache = await SpotCache.open(
      databaseFactoryFfi,
      '${root.path}/spots.sqlite',
      Directory('${root.path}/originals'),
    );
    shared = _TimelineSpots(
      openCache: () async => cache,
      api: api,
      prewarmReferences: false,
    );
    await shared.updateProjects([meadow]);
    selected = shared.spots.single;
  });
  tearDown(() async {
    for (final gate in api.imageGates.values) {
      if (!gate.isCompleted) gate.complete(api.bytes);
    }
    for (final gate in api.stabilisedGates.values) {
      if (!gate.isCompleted) gate.complete(api.bytes);
    }
    if (api.historyGate != null && !api.historyGate!.isCompleted) {
      api.historyGate!.complete(api.rows);
    }
    if (api.referenceGate != null && !api.referenceGate!.isCompleted) {
      api.referenceGate!.complete(api.bytes);
    }
    await shared.close();
    await root.delete(recursive: true);
  });
  Future<void> mount(WidgetTester tester, {CaptureLibrary? captures}) async {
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
    await waitFor(tester, find.byKey(const ValueKey('photo-timeline-slider')));
    await waitFor(tester, find.byType(RefreshIndicator));
  }

  Future<void> refreshTimeline(WidgetTester tester) async {
    await tester.runAsync(
      () => tester
          .widget<RefreshIndicator>(find.byType(RefreshIndicator))
          .onRefresh(),
    );
    await tester.pump();
  }

  Future<void> waitForPhotoRead(
    WidgetTester tester,
    String observationId,
  ) async {
    for (var attempt = 0; attempt < 1000; attempt++) {
      await tester.pump();
      if (api.imageReads.contains(observationId)) return;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    expect(api.imageReads, contains(observationId));
  }

  Future<void> waitForNavigationReady(WidgetTester tester) async {
    await waitFor(
      tester,
      find.byWidgetPredicate(
        (widget) =>
            widget is Slider &&
            widget.key == const ValueKey('photo-timeline-slider') &&
            widget.onChanged != null,
      ),
    );
  }

  Future<void> scrub(WidgetTester tester, double value) async {
    await waitForNavigationReady(tester);
    await tester.runAsync(() async {
      tester
          .widget<Slider>(find.byKey(const ValueKey('photo-timeline-slider')))
          .onChanged!(value);
    });
    final laterTime = photoTime(api.rows[value.ceil()].capturedAt);
    final visiblePhoto = value == value.floor()
        ? find.byKey(const ValueKey('timeline-earlier-image'))
        : find.byKey(const ValueKey('timeline-blend'));
    await waitFor(
      tester,
      find.byWidgetPredicate(
        (widget) =>
            widget is Semantics &&
            widget.key == const ValueKey('timeline-dates') &&
            widget.properties.label!.contains(laterTime) &&
            widget.properties.label!.startsWith(
              value == value.floor() ? 'Captured:' : 'Blend:',
            ) &&
            (visiblePhoto.evaluate().isNotEmpty ||
                find
                    .byKey(const ValueKey('masked-alignment-blend'))
                    .evaluate()
                    .isNotEmpty),
      ),
    );
  }

  Future<void> removeCachedRepeat(WidgetTester tester) async {
    final file = await tester.runAsync(
      () => cache.cachedImage(selected.project, api.rows[1]),
    );
    expect(file, isNotNull);
    await tester.runAsync(() => file!.delete());
  }

  String timelineDate(WidgetTester tester) => tester
      .widget<Semantics>(find.byKey(const ValueKey('timeline-dates')))
      .properties
      .label!;

  Future<void> mountCommunity(
    WidgetTester tester, {
    List<String>? deleted,
  }) async {
    final store = await tester.runAsync(
      () => ProjectStore.open(databaseFactoryFfi, inMemoryDatabasePath),
    );
    addTearDown(() => store!.database.close());
    final community = await tester.runAsync(
      () => Community.open(store!.database),
    );

    await tester.pumpWidget(
      CommunityScope(
        community: community!,
        spots: shared,
        child: MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: SpotPhotoTimeline(
                library: shared,
                selected: selected,
                onDeletePhoto: (row) => deleted?.add(row.observationId),
              ),
            ),
          ),
        ),
      ),
    );
    await waitForNavigationReady(tester);
  }

  testWidgets(
    'hiding a user filters matching photos and hiding the last one clears the slider',
    (tester) async {
      for (final index in [1, 2]) {
        api.rows[index] = PublishedObservation.fromJson({
          ...api.rows[index].toJson(),
          'contributorId': 'a' * 64,
        });
      }
      await mountCommunity(tester);
      tester.widget<Slider>(find.byType(Slider)).onChanged!(0.75);
      await waitFor(tester, find.byKey(const ValueKey('timeline-blend')));
      await tester.tap(find.byTooltip('Photo options'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Hide user'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Hide'));
      await waitFor(tester, find.text('User hidden.'));
      await waitFor(tester, find.byType(PhotoMenu));
      expect(tester.widget<PhotoMenu>(find.byType(PhotoMenu)).id, referenceId);
      expect(find.text('1 of 1 photos'), findsOneWidget);
      await tester.tap(find.byTooltip('Photo options'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Hide photo'));
      await waitFor(tester, find.text('No visible photos'));
      expect(find.byType(Slider), findsNothing);
      expect(find.byType(PhotoMenu), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('menu follows the dominant photo but delete excludes blends', (
    tester,
  ) async {
    final menu = find.byType(PhotoMenu);
    final deleted = <String>[];
    await mountCommunity(tester, deleted: deleted);
    final delete = find.byTooltip('Delete this photo');
    expect(delete, findsNothing);
    await waitFor(tester, menu);
    expect(tester.widget<PhotoMenu>(menu).id, selected.spot.observationId);
    final dots = find.byIcon(Icons.more_vert);
    final position = tester.getCenter(dots);
    await removeCachedRepeat(tester);
    final gate = api.imageGates[repeatId] = Completer<List<int>>();
    void select(double index) =>
        tester.widget<Slider>(find.byType(Slider)).onChanged!(index);
    select(1);
    await tester.pump();
    expect(delete, findsNothing);
    expect(tester.getCenter(dots), position);
    await tester.tap(dots);
    await tester.pump();
    expect(find.text('Report photo'), findsNothing);
    gate.complete(api.bytes);
    await waitFor(tester, delete);
    expect(tester.getCenter(dots), position);
    final action = tester
        .widget<IconButton>(find.byKey(const ValueKey('delete-spot-photo')))
        .onPressed!;
    expect(tester.widget<PhotoMenu>(menu).id, repeatId);
    select(2);
    action();
    expect(deleted, [repeatId]);
    select(1.5);
    await tester.pump();
    expect(delete, findsNothing);
    await waitFor(tester, find.byKey(const ValueKey('timeline-blend')));
    expect(delete, findsNothing);
    expect(tester.widget<PhotoMenu>(menu).id, repeatId);
    expect(find.text('2 of 3 photos'), findsOneWidget);
    expect(tester.getCenter(dots), position);
    select(1.51);
    await tester.pump();
    expect(tester.widget<PhotoMenu>(menu).id, thirdId);
    expect(delete, findsNothing);
    expect(find.text('3 of 3 photos'), findsOneWidget);
    select(1.49);
    await tester.pump();
    expect(tester.widget<PhotoMenu>(menu).id, repeatId);
    await tester.tap(find.byKey(const ValueKey('timeline-open-fullscreen')));
    await tester.pumpAndSettle();
    await waitFor(tester, menu);
    expect(tester.widget<PhotoMenu>(menu).id, repeatId);
    tester
        .widget<Slider>(find.byKey(const ValueKey('fullscreen-photo-slider')))
        .onChanged!(1.75);
    await tester.pump();
    expect(tester.widget<PhotoMenu>(menu).id, thirdId);
    await tester.tap(find.byTooltip('Close fullscreen'));
    await tester.pumpAndSettle();
    select(2);
    await waitFor(tester, delete);
    tester
        .widget<IconButton>(find.byKey(const ValueKey('delete-spot-photo')))
        .onPressed!();
    expect(deleted, [repeatId, thirdId]);
    expect(tester.widget<PhotoMenu>(menu).id, thirdId);
    await tester.tap(find.byKey(const ValueKey('timeline-open-fullscreen')));
    await tester.pumpAndSettle();
    await waitFor(tester, menu);
    await tester.tap(find.byTooltip('Photo options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Hide photo'));
    await waitFor(tester, find.text('Photo hidden.'));
    await waitFor(tester, menu);
    expect(tester.widget<PhotoMenu>(menu).id, repeatId);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await waitFor(tester, menu);
    expect(tester.widget<PhotoMenu>(menu).id, repeatId);
    expect(find.text('2 of 2 photos'), findsOneWidget);
    expect(tester.widget<Slider>(find.byType(Slider)).max, 1);
    select(0);
    await tester.pump();
    await waitFor(tester, menu);
    await removeCachedRepeat(tester);
    api.failedImageIds.add(repeatId);
    select(1);
    await waitFor(tester, find.text('Retry photographs'));
    expect(menu, findsNothing);
    expect(delete, findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  test('ready-only rows keep the reference and ready repeats', () {
    final status = StabilisationStatus(
      methods: const ['sift_similarity'],
      defaultMethod: 'sift_similarity',
      observations: {
        repeatId: {
          'sift_similarity': MethodStatus(
            state: 'ready',
            version: 1,
            generation: 1,
            checksum: sha256.convert(api.bytes).toString(),
          ),
        },
        thirdId: const {
          'sift_similarity': MethodStatus(
            state: 'processing',
            version: 1,
            generation: 1,
          ),
        },
      },
    );
    expect(
      visibleTimelineRows(
        api.rows,
        referenceId: selected.spot.observationId,
        method: 'sift_similarity',
        status: status,
        onlyReady: true,
      ).map((row) => row.observationId),
      [selected.spot.observationId, repeatId],
    );
    expect(
      visibleTimelineRows(
        api.rows,
        referenceId: selected.spot.observationId,
        method: 'original',
        status: status,
        onlyReady: true,
      ),
      api.rows,
    );
  });

  testWidgets(
    'ready-only switch hides unready photos and Original restores all',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      api.status = StabilisationStatus(
        methods: const ['sift_similarity'],
        defaultMethod: 'sift_similarity',
        observations: {
          repeatId: {
            'sift_similarity': MethodStatus(
              state: 'ready',
              version: 1,
              generation: 1,
              checksum: sha256.convert(api.bytes).toString(),
            ),
          },
        },
      );
      await mount(tester);
      await waitFor(
        tester,
        find.byKey(const ValueKey('only-stabilised-photos')),
      );
      expect(find.text('1 of 3 photos'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('only-stabilised-photos')));
      await tester.pump();
      expect(find.text('1 of 2 photos'), findsOneWidget);
      expect(
        find.text(
          'Photos without a ready stabilised version are hidden from the slider.',
        ),
        findsNothing,
      );
      tester
          .widget<DropdownButton<String>>(
            find.byKey(const ValueKey('stabilisation-method')),
          )
          .onChanged!('original');
      await tester.pump();
      expect(find.text('1 of 3 photos'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('only-stabilised-photos')),
        findsNothing,
      );
      tester
          .widget<DropdownButton<String>>(
            find.byKey(const ValueKey('stabilisation-method')),
          )
          .onChanged!('sift_similarity');
      await tester.pump();
      expect(find.text('1 of 2 photos'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await mount(tester);
      await waitFor(tester, find.text('1 of 2 photos'));
      expect(
        tester
            .widget<SwitchListTile>(
              find.byKey(const ValueKey('only-stabilised-photos')),
            )
            .value,
        isTrue,
      );
    },
  );

  testWidgets('project default filters until an unready repeat becomes ready', (
    tester,
  ) async {
    const alignedProject = Project(
      installationId: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
      name: 'Meadow',
      baseUrl: 'https://meadow.example',
      allowVisitorSpotCreation: false,
      tileUrl: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
      attribution: 'OSM',
      stabilisation: StabilisationConfiguration(
        enabled: true,
        methods: ['sift_similarity'],
        defaultMethod: 'sift_similarity',
        showOnlyReadyDefault: true,
      ),
    );
    selected = ScopedSpot(alignedProject, selected.spot);
    api.status = StabilisationStatus(
      methods: const ['sift_similarity'],
      defaultMethod: 'sift_similarity',
      observations: {
        repeatId: {
          'sift_similarity': MethodStatus(
            state: 'ready',
            version: 1,
            generation: 1,
            checksum: sha256.convert(api.bytes).toString(),
          ),
        },
      },
    );
    await mount(tester);
    await waitFor(tester, find.text('1 of 2 photos'));
    expect(
      tester
          .widget<SwitchListTile>(
            find.byKey(const ValueKey('only-stabilised-photos')),
          )
          .value,
      isTrue,
    );
    final readyStatus = StabilisationStatus(
      methods: const ['sift_similarity'],
      defaultMethod: 'sift_similarity',
      observations: {
        ...api.status.observations,
        thirdId: {
          'sift_similarity': MethodStatus(
            state: 'ready',
            version: 1,
            generation: 1,
            checksum: sha256.convert(api.bytes).toString(),
          ),
        },
      },
    );
    expect(
      visibleTimelineRows(
        api.rows,
        referenceId: selected.spot.observationId,
        method: 'sift_similarity',
        status: readyStatus,
        onlyReady: true,
      ),
      api.rows,
    );
  });

  testWidgets('spot page keeps the photo, timeline and about card together', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await mount(
      tester,
      captures: CaptureLibrary(
        openRepository: () async => throw StateError('unused'),
      ),
    );
    await waitFor(
      tester,
      find.byKey(const ValueKey('timeline-open-fullscreen')),
    );
    await waitFor(tester, find.byTooltip('Take another photo'));
    await waitFor(tester, find.byKey(const ValueKey('timeline-earlier-image')));
    final photo = tester.getRect(
      find.byKey(const ValueKey('timeline-open-fullscreen')),
    );
    expect(photo.width / photo.height, closeTo(1, .01));
    final camera = tester.getRect(find.byTooltip('Take another photo'));
    expect(camera.top, greaterThanOrEqualTo(photo.bottom));
    expect(camera.right, lessThanOrEqualTo(photo.right));
    expect(
      tester.getTopLeft(find.text('1 of 3 photos')).dx,
      lessThan(camera.left),
    );
    expect(find.text('Photo history'), findsNothing);
    expect(find.text('Photo timeline'), findsNothing);
    expect(find.textContaining('Tap to compare photos'), findsNothing);
    expect(find.text('2 Nov 2026'), findsOneWidget);
    expect(find.textContaining('Reference ·'), findsNothing);
    expect(find.text('Reference photo'), findsNothing);
    expect(find.byTooltip('Refresh timeline'), findsNothing);
    expect(find.byTooltip('Photo alignment options'), findsNothing);
    expect(find.text('Earlier'), findsNothing);
    expect(find.text('Later'), findsNothing);
    await waitForNavigationReady(tester);
    final previous = find.byTooltip('Previous photograph');
    final next = find.byTooltip('Next photograph');
    expect(previous, findsOneWidget);
    expect(next, findsOneWidget);
    expect(photo.contains(tester.getCenter(previous)), isTrue);
    expect(photo.contains(tester.getCenter(next)), isTrue);
    expect(
      tester
          .widget<IconButton>(
            find.ancestor(of: previous, matching: find.byType(IconButton)),
          )
          .onPressed,
      isNull,
    );
    await tester.tap(next);
    await waitFor(tester, find.text('2 of 3 photos'));
    expect(find.byKey(const ValueKey('fullscreen-photo-viewer')), findsNothing);
    await tester.tapAt(photo.center);
    await waitFor(
      tester,
      find.byKey(const ValueKey('fullscreen-photo-viewer')),
    );
    expect(find.text('About this spot'), findsOneWidget);
    expect(tester.getTopLeft(find.text('About this spot')).dy, lessThan(844));
  });

  testWidgets(
    'spot photo has a manual equally spaced timeline with dates and retained history',
    (tester) async {
      await mount(tester);
      await waitFor(
        tester,
        find.byKey(const ValueKey('timeline-earlier-image')),
      );
      final photoRect = tester.getRect(
        find.byKey(const ValueKey('timeline-open-fullscreen')),
      );
      final slider = tester.widget<Slider>(
        find.byKey(const ValueKey('photo-timeline-slider')),
      );
      expect(slider.max, 2);
      expect(slider.value, 0);
      expect(find.text('Photo history'), findsNothing);
      expect(find.byIcon(Icons.play_arrow), findsNothing);
      expect(find.text('2 Nov 2026'), findsOneWidget);
      expect(
        tester
            .widget<Image>(find.byKey(const ValueKey('timeline-earlier-image')))
            .fit,
        BoxFit.contain,
      );
      await scrub(tester, .5);
      expect(find.text('2 Nov 2026 → 3 Nov 2026'), findsOneWidget);
      expect(
        tester
            .widget<Image>(find.byKey(const ValueKey('timeline-later-image')))
            .fit,
        BoxFit.contain,
      );
      expect(
        tester
            .widget<Opacity>(find.byKey(const ValueKey('timeline-blend')))
            .opacity,
        .5,
      );
      final dates = timelineDate(tester);
      expect(dates, contains('2026-11-02'));
      expect(dates, contains('2026-11-03'));
      await scrub(tester, 2);
      expect(
        tester.getRect(find.byKey(const ValueKey('timeline-open-fullscreen'))),
        photoRect,
      );
      expect(find.text('3 Nov 2027'), findsOneWidget);
      final lastDates = timelineDate(tester);
      expect(lastDates, contains('2027-11-03'));
      expect(lastDates, isNot(contains('2026-11-03')));
      expect(api.peak, lessThanOrEqualTo(2));
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets('timeline preloads every photograph before it is selected', (
    tester,
  ) async {
    await mount(tester);
    await waitFor(tester, find.byKey(const ValueKey('timeline-earlier-image')));
    await waitForPhotoRead(tester, thirdId);
    expect(api.imageReads.toSet(), {repeatId, thirdId});
    expect(
      tester
          .widget<Slider>(find.byKey(const ValueKey('photo-timeline-slider')))
          .value,
      0,
    );
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('remaining photos begin downloading together', (tester) async {
    final second = Completer<List<int>>();
    final third = Completer<List<int>>();
    api.imageGates[repeatId] = second;
    api.imageGates[thirdId] = third;

    await mount(tester);
    await waitForPhotoRead(tester, repeatId);
    await waitForPhotoRead(tester, thirdId);
    expect(api.peak, 2);

    second.complete(api.bytes);
    third.complete(api.bytes);
    await waitFor(tester, find.byKey(const ValueKey('timeline-earlier-image')));
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets(
    'new spot keeps the displayed photo and disables navigation while the next photo downloads',
    (tester) async {
      final lastPhoto = Completer<List<int>>();
      api.imageGates[thirdId] = lastPhoto;
      await mount(tester);
      await waitFor(
        tester,
        find.byKey(const ValueKey('timeline-earlier-image')),
      );
      await waitForPhotoRead(tester, thirdId);

      expect(
        find.byKey(const ValueKey('timeline-preload-progress')),
        findsOneWidget,
      );
      expect(
        find.text(
          'Getting photos ready. A large project can take up to a minute the first time; opening them later should be quicker.',
        ),
        findsOneWidget,
      );
      expect(
        tester
            .widget<Slider>(find.byKey(const ValueKey('photo-timeline-slider')))
            .onChanged,
        isNull,
      );
      expect(
        tester
            .widget<IconButton>(
              find.byWidgetPredicate(
                (widget) =>
                    widget is IconButton && widget.tooltip == 'Next photograph',
              ),
            )
            .onPressed,
        isNull,
      );
      expect(
        find.byKey(const ValueKey('timeline-earlier-image')),
        findsOneWidget,
      );
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);

      lastPhoto.complete(api.bytes);
      await waitFor(
        tester,
        find.byWidgetPredicate(
          (widget) =>
              widget is Slider &&
              widget.key == const ValueKey('photo-timeline-slider') &&
              widget.onChanged != null &&
              find
                  .byKey(const ValueKey('timeline-preload-progress'))
                  .evaluate()
                  .isEmpty,
        ),
      );
      expect(
        tester
            .widget<IconButton>(
              find.byWidgetPredicate(
                (widget) =>
                    widget is IconButton && widget.tooltip == 'Next photograph',
              ),
            )
            .onPressed,
        isNotNull,
      );
      expect(
        find.textContaining('A large project can take up to a minute'),
        findsNothing,
      );
      await scrub(tester, 2);
      await waitFor(tester, find.text('3 of 3 photos'));
      expect(
        find.byKey(const ValueKey('timeline-earlier-image')),
        findsOneWidget,
      );
    },
  );
  testWidgets('fullscreen controls preserve zoom while moving through photos', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await mount(tester);
    await waitFor(tester, find.byKey(const ValueKey('timeline-earlier-image')));
    await tester.tap(find.byKey(const ValueKey('timeline-open-fullscreen')));
    await waitFor(tester, find.byKey(const ValueKey('fullscreen-photo-zoom')));
    await tester.pump(const Duration(milliseconds: 400));
    await waitFor(tester, find.byKey(const ValueKey('timeline-earlier-image')));

    final viewer = tester.widget<InteractiveViewer>(
      find.byKey(const ValueKey('fullscreen-photo-zoom')),
    );
    expect(
      tester.getSize(find.byKey(const ValueKey('fullscreen-photo-viewer'))),
      const Size(400, 900),
    );
    final photoCenter = tester.getCenter(
      find.byKey(const ValueKey('fullscreen-photo-zoom')),
    );
    await tester.tapAt(photoCenter);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(photoCenter);
    await tester.pump(const Duration(milliseconds: 100));
    final zoomScale = viewer.transformationController!.value
        .getMaxScaleOnAxis();
    expect(zoomScale, greaterThan(1));
    await tester.tap(find.byTooltip('Next photograph'));
    await waitFor(tester, find.textContaining('Photo 2 of 3'));
    expect(
      viewer.transformationController!.value.getMaxScaleOnAxis(),
      zoomScale,
    );

    await tester.drag(
      find.byKey(const ValueKey('fullscreen-photo-slider')),
      const Offset(50, 0),
    );
    await waitFor(tester, find.textContaining('Photos 2–3 of 3'));
    await waitFor(tester, find.byKey(const ValueKey('timeline-later-image')));
    final selectedValue = tester
        .widget<Slider>(find.byKey(const ValueKey('fullscreen-photo-slider')))
        .value;
    expect(selectedValue, greaterThan(1));
    expect(selectedValue, lessThan(2));
    expect(
      viewer.transformationController!.value.getMaxScaleOnAxis(),
      zoomScale,
    );
    tester.view.physicalSize = const Size(900, 400);
    await tester.pump();
    expect(
      tester.getSize(find.byKey(const ValueKey('fullscreen-photo-viewer'))),
      const Size(900, 400),
    );
    expect(
      viewer.transformationController!.value.getMaxScaleOnAxis(),
      zoomScale,
    );
    expect(
      find.byKey(const ValueKey('fullscreen-photo-slider')).hitTestable(),
      findsOneWidget,
    );
    await tester.tap(find.byTooltip('Close fullscreen'));
    await waitFor(tester, find.byKey(const ValueKey('photo-timeline-slider')));
    expect(
      tester
          .widget<Slider>(find.byKey(const ValueKey('photo-timeline-slider')))
          .value,
      selectedValue,
    );
    await waitFor(tester, find.byKey(const ValueKey('timeline-later-image')));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('reference photograph opens fullscreen without photo history', (
    tester,
  ) async {
    api.rows = [];
    await tester.pumpWidget(
      MaterialApp(
        home: SpotDetailScreen(
          library: shared,
          selected: selected,
          colour: 0xff123456,
        ),
      ),
    );
    await waitFor(tester, find.byType(Image));
    await waitForTimelineRefresh(tester);
    await waitFor(
      tester,
      find.byKey(const ValueKey('timeline-open-fullscreen')),
    );
    await tester.tap(find.byKey(const ValueKey('timeline-open-fullscreen')));
    await waitFor(
      tester,
      find.byKey(const ValueKey('fullscreen-photo-viewer')),
    );
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Reference photograph'), findsOneWidget);
    expect(
      tester
          .widget<Slider>(find.byKey(const ValueKey('fullscreen-photo-slider')))
          .onChanged,
      isNull,
    );
    await tester.tap(find.byTooltip('Close fullscreen'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('timeline preloads the configured alignment previews', (
    tester,
  ) async {
    api.status = StabilisationStatus(
      methods: const ['sift_similarity'],
      defaultMethod: 'sift_similarity',
      observations: {
        repeatId: {
          'sift_similarity': MethodStatus(
            state: 'ready',
            version: 1,
            generation: 1,
            checksum: sha256.convert(api.bytes).toString(),
          ),
        },
      },
    );
    await mount(tester);
    await waitFor(
      tester,
      find.byWidgetPredicate((_) => api.stabilisedReads.contains(repeatId)),
    );
    expect(
      tester
          .widget<Slider>(find.byKey(const ValueKey('photo-timeline-slider')))
          .value,
      0,
    );
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets(
    'replacing a spot while its reference is pending reloads and rejects the old file',
    (tester) async {
      final old = Completer<List<int>>();
      api.referenceGate = old;
      await mount(tester);
      await tester.runAsync(() => shared.updateProjects([meadow, forest]));
      final next = shared.spots.singleWhere(
        (spot) => spot.project.installationId == forest.installationId,
      );
      api.referenceGate = null;
      await tester.pumpWidget(
        MaterialApp(
          home: SpotDetailScreen(
            library: shared,
            selected: next,
            colour: 0xff654321,
          ),
        ),
      );
      final loaded = find.byWidgetPredicate(
        (widget) => widget is SpotPhotoTimeline && widget.reference != null,
      );
      await waitFor(tester, loaded);
      final expected = await tester.runAsync(
        () => cache.cachedReference(next.project, next.spot),
      );
      expect(
        tester.widget<SpotPhotoTimeline>(loaded).reference!.path,
        expected!.path,
      );
      old.complete(api.bytes);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      expect(
        tester.widget<SpotPhotoTimeline>(loaded).reference!.path,
        expected.path,
      );
      await waitForTimelineRefresh(tester);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'replacing a spot cancels pending repeat setup before navigation',
    (tester) async {
      await tester.runAsync(() => shared.updateProjects([meadow, forest]));
      final next = shared.spots.singleWhere(
        (spot) => spot.project.installationId == forest.installationId,
      );
      final repository = await tester.runAsync(
        () async => CaptureRepository(
          await CaptureStore.open(
            databaseFactoryFfi,
            '${root.path}/captures.sqlite',
          ),
          CaptureFiles(
            Directory('${root.path}/captures'),
            await Directory('${root.path}/capture-cache').create(),
          ),
        ),
      );
      final gate = Completer<CaptureRepository>();
      final captures = CaptureLibrary(openRepository: () => gate.future);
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
      await waitFor(
        tester,
        find.byWidgetPredicate(
          (widget) => widget is SpotPhotoTimeline && widget.reference != null,
        ),
      );
      await waitFor(tester, find.byTooltip('Take another photo'));
      await waitFor(
        tester,
        find.byWidgetPredicate(
          (widget) => widget is FilledButton && widget.onPressed != null,
        ),
      );
      await tester.runAsync(
        () => tester.tap(find.byTooltip('Take another photo')),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: SpotDetailScreen(
            library: shared,
            selected: next,
            colour: 0xff654321,
            captureLibrary: captures,
          ),
        ),
      );
      gate.complete(repository!);
      await waitFor(
        tester,
        find.byKey(const ValueKey('timeline-earlier-image')),
      );
      await waitFor(tester, find.byType(RefreshIndicator));
      expect(find.byType(CaptureScreen), findsNothing);
      expect(find.text('Forest'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(captures.close);
    },
  );

  testWidgets('one photograph is viewable with a disabled slider', (
    tester,
  ) async {
    api.rows = api.rows.take(1).toList();
    await mount(tester);
    await waitFor(tester, find.byKey(const ValueKey('timeline-earlier-image')));
    expect(
      tester
          .widget<Slider>(find.byKey(const ValueKey('photo-timeline-slider')))
          .onChanged,
      isNull,
    );
    expect(find.text('1 of 1 photos'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('uncached spot shows one loading bar below its placeholder', (
    tester,
  ) async {
    final reference = Completer<List<int>>();
    final history = Completer<List<PublishedObservation>>();
    api.referenceGate = reference;
    api.historyGate = history;
    await tester.pumpWidget(
      MaterialApp(
        home: SpotDetailScreen(
          library: shared,
          selected: selected,
          colour: 0xff123456,
        ),
      ),
    );
    final placeholder = find.byKey(
      const ValueKey('uncached-photo-placeholder'),
    );
    expect(placeholder, findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    reference.complete(api.bytes);
    history.complete(api.rows);
    await waitFor(tester, find.byKey(const ValueKey('timeline-earlier-image')));
    expect(placeholder, findsNothing);
  });

  testWidgets('uncached offline spot keeps its photo layout and refreshes', (
    tester,
  ) async {
    final warmed = await tester.runAsync(() => shared.reference(selected));
    await tester.runAsync(() => warmed!.delete());
    api.offline = true;
    await tester.pumpWidget(
      MaterialApp(
        home: SpotDetailScreen(
          library: shared,
          selected: selected,
          colour: 0xff123456,
        ),
      ),
    );
    await waitFor(tester, find.text('Could not connect to this project.'));
    expect(
      find.byKey(const ValueKey('uncached-photo-placeholder')),
      findsOneWidget,
    );
    expect(find.text('Retry reference'), findsNothing);
    expect(find.text('Retry timeline'), findsNothing);
    expect(
      find.textContaining('No timeline photographs available'),
      findsNothing,
    );
    expect(
      find.ancestor(
        of: find.text('Could not connect to this project.'),
        matching: find.byType(Card),
      ),
      findsOneWidget,
    );
    api.offline = false;
    await refreshTimeline(tester);
    await waitFor(tester, find.byKey(const ValueKey('timeline-earlier-image')));
    expect(find.text('Could not connect to this project.'), findsNothing);
    await tester.scrollUntilVisible(find.text('About this spot'), 250);
    expect(find.text('About this spot'), findsOneWidget);
  });

  testWidgets('empty history keeps the reference photo and a compact label', (
    tester,
  ) async {
    api.rows = [];
    await tester.pumpWidget(
      MaterialApp(
        home: SpotDetailScreen(
          library: shared,
          selected: selected,
          colour: 0xff123456,
        ),
      ),
    );
    await waitFor(tester, find.byType(Image));
    await waitForTimelineRefresh(tester);
    expect(find.text('2 Nov 2026'), findsOneWidget);
    expect(
      tester
          .widget<Image>(find.byKey(const ValueKey('reference-photo-image')))
          .fit,
      BoxFit.contain,
    );
    expect(find.byType(Slider), findsNothing);
    expect(find.text('Photo history'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('populated timeline replaces the separate history button', (
    tester,
  ) async {
    await mount(tester);
    expect(find.text('1 of 3 photos'), findsOneWidget);
    expect(find.text('Photo history'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('same-day photos show one date while blending', (tester) async {
    api.rows[1] = PublishedObservation.fromJson({
      ...observation(id: repeatId, at: '2026-11-02T15:00:00Z'),
      'image': api.imageFacts,
    });
    await mount(tester);
    await waitForNavigationReady(tester);
    tester
        .widget<Slider>(find.byKey(const ValueKey('photo-timeline-slider')))
        .onChanged!(.5);
    await tester.pump();
    expect(find.text('2 Nov 2026'), findsOneWidget);
    expect(find.text('2 Nov 2026 → 2 Nov 2026'), findsNothing);
  });
  testWidgets(
    'failed original retries without losing rows or moving the slider',
    (tester) async {
      api.failedImageIds.add(repeatId);
      await mount(tester);
      await waitFor(
        tester,
        find.byKey(const ValueKey('timeline-earlier-image')),
      );
      await waitForNavigationReady(tester);
      await tester.runAsync(() async {
        tester
            .widget<Slider>(find.byKey(const ValueKey('photo-timeline-slider')))
            .onChanged!(.5);
      });
      await waitFor(tester, find.text('Retry photographs'));
      expect(
        tester
            .widget<Slider>(find.byKey(const ValueKey('photo-timeline-slider')))
            .value,
        .5,
      );
      expect(
        find.byKey(const ValueKey('timeline-earlier-image')),
        findsNothing,
      );
      api.failedImageIds.clear();
      await tester.ensureVisible(find.text('Retry photographs'));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.runAsync(() => tester.tap(find.text('Retry photographs')));
      await waitFor(tester, find.byKey(const ValueKey('timeline-later-image')));
      expect(
        tester
            .widget<Opacity>(find.byKey(const ValueKey('timeline-blend')))
            .opacity,
        .5,
      );
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets('cached spot shows one photo error when offline', (tester) async {
    api.rows[1] = PublishedObservation.fromJson({
      ...observation(id: repeatId, at: '2026-11-03T12:00:00Z'),
      'image': {
        'checksum': sha256.convert([1, 2, 3]).toString(),
        'length': 5,
        'mediaType': 'image/jpeg',
      },
    });
    await tester.runAsync(() async {
      await shared.refreshHistory(selected);
      await shared.reference(selected);
    });
    api.offline = true;
    await mount(tester);
    tester
        .widget<Slider>(find.byKey(const ValueKey('photo-timeline-slider')))
        .onChanged!(1);
    await waitFor(tester, find.text('Could not connect to this project.'));
    expect(find.text('Retry photographs'), findsOneWidget);
    expect(find.text('Photographs unavailable'), findsNothing);
    expect(find.textContaining('Could not refresh timeline'), findsNothing);
    expect(find.text('Retry timeline'), findsNothing);
    expect(find.text('Retry description'), findsNothing);
    expect(find.textContaining('Alignment is processing'), findsNothing);
    expect(
      find.ancestor(
        of: find.text('Could not connect to this project.'),
        matching: find.byType(Card),
      ),
      findsOneWidget,
    );
    expect(find.text('About this spot'), findsNothing);
    expect(find.textContaining('Could not refresh this project'), findsNothing);
  });
  testWidgets('cached reference shows one history error offline', (
    tester,
  ) async {
    await tester.runAsync(() => shared.reference(selected));
    api.offline = true;
    await tester.pumpWidget(
      MaterialApp(
        home: SpotDetailScreen(
          library: shared,
          selected: selected,
          colour: 0xff123456,
        ),
      ),
    );
    await waitFor(tester, find.text('Could not connect to this project.'));
    expect(find.byKey(const ValueKey('reference-photo-image')), findsOneWidget);
    expect(find.text('Retry timeline'), findsNothing);
    expect(find.textContaining('Could not refresh this project'), findsNothing);
  });
  testWidgets('cached photographs and metadata survive offline reopening', (
    tester,
  ) async {
    await mount(tester);
    await scrub(tester, .5);
    await scrub(tester, 2);
    await waitFor(
      tester,
      find.byWidgetPredicate((_) => api.imageReads.toSet().length == 2),
    );
    await tester.pumpWidget(const SizedBox());
    final reads = api.imageReads.length;
    api.offline = true;
    await mount(tester);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump();
    expect(find.text('Retry timeline'), findsNothing);
    await scrub(tester, .5);
    await scrub(tester, 2);
    expect(api.imageReads.length, reads);
    expect(timelineDate(tester), contains('2027-11-03'));
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets(
    'rapid scrubbing keeps the displayed photo without flashing a loading bar',
    (tester) async {
      await mount(tester);
      await waitFor(
        tester,
        find.byKey(const ValueKey('timeline-earlier-image')),
      );
      await waitForNavigationReady(tester);
      await removeCachedRepeat(tester);
      final gate = Completer<List<int>>();
      api.imageGates[repeatId] = gate;
      await tester.runAsync(() async {
        tester
            .widget<Slider>(find.byKey(const ValueKey('photo-timeline-slider')))
            .onChanged!(.5);
      });
      await tester.pump();
      expect(
        find.byKey(const ValueKey('timeline-earlier-image')),
        findsOneWidget,
      );
      expect(timelineDate(tester), contains('2026-11-02'));
      expect(find.byType(CircularProgressIndicator), findsNothing);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(LinearProgressIndicator), findsNothing);
      await tester.runAsync(() async {
        tester
            .widget<Slider>(find.byKey(const ValueKey('photo-timeline-slider')))
            .onChanged!(1.5);
        tester
            .widget<Slider>(find.byKey(const ValueKey('photo-timeline-slider')))
            .onChanged!(2);
      });
      await tester.pump();
      expect(
        find.byKey(const ValueKey('timeline-earlier-image')),
        findsOneWidget,
      );
      expect(timelineDate(tester), contains('2026-11-02'));
      gate.complete(api.bytes);
      await waitFor(
        tester,
        find.byWidgetPredicate(
          (widget) =>
              widget is Semantics &&
              widget.key == const ValueKey('timeline-dates') &&
              widget.properties.label!.contains('Captured: 2027-11-03'),
        ),
      );
      await waitFor(
        tester,
        find.byKey(const ValueKey('timeline-earlier-image')),
      );
      final file =
          tester
                  .widget<Image>(
                    find.byKey(const ValueKey('timeline-earlier-image')),
                  )
                  .image
              as FileImage;
      expect(file.file.path, contains(thirdId));
      expect(api.peak, lessThanOrEqualTo(2));
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'refresh defers new ordering until dragging ends and preserves the selected pair',
    (tester) async {
      await mount(tester);
      await scrub(tester, .5);
      final slider = tester.widget<Slider>(
        find.byKey(const ValueKey('photo-timeline-slider')),
      );
      slider.onChangeStart!(.5);
      api.rows = [
        PublishedObservation.fromJson({
          ...observation(
            id: '55555555-5555-4555-8555-555555555555',
            at: '2025-11-03T12:00:00Z',
          ),
          'image': api.imageFacts,
        }),
        ...api.rows,
      ];
      await refreshTimeline(tester);
      expect(
        tester
            .widget<Slider>(find.byKey(const ValueKey('photo-timeline-slider')))
            .max,
        2,
      );
      await tester.runAsync(() async {
        slider.onChangeEnd!(.5);
      });
      await tester.pump();
      final updated = tester.widget<Slider>(
        find.byKey(const ValueKey('photo-timeline-slider')),
      );
      expect(updated.max, 3);
      expect(updated.value, 1.5);
      expect(timelineDate(tester), contains('2026-11-02'));
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'a disposed pending image read never updates the removed viewer',
    (tester) async {
      await mount(tester);
      await waitFor(
        tester,
        find.byKey(const ValueKey('timeline-earlier-image')),
      );
      await waitForNavigationReady(tester);
      await removeCachedRepeat(tester);
      final gate = Completer<List<int>>();
      api.imageGates[repeatId] = gate;
      api.imageReads.clear();
      await tester.runAsync(() async {
        tester
            .widget<Slider>(find.byKey(const ValueKey('photo-timeline-slider')))
            .onChanged!(.5);
      });
      await waitForPhotoRead(tester, repeatId);
      await tester.pumpWidget(const SizedBox());
      gate.complete(api.bytes);
      await tester.runAsync(() async {
        for (var attempt = 0; attempt < 200; attempt++) {
          if (await cache.cachedImage(selected.project, api.rows[1]) != null) {
            return;
          }
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        fail('Pending image was not saved before test teardown');
      });
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );
  for (final size in [const Size(400, 900), const Size(900, 400)]) {
    testWidgets('timeline remains usable at $size with enlarged text', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: SpotDetailScreen(
            library: shared,
            selected: selected,
            colour: 0xff123456,
          ),
        ),
      );
      await waitFor(
        tester,
        find.byKey(const ValueKey('photo-timeline-slider')),
      );
      await tester.ensureVisible(
        find.byKey(const ValueKey('photo-timeline-slider')),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('photo-timeline-slider')).hitTestable(),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }
  testWidgets('late reference availability enables navigation once loaded', (
    tester,
  ) async {
    final reference = Completer<List<int>>();
    api.referenceGate = reference;
    await mount(tester);
    expect(
      tester
          .widget<Slider>(find.byKey(const ValueKey('photo-timeline-slider')))
          .onChanged,
      isNull,
    );
    reference.complete(api.bytes);
    await waitForNavigationReady(tester);
    await tester.runAsync(() async {
      tester
          .widget<Slider>(find.byKey(const ValueKey('photo-timeline-slider')))
          .onChanged!(.5);
    });
    await tester.pump();
    await waitFor(
      tester,
      find.byWidgetPredicate(
        (widget) => widget is SpotPhotoTimeline && widget.reference != null,
      ),
    );
    await tester.pump();
    await waitFor(tester, find.byKey(const ValueKey('timeline-blend')));
    expect(
      tester
          .widget<Slider>(find.byKey(const ValueKey('photo-timeline-slider')))
          .value,
      .5,
    );
    expect(
      tester
          .widget<Opacity>(find.byKey(const ValueKey('timeline-blend')))
          .opacity,
      .5,
    );
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets(
    'undecodable original stays explicit and another photograph remains usable',
    (tester) async {
      final malformed = referenceBytes;
      api.imagePayloads[repeatId] = malformed;
      api.rows[1] = PublishedObservation.fromJson({
        ...observation(id: repeatId, at: '2026-11-03T12:00:00Z'),
        'image': {
          'checksum': sha256.convert(malformed).toString(),
          'length': malformed.length,
          'mediaType': 'image/jpeg',
        },
      });
      await mount(tester);
      await waitForNavigationReady(tester);
      await tester.runAsync(() async {
        tester
            .widget<Slider>(find.byKey(const ValueKey('photo-timeline-slider')))
            .onChanged!(.5);
      });
      await waitFor(tester, find.text('Retry photographs'));
      expect(
        find.byKey(const ValueKey('timeline-earlier-image')),
        findsNothing,
      );
      final retained = await tester.runAsync(
        () => cache.cachedImage(selected.project, api.rows[1]),
      );
      expect(retained, isNotNull);
      expect(await tester.runAsync(() => retained!.readAsBytes()), malformed);
      await scrub(tester, 2);
      expect(
        find.byKey(const ValueKey('timeline-earlier-image')),
        findsOneWidget,
      );
      final file = await tester.runAsync(
        () => cache.cachedReference(selected.project, selected.spot),
      );
      expect(await tester.runAsync(() => file!.readAsBytes()), api.bytes);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets('a pending old-source photograph cannot replace the new source', (
    tester,
  ) async {
    await mount(tester);
    await waitFor(tester, find.byKey(const ValueKey('timeline-earlier-image')));
    await waitForNavigationReady(tester);
    await removeCachedRepeat(tester);
    final gate = Completer<List<int>>();
    api.imageGates[repeatId] = gate;
    await tester.runAsync(() async {
      tester
          .widget<Slider>(find.byKey(const ValueKey('photo-timeline-slider')))
          .onChanged!(.5);
    });
    await tester.runAsync(() => shared.updateProjects([meadow, forest]));
    final next = shared.spots.singleWhere(
      (spot) => spot.project.installationId == forest.installationId,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: SpotDetailScreen(
          library: shared,
          selected: next,
          colour: 0xff654321,
        ),
      ),
    );
    await waitFor(tester, find.byKey(const ValueKey('timeline-earlier-image')));
    gate.complete(api.bytes);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
    final expected = await tester.runAsync(
      () => cache.cachedReference(next.project, next.spot),
    );
    final image =
        tester
                .widget<Image>(
                  find.byKey(const ValueKey('timeline-earlier-image')),
                )
                .image
            as FileImage;
    expect(image.file.path, expected!.path);
    expect(
      tester
          .widget<Slider>(find.byKey(const ValueKey('photo-timeline-slider')))
          .value,
      0,
    );
    await waitFor(tester, find.byType(RefreshIndicator));
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets(
    'blend photographs are decoded for display before presenting their dates',
    (tester) async {
      await mount(tester);
      await scrub(tester, .5);
      final image = tester
          .widget<Image>(find.byKey(const ValueKey('timeline-later-image')))
          .image;
      final stream = image.resolve(ImageConfiguration.empty);
      var decoded = false;
      final listener = ImageStreamListener((info, synchronousCall) {
        decoded = true;
        info.dispose();
      });
      stream.addListener(listener);
      try {
        expect(decoded, isTrue);
      } finally {
        stream.removeListener(listener);
      }
      await tester.pumpWidget(const SizedBox());
    },
  );
  for (final constrained in [false, true]) {
    testWidgets(
      'display readiness survives ${constrained ? 'a tiny image cache' : 'cache eviction on revisit'}',
      (tester) async {
        final images = PaintingBinding.instance.imageCache;
        final previousLimit = images.maximumSizeBytes;
        addTearDown(() {
          images.maximumSizeBytes = previousLimit;
          images.clear();
          images.clearLiveImages();
        });
        if (constrained) images.maximumSizeBytes = 1;
        await mount(tester);
        await scrub(tester, .5);
        if (!constrained) {
          await scrub(tester, 2);
          images.clear();
          images.clearLiveImages();
          await scrub(tester, .5);
        }
        final provider = tester
            .widget<Image>(find.byKey(const ValueKey('timeline-later-image')))
            .image;
        final stream = provider.resolve(ImageConfiguration.empty);
        var decoded = false;
        final listener = ImageStreamListener((info, synchronousCall) {
          decoded = true;
          info.dispose();
        });
        stream.addListener(listener);
        try {
          expect(decoded, isTrue);
        } finally {
          stream.removeListener(listener);
        }
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
  testWidgets(
    'reference-only decode failure retries validation and replacement at the same path',
    (tester) async {
      api.rows = [];
      final file = await tester.runAsync(() => shared.reference(selected));
      await tester.runAsync(
        () => file!.writeAsBytes(referenceBytes, flush: true),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SpotPhotoTimeline(
              library: shared,
              selected: selected,
              reference: file,
            ),
          ),
        ),
      );
      await waitFor(tester, find.text('Retry reference photograph'));
      expect(await tester.runAsync(() => file!.readAsBytes()), referenceBytes);
      await waitForTimelineRefresh(tester);
      await tester.ensureVisible(find.text('Retry reference photograph'));
      await tester.pumpAndSettle();
      await tester.runAsync(
        () => tester.tap(find.text('Retry reference photograph')),
      );
      await waitFor(tester, find.byType(Image));
      expect(await tester.runAsync(() => file!.readAsBytes()), api.bytes);
      expect(find.text('Retry reference photograph'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'decoded stream pins are released on pair replacement and disposal',
    (tester) async {
      await mount(tester);
      await scrub(tester, .5);
      final old = tester
          .widget<Image>(find.byKey(const ValueKey('timeline-later-image')))
          .image;
      expect(
        PaintingBinding.instance.imageCache.statusForKey(old).live,
        isTrue,
      );
      await scrub(tester, 2);
      await tester.pump();
      expect(
        PaintingBinding.instance.imageCache.statusForKey(old).live,
        isFalse,
      );
      final current = tester
          .widget<Image>(find.byKey(const ValueKey('timeline-earlier-image')))
          .image;
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(
        PaintingBinding.instance.imageCache.statusForKey(current).live,
        isFalse,
      );
    },
  );
  testWidgets('method selection uses ready previews and labels failed photos', (
    tester,
  ) async {
    api.status = StabilisationStatus(
      methods: const ['sift_similarity'],
      defaultMethod: 'original',
      observations: {
        repeatId: {
          'sift_similarity': MethodStatus(
            state: 'ready',
            version: 1,
            generation: 1,
            checksum: sha256.convert(api.bytes).toString(),
          ),
        },
        thirdId: const {
          'sift_similarity': MethodStatus(
            state: 'failed',
            version: 1,
            generation: 1,
            failureCode: 'insufficient_features',
          ),
        },
      },
    );
    await mount(tester);
    await waitFor(tester, find.byKey(const ValueKey('stabilisation-method')));
    tester
        .widget<DropdownButton<String>>(
          find.byKey(const ValueKey('stabilisation-method')),
        )
        .onChanged!('sift_similarity');
    await tester.pump();
    await waitFor(
      tester,
      find.byWidgetPredicate(
        (widget) =>
            widget is Slider &&
            widget.key == const ValueKey('photo-timeline-slider') &&
            widget.onChanged != null,
      ),
    );
    await scrub(tester, 1);
    await waitFor(
      tester,
      find.byWidgetPredicate((_) => api.stabilisedReads.contains(repeatId)),
    );
    await scrub(tester, 2);
    expect(find.textContaining('could not stabilise photo 3'), findsOneWidget);
    expect(api.stabilisedReads, isNot(contains(thirdId)));
    await scrub(tester, 1.5);
    expect(find.byKey(const ValueKey('masked-alignment-blend')), findsNothing);
    expect(find.textContaining('could not stabilise photo 3'), findsOneWidget);
    expect(
      tester
          .widget<Opacity>(find.byKey(const ValueKey('timeline-blend')))
          .opacity,
      .5,
    );
    expect(timelineDate(tester), startsWith('Blend:'));
    api.status = StabilisationStatus(
      methods: const ['sift_similarity'],
      defaultMethod: 'original',
      observations: {
        repeatId: api.status.observations[repeatId]!,
        thirdId: {
          'sift_similarity': MethodStatus(
            state: 'ready',
            version: 1,
            generation: 2,
            checksum: sha256.convert(api.bytes).toString(),
          ),
        },
      },
    );
    await refreshTimeline(tester);
    await waitFor(tester, find.byKey(const ValueKey('masked-alignment-blend')));
    expect(find.text('Aligned preview'), findsNothing);
    expect(timelineDate(tester), startsWith('Blend:'));
  });
  testWidgets(
    'cached slider drag crosses a failed alignment without a loading bar',
    (tester) async {
      api.status = StabilisationStatus(
        methods: const ['sift_similarity'],
        defaultMethod: 'original',
        observations: {
          thirdId: const {
            'sift_similarity': MethodStatus(
              state: 'failed',
              version: 1,
              generation: 1,
              failureCode: 'insufficient_features',
            ),
          },
        },
      );
      await mount(tester);
      await waitFor(
        tester,
        find.byWidgetPredicate(
          (widget) =>
              widget is Slider &&
              widget.key == const ValueKey('photo-timeline-slider') &&
              widget.onChanged != null,
        ),
      );
      tester
          .widget<DropdownButton<String>>(
            find.byKey(const ValueKey('stabilisation-method')),
          )
          .onChanged!('sift_similarity');
      await tester.pump();
      await waitFor(
        tester,
        find.byWidgetPredicate(
          (widget) =>
              widget is Slider &&
              widget.key == const ValueKey('photo-timeline-slider') &&
              widget.onChanged != null,
        ),
      );
      final slider = find.byKey(const ValueKey('photo-timeline-slider'));
      await tester.ensureVisible(slider);
      await tester.pump();
      final rect = tester.getRect(slider);
      final gesture = await tester.startGesture(
        Offset(rect.left + 24, rect.center.dy),
      );
      await gesture.moveTo(Offset(rect.center.dx, rect.center.dy));
      await tester.pump(const Duration(milliseconds: 400));
      expect(
        find.byKey(const ValueKey('timeline-preload-progress')),
        findsNothing,
      );
      expect(tester.getRect(slider).top, rect.top);
      await gesture.moveTo(Offset(rect.right - 24, rect.center.dy));
      await gesture.up();
      await tester.pump();
      expect(tester.widget<Slider>(slider).value, closeTo(2, 0.1));
      expect(
        find.textContaining('could not stabilise photo 3'),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('timeline-preload-progress')),
        findsNothing,
      );
    },
  );
  testWidgets('switching similarity prepares images before the slider moves', (
    tester,
  ) async {
    final previewGate = Completer<List<int>>();
    api.stabilisedGates[repeatId] = previewGate;
    api.status = StabilisationStatus(
      methods: const ['sift_similarity'],
      defaultMethod: 'original',
      observations: {
        repeatId: {
          'sift_similarity': MethodStatus(
            state: 'ready',
            version: 1,
            generation: 1,
            checksum: sha256.convert(api.bytes).toString(),
          ),
        },
      },
    );
    await mount(tester);
    await waitFor(tester, find.byKey(const ValueKey('stabilisation-method')));
    await waitFor(
      tester,
      find.byWidgetPredicate(
        (widget) =>
            widget is Slider &&
            widget.key == const ValueKey('photo-timeline-slider') &&
            widget.onChanged != null,
      ),
    );
    expect(
      find.textContaining('A large project can take up to a minute'),
      findsNothing,
    );
    tester
        .widget<DropdownButton<String>>(
          find.byKey(const ValueKey('stabilisation-method')),
        )
        .onChanged!('sift_similarity');
    await tester.pump();
    await waitFor(
      tester,
      find.byKey(const ValueKey('timeline-preload-progress')),
    );
    expect(
      find.textContaining('A large project can take up to a minute'),
      findsOneWidget,
    );
    expect(
      tester
          .widget<Slider>(find.byKey(const ValueKey('photo-timeline-slider')))
          .onChanged,
      isNull,
    );
    await waitFor(
      tester,
      find.byWidgetPredicate((_) => api.stabilisedReads.contains(repeatId)),
    );
    previewGate.complete(api.bytes);
    await waitFor(
      tester,
      find.byWidgetPredicate(
        (widget) =>
            widget is Slider &&
            widget.key == const ValueKey('photo-timeline-slider') &&
            widget.onChanged != null &&
            find
                .byKey(const ValueKey('timeline-preload-progress'))
                .evaluate()
                .isEmpty,
      ),
    );
    expect(
      find.textContaining('A large project can take up to a minute'),
      findsNothing,
    );
    final reads = api.stabilisedReads.length;
    await scrub(tester, 1);
    expect(api.stabilisedReads.length, reads);
    expect(find.text('3 Nov 2026'), findsOneWidget);
  });
}
