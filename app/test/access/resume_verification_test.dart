import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:rewilding_app/access/project_access_api.dart';
import 'package:rewilding_app/access/project_access_panel.dart';
import 'package:rewilding_app/projects/project_api.dart';

import '../projects/fixtures.dart';
import 'fixtures.dart';
import 'test_secrets.dart';

void main() {
  testWidgets(
    'resume must recheck even when the pre-pause request is still pending',
    (tester) async {
      final secrets = TestSecrets();
      await secrets.write(project(), secret);
      final pending = Completer<http.Response>();
      var calls = 0;
      var revoked = false;
      final client = MockClient((request) async {
        if (request.url.path.endsWith('/project')) {
          return http.Response(jsonEncode(discovery()), 200);
        }
        calls++;
        if (calls == 1) return pending.future;
        if (revoked) return http.Response('{}', 401);
        return http.Response(
          jsonEncode(access(admin: true, create: true)),
          200,
        );
      });
      await tester.pumpWidget(
        MaterialApp(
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
      );
      await tester.pump();
      expect(calls, 1);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      revoked = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      pending.complete(
        http.Response(jsonEncode(access(admin: true, create: true)), 200),
      );
      await tester.pumpAndSettle();
      expect(find.text('Administrator access verified'), findsNothing);
      expect(calls, greaterThanOrEqualTo(2));
    },
  );
}
