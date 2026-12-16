import 'package:flutter_test/flutter_test.dart';
import 'package:rewilding_app/access/administrator_secret_format.dart';

void main() {
  test('accepts hexadecimal and Render-generated secrets', () {
    expect(isAdministratorSecret('a' * 64), isTrue);
    expect(
      isAdministratorSecret('BwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwc='),
      isTrue,
    );
    expect(isAdministratorSecret('short'), isFalse);
    expect(
      isAdministratorSecret('planet meadow copper velvet'),
      isTrue,
    );
    expect(isAdministratorSecret(List.filled(20, 'planet').join(' ')), isTrue);
    expect(
      isAdministratorSecret('planet meadow copper'),
      isFalse,
    );
  });
}
