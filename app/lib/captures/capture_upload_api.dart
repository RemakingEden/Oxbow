import '../community/community.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../api_contract_limits.dart';
import '../access/administrator_secret_format.dart';
import '../access/administrator_secrets.dart';
import '../projects/project_api.dart';
import 'capture_files.dart';
import 'capture_record.dart';
import 'capture_upload.dart';

class _UploadAttempt {
  _UploadAttempt(this.client);
  final http.Client client;
  final aborted = Completer<void>();
  bool get active => !aborted.isCompleted;
  void check() {
    if (!active) throw const CaptureUploadFailure(UploadFailureKind.cancelled);
  }

  void cancel() {
    if (active) {
      aborted.complete();
      client.close();
    }
  }
}

class CaptureUploadApi {
  CaptureUploadApi({
    required this._createClient,
    required this._secrets,
    required this._allowLocalHttp,
    this._deadline = apiRequestTimeout,
  });
  final http.Client Function() _createClient;
  final AdministratorSecrets _secrets;
  final bool _allowLocalHttp;
  final Duration _deadline;
  final _attempts = <_UploadAttempt>{};
  final _uploadAttempts = <String, _UploadAttempt>{};
  bool _closed = false;

  Future<UploadReceipt> upload(CaptureRecord record, CaptureFiles files) async {
    if (_closed) throw const CaptureUploadFailure(UploadFailureKind.cancelled);
    final attempt = _UploadAttempt(_createClient());
    _attempts.add(attempt);
    _uploadAttempts[record.id] = attempt;
    try {
      return await Future.any([
        _upload(record, files, attempt),
        attempt.aborted.future.then<UploadReceipt>(
          (_) => throw const CaptureUploadFailure(UploadFailureKind.cancelled),
        ),
      ]).timeout(_deadline);
    } on CaptureUploadFailure {
      rethrow;
    } on ProjectFailure catch (error) {
      throw CaptureUploadFailure(
        error.kind == ProjectFailureKind.unavailable
            ? UploadFailureKind.network
            : UploadFailureKind.identity,
      );
    } on TimeoutException {
      throw const CaptureUploadFailure(UploadFailureKind.network);
    } on Object {
      throw const CaptureUploadFailure(UploadFailureKind.network);
    } finally {
      attempt.cancel();
      _attempts.remove(attempt);
      if (identical(_uploadAttempts[record.id], attempt)) {
        _uploadAttempts.remove(record.id);
      }
    }
  }

  void cancelUpload(String captureId) => _uploadAttempts[captureId]?.cancel();

  Future<String> publicationState(CaptureRecord record) async {
    if (_closed) throw const CaptureUploadFailure(UploadFailureKind.cancelled);
    final intent = record.intent;
    if (intent == null) {
      throw const CaptureUploadFailure(UploadFailureKind.invalid);
    }
    final attempt = _UploadAttempt(_createClient());
    _attempts.add(attempt);
    try {
      return await Future.any([
        (() async {
          final project =
              await ProjectApi(
                attempt.client,
                allowLocalHttp: _allowLocalHttp,
              ).discover(
                intent.baseUrl,
                allowInsecureHttp: intent.baseUrl.startsWith('http://'),
              );
          attempt.check();
          if (project.installationId != intent.projectId ||
              project.baseUrl != intent.baseUrl) {
            throw const CaptureUploadFailure(UploadFailureKind.identity);
          }
          final request = http.AbortableRequest(
            'GET',
            Uri.parse(
              '${intent.baseUrl}/api/v1/observations/${intent.id}/publication',
            ),
            abortTrigger: attempt.aborted.future,
          )..followRedirects = false;
          request.headers['X-Rewilding-Installation'] = intent.projectId;
          final response = await attempt.client.send(request);
          attempt.check();
          if (response.statusCode != 200) {
            throw const CaptureUploadFailure(UploadFailureKind.network);
          }
          final buffer = BytesBuilder(copy: false);
          await for (final chunk in response.stream) {
            attempt.check();
            if (buffer.length + chunk.length > maxUploadReceiptBytes) {
              throw const CaptureUploadFailure(UploadFailureKind.receipt);
            }
            buffer.add(chunk);
          }
          final json = jsonDecode(utf8.decode(buffer.takeBytes()));
          if (json is! Map<String, dynamic> ||
              json['installationId'] != intent.projectId ||
              json['observationId'] != intent.id ||
              !{'visible', 'processing'}.contains(json['publicationState'])) {
            throw const CaptureUploadFailure(UploadFailureKind.receipt);
          }
          return json['publicationState'] as String;
        })(),
        attempt.aborted.future.then<String>(
          (_) => throw const CaptureUploadFailure(UploadFailureKind.cancelled),
        ),
      ]).timeout(_deadline);
    } on CaptureUploadFailure {
      rethrow;
    } on Object {
      throw const CaptureUploadFailure(UploadFailureKind.network);
    } finally {
      attempt.cancel();
      _attempts.remove(attempt);
    }
  }

  Future<UploadReceipt> _upload(
    CaptureRecord record,
    CaptureFiles files,
    _UploadAttempt attempt,
  ) async {
    final intent = record.intent;
    final image = record.imageToSend;
    final path = record.pathToSend;
    final job = record.upload;
    if (record.state != CaptureState.complete ||
        intent == null ||
        image == null ||
        path == null ||
        job == null ||
        image.mediaType != 'image/jpeg' ||
        image.length > maxImageBytes) {
      throw const CaptureUploadFailure(UploadFailureKind.original);
    }
    late Uint8List bytes;
    try {
      final metadata = jsonDecode(job.metadataJson) as Map<String, dynamic>;
      final expected = ImageFacts.fromJson(
        metadata['image'] as Map<String, dynamic>,
      );
      if (!expected.matches(image)) throw const FormatException();
      final file = record.uploadImage == null
          ? files.file(path)
          : files.uploadFile(path);
      if (await FileSystemEntity.type(file.path, followLinks: false) !=
              FileSystemEntityType.file ||
          await file.length() != image.length) {
        throw const FormatException();
      }
      bytes = await file.readAsBytes();
      if (bytes.length != image.length ||
          sha256.convert(bytes).toString() != image.checksum) {
        throw const FormatException();
      }
    } catch (_) {
      throw const CaptureUploadFailure(UploadFailureKind.original);
    }
    attempt.check();
    final project =
        await ProjectApi(
          attempt.client,
          allowLocalHttp: _allowLocalHttp,
        ).discover(
          intent.baseUrl,
          allowInsecureHttp: intent.baseUrl.startsWith('http://'),
        );
    attempt.check();
    if (project.installationId != intent.projectId ||
        project.baseUrl != intent.baseUrl) {
      throw const CaptureUploadFailure(UploadFailureKind.identity);
    }
    String? secret;
    try {
      secret = await _secrets.read(project);
    } catch (_) {
      if (!intent.isRepeat && !project.allowVisitorSpotCreation) {
        throw const CaptureUploadFailure(UploadFailureKind.storage);
      }
    }
    attempt.check();
    if (!intent.isRepeat && !project.allowVisitorSpotCreation) {
      if (secret == null || !isAdministratorSecret(secret)) {
        throw const CaptureUploadFailure(UploadFailureKind.credentials);
      }
    }
    attempt.check();
    http.StreamedResponse? response;
    if (intent.reviewId != null) {
      final confirm = http.AbortableRequest(
        'POST',
        Uri.parse(
          '${intent.baseUrl}/api/v1/staged-photos/${intent.reviewId}/confirm',
        ),
        abortTrigger: attempt.aborted.future,
      )..followRedirects = false;
      confirm.headers['Accept'] = 'application/json';
      confirm.headers['Content-Type'] = 'application/json';
      final community = Community.current;
      if (community != null) {
        confirm.headers['X-Oxbow-Contributor'] = community.token(project);
      }
      confirm.headers['X-Rewilding-Installation'] = intent.projectId;
      if (secret != null) {
        confirm.headers['Authorization'] = administratorAuthorization(secret);
      }
      confirm.body = jsonEncode({
        'spotId': intent.spotId,
        'metadata': jsonDecode(job.metadataJson),
      });
      response = await attempt.client.send(confirm);
      attempt.check();
      if (response.statusCode == 404 || response.statusCode == 405) {
        await response.stream.drain<void>();
        response = null;
      }
    }
    if (response == null) {
      final request = http.AbortableMultipartRequest(
        'PUT',
        Uri.parse(
          intent.isRepeat
              ? '${intent.baseUrl}/api/v1/spots/${intent.spotId}/observations/${intent.id}'
              : '${intent.baseUrl}/api/v1/spots/${intent.spotId}',
        ),
        abortTrigger: attempt.aborted.future,
      )..followRedirects = false;
      request.headers['Accept'] = 'application/json';
      final community = Community.current;
      if (community != null) {
        request.headers['X-Oxbow-Contributor'] = community.token(project);
      }
      request.headers['X-Rewilding-Installation'] = intent.projectId;
      if (secret != null) {
        request.headers['Authorization'] = administratorAuthorization(secret);
      }
      request.fields['metadata'] = job.metadataJson;
      request.files.add(
        http.MultipartFile.fromBytes(
          'image',
          bytes,
          filename: 'original.jpg',
          contentType: http.MediaType('image', 'jpeg'),
        ),
      );
      response = await attempt.client.send(request);
    }
    attempt.check();
    if (response.statusCode != 200) {
      if (response.statusCode == 422) {
        final body = await response.stream.toBytes();
        if (body.length <= 8192) {
          try {
            final value = jsonDecode(utf8.decode(body));
            if (value is Map<String, dynamic> &&
                value['code'] == 'photo_flagged') {
              throw const CaptureUploadFailure(UploadFailureKind.flagged);
            }
          } on CaptureUploadFailure {
            rethrow;
          } catch (_) {
            // A malformed response stays an invalid-photo error.
          }
        }
      }
      if (response.statusCode == 429) {
        final body = await response.stream.toBytes();
        if (body.length <= 8192) {
          try {
            final value = jsonDecode(utf8.decode(body));
            if (value is Map<String, dynamic> &&
                value['code'] == 'spot_cooldown') {
              throw const CaptureUploadFailure(UploadFailureKind.cooldown);
            }
          } on CaptureUploadFailure {
            rethrow;
          } catch (_) {
            /* A malformed rate response remains a quota failure. */
          }
        }
      }
      throw CaptureUploadFailure(switch (response.statusCode) {
        401 => UploadFailureKind.credentials,
        403 => UploadFailureKind.permission,
        409 => UploadFailureKind.conflict,
        429 => UploadFailureKind.quota,
        410 => UploadFailureKind.spotRemoved,
        404 =>
          intent.isRepeat
              ? UploadFailureKind.spotUnavailable
              : UploadFailureKind.unsupported,
        405 => UploadFailureKind.unsupported,
        400 when intent.spotLatitude != null => UploadFailureKind.unsupported,
        400 || 413 || 415 || 422 => UploadFailureKind.invalid,
        >= 300 && < 400 => UploadFailureKind.identity,
        _ => UploadFailureKind.network,
      });
    }
    final buffer = BytesBuilder(copy: false);
    await for (final chunk in response.stream) {
      attempt.check();
      if (buffer.length + chunk.length > maxUploadReceiptBytes) {
        throw const CaptureUploadFailure(UploadFailureKind.receipt);
      }
      buffer.add(chunk);
    }
    attempt.check();
    try {
      final json = jsonDecode(utf8.decode(buffer.takeBytes()));
      if (json is! Map<String, dynamic> ||
          json['installationId'] != intent.projectId ||
          json['spotId'] != intent.spotId ||
          json['observationId'] != intent.id ||
          json['checksum'] != image.checksum ||
          json['length'] is! int ||
          json['length'] != image.length ||
          json['mediaType'] != image.mediaType ||
          json['state'] != 'complete') {
        throw const FormatException();
      }
      final receivedAt = json['receivedAt'];
      if (receivedAt is! String ||
          !RegExp(r'^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d{1,6})?Z$')
              .hasMatch(receivedAt)) {
        throw const FormatException();
      }
      final parsed = DateTime.parse(receivedAt);
      if (parsed.toUtc().toIso8601String().substring(0, 19) !=
          receivedAt.substring(0, 19)) {
        throw const FormatException();
      }
      final publicationState = json['publicationState'] ?? 'visible';
      if (publicationState != 'visible' && publicationState != 'processing') {
        throw const FormatException();
      }
      return UploadReceipt(
        installationId: intent.projectId,
        spotId: intent.spotId,
        observationId: intent.id,
        checksum: image.checksum,
        length: image.length,
        mediaType: image.mediaType,
        receivedAt: receivedAt,
        publicationState: publicationState as String,
      );
    } catch (_) {
      throw const CaptureUploadFailure(UploadFailureKind.receipt);
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    for (final attempt in _attempts.toList()) {
      attempt.cancel();
    }
  }
}
