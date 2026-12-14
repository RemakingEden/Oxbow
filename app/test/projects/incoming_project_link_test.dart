import 'package:flutter_test/flutter_test.dart';
import 'package:rewilding_app/projects/incoming_project_link.dart';

void main() {
  const spotId = '22222222-2222-4222-8222-222222222222';

  test('reads a project and optional spot from an app link', () {
    final uri = Uri(
      scheme: 'oxbow',
      host: 'open',
      queryParameters: {
        'projectUrl': 'https://photos.example.org/field/',
        'spotId': spotId,
      },
    );
    final link = IncomingProjectLink.fromUri(uri);
    expect(link?.projectUrl, 'https://photos.example.org/field');
    expect(link?.spotId, spotId);
    expect(
      IncomingProjectLink.fromUri(
        Uri.parse('oxbow://open?projectUrl=https%3A%2F%2Fphotos.example.org'),
      )?.spotId,
      isNull,
    );
  });

  test('still accepts links issued before the rename', () {
    final link = IncomingProjectLink.fromUri(
      Uri.parse('arta://open?projectUrl=https%3A%2F%2Fphotos.example.org'),
    );
    expect(link?.projectUrl, 'https://photos.example.org');
  });

  test('reads the same project and spot from a future verified website link', () {
    final link = IncomingProjectLink.fromUri(
      Uri.parse(
        'https://viewer.example.org/?projectUrl=https%3A%2F%2Fphotos.example.org&spotId=$spotId',
      ),
    );
    expect(link?.projectUrl, 'https://photos.example.org');
    expect(link?.spotId, spotId);
  });

  test('rejects malformed and credential-bearing links', () {
    for (final raw in [
      'arta://open?spotId=$spotId',
      'arta://open?projectUrl=http%3A%2F%2Fphotos.example.org',
      'arta://open?projectUrl=https%3A%2F%2Fuser%3Apass%40photos.example.org',
      'arta://open?projectUrl=https%3A%2F%2Fphotos.example.org%2F%3Ftoken%3Dsecret',
      'arta://open?projectUrl=https%3A%2F%2Fphotos.example.org&spotId=wrong',
      'arta://open?projectUrl=https%3A%2F%2Fphotos.example.org&projectUrl=https%3A%2F%2Fother.org',
      'arta://other?projectUrl=https%3A%2F%2Fphotos.example.org',
    ]) {
      expect(IncomingProjectLink.fromUri(Uri.parse(raw)), isNull, reason: raw);
    }
  });
}
