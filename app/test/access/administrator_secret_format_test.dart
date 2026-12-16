import 'package:flutter_test/flutter_test.dart';
import 'package:rewilding_app/access/administrator_secret_format.dart';

void main() {
  test('accepts any nonempty password and encodes it for HTTP', () {
    expect(isAdministratorSecret('a' * 64), isTrue);
    expect(
      isAdministratorSecret('BwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwc='),
      isTrue,
    );
    expect(isAdministratorSecret('short'), isTrue);
    expect(
      isAdministratorSecret('planet meadow copper velvet'),
      isTrue,
    );
    expect(isAdministratorSecret(List.filled(20, 'planet').join(' ')), isTrue);
    expect(
      isAdministratorSecret('planet meadow copper'),
      isTrue,
    );
    expect(isAdministratorSecret(''), isFalse);
    expect(administratorAuthorization('Words with SPACES! café 🔑'),
        'Oxbow V29yZHMgd2l0aCBTUEFDRVMhIGNhZsOpIPCflJE=');
    expect(administratorAuthorization('a' * 64), 'Bearer ${'a' * 64}');
    expect(administratorAuthorization('planet meadow copper velvet'),
        'Bearer planet meadow copper velvet');
  });
}
