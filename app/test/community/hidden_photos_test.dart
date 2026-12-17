import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rewilding_app/access/project_access.dart';
import 'package:rewilding_app/access/project_access_api.dart';
import 'package:rewilding_app/access/project_access_panel.dart';
import 'package:rewilding_app/community/community.dart';
import 'package:rewilding_app/community/community_scope.dart';
import 'package:rewilding_app/projects/project.dart';
import 'package:rewilding_app/spots/shared_spots.dart';

import '../access/test_secrets.dart';
import '../spots/fixtures.dart';
import '../spots/history_fixtures.dart';

class _Access extends Fake implements ProjectAccessApi {
  @override
  Future<ProjectAccess> check(Project project, {String? secret}) async =>
      ProjectAccess(
        installationId: project.installationId,
        isAdministrator: secret != null,
        canCreateSpots: secret != null,
      );
}

class _OfflineSpots extends Fake implements SharedSpots {
  @override
  Future<Uint8List> hiddenPhotoPreview(
    Project project,
    String observationId,
  ) async => throw StateError('Offline');
}

class _LocalSettings extends Fake implements Community {
  final photos = [repeatId];
  final contributors = ['abcdef12' * 8];

  @override
  List<String> hiddenPhotoIds(Project project) => photos.toList();

  @override
  List<String> blockedContributorIds(Project project) => contributors.toList();

  @override
  Future<void> unhide(Project project, String observationId) async {
    if (project == meadow) photos.remove(observationId);
  }

  @override
  Future<void> unblock(Project project, String contributorId) async {
    if (project == meadow) contributors.remove(contributorId);
  }
}

void main() {
  Future<void> mount(WidgetTester tester, {bool administrator = false}) async {
    final secrets = TestSecrets();
    addTearDown(secrets.dispose);
    if (administrator) await secrets.write(meadow, 'a' * 64);
    await tester.pumpWidget(
      CommunityScope(
        community: _LocalSettings(),
        spots: _OfflineSpots(),
        child: MaterialApp(
          home: Scaffold(
            body: ProjectAccessPanel(
              project: meadow,
              api: _Access(),
              secrets: secrets,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('administrators can open hidden photos alongside reports', (
    tester,
  ) async {
    await mount(tester, administrator: true);
    expect(find.text('Reported photos'), findsOneWidget);
    await tester.tap(find.text('Hidden photos'));
    await tester.pumpAndSettle();
    expect(find.text('Unhide'), findsOneWidget);
  });

  testWidgets(
    'visitors can unhide offline and unblock separately without access to reports',
    (tester) async {
      await mount(tester);
      expect(find.text('Visitor access'), findsOneWidget);
      expect(find.text('Reported photos'), findsNothing);
      await tester.tap(find.text('Hidden photos'));
      await tester.pumpAndSettle();
      expect(find.text('Preview unavailable'), findsOneWidget);
      await tester.tap(find.text('Unhide'));
      await tester.pumpAndSettle();
      expect(find.text('No hidden photos'), findsOneWidget);
      expect(find.textContaining('abcdef12'), findsOneWidget);
      expect(find.textContaining('abcdef12' * 8), findsNothing);
      await tester.tap(find.text('Unblock'));
      await tester.pumpAndSettle();
      expect(find.text('No blocked contributors'), findsOneWidget);
    },
  );
}
