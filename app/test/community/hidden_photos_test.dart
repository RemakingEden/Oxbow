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
import 'package:rewilding_app/spots/shared_spot.dart';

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
  bool missing = false;
  bool restored = false;
  @override
  Future<Uint8List> hiddenPhotoPreview(
    Project project,
    String observationId,
  ) async {
    if (missing) throw const SpotReadFailure(SpotFailureKind.expired);
    if (restored) return Uint8List.fromList(referenceBytes);
    throw StateError('Offline');
  }
}

class _LocalSettings extends Fake implements Community {
  final photos = [repeatId];
  final missing = <String>{};
  @override
  bool photoMissing(Project project, String id) => missing.contains(id);
  @override
  Future<void> setPhotoMissing(Project project, String id, bool value) async {
    if (value) {
      missing.add(id);
    } else {
      missing.remove(id);
    }
  }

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
  late _OfflineSpots spots;
  Future<void> mount(WidgetTester tester, {bool administrator = false}) async {
    final secrets = TestSecrets();
    addTearDown(secrets.dispose);
    if (administrator) await secrets.write(meadow, 'a' * 64);
    await tester.pumpWidget(
      CommunityScope(
        community: _LocalSettings(),
        spots: spots = _OfflineSpots(),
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

  testWidgets('missing photos disappear without changing contributor blocks', (
    tester,
  ) async {
    await mount(tester);
    spots.missing = true;
    await tester.tap(find.text('Hidden photos'));
    await tester.pumpAndSettle();
    expect(find.text('No hidden photos'), findsOneWidget);
    expect(find.text('Unhide'), findsNothing);
    expect(find.text('Preview unavailable'), findsNothing);
    expect(find.text('Unblock'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    spots.missing = false;
    await tester.tap(find.text('Hidden photos'));
    await tester.pumpAndSettle();
    expect(find.text('No hidden photos'), findsOneWidget);
    expect(find.text('Unhide'), findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();
    spots.restored = true;
    await tester.tap(find.text('Hidden photos'));
    await tester.pumpAndSettle();
    expect(find.text('Unhide'), findsOneWidget);
  });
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
