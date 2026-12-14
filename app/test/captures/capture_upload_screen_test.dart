import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:rewilding_app/captures/capture_files.dart';
import 'package:rewilding_app/captures/capture_library.dart';
import 'package:rewilding_app/captures/capture_repository.dart';
import 'package:rewilding_app/captures/capture_store.dart';
import 'package:rewilding_app/captures/capture_upload.dart';
import 'package:rewilding_app/captures/saved_captures_screen.dart';

import 'capture_uploads_test.dart' show FakeUploadApi;
import 'fixtures.dart';

void main() {
  sqfliteFfiInit();
  late Directory root;
  late CaptureLibrary library;
  late FakeUploadApi api;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('upload-ui-');
    final cache = await Directory('${root.path}/cache').create();
    final repository = CaptureRepository(
      await CaptureStore.open(
        databaseFactoryFfi,
        '${root.path}/captures.sqlite',
      ),
      CaptureFiles(Directory('${root.path}/originals'), cache),
    );
    final source = await File('${cache.path}/CAP.jpg')
        .writeAsBytes(File('test/fixtures/map_tile.png').readAsBytesSync());
    await repository.prepare(intent());
    await repository.save(intent().id, source.path);
    api = FakeUploadApi()
      ..handler = (_) async =>
          throw const CaptureUploadFailure(UploadFailureKind.network);
    library = CaptureLibrary(
      openRepository: () => Future.value(repository),
      uploadApi: api,
    );
    await library.open();
    await library.uploads!.sync();
  });
  tearDown(() async {
    await library.close();
    await root.delete(recursive: true);
  });
  testWidgets(
    'list shows upload failure and retries all without changing saved photo',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(home: SavedCapturesScreen(library: library)),
      );
      expect(
        find.text('Upload failed — original saved on this phone'),
        findsOneWidget,
      );
      expect(find.text('Retry uploads'), findsOneWidget);
      api.handler = null;
      await tester.runAsync(() async {
        await tester.tap(find.text('Retry uploads'));
        await library.uploads!.sync();
      });
      await tester.pumpAndSettle();
      expect(
        find.text('Uploaded — original kept on this phone'),
        findsOneWidget,
      );
      expect(library.repository!.records.single.relativePath, isNotNull);
    },
  );
  testWidgets(
    'detail separates upload retry from local save and updates receipt status',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: CaptureDetailScreen(library: library, id: intent().id),
        ),
      );
      expect(
        find.text(
          const CaptureUploadFailure(UploadFailureKind.network).message,
        ),
        findsOneWidget,
      );
      expect(
        find.text('Upload failed — original saved on this phone'),
        findsNothing,
      );
      expect(
        find.text(
          'This spot will appear on the shared map after its upload succeeds.',
        ),
        findsNothing,
      );
      expect(find.text('Retry save'), findsNothing);
      expect(find.text('Photo spot'), findsOneWidget);
      expect(find.text('Spot upload failed'), findsOneWidget);
      expect(find.text('About this spot'), findsOneWidget);
      expect(find.textContaining('Capture position:'), findsNothing);
      expect(find.textContaining('Timezone offset:'), findsNothing);
      expect(find.textContaining('Orientation:'), findsNothing);
      expect(find.text(intent().baseUrl), findsNothing);
      expect(find.byType(Image), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('Spot upload failed')).dy,
        greaterThan(tester.getBottomLeft(find.byType(Image)).dy),
      );
      await tester.ensureVisible(find.text('Retry'));
      await tester.pumpAndSettle();
      api.handler = null;
      await tester.runAsync(() async {
        await tester.tap(find.text('Retry'));
        await library.uploads!.sync();
      });
      await tester.pumpAndSettle();
      expect(
        find.text('Uploaded — original kept on this phone'),
        findsOneWidget,
      );
      expect(find.text('Retry'), findsNothing);
    },
  );
  testWidgets('detail offers Retry and Cancel; Cancel keeps the original', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: CaptureDetailScreen(library: library, id: intent().id),
      ),
    );
    await tester.ensureVisible(find.text('Cancel'));
    expect(find.text('Retry'), findsOneWidget);
    await tester.runAsync(() async {
      await tester.tap(find.text('Cancel'));
      final deadline = DateTime.now().add(const Duration(seconds: 2));
      while (library.repository!.records.single.upload!.cancelled != true &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    });
    await tester.pump();
    expect(library.repository!.records.single.upload!.cancelled, isTrue);
    expect(
      await tester.runAsync(
        () => library.repository!.files
            .file(library.repository!.records.single.relativePath!)
            .exists(),
      ),
      isTrue,
    );
  });
  testWidgets('damaged capture metadata has no retry action or invented name', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await library.repository!.store.database.update(
        'captures',
        {'intent': '{broken'},
        where: 'id = ?',
        whereArgs: [intent().id],
      );
      await library.repository!.reconcile();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: CaptureDetailScreen(library: library, id: intent().id),
      ),
    );
    expect(find.text('Damaged capture metadata'), findsOneWidget);
    expect(find.text('Recovered photograph'), findsNothing);
    expect(find.text('Retry save'), findsNothing);
  });
  testWidgets(
    'idle unconfirmed upload offers retry after receipt persistence failure',
    (tester) async {
      await tester.runAsync(() async {
        api.handler = null;
        await library.repository!.store.database.execute(
          "CREATE TRIGGER fail_receipt BEFORE UPDATE ON capture_uploads WHEN NEW.state = 'uploaded' BEGIN SELECT RAISE(ABORT, 'full'); END",
        );
        await library.uploads!.sync();
      });
      await tester.pumpWidget(
        MaterialApp(
          home: CaptureDetailScreen(library: library, id: intent().id),
        ),
      );
      expect(
        find.text('Uploading — original saved on this phone'),
        findsNothing,
      );
      expect(find.text('Retry'), findsOneWidget);
      await tester.runAsync(() async {
        await library.repository!.store.database.execute(
          'DROP TRIGGER fail_receipt',
        );
        await tester.tap(find.text('Retry'));
        await library.uploads!.sync();
      });
      await tester.pumpAndSettle();
      expect(
        find.text('Uploaded — original kept on this phone'),
        findsOneWidget,
      );
    },
  );
  testWidgets('detail can retry when the queue record could not be created', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await library.repository!.store.database.delete('capture_uploads');
      await library.repository!.store.database.execute(
        "CREATE TRIGGER fail_queue BEFORE INSERT ON capture_uploads BEGIN SELECT RAISE(ABORT, 'full'); END",
      );
      await library.uploads!.sync();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: CaptureDetailScreen(library: library, id: intent().id),
      ),
    );
    expect(find.text('Retry'), findsOneWidget);
    await tester.runAsync(() async {
      await library.repository!.store.database.execute(
        'DROP TRIGGER fail_queue',
      );
      api.handler = null;
      await tester.tap(find.text('Retry'));
      await library.uploads!.sync();
    });
    await tester.pumpAndSettle();
    expect(find.text('Uploaded — original kept on this phone'), findsOneWidget);
  });
}
