import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:rewilding_app/community/community.dart';
import 'package:rewilding_app/community/community_scope.dart';
import 'package:rewilding_app/community/reports.dart';
import 'package:rewilding_app/spots/shared_spots.dart';
import 'package:rewilding_app/spots/spot_api.dart';

import '../access/test_secrets.dart';
import '../spots/fixtures.dart';
import '../spots/history_fixtures.dart';

class _UnusedCommunity extends Fake implements Community {}

void main() {
  testWidgets(
    'queue previews survive cancelled actions and reload after dismissal',
    (tester) async {
      final secrets = TestSecrets();
      await secrets.write(meadow, 'a' * 64);
      addTearDown(secrets.dispose);
      var dismissed = false;
      var previews = 0;
      final spots = SharedSpots(
        openCache: () => throw StateError('Unexpected cache read'),
        api: SpotApi(
          allowLocalHttp: false,
          createClient: () => MockClient((request) async {
            switch (request.url.path) {
              case '/api/v1/project':
                return http.Response(jsonEncode(meadow.toJson()), 200);
              case '/api/v1/admin/reports':
                return http.Response(
                  jsonEncode([
                    if (!dismissed)
                      {
                        'id': repeatId,
                        'spot': summary()['spotId'],
                        'kind': 'repeat',
                        'blockable': false,
                        'reasons': ['Privacy concern'],
                      },
                  ]),
                  200,
                );
              case '/api/v1/observations/$repeatId/image':
                previews++;
                return http.Response('', 404);
              case '/api/v1/admin/reports/$repeatId':
                dismissed = request.method == 'DELETE';
                return http.Response('', 204);
              default:
                throw StateError('Unexpected request');
            }
          }),
        ),
      );
      addTearDown(spots.close);
      await tester.pumpWidget(
        CommunityScope(
          community: _UnusedCommunity(),
          spots: spots,
          child: MaterialApp(home: ReportQueue(meadow, secrets)),
        ),
      );
      await tester.pumpAndSettle();
      final intro = find.textContaining(
        'Review photos reported in this project.',
      );
      expect(intro, findsOneWidget);
      expect(
        tester.getTopLeft(intro).dy,
        lessThan(tester.getTopLeft(find.text('Privacy concern')).dy),
      );
      expect(find.text('Preview unavailable'), findsOneWidget);
      expect(find.text('Block uploads'), findsNothing);
      await tester.tap(find.text('Delete photo'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('Privacy concern'), findsOneWidget);
      expect(previews, 1);
      await tester.tap(find.text('Dismiss'));
      await tester.pumpAndSettle();
      expect(intro, findsOneWidget);
      expect(find.widgetWithText(Card, 'No reported photos'), findsOneWidget);
    },
  );
}
