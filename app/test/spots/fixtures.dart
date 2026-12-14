import 'package:crypto/crypto.dart';
import 'package:rewilding_app/projects/project.dart';

const meadow = Project(
  installationId: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  name: 'Meadow',
  baseUrl: 'https://meadow.example',
  allowVisitorSpotCreation: false,
  tileUrl: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
  attribution: 'OSM',
);
const forest = Project(
  installationId: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
  name: 'Forest',
  baseUrl: 'https://forest.example',
  allowVisitorSpotCreation: true,
  tileUrl: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
  attribution: 'OSM',
);
final referenceBytes = [255, 216, 255, 224, 1, 2, 3, 255, 217];
Map<String, dynamic> summary({
  String id = '11111111-1111-4111-8111-111111111111',
  String? observationId,
  String name = 'Old oak',
  double latitude = 54,
  double longitude = -2,
}) => {
  'spotId': id,
  'observationId':
      observationId ??
      (id == '11111111-1111-4111-8111-111111111111'
          ? '22222222-2222-4222-8222-222222222222'
          : id),
  'name': name,
  'position': {'latitude': latitude, 'longitude': longitude},
  'capturedAt': '2026-11-02T12:00:00.123456Z',
  'image': {
    'checksum': sha256.convert(referenceBytes).toString(),
    'length': referenceBytes.length,
    'mediaType': 'image/jpeg',
  },
};
