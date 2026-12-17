import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:rewilding_app/captures/capture_files.dart';
import 'package:rewilding_app/captures/capture_library.dart';
import 'package:rewilding_app/captures/capture_record.dart';
import 'package:rewilding_app/captures/capture_repository.dart';
import 'package:rewilding_app/captures/capture_store.dart';
import 'package:rewilding_app/captures/saved_captures_screen.dart';
import 'package:rewilding_app/community/community.dart';
import 'package:rewilding_app/community/community_scope.dart';
import 'package:rewilding_app/projects/project_store.dart';
import 'package:rewilding_app/spots/shared_spots.dart';

import 'capture_uploads_test.dart' show FakeUploadApi;
import 'fixtures.dart';

void main() {
  sqfliteFfiInit();
  late Directory root;
  late CaptureLibrary library;
  late Community community;
  late Future<void> rescan;
  late ProjectStore projects;
  late FakeUploadApi api;
  late SharedSpots spots;
  final review = intent(
    id: '22222222-2222-4222-8222-222222222222',
    reviewId: '33333333-3333-4333-8333-333333333333',
  );

  setUp(() async {
    root = await Directory.systemTemp.createTemp('upgrade-');
    final cache = await Directory('${root.path}/cache').create();
    final repository = CaptureRepository(
      await CaptureStore.open(
        databaseFactoryFfi,
        '${root.path}/captures.sqlite',
      ),
      CaptureFiles(Directory('${root.path}/originals'), cache),
    );
    for (final capture in [intent(), review]) {
      final source = await File('test/fixtures/map_tile.png')
          .copy('${cache.path}/${capture.id}.jpg');
      await repository.prepare(capture);
      await repository.save(capture.id, source.path);
    }
    projects = await ProjectStore.open(
      databaseFactoryFfi,
      inMemoryDatabasePath,
    );

    community = await Community.open(
      projects.database,
      onGuidelinesAccepted: () => rescan = library.uploads!.sync(rescan: true),
    );
    spots = SharedSpots.device(allowLocalHttp: false);
    api = FakeUploadApi();
    library = CaptureLibrary(
      openRepository: () async => repository,
      uploadApi: api,
      canSyncCapture: (_) => community.guidelinesAccepted,
    );
    await library.open();
    await library.uploads!.sync();
  });

  tearDown(() async {
    await library.close();
    await spots.close();
    await projects.database.close();
    await root.delete(recursive: true);
  });

  Widget scoped(Widget home) => CommunityScope(
    community: community,
    spots: spots,
    child: MaterialApp(home: home),
  );

  testWidgets('upgrade holds queued originals and prompts on retry', (
    tester,
  ) async {
    expect(api.calls, isEmpty);
    await tester.pumpWidget(scoped(SavedCapturesScreen(library: library)));
    await tester.tap(find.text('Retry uploads'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(api.calls, isEmpty);
  });

  testWidgets(
    'reopening a review waits for agreement and releases pending uploads',
    (tester) async {
      await tester.pumpWidget(
        scoped(CaptureDetailScreen(library: library, id: review.id)),
      );
      await tester.tap(find.text('Review photograph'));
      await tester.pumpAndSettle();
      expect(find.text('Community guidelines'), findsOneWidget);
      expect(find.text('Confirm photo'), findsNothing);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(
        library.repository!.records
            .singleWhere((record) => record.id == review.id)
            .state,
        CaptureState.review,
      );
      await tester.runAsync(() async {
        await community.acceptGuidelines();
        await rescan;
      });
      await tester.pumpAndSettle();
      await tester.tap(find.text('Review photograph'));
      await tester.pumpAndSettle();
      expect(find.text('Confirm photo'), findsOneWidget);
      expect(api.calls.map((record) => record.id), [intent().id]);
    },
  );
}
