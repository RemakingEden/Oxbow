import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rewilding_app/captures/capture_gallery.dart';
import 'package:rewilding_app/captures/capture_record.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('org.rewilding.rewilding_app/capture_gallery');
  const captureId = '11111111-1111-4111-8111-111111111111';
  final image = ImageFacts(
    checksum: 'a' * 64,
    length: 3,
    mediaType: 'image/png',
  );

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('sends verified capture identity and image facts to Android', () async {
    MethodCall? published;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          published = call;
          return null;
        });

    await const AndroidCaptureGallery().publish(
      captureId,
      File('/private/original.png'),
      image,
    );

    expect(published!.method, 'publish');
    expect(published!.arguments, {
      'id': captureId,
      'path': '/private/original.png',
      'checksum': 'a' * 64,
      'length': 3,
      'mediaType': 'image/png',
    });
  });

  test('Android gallery error gives a retryable capture failure', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async {
          throw PlatformException(code: 'gallery_unavailable');
        });

    await expectLater(
      const AndroidCaptureGallery().publish(
        captureId,
        File('/private/original.png'),
        image,
      ),
      throwsA(isA<CaptureFailure>()),
    );
  });
}
