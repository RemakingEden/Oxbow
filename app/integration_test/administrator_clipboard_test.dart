import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:rewilding_app/access/administrator_password.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a password expires but newer clipboard content survives', (
    tester,
  ) async {
    await tester.pumpWidget(const SizedBox.shrink());
    const lifetime = Duration(seconds: 30);
    const sample = 'Oxbow clipboard test';
    const replacement = 'Newer clipboard test';
    Future<String?> contents() async =>
        (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    try {
      // Android can resume before the window has focus on cold start.
      var copied = false;
      for (var attempt = 0; attempt < 30 && !copied; attempt++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        copied = await copyAdministratorPassword(sample, lifetime: lifetime);
      }
      expect(copied, isTrue);
      expect(await contents(), sample);
      await Future<void>.delayed(lifetime + const Duration(seconds: 1));
      expect(await contents(), anyOf(isNull, isEmpty));

      expect(
        await copyAdministratorPassword(sample, lifetime: lifetime),
        isTrue,
      );
      await Clipboard.setData(const ClipboardData(text: replacement));
      await Future<void>.delayed(lifetime + const Duration(seconds: 1));
      expect(await contents(), replacement);
    } finally {
      if (const {sample, replacement}.contains(await contents())) {
        await Clipboard.setData(const ClipboardData(text: ''));
      }
    }
  });
}
