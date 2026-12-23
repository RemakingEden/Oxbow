import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:rewilding_app/access/project_access_api.dart';
import 'package:rewilding_app/access/project_access_panel.dart';
import 'package:rewilding_app/projects/project_api.dart';
import 'package:rewilding_app/projects/project_controller.dart';
import 'package:rewilding_app/projects/project.dart';
import 'package:rewilding_app/projects/project_screen.dart';
import 'package:rewilding_app/projects/project_spot_sheets.dart';
import 'package:rewilding_app/projects/project_store.dart';
import 'package:rewilding_app/map/project_map.dart';
import 'package:rewilding_app/captures/capture_library.dart';
import 'package:rewilding_app/captures/capture_files.dart';
import 'package:rewilding_app/captures/capture_record.dart';
import 'package:rewilding_app/captures/capture_repository.dart';
import 'package:rewilding_app/captures/capture_store.dart';
import 'package:rewilding_app/captures/capture_upload.dart';
import 'package:rewilding_app/spots/shared_spot.dart';

import '../access/test_secrets.dart';
import '../captures/fixtures.dart' as capture_fixtures;
import '../support/test_tile_provider.dart';
import '../spots/fixtures.dart' as spot_fixtures;
import 'fixtures.dart';

void main() {
  sqfliteFfiInit();
  late ProjectStore store;
  late ProjectController controller;
  late ProjectAccessApi accessApi;
  late TestSecrets secrets;
  late CaptureLibrary captureLibrary;
  late Map<String, Map<String, Object?>> responses;
  late Set<String> unavailable;
  var adminRequests = 0;
  setUp(() async {
    store = await ProjectStore.open(databaseFactoryFfi, inMemoryDatabasePath);
    secrets = TestSecrets();
    captureLibrary = CaptureLibrary(
      openRepository: () async => throw StateError('storage unavailable'),
    );
    adminRequests = 0;
    unavailable = {};
    responses = {
      'a.example': discovery(),
      'b.example': discovery(
        id: '22222222-2222-4222-8222-222222222222',
        name: 'Forest',
      ),
      'c.example': discovery(
        id: '33333333-3333-4333-8333-333333333333',
        name: 'River',
      ),
    };
    final client = MockClient(
      (request) async => unavailable.contains(request.url.host)
          ? http.Response('{}', 503)
          : http.Response(jsonEncode(responses[request.url.host]), 200),
    );
    controller = ProjectController(
      ProjectApi(client, allowLocalHttp: false),
      store,
    );
    await controller.load();
    final admin = MockClient((request) async {
      adminRequests++;
      final details = responses[request.url.host]!;
      return http.Response(
        jsonEncode(
          request.url.path.endsWith('/project')
              ? details
              : {
                  'installationId': details['installationId'],
                  'isAdministrator': request.headers['Authorization'] != null,
                  'canCreateSpots': request.headers['Authorization'] != null,
                },
        ),
        200,
      );
    });
    accessApi = ProjectAccessApi(
      ProjectApi(admin, allowLocalHttp: false),
      admin,
    );
  });
  tearDown(() async {
    await captureLibrary.close();
    controller.dispose();
    await store.database.close();
  });
  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.runAsync(() async {
      final end = DateTime.now().add(const Duration(seconds: 5));
      while ((controller.busy ||
              controller.projects.any(
                (p) =>
                    controller.statusFor(p) == ProjectConnectionStatus.checking,
              )) &&
          DateTime.now().isBefore(end)) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    });
    expect(controller.busy, false);
    await tester.pumpAndSettle();
  }

  Future<void> mount(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: ProjectScreen(
          controller: controller,
          accessApi: accessApi,
          administratorSecrets: secrets,
          captureLibrary: captureLibrary,
          createTileProvider: () => TestTileProvider(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> picker(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('projects-picker')));
    await tester.pumpAndSettle();
  }

  Future<void> seed(WidgetTester tester) async {
    await tester.runAsync(() async {
      await controller.connect('https://a.example');
      await controller.connect('https://b.example');
    });
  }

  testWidgets(
    'map is the visitor home with an honest empty state and no administrator controls',
    (tester) async {
      await mount(tester);
      expect(find.byType(FlutterMap), findsOneWidget);
      expect(find.text('Your saved photographs'), findsOneWidget);
      expect(find.byType(MarkerLayer), findsNothing);
      expect(find.byType(TextField), findsNothing);
      expect(find.text('Unlock'), findsNothing);
      expect(adminRequests, 0);
    },
  );
  test(
    'local map markers include only completed baselines in connected projects',
    () {
      const project = Project(
        installationId: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
        name: 'Meadow',
        baseUrl: 'https://meadow.example',
        allowVisitorSpotCreation: true,
        tileUrl: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
        attribution: 'OSM',
      );
      final intent = CaptureIntent(
        id: '11111111-1111-4111-8111-111111111111',
        spotId: '22222222-2222-4222-8222-222222222222',
        projectId: project.installationId,
        projectName: project.name,
        baseUrl: project.baseUrl,
        spotName: 'New oak',
        capturedAt: DateTime.utc(2026, 11, 27),
        timezoneOffsetMinutes: 0,
        position: null,
        settings: const CaptureSettings(
          cameraName: 'rear',
          orientation: CaptureOrientation.portraitUp,
        ),
        cacheInventory: const [],
        awaitingLocation: true,
        spotLatitude: 53.5,
        spotLongitude: -1.5,
        spotPositionSelection: 'userConfirmed',
      );
      final completed = CaptureRecord(
        id: intent.id,
        state: CaptureState.complete,
        intent: intent,
      );
      expect(
        localSpotMarkersForProjects([completed], const [project]).single.name,
        'New oak',
      );
      expect(
        localSpotMarkersForProjects(
          [
            CaptureRecord(
              id: intent.id,
              state: CaptureState.complete,
              intent: intent,
              upload: const CaptureUpload(
                state: UploadState.failed,
                metadataJson: '{}',
              ),
            ),
          ],
          const [project],
        ).single.uploadFailed,
        isTrue,
      );
      expect(localSpotMarkersForProjects([completed], const []), isEmpty);
      expect(
        localSpotMarkersForProjects(
          [
            CaptureRecord(
              id: intent.id,
              state: CaptureState.complete,
              intent: intent,
              upload: const CaptureUpload(
                state: UploadState.uploaded,
                metadataJson: '{}',
              ),
            ),
          ],
          const [project],
        ),
        isEmpty,
      );
      expect(
        localSpotMarkersForProjects(
          [
            CaptureRecord(
              id: intent.id,
              state: CaptureState.complete,
              intent: intent,
              upload: const CaptureUpload(
                state: UploadState.pending,
                metadataJson: '{}',
                cancelled: true,
              ),
            ),
          ],
          const [project],
        ),
        isEmpty,
      );
      expect(
        localSpotMarkersForProjects(
          [
            CaptureRecord(
              id: intent.id,
              state: CaptureState.awaitingLocation,
              intent: intent,
            ),
          ],
          const [project],
        ),
        isEmpty,
      );
    },
  );
  test('failed uploads grey their spot until cancelled or uploaded', () {
    final intent = capture_fixtures.intent();
    CaptureRecord record(UploadState state, {bool cancelled = false}) =>
        CaptureRecord(
          id: intent.id,
          state: CaptureState.complete,
          intent: intent,
          upload: CaptureUpload(
            state: state,
            metadataJson: '{}',
            cancelled: cancelled,
          ),
        );
    expect(spotKeysWithFailedUploads([record(UploadState.failed)]), {
      '${intent.projectId}|${intent.baseUrl}|${intent.spotId}',
    });
    expect(
      spotKeysWithFailedUploads([record(UploadState.failed, cancelled: true)]),
      isEmpty,
    );
    expect(spotKeysWithFailedUploads([record(UploadState.uploaded)]), isEmpty);
  });
  testWidgets('group chooser opens a grey local spot', (tester) async {
    const local = LocalSpotMarker(
      captureId: '44444444-4444-4444-8444-444444444444',
      spotId: '55555555-5555-4555-8555-555555555555',
      projectId: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
      projectName: 'Meadow',
      baseUrl: 'https://meadow.example',
      name: 'New oak',
      latitude: 54,
      longitude: -2,
      uploadFailed: true,
    );
    SpotMarkerItem? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                selected = await showModalBottomSheet<SpotMarkerItem>(
                  context: context,
                  builder: (_) => SpotChoiceSheet(
                    spots: [
                      SpotMarkerItem.shared(
                        ScopedSpot(
                          spot_fixtures.meadow,
                          PublishedSpot.fromJson(spot_fixtures.summary()),
                        ),
                        isGray: true,
                      ),
                      const SpotMarkerItem.local(local),
                    ],
                    colourFor: (_) => 0xff365c3b,
                  ),
                );
              },
              child: const Text('Open group'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open group'));
    await tester.pumpAndSettle();
    expect(find.text('Meadow · Spot upload failed'), findsOneWidget);
    expect(find.text('Meadow · Image upload failed'), findsOneWidget);
    await tester.tap(find.text('New oak'));
    await tester.pumpAndSettle();
    expect(selected?.local?.captureId, local.captureId);
  });
  test('attention captures get a recovery entry without a local map pin', () {
    final record = CaptureRecord(
      id: '11111111-1111-4111-8111-111111111111',
      state: CaptureState.attention,
    );
    expect(capturesNeedingAttention([record]), [record]);
  });
  testWidgets(
    'home opens recovery details only when a saved photo needs attention',
    (tester) async {
      late Directory root;
      await tester.runAsync(() async {
        await captureLibrary.close();
        root = await Directory.systemTemp.createTemp('home-recovery-');
        final repository = CaptureRepository(
          await CaptureStore.open(
            databaseFactoryFfi,
            '${root.path}/captures.sqlite',
          ),
          CaptureFiles(Directory('${root.path}/originals'), root),
        );
        captureLibrary = CaptureLibrary(
          openRepository: () => Future.value(repository),
        );
        await captureLibrary.open();
        final capture = capture_fixtures.intent();
        await repository.prepare(capture);
        await repository.interrupted(
          capture.id,
          StateError('save interrupted'),
        );
      });
      addTearDown(() => root.delete(recursive: true));
      await mount(tester);
      expect(find.text('Saved photos need attention'), findsOneWidget);
      await tester.tap(find.text('Saved photos need attention'));
      await tester.pumpAndSettle();
      expect(find.text('Saved photograph needs attention'), findsOneWidget);
    },
  );
  testWidgets(
    'picker lists all projects with registry colours and no visibility selection',
    (tester) async {
      await seed(tester);
      await mount(tester);
      await picker(tester);
      expect(find.text('Meadow'), findsOneWidget);
      expect(find.text('Forest'), findsOneWidget);
      expect(
        find.text('Connected projects can be shown or hidden on the home map.'),
        findsOneWidget,
      );
      expect(find.byType(Checkbox), findsNothing);
      expect(find.textContaining('Active project:'), findsNothing);
      for (final p in controller.projects) {
        final swatch = tester.widget<CircleAvatar>(
          find.byKey(ValueKey('project-colour-${p.installationId}')),
        );
        expect(
          swatch.backgroundColor,
          Color(controller.colourFor(p.installationId)),
        );
      }
      expect(find.byType(FlutterMap, skipOffstage: false), findsOneWidget);
      expect(adminRequests, 0);
    },
  );
  testWidgets('home project status opens persistent project checkboxes', (
    tester,
  ) async {
    await seed(tester);
    await mount(tester);

    await tester.tap(find.byKey(const ValueKey('project-status-picker')));
    await tester.pumpAndSettle();
    expect(find.byType(Checkbox), findsNWidgets(2));
    expect(
      tester
          .widgetList<Checkbox>(find.byType(Checkbox))
          .every((checkbox) => checkbox.value == true),
      true,
    );

    await tester.tap(
      find.byKey(
        const ValueKey('project-enabled-11111111-1111-4111-8111-111111111111'),
      ),
    );
    await settle(tester);
    expect(controller.enabledProjects.map((p) => p.name), ['Forest']);
    Navigator.of(tester.element(find.text('Projects on the map'))).pop();
    await tester.pumpAndSettle();
    expect(find.text('1 of 2 projects enabled'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('project-status-picker')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(
        const ValueKey('project-enabled-11111111-1111-4111-8111-111111111111'),
      ),
    );
    await settle(tester);
    expect(controller.enabledProjects, hasLength(2));
  });
  testWidgets(
    'joining adds another project and back returns to the combined map',
    (tester) async {
      await mount(tester);
      await picker(tester);
      await tester.enterText(
        find.byKey(const ValueKey('project-url')),
        'https://a.example',
      );
      await tester.tap(find.text('Join project'));
      await settle(tester);
      expect(find.text('Meadow'), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('project-url')),
        'https://b.example',
      );
      await tester.tap(find.text('Join project'));
      await settle(tester);
      expect(find.text('Meadow'), findsOneWidget);
      expect(find.text('Forest'), findsOneWidget);
      expect(controller.projects, hasLength(2));
      expect(adminRequests, 0);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byType(FlutterMap), findsOneWidget);
      expect(find.text('Projects (2)'), findsOneWidget);
    },
  );
  testWidgets('HTTP project requires the insecure connection switch', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await mount(tester);
    await picker(tester);
    await tester.enterText(
      find.byKey(const ValueKey('project-url')),
      'http://a.example',
    );
    await tester.tap(find.text('Join project'));
    await settle(tester);
    expect(controller.projects, isEmpty);
    await tester.tap(find.byKey(const ValueKey('allow-insecure-http')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Join project'));
    await settle(tester);
    expect(controller.projects.single.baseUrl, 'http://a.example');
  });
  testWidgets('copies the full project address from Projects and access', (
    tester,
  ) async {
    const address = 'https://a.example:8443/field-notebook';
    String? copiedAddress;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copiedAddress =
            (call.arguments as Map<Object?, Object?>)['text'] as String?;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );

    await tester.runAsync(() => controller.connect(address));
    await mount(tester);
    await picker(tester);

    final copyButton = find.byTooltip('Copy project address for Meadow');
    expect(find.text(address), findsOneWidget);
    final nameBottom = tester.getBottomLeft(find.text('Meadow')).dy;
    final statusTop = tester.getTopLeft(find.text('Available')).dy;
    expect(statusTop - nameBottom, inInclusiveRange(0, 12));
    await tester.tap(copyButton);
    await tester.pump();
    expect(copiedAddress, address);
    expect(find.text('Project address copied'), findsOneWidget);

    await tester.tap(
      find.byKey(
        const ValueKey('project-settings-11111111-1111-4111-8111-111111111111'),
      ),
    );
    await tester.pumpAndSettle();
    copiedAddress = null;
    await tester.tap(copyButton);
    await tester.pump();
    expect(copiedAddress, address);
  });
  testWidgets('project actions show refresh, remove, then settings', (
    tester,
  ) async {
    await seed(tester);
    await mount(tester);
    await picker(tester);

    final refresh = tester.getCenter(find.byTooltip('Refresh Meadow')).dx;
    final remove = tester.getCenter(find.byTooltip('Remove Meadow')).dx;
    final settings = tester.getCenter(find.byTooltip('Settings for Meadow')).dx;
    expect(refresh, lessThan(remove));
    expect(remove, lessThan(settings));
  });
  testWidgets(
    'removing a project requires confirmation and forgets its access',
    (tester) async {
      await seed(tester);
      final meadow = controller.projects.firstWhere((p) => p.name == 'Meadow');
      await secrets.write(meadow, 'a' * 64);
      await mount(tester);
      await picker(tester);

      await tester.tap(find.byTooltip('Remove Meadow'));
      await tester.pumpAndSettle();
      expect(find.text('Remove Meadow from this phone?'), findsOneWidget);
      expect(controller.projects, hasLength(2));
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(controller.projects, hasLength(2));

      await tester.tap(find.byTooltip('Remove Meadow'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove project'));
      await settle(tester);
      expect(controller.projects.map((p) => p.name), ['Forest']);
      expect(await secrets.read(meadow), isNull);
      expect(find.text('Meadow'), findsNothing);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Projects (1)'), findsOneWidget);
    },
  );
  testWidgets('failed access deletion keeps the project connected', (
    tester,
  ) async {
    await seed(tester);
    secrets.failDelete = true;
    await mount(tester);
    await picker(tester);

    await tester.tap(find.byTooltip('Remove Meadow'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove project'));
    await tester.pumpAndSettle();

    expect(controller.projects, hasLength(2));
    expect(find.textContaining('Could not remove'), findsOneWidget);
  });
  testWidgets('failed connection removal restores saved access', (
    tester,
  ) async {
    await seed(tester);
    final meadow = controller.projects.firstWhere((p) => p.name == 'Meadow');
    await secrets.write(meadow, 'a' * 64);
    await mount(tester);
    await picker(tester);
    await tester.runAsync(
      () => store.database.execute('PRAGMA query_only = ON'),
    );

    await tester.tap(find.byTooltip('Remove Meadow'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove project'));
    await settle(tester);

    expect(controller.projects, hasLength(2));
    expect(await secrets.read(meadow), 'a' * 64);
    expect(find.textContaining('Could not save'), findsOneWidget);
  });
  testWidgets(
    'failed joining retains saved projects and reports a useful error',
    (tester) async {
      await seed(tester);
      unavailable.add('c.example');
      await mount(tester);
      await picker(tester);
      await tester.enterText(
        find.byKey(const ValueKey('project-url')),
        'https://c.example',
      );
      await tester.tap(find.text('Join project'));
      await settle(tester);
      expect(find.textContaining('Could not reach'), findsOneWidget);
      expect(controller.projects, hasLength(2));
    },
  );
  testWidgets('identity replacement still requires explicit confirmation', (
    tester,
  ) async {
    await tester.runAsync(() => controller.connect('https://a.example'));
    responses['a.example'] = discovery(
      id: '33333333-3333-4333-8333-333333333333',
      name: 'Replacement',
    );
    await mount(tester);
    await picker(tester);
    await tester.enterText(
      find.byKey(const ValueKey('project-url')),
      'https://a.example',
    );
    await tester.tap(find.text('Join project'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Project identity changed'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await settle(tester);
    expect(controller.projects.single.name, 'Meadow');
  });
  testWidgets('each project has its own settings cog and access controls', (
    tester,
  ) async {
    await seed(tester);
    await secrets.write(
      controller.projects.firstWhere((p) => p.name == 'Meadow'),
      'a' * 64,
    );
    await mount(tester);
    await picker(tester);
    expect(find.byType(ProjectAccessPanel), findsNothing);
    expect(adminRequests, 0);
    expect(find.byTooltip('Settings for Forest'), findsOneWidget);
    expect(find.byIcon(Icons.settings_outlined), findsNWidgets(2));
    await tester.tap(
      find.byKey(
        const ValueKey('project-settings-22222222-2222-4222-8222-222222222222'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Forest'), findsOneWidget);
    expect(find.text('Project settings'), findsOneWidget);
    expect(find.text('Hidden photos'), findsOneWidget);
    expect(find.text('Check access'), findsNothing);
    expect(find.text('Only administrators can create spots.'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(
        const ValueKey('project-settings-11111111-1111-4111-8111-111111111111'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Meadow'), findsOneWidget);
    expect(find.text('Administrator access verified'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byType(FlutterMap), findsOneWidget);
  });
  testWidgets(
    'unavailable project does not block other projects or administration',
    (tester) async {
      await seed(tester);
      unavailable.add('a.example');
      await mount(tester);
      await tester.tap(find.byTooltip('Refresh projects'));
      await settle(tester);
      await picker(tester);
      expect(find.text('Unavailable'), findsOneWidget);
      expect(find.text('Available'), findsOneWidget);
      expect(find.text('Meadow'), findsOneWidget);
      expect(find.text('Forest'), findsOneWidget);
      await tester.tap(
        find.byKey(
          const ValueKey(
            'project-settings-22222222-2222-4222-8222-222222222222',
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text('Only administrators can create spots.'),
        findsOneWidget,
      );
    },
  );
  testWidgets('map tile errors leave project management accessible', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: ProjectScreen(
          controller: controller,
          accessApi: accessApi,
          administratorSecrets: secrets,
          captureLibrary: captureLibrary,
          createTileProvider: () => TestTileProvider(fail: true),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Map tiles unavailable'), findsOneWidget);
    await picker(tester);
    expect(find.text('Join project'), findsOneWidget);
  });
  testWidgets('New spot is hidden without any creation access', (tester) async {
    await seed(tester);
    await mount(tester);
    expect(find.text('New spot'), findsNothing);
    expect(find.text('Choose a project'), findsNothing);
    expect(adminRequests, 0);
  });
  testWidgets(
    'visitor policy enables New spot without administrator requests',
    (tester) async {
      responses['a.example']!['allowVisitorSpotCreation'] = true;
      await tester.runAsync(() => controller.connect('https://a.example'));
      await mount(tester);
      expect(find.text('New spot'), findsOneWidget);
      expect(find.text('Saved captures'), findsNothing);
      expect(adminRequests, 0);
    },
  );
  testWidgets('map credit stays in the bottom left with New spot visible', (
    tester,
  ) async {
    responses['a.example']!['allowVisitorSpotCreation'] = true;
    await tester.runAsync(() => controller.connect('https://a.example'));
    await mount(tester);
    final credit = find.text('© OpenStreetMap contributors');
    final newSpot = find.text('New spot');
    expect(credit, findsOneWidget);
    final mapBottom = tester.getBottomLeft(find.byType(ProjectMap)).dy;
    final creditBottomLeft = tester.getBottomLeft(credit);
    expect(creditBottomLeft.dx, lessThan(24));
    expect(mapBottom - creditBottomLeft.dy, lessThan(40));
    expect(creditBottomLeft.dy, greaterThan(tester.getTopLeft(newSpot).dy));
    expect(mapBottom, greaterThan(tester.getBottomLeft(newSpot).dy));
    final newSpotButton = find.byType(FloatingActionButton).last;
    expect(
      (tester.getBottomLeft(newSpotButton).dy - creditBottomLeft.dy).abs(),
      lessThan(12),
    );
  });
  testWidgets(
    'saved administrator changes update New spot without restarting',
    (tester) async {
      await seed(tester);
      await mount(tester);
      expect(find.text('New spot'), findsNothing);
      final project = controller.projects.first;
      await secrets.write(project, List.filled(64, 'a').join());
      await tester.pumpAndSettle();
      expect(find.text('New spot'), findsOneWidget);
      await secrets.delete(project);
      await tester.pumpAndSettle();
      expect(find.text('New spot'), findsNothing);
      expect(adminRequests, 0);
    },
  );
}
