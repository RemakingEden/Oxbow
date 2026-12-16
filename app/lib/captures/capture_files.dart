import 'dart:io';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as path;

import '../projects/project.dart';
import 'capture_record.dart';
import 'upload_image.dart';

const maxLocalCaptureInspectionBytes = 64 * 1024 * 1024;

Uint8List _encodeUploadImage((Uint8List, int, int) input) {
  final decoded = img.decodeImage(input.$1);
  if (decoded == null) {
    throw const FormatException('Image could not be decoded');
  }
  var upright = img.bakeOrientation(decoded);
  final longest = upright.width > upright.height
      ? upright.width
      : upright.height;
  if (longest > input.$2) {
    final width = (upright.width * input.$2 / longest).round();
    final height = (upright.height * input.$2 / longest).round();
    upright = img.copyResize(upright, width: width, height: height);
  }
  return img.encodeJpg(upright, quality: input.$3);
}

String? _imageMediaType(List<int> header, List<int> trailer) {
  if (header.length >= 8 &&
      header[0] == 137 &&
      header[1] == 80 &&
      header[2] == 78 &&
      header[3] == 71) {
    return 'image/png';
  }
  if (header.length >= 4 &&
      header[0] == 255 &&
      header[1] == 216 &&
      trailer.length == 2 &&
      trailer[0] == 255 &&
      trailer[1] == 217) {
    return 'image/jpeg';
  }
  return null;
}

class CaptureFiles {
  CaptureFiles(this.root, this.cache);
  final Directory root;
  final Directory cache;

  File file(String relativePath) {
    if (path.basename(relativePath) != relativePath ||
        !RegExp(r'^[a-f0-9-]{36}\.original$').hasMatch(relativePath)) {
      throw const CaptureFailure(
        'The image path is invalid. Original files were retained.',
      );
    }
    return File(path.join(root.path, relativePath));
  }

  File uploadFile(String relativePath) {
    if (path.basename(relativePath) != relativePath ||
        !RegExp(
          r'^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}\.upload\.jpg$',
        ).hasMatch(relativePath)) {
      throw const CaptureFailure('The upload image path is invalid.');
    }
    return File(path.join(root.path, relativePath));
  }

  Future<UploadImage> prepareUploadImage(
    String id,
    ImageFacts original,
    UploadImagePolicy policy, {
    UploadImage? existing,
  }) async {
    if (!isCaptureId(id)) {
      throw const CaptureFailure('The capture identifier is invalid.');
    }
    final relativePath = '$id.upload.jpg';
    if (existing != null && existing.relativePath != relativePath) {
      throw const CaptureFailure('The saved upload image path is invalid.');
    }
    final destination = uploadFile(relativePath);
    if (await destination.exists()) {
      final facts = await inspect(destination.path);
      if (facts.mediaType != 'image/jpeg' ||
          (policy.maxBytes != null && facts.length > policy.maxBytes!) ||
          (existing != null && !existing.image.matches(facts))) {
        throw const CaptureFailure(
          'The upload image changed. The original was retained; retry needs attention.',
        );
      }
      return existing ?? UploadImage(relativePath: relativePath, image: facts);
    }
    final source = file('$id.original');
    await verify('$id.original', original);
    final bytes = await source.readAsBytes();
    late final Uint8List encoded;
    try {
      encoded = await compute(_encodeUploadImage, (
        bytes,
        policy.maxEdge,
        policy.quality,
      ));
    } catch (_) {
      throw const CaptureFailure(
        'Could not prepare the upload image. The original was retained; retry save.',
      );
    }
    if (policy.maxBytes != null && encoded.length > policy.maxBytes!) {
      throw const CaptureFailure(
        'The compressed photo exceeds this project\'s upload limit. The original was retained.',
      );
    }
    final staging = File(path.join(root.path, '$id.upload.part'));
    await staging.writeAsBytes(encoded, flush: true);
    final facts = await inspect(staging.path);
    if (facts.mediaType != 'image/jpeg') {
      throw const CaptureFailure('The upload image is invalid. Retry save.');
    }
    if (existing != null && !existing.image.matches(facts)) {
      await staging.delete();
      throw const CaptureFailure(
        'The saved upload image cannot be recreated with matching bytes. The original was retained.',
      );
    }
    await promote(staging.path, destination.path);
    return existing ?? UploadImage(relativePath: relativePath, image: facts);
  }

  Future<List<String>> cameraSources() async {
    if (!await cache.exists()) return [];
    final sources = <String>[];
    await for (final entry in cache.list(followLinks: false)) {
      if (entry is File &&
          RegExp(r'^CAP[^/]*\.jpg$').hasMatch(path.basename(entry.path)) &&
          await FileSystemEntity.type(entry.path, followLinks: false) ==
              FileSystemEntityType.file) {
        sources.add(entry.path);
      }
    }
    return sources..sort();
  }

  Future<ImageFacts> inspect(String filename) async {
    final source = File(filename);
    if (await FileSystemEntity.type(filename, followLinks: false) !=
        FileSystemEntityType.file) {
      throw const CaptureFailure(
        'The original image is missing. Existing records and files were retained.',
      );
    }
    if (await source.length() > maxLocalCaptureInspectionBytes) {
      throw const CaptureFailure(
        'The original image exceeds the 64 MiB local inspection limit. Existing records and files were retained.',
      );
    }
    final bytes = await source.readAsBytes();
    final mediaType = _imageMediaType(
      bytes,
      bytes.length >= 2 ? bytes.sublist(bytes.length - 2) : const [],
    );
    if (mediaType == null) {
      throw const CaptureFailure(
        'The image is incomplete or unsupported. Original files were retained.',
      );
    }
    try {
      final codec = await ui.instantiateImageCodec(bytes);
      try {
        final frame = await codec.getNextFrame();
        frame.image.dispose();
      } finally {
        codec.dispose();
      }
    } catch (_) {
      throw const CaptureFailure(
        'The image could not be decoded. Original files were retained.',
      );
    }
    return ImageFacts(
      checksum: (await sha256.bind(source.openRead()).first).toString(),
      length: bytes.length,
      mediaType: mediaType,
    );
  }

  Future<void> verify(String relativePath, ImageFacts expected) async {
    if (!await _matchesExpected(file(relativePath), expected)) {
      throw const CaptureFailure(
        'Image verification failed. Conflicting files were retained.',
      );
    }
  }

  Future<bool> _matchesExpected(File original, ImageFacts expected) async {
    if (await FileSystemEntity.type(original.path, followLinks: false) !=
        FileSystemEntityType.file) {
      throw const CaptureFailure(
        'The original image is missing. Existing records and files were retained.',
      );
    }
    final length = await original.length();
    if (length > maxLocalCaptureInspectionBytes) {
      // Older saved originals can exceed the current intake limit. Their
      // recorded digest was established when they were first saved.
      final checksum = (await sha256.bind(original.openRead()).first)
          .toString();
      final reader = await original.open();
      String? mediaType;
      try {
        final header = await reader.read(8);
        await reader.setPosition(length - 2);
        final trailer = await reader.read(2);
        mediaType = _imageMediaType(header, trailer);
      } finally {
        await reader.close();
      }
      return length == expected.length &&
          checksum == expected.checksum &&
          mediaType == expected.mediaType;
    }
    return expected.matches(await inspect(original.path));
  }

  Future<String> save(String id, String source, ImageFacts expected) async {
    if (!isCaptureId(id)) {
      throw const CaptureFailure('The capture identifier is invalid.');
    }
    await root.create(recursive: true);
    final relativePath = '$id.original';
    final destination = file(relativePath);
    if (await destination.exists()) {
      await verify(relativePath, expected);
      return relativePath;
    }
    final staging = File(path.join(root.path, '$id.part'));
    var staged = false;
    if (await staging.exists()) {
      try {
        staged = await _matchesExpected(staging, expected);
      } catch (_) {
        staged = false;
      }
      if (!staged) {
        await staging.rename('${staging.path}.failed-${captureId()}');
      }
    }
    if (!staged) {
      if (!await _matchesExpected(File(source), expected)) {
        throw const CaptureFailure(
          'The camera source changed. Existing images were retained.',
        );
      }
      await copyIntoStaging(source, staging.path);
      if (!await _matchesExpected(staging, expected)) {
        throw const CaptureFailure('The image copy is incomplete. Retry save.');
      }
    }
    await promote(staging.path, destination.path);
    await verify(relativePath, expected);
    return relativePath;
  }

  Future<void> copyIntoStaging(String source, String target) async {
    final output = await File(target).open(mode: FileMode.write);
    try {
      await for (final chunk in File(source).openRead()) {
        await output.writeFrom(chunk);
      }
      await output.flush();
    } finally {
      await output.close();
    }
  }

  Future<void> promote(String staging, String target) async {
    if (await File(target).exists()) {
      throw const CaptureFailure(
        'A different image already exists. Existing images were retained.',
      );
    }
    await File(staging).rename(target);
  }
}
