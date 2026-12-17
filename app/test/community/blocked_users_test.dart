import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:rewilding_app/access/administrator_secret_format.dart';
import 'package:rewilding_app/access/administrator_secrets.dart';
import 'package:rewilding_app/access/project_access_api.dart';
import 'package:rewilding_app/access/project_access_panel.dart';
import 'package:rewilding_app/community/community.dart';
import 'package:rewilding_app/community/community_scope.dart';
import 'package:rewilding_app/community/report_service.dart';
import 'package:rewilding_app/projects/project.dart';
import 'package:rewilding_app/projects/project_api.dart';
import 'package:rewilding_app/spots/shared_spots.dart';
import 'package:rewilding_app/spots/spot_api.dart';

import '../access/fixtures.dart';
import '../access/test_secrets.dart';
import '../projects/fixtures.dart';

class _Community extends Fake implements Community {}

class _Spots extends Fake implements SharedSpots {
  _Spots(this.api);
  final SpotApi api;
  @override
  ReportService reportQueue(Project project, AdministratorSecrets secrets) =>
      ReportService(
        project,
        secrets,
        api,
        removeSpot: (_, _) async => fail('remove'),
        deletePhoto: (_, _) async => fail('delete'),
      );
}

void main() {
  final first = '1' * 64, second = '2' * 64;
  const path = '/api/v1/admin/blocked-contributors';
  late List<String> calls;
  late bool offline;
  Future<void> openSettings(
    WidgetTester tester, {
    bool admin = true,
    String? invalidPage,
  }) async {
    calls = [];
    offline = false;
    final secrets = TestSecrets();
    addTearDown(secrets.dispose);
    if (admin) await secrets.write(project(), secret);
    var removed = false;
    final client = MockClient((request) async {
      if (request.url.path.endsWith('/project')) {
        return http.Response(jsonEncode(discovery()), 200);
      }
      if (!request.url.path.startsWith(path)) {
        return http.Response(
          jsonEncode(access(admin: admin, create: admin)),
          200,
        );
      }
      calls.add(
        '${request.method} ${request.url.path}${request.url.hasQuery ? '?${request.url.query}' : ''}',
      );
      if (offline) throw http.ClientException('offline');
      if (request.headers['Authorization'] !=
              administratorAuthorization(secret) ||
          request.headers['X-Rewilding-Installation'] != id) {
        return http.Response('', 403);
      }
      if (request.method == 'DELETE' && request.url.path == '$path/$second') {
        removed = true;
        return http.Response('', 204);
      }
      final more = request.url.queryParameters['after'] == first;
      return http.Response(
        invalidPage ??
            jsonEncode({
              'contributors': [more ? second : first],
              'nextCursor': more || removed ? null : first,
            }),
        200,
      );
    });
    final api = SpotApi(createClient: () => client, allowLocalHttp: false);
    await tester.pumpWidget(
      CommunityScope(
        community: _Community(),
        spots: _Spots(api),
        child: MaterialApp(
          home: Scaffold(
            body: ProjectAccessPanel(
              project: project(),
              api: ProjectAccessApi(
                ProjectApi(client, allowLocalHttp: false),
                client,
              ),
              secrets: secrets,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String label) async {
    await tester.tap(find.text(label).last);
    await tester.pumpAndSettle();
  }

  testWidgets('only administrators can review project upload blocks', (
    tester,
  ) async {
    await openSettings(tester, admin: false);
    expect(find.text('Blocked users'), findsNothing);
    await openSettings(tester);
    expect(find.widgetWithText(ListTile, 'Blocked users'), findsOneWidget);
  });

  testWidgets('pages by cursor and confirms before unblocking then refreshes', (
    tester,
  ) async {
    await openSettings(tester);
    await tap(tester, 'Blocked users');
    expect(find.textContaining('11111111…'), findsOneWidget);
    expect(find.textContaining(first), findsNothing);
    expect(
      find.textContaining('Blocked users can’t upload photos to this project.'),
      findsOneWidget,
    );
    expect(
      find.textContaining(RegExp('hidden', caseSensitive: false)),
      findsNothing,
    );
    await tap(tester, 'Next');
    expect(find.textContaining('22222222…'), findsOneWidget);
    await tap(tester, 'Unblock');
    expect(
      find.textContaining('will be able to upload photos again'),
      findsOneWidget,
    );
    expect(find.textContaining('hidden'), findsNothing);
    await tap(tester, 'Cancel');
    expect(calls, ['GET $path', 'GET $path?after=$first']);
    await tap(tester, 'Unblock');
    await tap(tester, 'Unblock');
    expect(calls, [
      'GET $path',
      'GET $path?after=$first',
      'DELETE $path/$second',
      'GET $path',
    ]);
    expect(find.textContaining('11111111…'), findsOneWidget);
    expect(find.text('Next'), findsNothing);
  });

  testWidgets('offline reads can retry and failed unblocks retain the row', (
    tester,
  ) async {
    await openSettings(tester);
    offline = true;
    await tap(tester, 'Blocked users');
    expect(find.textContaining('connection'), findsOneWidget);
    expect(find.textContaining('Blocked users can’t upload'), findsOneWidget);
    offline = false;
    await tester.tap(find.byTooltip('Refresh'));
    await tester.pumpAndSettle();
    offline = true;
    await tap(tester, 'Unblock');
    await tap(tester, 'Unblock');
    expect(find.textContaining('Could not unblock'), findsOneWidget);
    expect(find.textContaining('11111111…'), findsOneWidget);
  });

  testWidgets('rejects a cursor outside the returned page', (tester) async {
    await openSettings(
      tester,
      invalidPage: jsonEncode({
        'contributors': [first],
        'nextCursor': second,
      }),
    );
    await tap(tester, 'Blocked users');
    expect(find.textContaining('Could not load'), findsOneWidget);
    expect(find.text('Unblock'), findsNothing);
  });
}
