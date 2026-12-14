import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:integration_test/integration_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:rewilding_app/captures/capture_gallery.dart';
import 'package:rewilding_app/captures/capture_record.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('publishes exact bytes to the Android gallery twice safely', (
    tester,
  ) async {
    const id = '99999999-9999-4999-8999-999999999999';
    final bytes = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/lXcAAAAASUVORK5CYII=',
    );
    final support = await getApplicationSupportDirectory();
    final directory = await Directory(
      path.join(support.path, 'captures', 'originals'),
    ).create(recursive: true);
    final original = await File(path.join(directory.path, '$id.original'))
        .writeAsBytes(bytes, flush: true);
    final image = ImageFacts(
      checksum: sha256.convert(bytes).toString(),
      length: bytes.length,
      mediaType: 'image/png',
    );

    await const AndroidCaptureGallery().publish(id, original, image);
    await const AndroidCaptureGallery().publish(id, original, image);

    expect(await original.readAsBytes(), bytes);
  });
}
