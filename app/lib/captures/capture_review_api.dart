import '../community/community.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../api_contract_limits.dart';
import '../access/administrator_secret_format.dart';
import '../projects/project_api.dart';
import '../projects/project.dart';
import '../access/administrator_secrets.dart';
import 'capture_files.dart';
import 'capture_record.dart';

class ReviewMethodResult {
  const ReviewMethodResult(this.method, this.status, this.code);
  final String method;
  final String status;
  final String? code;
}

class ReviewStatus {
  const ReviewStatus(this.state, this.methods);
  final String state;
  final List<ReviewMethodResult> methods;
  bool get finished =>
      state == 'ready' ||
      (methods.isNotEmpty &&
          methods.every((method) => method.status != 'processing'));
}

class PhotoFlaggedFailure extends CaptureFailure {
  const PhotoFlaggedFailure()
    : super(
        'This photo was flagged as potentially explicit. Please take and upload another photo.',
      );
}

class CaptureReviewApi {
  CaptureReviewApi({
    required this.createClient,
    required this.allowLocalHttp,
    this.secrets,
  });
  final http.Client Function() createClient;
  final bool allowLocalHttp;
  final AdministratorSecrets? secrets;

  Future<T> _withProject<T>(
    CaptureIntent intent,
    Future<T> Function(http.Client, Project) action,
  ) async {
    final client = createClient();
    try {
      final project = await ProjectApi(client, allowLocalHttp: allowLocalHttp)
          .discover(
            intent.baseUrl,
            allowInsecureHttp: intent.baseUrl.startsWith('http://'),
          )
          .timeout(apiRequestTimeout);
      if (project.installationId != intent.projectId ||
          project.baseUrl != intent.baseUrl) {
        throw const CaptureFailure(
          'The project identity changed. Review checks are unavailable.',
        );
      }
      return await action(client, project).timeout(apiRequestTimeout);
    } finally {
      client.close();
    }
  }

  Uri _uri(CaptureIntent intent) =>
      Uri.parse('${intent.baseUrl}/api/v1/staged-photos/${intent.reviewId}');

  Future<ReviewStatus> stage(CaptureRecord record, CaptureFiles files) async {
    final intent = record.intent;
    final image = record.imageToSend;
    final path = record.pathToSend;
    if (intent?.reviewId == null ||
        image == null ||
        path == null ||
        image.mediaType != 'image/jpeg' ||
        image.length > maxImageBytes) {
      throw const CaptureFailure(
        'The saved original is unavailable for review checks.',
      );
    }
    final original = record.uploadImage == null
        ? files.file(path)
        : files.uploadFile(path);
    if (await FileSystemEntity.type(original.path, followLinks: false) !=
            FileSystemEntityType.file ||
        await original.length() != image.length) {
      throw const CaptureFailure(
        'The saved original is unavailable for review checks.',
      );
    }
    final bytes = await original.readAsBytes();
    if (sha256.convert(bytes).toString() != image.checksum) {
      throw const CaptureFailure(
        'The saved original did not match its checksum.',
      );
    }
    return _withProject(intent!, (client, project) async {
      final request = http.MultipartRequest('PUT', _uri(intent))
        ..followRedirects = false;
      request.headers['Accept'] = 'application/json';
      final community = Community.current;
      if (community != null) {
        request.headers['X-Oxbow-Contributor'] = community.token(project);
      }
      request.headers['X-Rewilding-Installation'] = intent.projectId;
      String? secret;
      try {
        secret = await secrets?.read(project);
      } catch (_) {
        // Staging remains available to visitors if secure storage is unavailable.
      }
      if (secret != null) {
        request.headers['Authorization'] = administratorAuthorization(secret);
      }
      request.fields['metadata'] = jsonEncode({
        'captureId': intent.id,
        'spotId': intent.spotId,
        if (intent.reference != null)
          'referenceObservationId': intent.reference!.observationId,
        'image': image.toJson(),
      });
      request.files.add(
        http.MultipartFile.fromBytes(
          'image',
          bytes,
          filename: 'original.jpg',
          contentType: http.MediaType('image', 'jpeg'),
        ),
      );
      final response = await client.send(request);
      return _parse(response);
    });
  }

  Future<ReviewStatus> status(CaptureIntent intent) =>
      _withProject(intent, (client, _) async {
        final request = http.Request(
          'GET',
          _uri(intent).replace(path: '${_uri(intent).path}/status'),
        )..followRedirects = false;
        request.headers['X-Rewilding-Installation'] = intent.projectId;
        request.headers['Accept'] = 'application/json';
        return _parse(await client.send(request));
      });

  Future<void> delete(CaptureIntent intent) => _withProject(intent, (
    client,
    _,
  ) async {
    final request = http.Request('DELETE', _uri(intent))
      ..followRedirects = false;
    request.headers['X-Rewilding-Installation'] = intent.projectId;
    final response = await client.send(request);
    await response.stream.drain<void>();
    if (response.statusCode != 204) {
      throw const CaptureFailure('Could not remove the temporary review copy.');
    }
  });

  Future<ReviewStatus> _parse(http.StreamedResponse response) async {
    if (response.statusCode != 200) {
      if (response.statusCode == 422) {
        final bytes = await response.stream.toBytes();
        if (bytes.length <= maxUploadReceiptBytes) {
          try {
            final body = jsonDecode(utf8.decode(bytes));
            if (body is Map<String, dynamic> &&
                body['code'] == 'photo_flagged') {
              throw const PhotoFlaggedFailure();
            }
          } on PhotoFlaggedFailure {
            rethrow;
          } catch (_) {
            // An invalid response stays a failed review check.
          }
        }
        throw const CaptureFailure('Review checks are unavailable.');
      }
      await response.stream.drain<void>();
      if (response.statusCode == 429) {
        throw const CaptureFailure(
          'This project has reached its daily photo limit. Retry after the limit resets.',
        );
      }
      throw const CaptureFailure('Review checks are unavailable.');
    }
    final bytes = await response.stream.toBytes();
    if (bytes.length > maxUploadReceiptBytes) {
      throw const CaptureFailure('The review response was too large.');
    }
    final value = jsonDecode(utf8.decode(bytes));
    if (value is! Map<String, dynamic> ||
        value['state'] is! String ||
        value['methods'] is! List) {
      throw const CaptureFailure('The review response was invalid.');
    }
    final methods = <ReviewMethodResult>[];
    for (final item in value['methods'] as List) {
      if (item is! Map<String, dynamic> ||
          item['method'] is! String ||
          item['status'] is! String) {
        throw const CaptureFailure('The review response was invalid.');
      }
      methods.add(
        ReviewMethodResult(
          item['method'] as String,
          item['status'] as String,
          item['code'] as String?,
        ),
      );
    }
    return ReviewStatus(value['state'] as String, methods);
  }
}
