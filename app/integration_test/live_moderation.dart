import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:rewilding_app/access/project_access_api.dart';
import 'package:rewilding_app/access/project_settings_screen.dart';
import 'package:rewilding_app/captures/capture_files.dart';
import 'package:rewilding_app/captures/capture_library.dart';
import 'package:rewilding_app/captures/capture_record.dart';
import 'package:rewilding_app/captures/capture_review_api.dart';
import 'package:rewilding_app/captures/capture_screen.dart';
import 'package:rewilding_app/community/community.dart';
import 'package:rewilding_app/community/community_scope.dart';
import 'package:rewilding_app/community/photo_report.dart';
import 'package:rewilding_app/community/reports.dart';
import 'package:rewilding_app/projects/project.dart';
import 'package:rewilding_app/projects/project_api.dart';
import 'package:rewilding_app/projects/project_store.dart';
import 'package:rewilding_app/spots/fullscreen_photo_viewer.dart';
import 'package:rewilding_app/spots/shared_spot.dart';
import 'package:rewilding_app/spots/shared_spots.dart';
import 'package:rewilding_app/spots/spot_api.dart';
import 'package:rewilding_app/spots/spot_cache.dart';
import 'package:rewilding_app/spots/spot_detail_screen.dart';
import 'package:sqflite/sqflite.dart';

import '../test/access/test_secrets.dart';

typedef _Profile = ({
  Community identity,
  SharedSpots spots,
  TestSecrets secrets,
});

Future<void> verifyModeration(
  WidgetTester tester, {
  required Project project,
  required Directory root,
  required Community author,
  required CaptureRecord repeat,
  required CaptureLibrary library,
  required CaptureFiles files,
  required String password,
  required http.Client client,
  required Future<void> Function(Finder) waitFor,
}) async {
  final cleanup = <Future<void> Function()>[];
  Future<_Profile> profile(String name, [Community? existing]) async {
    final path = '${root.path}/$name';
    if (existing == null) {
      final store = await ProjectStore.open(databaseFactory, '$path.sqlite');
      cleanup.add(store.database.close);
      existing = await Community.open(store.database);
    }
    final spots = SharedSpots(
      api: SpotApi(
        createClient: http.Client.new,
        allowLocalHttp: true,
        contributorToken: existing.token,
      ),
      openCache: () => SpotCache.open(
        databaseFactory,
        '$path-spots.sqlite',
        Directory('$path-images'),
      ),
      prewarmReferences: false,
    );
    cleanup.add(spots.close);
    await spots.updateProjects([project]);
    final secrets = TestSecrets();
    cleanup.add(() async => secrets.dispose());
    return (identity: existing, spots: spots, secrets: secrets);
  }

  Future<void> mount(_Profile user, Widget home) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(
      CommunityScope(
        community: user.identity,
        spots: user.spots,
        child: MaterialApp(home: home),
      ),
    );
  }

  Future<void> tap(Finder target) async {
    await waitFor(target);
    await tester.ensureVisible(target.last);
    await tester.pumpAndSettle();
    await tester.tap(target.last);
    await tester.pumpAndSettle();
  }

  Future<void> settings(_Profile user, String section) async {
    await mount(
      user,
      ProjectSettingsScreen(
        project: project,
        api: ProjectAccessApi(ProjectApi(client, allowLocalHttp: true), client),
        secrets: user.secrets,
      ),
    );
    await tap(find.text(section));
  }

  final authorId = author.contributorId(
    project.baseUrl,
    project.installationId,
  );
  Future<void> timeline(_Profile user) async {
    final selected = user.spots.spots.singleWhere(
      (s) => s.spot.spotId == repeat.intent!.spotId,
    );
    await mount(
      user,
      SpotDetailScreen(
        library: user.spots,
        selected: selected,
        colour: 0xff315f40,
        captureLibrary: user.identity == author ? library : null,
      ),
    );
    await waitFor(find.textContaining('of 2 photos'));
    await tester.pumpAndSettle();
    await waitFor(find.byWidgetPredicate((w) => w is PhotoMenu && w.enabled));
    if (tester.widget<PhotoMenu>(find.byType(PhotoMenu)).id != repeat.id) {
      await tap(find.byTooltip('Next photograph'));
    }
    await waitFor(
      find.byWidgetPredicate(
        (w) =>
            w is PhotoMenu &&
            w.enabled &&
            w.id == repeat.id &&
            w.author == authorId,
        description: 'repeat photo options',
      ),
    );
  }

  Future<void> options(_Profile user) async {
    await timeline(user);
    await tap(find.byTooltip('Photo options'));
  }

  try {
    final owner = await profile('owner', author);
    final viewer = await profile('viewer');
    final admin = await profile('admin');
    await admin.secrets.write(project, password);
    final queue = admin.spots.reportQueue(project, admin.secrets);
    expect(await queue.load(), isEmpty);
    expect((await queue.blockedUsers()).contributors, isEmpty);
    await options(owner);
    expect(find.text('Report photo'), findsNothing);
    expect(find.text('Hide user'), findsNothing);
    expect(find.text('Hide photo'), findsOneWidget);
    await expectLater(
      owner.spots.reportPhoto(project, repeat.id, ReportReason.privacy),
      throwsA(
        isA<SpotReadFailure>().having(
          (e) => e.kind,
          'kind',
          SpotFailureKind.access,
        ),
      ),
    );
    await options(viewer);
    await tap(find.text('Hide photo'));
    await waitFor(find.text('1 of 1 photos'));
    await settings(viewer, 'Hidden photos');
    await tap(find.bySemanticsLabel('View hidden photo fullscreen'));
    expect(find.byType(FullscreenPhotoViewer), findsOneWidget);
    await tap(find.text('Unhide'));
    await waitFor(find.text('No hidden photos'));
    await options(viewer);
    await tap(find.text('Hide user'));
    await tap(find.text('Hide'));
    await waitFor(find.text('No visible photos'));
    expect(find.byType(Slider), findsNothing);
    await timeline(owner);
    await owner.spots.checkCaptureAccess(project);
    await settings(viewer, 'Hidden photos');
    await tap(find.text('Unhide user'));
    await waitFor(find.text('No hidden users'));
    await options(viewer);
    await tap(find.text('Report photo'));
    await tap(find.text('Privacy concern'));
    await waitFor(find.text('Photo reported to the project administrator.'));
    final report = (await queue.load()).single;
    expect(report.observationId, repeat.id);
    expect(report.reasons, contains(ReportReason.privacy));
    await settings(admin, 'Reported photos');
    await tap(find.text('Block uploads'));
    await tap(find.widgetWithText(FilledButton, 'Block uploads'));
    await waitFor(
      find.byWidgetPredicate(
        (w) =>
            w is Text &&
            w.data == 'Delete photo' &&
            find.text('Block uploads').evaluate().isEmpty,
        description: 'report reloaded after blocking',
      ),
    );
    expect((await queue.blockedUsers()).contributors, [authorId]);
    await timeline(owner);
    await tap(find.text('Take photo'));
    await waitFor(find.text('Photos blocked for this project'));
    expect(find.text('support@oxbowapp.io'), findsOneWidget);
    expect(find.text(authorId), findsNothing);
    expect(find.byTooltip('Copy contributor ID'), findsNothing);
    expect(find.byType(CameraPreview), findsNothing);
    expect(find.byType(CaptureScreen), findsNothing);
    await expectLater(
      library.reviewApi!.stage(repeat, files),
      throwsA(isA<ContributorBlockedFailure>()),
    );
    await viewer.spots.checkCaptureAccess(project);
    await settings(admin, 'Blocked users');
    await tap(find.text('Unblock'));
    await tap(find.widgetWithText(FilledButton, 'Unblock'));
    await waitFor(find.text('No blocked users'));
    await owner.spots.checkCaptureAccess(project);
    await options(viewer);
    await tap(find.text('Hide photo'));
    await waitFor(find.text('1 of 1 photos'));
    await settings(admin, 'Reported photos');
    await tap(find.text('Delete photo'));
    await tap(find.widgetWithText(FilledButton, 'Delete photo'));
    await waitFor(find.text('No reported photos'));
    await settings(viewer, 'Hidden photos');
    await waitFor(find.text('No hidden photos'));
    expect(viewer.identity.photoMissing(project, repeat.id), isTrue);
  } catch (error, stack) {
    debugPrint('$error\n$stack');
    rethrow;
  } finally {
    await tester.pumpWidget(const SizedBox());
    for (final close in cleanup.reversed) {
      await close();
    }
  }
}
