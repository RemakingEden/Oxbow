import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:rewilding_app/access/administrator_secret_format.dart';
import 'package:rewilding_app/access/project_access_api.dart';
import 'package:rewilding_app/access/project_access_panel.dart';
import 'package:rewilding_app/projects/project_api.dart';

import '../projects/fixtures.dart';
import 'fixtures.dart';
import 'test_secrets.dart';

void main() {
  late TestSecrets secrets;
  late ProjectAccessApi api;
  var publicCreation = false;
  var online = true, revoked = false;
  late Future<bool> Function(String) authenticate;
  Completer<void>? gate;
  setUp(() {
    authenticate = (_) async => false;
    publicCreation = false;
    online = true;
    revoked = false;
    gate = null;
    secrets = TestSecrets();
    final client = MockClient((request) async {
      if (!online) throw http.ClientException('offline');
      final second = request.url.host == 'forest.example.org';
      final installation = second ? '22222222-2222-4222-8222-222222222222' : id;
      if (request.url.path.endsWith('/project')) {
        return http.Response(jsonEncode(discovery(id: installation)), 200);
      }
      await gate?.future;
      final token = request.headers['Authorization'];
      if (token != null &&
          (token != administratorAuthorization(secret) || revoked)) {
        return http.Response('{}', 401);
      }
      return http.Response(
        jsonEncode(
          access(
            installationId: installation,
            admin: token != null,
            create: publicCreation || token != null,
          ),
        ),
        200,
      );
    });
    api = ProjectAccessApi(ProjectApi(client, allowLocalHttp: false), client);
  });
  Future<void> mount(WidgetTester tester, {bool second = false}) async {
    final p = second
        ? project(
            installationId: '22222222-2222-4222-8222-222222222222',
            url: 'https://forest.example.org',
          )
        : project();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ProjectAccessPanel(
            key: ValueKey(p.installationId),
            project: p,
            api: api,
            secrets: secrets,
            onPrepareLocalSpot: () {},
            authenticate: (reason) => authenticate(reason),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('access status has its own readable accessibility label', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      await mount(tester);
      expect(find.text('Visitor access'), findsNothing);
      expect(find.text('Administrator access'), findsOneWidget);
      expect(
        tester
            .getSemantics(find.text('Only administrators can create spots.'))
            .getSemanticsData()
            .label,
        'Only administrators can create spots.',
      );
    } finally {
      semantics.dispose();
    }
  });
  testWidgets('shows when anyone can create spots', (tester) async {
    publicCreation = true;
    await mount(tester);
    expect(find.text('Anyone can create spots.'), findsOneWidget);
  });

  testWidgets('obscures input and unlocks administrator access', (
    tester,
  ) async {
    await mount(tester);
    expect(find.text('Only administrators can create spots.'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).obscureText, true);
    await tester.enterText(find.byType(TextField), secret);
    await tester.tap(find.text('Unlock'));
    await tester.pumpAndSettle();
    expect(find.text('Administrator access verified'), findsOneWidget);
    expect(find.text('You can create spots.'), findsOneWidget);
    expect(find.text('Check access'), findsNothing);
    expect(find.byType(TextField), findsNothing);
    expect(find.text('Unlock'), findsNothing);
    expect(find.byTooltip('Show administrator password'), findsOneWidget);
    expect(find.text('Prepare local spot'), findsNothing);
    expect(
      find.textContaining('The original is saved on this phone first.'),
      findsNothing,
    );
    expect(await secrets.read(project()), secret);
    final hidden = find.widgetWithText(ListTile, 'Hidden photos');
    final reports = find.widgetWithText(ListTile, 'Reported photos');
    expect(hidden, findsOneWidget);
    expect(reports, findsOneWidget);
    expect(tester.getTopLeft(hidden).dx, tester.getTopLeft(reports).dx);
    expect(
      tester.getBottomLeft(reports).dy,
      lessThan(tester.getTopLeft(find.text('Administrator password')).dy),
    );
    expect(find.text(secret), findsNothing);
  });
  testWidgets(
    'copy reuses only the active reveal without extending its lifetime',
    (tester) async {
      await secrets.write(project(), secret);
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('com.oxbowapp.oxbow/administrator'),
        (call) async {
          expect(call.method, 'copyPassword');
          final args = call.arguments as Map;
          expect(args['expirySeconds'], 300);
          copied = args['password'] as String;
          return true;
        },
      );
      var allowed = false;
      var checks = 0;
      authenticate = (_) async {
        checks++;
        return allowed;
      };
      await mount(tester);
      final show = find.byTooltip('Show administrator password');
      final copy = find.byTooltip('Copy administrator password');
      await tester.tap(show);
      await tester.pumpAndSettle();
      expect(find.text(secret), findsNothing);
      await tester.tap(copy);
      await tester.pumpAndSettle();
      expect(copied, isNull);
      allowed = true;
      await tester.tap(show);
      await tester.pumpAndSettle();
      expect(find.text(secret), findsOneWidget);
      await tester.pump(const Duration(seconds: 20));
      await tester.tap(copy);
      await tester.pumpAndSettle();
      expect(checks, 3);
      expect(copied, secret);
      expect(find.text(secret), findsOneWidget);
      copied = null;
      await tester.pump(const Duration(seconds: 10));
      expect(find.text(secret), findsNothing);
      await tester.tap(copy);
      await tester.pumpAndSettle();
      expect(copied, secret);
      expect(find.text(secret), findsNothing);
      expect(checks, 4);
    },
  );
  testWidgets(
    'conceals the password on demand, on leaving settings and on backgrounding',
    (tester) async {
      await secrets.write(project(), secret);
      var copyChecks = 0;
      authenticate = (reason) async {
        if (reason.contains('copy')) {
          copyChecks++;
          return false;
        }
        return true;
      };
      Future<void> expectCopyPrompt() async {
        final previous = copyChecks;
        await tester.tap(find.byTooltip('Copy administrator password'));
        await tester.pumpAndSettle();
        expect(copyChecks, previous + 1);
      }

      await mount(tester);
      Future<void> reveal() async {
        await tester.tap(find.byTooltip('Show administrator password'));
        await tester.pumpAndSettle();
        expect(find.text(secret), findsOneWidget);
      }

      await reveal();
      await tester.tap(find.byTooltip('Hide administrator password'));
      await tester.pumpAndSettle();
      expect(find.text(secret), findsNothing);
      await expectCopyPrompt();
      await reveal();
      final nav = tester.state<NavigatorState>(find.byType(Navigator));
      unawaited(
        nav.push<void>(MaterialPageRoute(builder: (_) => const Scaffold())),
      );
      await tester.pumpAndSettle();
      nav.pop();
      await tester.pumpAndSettle();
      expect(find.text(secret), findsNothing);
      await expectCopyPrompt();
      await reveal();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(find.text(secret), findsNothing);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      await expectCopyPrompt();
    },
  );
  testWidgets('PIN approval waits for resume and administrator verification', (
    tester,
  ) async {
    final approval = Completer<bool>();
    authenticate = (_) => approval.future;
    await secrets.write(project(), secret);
    await mount(tester);
    await tester.tap(find.byTooltip('Show administrator password'));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    approval.complete(true);
    await tester.pump();
    expect(find.text(secret), findsNothing);
    gate = Completer<void>();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    // A second focus change can arrive before the first check finishes.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(find.text(secret), findsNothing);
    gate!.complete();
    await tester.pumpAndSettle();
    expect(find.text(secret), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('a delayed approval cannot reveal a revoked password', (
    tester,
  ) async {
    final approval = Completer<bool>();
    authenticate = (_) => approval.future;
    await secrets.write(project(), secret);
    await mount(tester);
    await tester.tap(find.byTooltip('Show administrator password'));
    revoked = true;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    approval.complete(true);
    await tester.pumpAndSettle();
    expect(find.text(secret), findsNothing);
    expect(find.byTooltip('Show administrator password'), findsNothing);
  });
  testWidgets('reports incorrect secrets without persisting them', (
    tester,
  ) async {
    await mount(tester);
    await tester.enterText(find.byType(TextField), otherSecret);
    await tester.tap(find.text('Unlock'));
    await tester.pumpAndSettle();
    expect(find.textContaining('invalid or has been revoked'), findsOneWidget);
    expect(await secrets.read(project()), isNull);
  });
  testWidgets('forgetting access removes this project credential', (
    tester,
  ) async {
    await secrets.write(project(), secret);
    await mount(tester);
    await tester.tap(find.text('Forget administrator access'));
    await tester.pumpAndSettle();
    expect(await secrets.read(project()), isNull);
    expect(find.text('Administrator access verified'), findsNothing);
  });
  testWidgets(
    'switching projects clears input and does not carry administrator status',
    (tester) async {
      await secrets.write(project(), secret);
      await mount(tester);
      expect(find.text('Administrator access verified'), findsOneWidget);
      await mount(tester, second: true);
      expect(
        find.text('Only administrators can create spots.'),
        findsOneWidget,
      );
      expect(find.text('Administrator access verified'), findsNothing);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller?.text,
        isEmpty,
      );
    },
  );
  testWidgets(
    'offline access is unverified and retains a credential for retry',
    (tester) async {
      await secrets.write(project(), secret);
      online = false;
      await mount(tester);
      expect(find.text('Access not verified'), findsOneWidget);
      expect(await secrets.read(project()), secret);
      expect(find.textContaining('connection'), findsOneWidget);
      expect(find.text('Prepare local spot'), findsOneWidget);
      expect(
        find.textContaining('The original is saved on this phone first.'),
        findsOneWidget,
      );
    },
  );
  testWidgets('checking access disables conflicting controls', (tester) async {
    await mount(tester);
    gate = Completer<void>();
    await tester.enterText(find.byType(TextField), secret);
    await tester.tap(find.text('Unlock'));
    await tester.pump();
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Unlock'))
          .onPressed,
      isNull,
    );
    expect(tester.widget<TextField>(find.byType(TextField)).enabled, false);
    gate!.complete();
    await tester.pumpAndSettle();
    expect(find.text('Administrator access verified'), findsOneWidget);
  });
  testWidgets('resuming the app rechecks and removes revoked access', (
    tester,
  ) async {
    await secrets.write(project(), secret);
    await mount(tester);
    revoked = true;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('Administrator access verified'), findsNothing);
    expect(await secrets.read(project()), isNull);
  });
}
