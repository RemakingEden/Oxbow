import 'dart:io';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:rewilding_app/access/project_access_api.dart';
import 'package:rewilding_app/projects/project_api.dart';
import 'package:rewilding_app/spots/shared_spot.dart';
import 'package:rewilding_app/spots/shared_spots.dart';
import 'package:rewilding_app/spots/spot_cache.dart';
import 'package:rewilding_app/spots/spot_description.dart';
import 'package:rewilding_app/spots/spot_description_editor.dart';
import 'package:rewilding_app/spots/spot_detail_screen.dart';

import '../access/test_secrets.dart';
import 'fixtures.dart';
import 'shared_spots_test.dart' show FakeSpotApi;

class DescriptionApi extends FakeSpotApi {
  bool descriptionUnavailable = false;
  SpotDescription current = const SpotDescription(
    markdown: 'An **old oak** beside the path.',
    revision: 0,
  );
  @override
  Future<SpotDescription> description(project, spotId) async {
    if (descriptionUnavailable) {
      throw const SpotReadFailure(SpotFailureKind.unavailable);
    }
    return current;
  }

  @override
  Future<SpotDescription> updateDescription(
    project,
    spotId,
    SpotDescription previous,
    String markdown,
    String secret,
  ) async {
    current = SpotDescription(
      markdown: markdown,
      revision: current.revision + 1,
    );
    return current;
  }
}

void main() {
  sqfliteFfiInit();
  testWidgets('visitors read Markdown; verified administrators can edit it', (
    tester,
  ) async {
    Future<void> settle() async {
      for (var attempt = 0; attempt < 12; attempt++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    late Directory root;
    late SpotCache cache;
    await tester.runAsync(() async {
      root = await Directory.systemTemp.createTemp('description-widget-');
      cache = await SpotCache.open(
        databaseFactoryFfi,
        '${root.path}/spots.sqlite',
        Directory('${root.path}/references'),
      );
    });
    final api = DescriptionApi();
    final library = SharedSpots(openCache: () async => cache, api: api);
    await tester.runAsync(() => library.updateProjects([meadow]));
    final selected = ScopedSpot(meadow, library.spots.single.spot);
    await tester.runAsync(() => library.refreshDescription(selected));
    final secrets = TestSecrets();
    final client = MockClient((request) async {
      if (request.url.path == '/api/v1/access') {
        return http.Response(
          jsonEncode({
            'installationId': meadow.installationId,
            'isAdministrator': request.headers.containsKey('Authorization'),
            'canCreateSpots': true,
          }),
          200,
        );
      }
      return http.Response(jsonEncode(meadow.toJson()), 200);
    });
    final accessApi = ProjectAccessApi(
      ProjectApi(client, allowLocalHttp: false),
      client,
    );
    Widget screen(Key key) => MaterialApp(
      home: SpotDetailScreen(
        key: key,
        library: library,
        selected: selected,
        colour: 0xff447755,
        accessApi: accessApi,
        administratorSecrets: secrets,
      ),
    );
    await tester.pumpWidget(screen(const ValueKey('visitor')));
    await settle();
    await tester.scrollUntilVisible(find.text('About this spot'), 250);
    expect(find.text('About this spot'), findsOneWidget);
    expect(find.textContaining('old oak', findRichText: true), findsWidgets);
    expect(find.byKey(const ValueKey('edit-spot-description')), findsNothing);
    api.descriptionUnavailable = true;
    await tester.runAsync(
      () => tester
          .widget<RefreshIndicator>(find.byType(RefreshIndicator))
          .onRefresh(),
    );
    await settle();
    await tester.scrollUntilVisible(find.text('About this spot'), 250);
    expect(find.textContaining('old oak', findRichText: true), findsWidgets);
    expect(find.textContaining('Could not refresh this project'), findsNothing);
    api.descriptionUnavailable = false;
    await tester.runAsync(() => secrets.write(meadow, 'a' * 64));
    await tester.pumpWidget(screen(const ValueKey('admin')));
    await settle();
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('edit-spot-description')),
      250,
    );
    expect(find.byKey(const ValueKey('edit-spot-description')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('edit-spot-description')));
    await settle();
    expect(find.byType(SpotDescriptionEditor), findsOneWidget);
    expect(find.text('Edit description'), findsOneWidget);
    expect(find.text(selected.spot.name), findsWidgets);
    expect(find.text('${meadow.name} · administrator'), findsOneWidget);
    expect(find.text('Save description'), findsOneWidget);
    expect(
      find.text('Markdown supported · headings, lists, emphasis and links'),
      findsOneWidget,
    );
    expect(
      find.text('Use Markdown for headings, lists, emphasis and links.'),
      findsNothing,
    );
    expect(
      tester
          .getBottomLeft(
            find.text(
              'Markdown supported · headings, lists, emphasis and links',
            ),
          )
          .dy,
      lessThan(
        tester
            .getTopLeft(find.byKey(const ValueKey('spot-description-editor')))
            .dy,
      ),
    );
    await tester.enterText(
      find.byKey(const ValueKey('spot-description-editor')),
      'A **new** note.',
    );
    await tester.tap(find.text('Preview'));
    await settle();
    expect(
      find.text('Markdown supported · headings, lists, emphasis and links'),
      findsOneWidget,
    );
    expect(find.textContaining('new', findRichText: true), findsWidgets);
    await tester.tap(find.text('Save description'));
    await settle();
    expect(api.current.markdown, 'A **new** note.');
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(library.close);
    secrets.dispose();
    client.close();
    await tester.runAsync(() => root.delete(recursive: true));
  });
}
