import 'package:flutter_test/flutter_test.dart';
import 'package:rewilding_app/access/administrator_secret_format.dart';

void main() {
  test('accepts passwords with at least eight characters and encodes them for HTTP', () {
    expect(isAdministratorSecret('a' * 64), isTrue);
    expect(
      isAdministratorSecret('BwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwc='),
      isTrue,
    );
    expect(isAdministratorSecret('short'), isFalse);
    expect(isAdministratorSecret('12345678'), isTrue);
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
