import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:rewilding_app/access/administrator_secrets.dart';

import 'fixtures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));
  test(
    'credential storage separates installation identity and address',
    () async {
      final store = SecureAdministratorSecrets(const FlutterSecureStorage());
      await store.write(project(), secret);
      expect(await store.read(project()), secret);
      expect(
        await store.read(project(url: 'https://other.example.org')),
        isNull,
      );
      expect(
        await store.read(
          project(installationId: '22222222-2222-4222-8222-222222222222'),
        ),
        isNull,
      );
      final second = project(
        installationId: '22222222-2222-4222-8222-222222222222',
        url: 'https://forest.example.org',
      );
      await store.write(second, otherSecret);
      await store.delete(project());
      expect(await store.read(project()), isNull);
      expect(await store.read(second), otherSecret);
    },
  );
}
