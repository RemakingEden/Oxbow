import 'package:flutter/services.dart';
import 'package:rewilding_app/community/contributor_ids.dart';
import 'package:rewilding_app/captures/capture_blocked_dialog.dart';

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rewilding_app/captures/capture_record.dart';
import 'package:rewilding_app/captures/capture_upload.dart';
import 'package:rewilding_app/community/community.dart';
import 'package:rewilding_app/community/community_scope.dart';
import 'package:rewilding_app/community/reports.dart';
import 'package:rewilding_app/projects/project_store.dart';
import 'package:rewilding_app/spots/shared_spots.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../captures/fixtures.dart' show intent;
import '../spots/fixtures.dart';
import '../spots/history_fixtures.dart';

void main() {
  sqfliteFfiInit();
  late Community community;
  late SharedSpots spots;
  setUp(() async {
    final store = await ProjectStore.open(
      databaseFactoryFfi,
      inMemoryDatabasePath,
    );
    addTearDown(store.database.close);
    community = await Community.open(
      store.database,
      captures: () => [
        CaptureRecord(
          id: referenceId,
          state: CaptureState.complete,
          intent: intent(id: referenceId),
          upload: const CaptureUpload(
            state: UploadState.uploaded,
            metadataJson: '{}',
          ),
        ),
      ],
    );
    spots = SharedSpots.device(allowLocalHttp: false);
    addTearDown(spots.close);
  });

  testWidgets('clipboard and support draft use only the public project hash', (
    tester,
  ) async {
    final token = community.token(meadow);
    final id = sha256.convert(utf8.encode(token)).toString();
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = call.arguments['text'] as String;
        }
        return null;
      },
    );
    await tester.pumpWidget(
      CommunityScope(
        community: community,
        spots: spots,
        child: const MaterialApp(
          home: Scaffold(body: ContributorIds(projects: [meadow])),
        ),
      ),
    );
    await tester.tap(find.text('Contributor IDs'));
    await tester.pumpAndSettle();
    expect(find.text(id), findsOneWidget);
    await tester.tap(find.byTooltip('Copy contributor ID'));
    await tester.pump();
    expect(copied, id);
    final draft = blockedSupportEmail(meadow.name, id);
    expect(draft.path, 'support@oxbowapp.io');
    expect(draft.scheme, 'mailto');
    expect(draft.queryParameters['body'], contains(id));
    expect(draft.queryParameters['body'], contains(meadow.name));
    expect(draft.toString(), isNot(contains(token)));
  });
  testWidgets(
    'blocked popup keeps the contributor ID in the email draft only',
    (tester) async {
      final id = community.contributorId(meadow.baseUrl, meadow.installationId);
      Uri? draft;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/url_launcher'),
        (call) async {
          if (call.method == 'launch') {
            draft = Uri.parse(call.arguments['url'] as String);
          }
          return true;
        },
      );
      await tester.pumpWidget(
        CommunityScope(
          community: community,
          spots: spots,
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showCaptureBlockedDialog(context, meadow),
                  child: const Text('Take photo'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Take photo'));
      await tester.pumpAndSettle();
      expect(find.text(blockedExplanation), findsOneWidget);
      expect(find.text(id), findsNothing);
      expect(find.text('Your contributor ID'), findsNothing);
      expect(find.byTooltip('Copy contributor ID'), findsNothing);
      await tester.tap(find.text(supportEmail));
      await tester.pumpAndSettle();
      expect(draft, blockedSupportEmail(meadow.name, id));
    },
  );

  Future<void> openMenu(
    WidgetTester tester,
    String? author, {
    String id = repeatId,
  }) async {
    await tester.pumpWidget(
      CommunityScope(
        community: community,
        spots: spots,
        child: MaterialApp(
          home: Scaffold(body: PhotoMenu(meadow, id, author, () {})),
        ),
      ),
    );
    await tester.tap(find.byTooltip('Photo options'));
    await tester.pumpAndSettle();
  }

  testWidgets('my photo only offers local hiding', (tester) async {
    final author = sha256
        .convert(utf8.encode(community.token(meadow)))
        .toString();
    await openMenu(tester, author);
    expect(find.text('Hide photo'), findsOneWidget);
    expect(find.text('Report photo'), findsNothing);
    expect(find.text('Report contributor'), findsNothing);
    expect(find.text('Hide user'), findsNothing);
  });

  testWidgets('a saved legacy upload is recognized only in its project', (
    tester,
  ) async {
    await openMenu(tester, null, id: referenceId);
    expect(find.text('Report photo'), findsNothing);
    expect(find.text('Hide photo'), findsOneWidget);
    expect(community.ownsPhoto(forest, referenceId, null), isFalse);
  });

  testWidgets('another contributor retains all actions', (tester) async {
    await openMenu(tester, 'b' * 64);
    for (final action in [
      'Hide photo',
      'Report photo',
      'Report contributor',
      'Hide user',
    ]) {
      expect(find.text(action), findsOneWidget);
    }
  });

  testWidgets('unidentified photos still allow individual reports', (
    tester,
  ) async {
    await openMenu(tester, null);
    expect(find.text('Report photo'), findsOneWidget);
    expect(find.text('Hide user'), findsNothing);
  });
}
