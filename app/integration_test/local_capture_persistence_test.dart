import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:rewilding_app/captures/capture_files.dart';
import 'package:rewilding_app/captures/capture_record.dart';
import 'package:rewilding_app/captures/capture_repository.dart';
import 'package:rewilding_app/captures/capture_store.dart';

import '../test/captures/fixtures.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'native original and interrupted completion survive reopen without duplicates',
    (tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      final root = await Directory(
        '${(await getApplicationSupportDirectory()).path}/capture-persistence-test',
      ).create(recursive: true);
      final cache = await Directory('${root.path}/cache')
          .create(recursive: true);
      final databasePath = '${root.path}/captures.sqlite';
      await deleteDatabase(databasePath);
      final original = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGN49f7ZfwAJRQO/bnifiwAAAABJRU5ErkJggg==',
      );
      final source = await File('${cache.path}/CAPnative.jpg')
          .writeAsBytes(original, flush: true);
      final files = CaptureFiles(Directory('${root.path}/originals'), cache);
      var store = await CaptureStore.open(databaseFactory, databasePath);
      var repository = CaptureRepository(store, files);
      try {
        final first = intent();
        await repository.prepare(first);
        await repository.save(first.id, source.path);
        final second = intent(
          id: '22222222-2222-4222-8222-222222222222',
          projectId: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
          baseUrl: 'https://forest.example',
          orientation: CaptureOrientation.landscapeLeft,
        );
        final secondSource = await File('${cache.path}/CAPnative2.jpg')
            .writeAsBytes(original, flush: true);
        await repository.prepare(second);
        await store.database.execute(
          "CREATE TRIGGER fail_completion BEFORE UPDATE OF state ON captures WHEN NEW.state = 'complete' BEGIN SELECT RAISE(ABORT, 'interrupted completion'); END",
        );
        await expectLater(
          repository.save(second.id, secondSource.path),
          throwsA(isA<CaptureFailure>()),
        );
        await secondSource.delete();
        await store.database.execute('DROP TRIGGER fail_completion');
        await repository.close();
        store = await CaptureStore.open(databaseFactory, databasePath);
        repository = CaptureRepository(store, files);
        await files.file('${first.id}.original').writeAsBytes([0]);
        await store.database.execute(
          "CREATE TRIGGER fail_attention BEFORE UPDATE OF state ON captures WHEN NEW.state = 'attention' BEGIN SELECT RAISE(ABORT, 'disk full'); END",
        );
        await repository.reconcile();
        expect(
          repository.records.singleWhere((r) => r.id == first.id).state,
          CaptureState.attention,
        );
        expect(
          repository.records.singleWhere((r) => r.id == second.id).state,
          CaptureState.complete,
        );
        await store.database.execute('DROP TRIGGER fail_attention');
        await files
            .file('${first.id}.original')
            .writeAsBytes(original, flush: true);
        await repository.reconcile();
        expect(
          repository.records.singleWhere((r) => r.id == first.id).state,
          CaptureState.complete,
        );
        expect(repository.records, hasLength(2));
        for (final record in repository.records) {
          expect(record.state, CaptureState.complete);
          expect(
            await files.file(record.relativePath!).readAsBytes(),
            original,
          );
        }
        final restored = repository.records.singleWhere(
          (r) => r.id == second.id,
        );
        expect(restored.intent!.baseUrl, 'https://forest.example');
        expect(
          restored.intent!.settings.orientation,
          CaptureOrientation.landscapeLeft,
        );
        await repository.reconcile();
        expect(repository.records, hasLength(2));
      } finally {
        await repository.close();
        await root.delete(recursive: true);
      }
    },
  );
}
