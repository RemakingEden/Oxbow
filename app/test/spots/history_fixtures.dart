import 'fixtures.dart';

const referenceId = '22222222-2222-4222-8222-222222222222';
const repeatId = '33333333-3333-4333-8333-333333333333';
Map<String, dynamic> observation({
  String id = referenceId,
  String at = '2026-11-02T12:00:00.123456Z',
}) => {
  'observationId': id,
  'capturedAt': at,
  'receivedAt': '2026-11-03T12:00:00.123456Z',
  'image': summary()['image'],
};
Map<String, dynamic> historyPage(
  List<Map<String, dynamic>> rows, {
  String? cursor,
}) => {
  'installationId': meadow.installationId,
  'spotId': summary()['spotId'],
  'referenceObservationId': referenceId,
  'observations': rows,
  'nextCursor': cursor,
};
