import 'package:rewilding_app/projects/project.dart';

import '../projects/fixtures.dart';

const id = '11111111-1111-4111-8111-111111111111';
final secret = 'a' * 64;
final otherSecret = 'b' * 64;
Project project({
  String installationId = id,
  String url = 'https://meadow.example.org',
}) => Project.fromJson(discovery(id: installationId), url);
Map<String, Object?> access({
  String installationId = id,
  bool admin = false,
  bool create = false,
}) => {
  'installationId': installationId,
  'isAdministrator': admin,
  'canCreateSpots': create,
};
