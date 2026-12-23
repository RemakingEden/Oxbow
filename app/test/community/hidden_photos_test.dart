import 'dart:io';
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
    if (restored) return File('test/fixtures/reference.jpg').readAsBytesSync();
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
  List<String> hiddenContributorIds(Project project) => contributors.toList();

  @override
  Future<void> unhide(Project project, String observationId) async {
    if (project == meadow) photos.remove(observationId);
  }

  @override
  Future<void> unhideContributor(Project project, String contributorId) async {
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

  testWidgets(
    'hidden previews open fullscreen without labels and only unhide on request',
    (tester) async {
      await mount(tester);
      spots.restored = true;
      await tester.tap(find.text('Hidden photos'));
      await tester.pumpAndSettle();
      expect(find.textContaining(repeatId.substring(0, 8)), findsNothing);
      await tester.tap(find.byType(Image));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('fullscreen-photo-zoom')),
        findsOneWidget,
      );
      expect(find.byType(Slider), findsNothing);
      expect(find.byTooltip('Next photograph'), findsNothing);
      await tester.tap(find.byTooltip('Close fullscreen'));
      await tester.pumpAndSettle();
      expect(find.text('Unhide'), findsOneWidget);
      await tester.tap(find.byType(Image));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Unhide'));
      await tester.pumpAndSettle();
      expect(find.text('No hidden photos'), findsOneWidget);
    },
  );

  testWidgets('missing photos disappear without changing hidden users', (
    tester,
  ) async {
    await mount(tester);
    spots.missing = true;
    await tester.tap(find.text('Hidden photos'));
    await tester.pumpAndSettle();
    expect(find.text('No hidden photos'), findsOneWidget);
    expect(find.text('Unhide'), findsNothing);
    expect(find.text('Preview unavailable'), findsNothing);
    expect(find.text('Unhide user'), findsOneWidget);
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
    'visitors can unhide offline and unhide users separately without access to reports',
    (tester) async {
      await mount(tester);
      expect(
        find.text('Only administrators can create spots.'),
        findsOneWidget,
      );
      expect(find.text('Reported photos'), findsNothing);
      expect(find.text('Blocked users'), findsNothing);
      await tester.tap(find.text('Hidden photos'));
      await tester.pumpAndSettle();
      expect(find.text('Hidden users'), findsOneWidget);
      expect(find.text('Preview unavailable'), findsOneWidget);
      await tester.tap(find.text('Unhide'));
      await tester.pumpAndSettle();
      expect(find.text('No hidden photos'), findsOneWidget);
      expect(find.textContaining('abcdef12'), findsOneWidget);
      expect(find.textContaining('abcdef12' * 8), findsNothing);
      await tester.tap(find.text('Unhide user'));
      await tester.pumpAndSettle();
      expect(find.textContaining('on this device'), findsOneWidget);
      expect(find.widgetWithText(Card, 'No hidden photos'), findsOneWidget);
      expect(find.widgetWithText(Card, 'No hidden users'), findsOneWidget);
    },
  );
}
