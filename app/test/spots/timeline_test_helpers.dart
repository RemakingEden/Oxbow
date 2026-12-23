import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> waitForTimelineRefresh(WidgetTester tester) async {
  // SQLite needs real time to finish even when Flutter's clock advances.
  final loading = find.byKey(const ValueKey('timeline-preload-progress'));
  for (var i = 0; i < 200 && loading.evaluate().isNotEmpty; i++) {
    const step = Duration(milliseconds: 10);
    await tester.runAsync(() => Future<void>.delayed(step));
    await tester.pump(step);
  }
  expect(loading, findsNothing);
}
