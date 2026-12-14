import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:rewilding_app/captures/spot_creation_access.dart';
import 'package:rewilding_app/projects/project.dart';

import '../access/test_secrets.dart';

Project creationProject({
  bool visitors = false,
  String id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  String url = 'https://meadow.example',
}) => Project(
  installationId: id,
  name: 'Meadow',
  baseUrl: url,
  allowVisitorSpotCreation: visitors,
  tileUrl: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
  attribution: 'OSM',
);
const savedSecret =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

class DelayedSecrets extends TestSecrets {
  Completer<String?>? nextRead;
  @override
  Future<String?> read(Project project) {
    final gate = nextRead;
    if (gate != null) {
      nextRead = null;
      return gate.future;
    }
    return super.read(project);
  }
}

void main() {
  late DelayedSecrets secrets;
  late SpotCreationAccess access;
  setUp(() {
    secrets = DelayedSecrets();
    access = SpotCreationAccess(secrets);
  });
  tearDown(() {
    access.dispose();
    secrets.dispose();
  });
  test(
    'no projects or restricted visitor projects cannot create a spot',
    () async {
      await access.updateProjects([]);
      expect(access.canCreateAnywhere, false);
      final project = creationProject();
      await access.updateProjects([project]);
      expect(access.canCreate(project), false);
      expect(access.canCreateAnywhere, false);
    },
  );
  test(
    'visitor creation policy enables its project without administrator access',
    () async {
      final project = creationProject(visitors: true);
      secrets.failRead = true;
      await access.updateProjects([project]);
      expect(access.canCreate(project), true);
      expect(access.canCreateAnywhere, true);
    },
  );
  test('saved administrator access changes eligibility immediately after write and delete', () async {
    final project = creationProject();
    await access.updateProjects([project]);
    await secrets.write(project, savedSecret);
    await Future<void>.delayed(Duration.zero);
    expect(access.canCreate(project), true);
    await secrets.delete(project);
    await Future<void>.delayed(Duration.zero);
    expect(access.canCreateAnywhere, false);
  });
  test(
    'address and installation changes cannot inherit administrator access',
    () async {
      final project = creationProject();
      await secrets.write(project, savedSecret);
      await access.updateProjects([project]);
      expect(access.canCreateAnywhere, true);
      for (final changed in [
        creationProject(url: 'https://moved.example'),
        creationProject(id: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'),
      ]) {
        await access.updateProjects([changed]);
        expect(access.canCreate(changed), false);
        expect(access.canCreate(project), false);
      }
    },
  );
  test(
    'unreadable or malformed credentials never grant creation access',
    () async {
      final project = creationProject();
      await secrets.write(project, 'invalid');
      await access.updateProjects([project]);
      expect(access.canCreateAnywhere, false);
      secrets.failRead = true;
      await access.refresh();
      expect(access.canCreateAnywhere, false);
      expect(access.hasReadError, true);
    },
  );
  test(
    'stale credential read cannot undo forgetting administrator access',
    () async {
      final project = creationProject();
      await secrets.write(project, savedSecret);
      await access.updateProjects([project]);
      final gate = Completer<String?>();
      secrets.nextRead = gate;
      final stale = access.refresh();
      await secrets.delete(project);
      await Future<void>.delayed(Duration.zero);
      gate.complete(savedSecret);
      await stale;
      expect(access.canCreateAnywhere, false);
    },
  );
  test(
    'slow credential storage for one project does not block another project',
    () async {
      final slow = creationProject();
      final fast = creationProject(
        id: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
        url: 'https://forest.example',
      );
      await secrets.write(fast, savedSecret);
      final gate = Completer<String?>();
      secrets.nextRead = gate;
      final loading = access.updateProjects([slow, fast]);
      await Future<void>.delayed(Duration.zero);
      expect(access.canCreate(fast), true);
      expect(access.checking, true);
      gate.complete(null);
      await loading;
      expect(access.canCreate(slow), false);
    },
  );
}
