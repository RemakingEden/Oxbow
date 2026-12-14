import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rewilding_app/app_theme.dart';

void main() {
  test('enabled off switches keep the forest accent', () {
    final theme = buildAppTheme().switchTheme;
    expect(theme.thumbColor!.resolve({}), AppPalette.forest);
    expect(theme.trackColor!.resolve({}), AppPalette.card);
    expect(theme.trackOutlineColor!.resolve({}), AppPalette.forest);
    expect(theme.thumbColor!.resolve({WidgetState.disabled}), isNull);
  });
}
