import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rewilding_app/captures/capture_location.dart';
import 'package:rewilding_app/captures/capture_location_dialog.dart';
import 'package:rewilding_app/captures/capture_record.dart';

class StreamingLocation extends CaptureLocation {
  final sessions = <StreamController<CapturePosition>>[];
  int cancellations = 0, settings = 0;
  @override
  Stream<CapturePosition> readings() {
    final stream = StreamController<CapturePosition>(
      onCancel: () async {
        cancellations++;
      },
    );
    sessions.add(stream);
    return stream.stream;
  }

  @override
  Future<CapturePosition> current() => throw StateError('Use live readings');
  @override
  Future<void> openSettings() async {
    settings++;
  }
}

CapturePosition reading(
  double accuracy, {
  DateTime? measuredAt,
  double latitude = 54,
}) => CapturePosition(
  latitude: latitude,
  longitude: -2,
  accuracy: accuracy,
  measuredAt: measuredAt ?? DateTime.now(),
);
void main() {
  late StreamingLocation location;
  CapturePosition? result;
  var finished = false;
  setUp(() {
    location = StreamingLocation();
    result = null;
    finished = false;
  });
  tearDown(() async {
    for (final session in location.sessions) {
      if (!session.isClosed) await session.close();
    }
  });
  Future<void> open(WidgetTester tester, {bool nested = false}) async {
    Widget capturePage(BuildContext context) => Scaffold(
      body: TextButton(
        onPressed: () async {
          result = await CaptureLocationDialog.acquire(context, location);
          finished = true;
        },
        child: const Text('Locate'),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: nested
              ? (context) => Scaffold(
                  body: TextButton(
                    onPressed: () => Navigator.of(context)
                        .push(MaterialPageRoute<void>(builder: capturePage)),
                    child: const Text('Open capture'),
                  ),
                )
              : capturePage,
        ),
      ),
    );
    if (nested) {
      await tester.tap(find.text('Open capture'));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text('Locate'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  for (final lateEvent in ['fix', 'pause']) {
    testWidgets(
      'Back dismissal ignores a $lateEvent before its animation ends',
      (tester) async {
        await open(tester, nested: true);
        await tester.binding.handlePopRoute();
        if (lateEvent == 'fix') {
          location.sessions.single.add(reading(5));
        } else {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.paused,
          );
        }
        await tester.pumpAndSettle();
        if (lateEvent == 'pause') {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
        }
        expect(find.text('Locate').hitTestable(), findsOneWidget);
        expect(find.text('Open capture'), findsNothing);
        expect(location.cancellations, 1);
        expect(result, isNull);
        expect(tester.takeException(), isNull);
      },
    );
  }

  Future<void> cancel(WidgetTester tester) async {
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'GPS updates show improving accuracy and accept only a fresh precise fix',
    (tester) async {
      await open(tester);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.textContaining('Waiting for the first'), findsOneWidget);
      for (final accuracy in [80.0, 40.0]) {
        location.sessions.single.add(reading(accuracy));
        await tester.pump();
        expect(
          find.text('Reported accuracy: ${accuracy.toStringAsFixed(1)} metres'),
          findsOneWidget,
        );
        expect(finished, isFalse);
      }
      location.sessions.single.add(
        reading(
          25,
          measuredAt: DateTime.now().subtract(const Duration(minutes: 2)),
        ),
      );
      await tester.pump();
      expect(finished, isFalse);
      location.sessions.single.add(reading(5, latitude: double.nan));
      await tester.pump();
      expect(finished, isFalse);
      location.sessions.single.add(reading(25));
      await tester.pumpAndSettle();
      expect(result?.accuracy, 25);
      expect(finished, isTrue);
      expect(location.cancellations, 1);
    },
  );
  testWidgets(
    'silent GPS times out and explicit retry starts a fresh subscription',
    (tester) async {
      await open(tester);
      await tester.pump(const Duration(seconds: 20));
      expect(find.textContaining('timed out'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(location.cancellations, 1);
      await tester.tap(find.text('Open settings'));
      await tester.pump();
      expect(location.settings, 1);
      expect(location.sessions, hasLength(1));
      await tester.tap(find.text('Retry location'));
      await tester.pump();
      await tester.pump();
      expect(location.sessions, hasLength(2));
      location.sessions.last.add(reading(5));
      await tester.pumpAndSettle();
      expect(result?.accuracy, 5);
      expect(location.cancellations, 2);
    },
  );
  testWidgets('frequent poor readings do not extend the overall deadline', (
    tester,
  ) async {
    await open(tester);
    for (var i = 0; i < 4; i++) {
      location.sessions.single.add(reading(80));
      await tester.pump(const Duration(seconds: 5));
    }
    expect(find.textContaining('timed out'), findsOneWidget);
    expect(location.cancellations, 1);
    expect(finished, isFalse);
    await cancel(tester);
    expect(result, isNull);
  });
  for (final mode in ['cancel', 'back', 'paused', 'dispose']) {
    testWidgets('$mode stops acquisition and ignores later fixes', (
      tester,
    ) async {
      await open(tester);
      if (mode == 'cancel') {
        await cancel(tester);
      } else if (mode == 'back') {
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
      } else if (mode == 'paused') {
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pumpAndSettle();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
      } else {
        await tester.pumpWidget(const SizedBox());
      }
      location.sessions.single.add(reading(5));
      await tester.pumpAndSettle();
      expect(location.cancellations, 1);
      expect(result, isNull);
      expect(find.byType(CaptureLocationDialog), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets('permission failure does not automatically retry on resume', (
    tester,
  ) async {
    await open(tester);
    location.sessions.single.addError(
      const CaptureFailure('Location permission is required.'),
    );
    await tester.pump();
    expect(find.textContaining('Location permission'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(location.sessions, hasLength(1));
    await cancel(tester);
  });
  for (final poorFix in [false, true]) {
    testWidgets('ended ${poorFix ? 'poor' : 'empty'} stream offers retry', (
      tester,
    ) async {
      await open(tester);
      if (poorFix) location.sessions.single.add(reading(80));
      unawaited(location.sessions.single.close());
      await tester.pump();
      expect(find.textContaining('Location updates stopped'), findsOneWidget);
      expect(find.text('Retry location'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(finished, isFalse);
      await cancel(tester);
    });
  }
}
