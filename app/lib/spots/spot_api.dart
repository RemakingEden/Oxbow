import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../api_contract_limits.dart';
import '../captures/capture_record.dart';
import '../captures/capture_response.dart';
import '../community/photo_report.dart';
import '../access/administrator_secret_format.dart';
import '../projects/project.dart';
import '../projects/project_api.dart';
import 'shared_spot.dart';
import 'published_observation.dart';
import 'stabilisation_status.dart';
import 'spot_description.dart';
import 'removed_spot.dart';

part 'report_api.dart';

class _SpotAttempt {
  _SpotAttempt(this.client);
  final http.Client client;
  final cancelled = Completer<void>();
  void check() {
    if (cancelled.isCompleted) {
      throw const SpotReadFailure(SpotFailureKind.cancelled);
    }
  }

  void close() {
    if (!cancelled.isCompleted) {
      cancelled.complete();
      client.close();
    }
  }
}

class SpotApi {
  SpotApi({
    required this._createClient,
    required this._allowLocalHttp,
    this._deadline = apiRequestTimeout,
    this._contributorToken,
  });
  final http.Client Function() _createClient;
  final bool _allowLocalHttp;
  final Duration _deadline;
  final String? Function(Project)? _contributorToken;
  final _active = <_SpotAttempt>{};
  bool _closed = false;
  final _administratorSecrets = <String, String>{};
  void setAdministratorSecret(Project project, String? secret) {
    if (secret == null) {
      _administratorSecrets.remove(spotScope(project));
    } else {
      _administratorSecrets[spotScope(project)] = secret;
    }
  }

  Future<SpotDescription> description(Project project, String spotId) =>
      _read(project, (attempt) async {
        final json = await _json(
          attempt,
          project,
          '/api/v1/spots/$spotId/description',
        );
        return SpotDescription.fromJson(json, project, spotId);
      });

  Future<void> checkCaptureAccess(Project project) =>
      _read(project, (attempt) async {
        final response = await _get(
          attempt,
          project,
          '/api/v1/access',
          contributorToken: _contributorToken?.call(project),
          useSavedSecret: false,
        );
        await _bytes(attempt, response, 8192);
      });

  Future<int> captureAvailability(
    Project project,
    String spotId, {
    String? administratorSecret,
  }) => _read(project, (attempt) async {
    final response = await _get(
      attempt,
      project,
      '/api/v1/spots/$spotId/capture-availability',
      contributorToken: _contributorToken?.call(project),
      administratorSecret: administratorSecret,
    );
    final bytes = await _bytes(attempt, response, 8192);
    try {
      final json = jsonDecode(utf8.decode(bytes));
      final seconds = json['retryAfterSeconds'];
      if (seconds is! int || seconds < 0 || seconds > 604800) {
        throw const FormatException();
      }
      return seconds;
    } catch (_) {
      throw const SpotReadFailure(SpotFailureKind.malformed);
    }
  });

  Future<SpotDescription> updateDescription(
    Project project,
    String spotId,
    SpotDescription current,
    String markdown,
    String secret,
  ) => _read(project, (attempt) async {
    attempt.check();
    final request = http.AbortableRequest(
      'PUT',
      Uri.parse('${project.baseUrl}/api/v1/spots/$spotId/description'),
      abortTrigger: attempt.cancelled.future,
    )..followRedirects = false;
    request.headers['Content-Type'] = 'application/json';
    request.headers['X-Rewilding-Installation'] = project.installationId;
    request.headers['Authorization'] = administratorAuthorization(secret);
    request.body = jsonEncode({
      'descriptionMarkdown': markdown,
      'expectedRevision': current.revision,
    });
    final response = await attempt.client.send(request);
    attempt.check();
    if (response.statusCode == 409) {
      throw const SpotReadFailure(SpotFailureKind.conflict);
    }
    if (response.statusCode == 401 || response.statusCode == 403) {
      throw const SpotReadFailure(SpotFailureKind.access);
    }
    if (response.statusCode == 410) {
      throw const SpotReadFailure(SpotFailureKind.expired);
    }
    if (response.statusCode != 200) {
      throw const SpotReadFailure(SpotFailureKind.unavailable);
    }
    final bytes = await _bytes(attempt, response, 8192);
    try {
      final json = jsonDecode(utf8.decode(bytes));
      if (json is! Map<String, dynamic>) throw const FormatException();
      return SpotDescription.fromJson(json, project, spotId);
    } catch (_) {
      throw const SpotReadFailure(SpotFailureKind.malformed);
    }
  });
  Future<T> _read<T>(
    Project project,
    Future<T> Function(_SpotAttempt) action,
  ) async {
    if (_closed) throw const SpotReadFailure(SpotFailureKind.cancelled);
    final attempt = _SpotAttempt(_createClient());
    _active.add(attempt);
    Future<T> run() async {
      final discovered =
          await ProjectApi(
            attempt.client,
            allowLocalHttp: _allowLocalHttp,
          ).discover(
            project.baseUrl,
            allowInsecureHttp: project.baseUrl.startsWith('http://'),
          );
      attempt.check();
      if (discovered.installationId != project.installationId ||
          discovered.baseUrl != project.baseUrl) {
        throw const SpotReadFailure(SpotFailureKind.identity);
      }
      return action(attempt);
    }

    try {
      return await Future.any([
        run(),
        attempt.cancelled.future.then<T>(
          (_) => throw const SpotReadFailure(SpotFailureKind.cancelled),
        ),
      ]).timeout(_deadline);
    } on SpotReadFailure {
      rethrow;
    } on ProjectFailure catch (error) {
      throw SpotReadFailure(
        error.kind == ProjectFailureKind.unavailable
            ? SpotFailureKind.unavailable
            : SpotFailureKind.identity,
      );
    } on Object {
      throw const SpotReadFailure(SpotFailureKind.unavailable);
    } finally {
      attempt.close();
      _active.remove(attempt);
    }
  }

  Future<http.StreamedResponse> _get(
    _SpotAttempt attempt,
    Project project,
    String suffix, {
    bool feed = false,
    bool useSavedSecret = true,
    bool photoPreview = false,
    String? contributorToken,
    String? administratorSecret,
  }) async {
    attempt.check();
    final request = http.AbortableRequest(
      'GET',
      Uri.parse('${project.baseUrl}$suffix'),
      abortTrigger: attempt.cancelled.future,
    )..followRedirects = false;
    request.headers['X-Rewilding-Installation'] = project.installationId;
    if (contributorToken != null) {
      request.headers['X-Oxbow-Contributor'] = contributorToken;
    }
    final secret =
        administratorSecret ??
        (useSavedSecret ? _administratorSecrets[spotScope(project)] : null);
    if (secret != null && !suffix.startsWith('/api/v1/spots?')) {
      request.headers['Authorization'] = administratorAuthorization(secret);
    }
    final response = await attempt.client.send(request);
    attempt.check();
    if (response.statusCode == 403 &&
        contributorToken != null &&
        await captureErrorCode(response.stream) == 'contributor_blocked') {
      throw const SpotReadFailure(SpotFailureKind.contributorBlocked);
    }
    if (response.statusCode != 200) {
      throw SpotReadFailure(switch (response.statusCode) {
        409 => SpotFailureKind.identity,
        401 || 403 => SpotFailureKind.access,
        404 when feed => SpotFailureKind.unsupported,
        404 || 410 when photoPreview => SpotFailureKind.expired,
        >= 300 && < 400 => SpotFailureKind.identity,
        _ => SpotFailureKind.unavailable,
      });
    }
    return response;
  }

  Future<Uint8List> _bytes(
    _SpotAttempt attempt,
    http.StreamedResponse response,
    int maximum,
  ) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response.stream) {
      attempt.check();
      if (builder.length + chunk.length > maximum) {
        throw const SpotReadFailure(SpotFailureKind.malformed);
      }
      builder.add(chunk);
    }
    attempt.check();
    return builder.takeBytes();
  }

  Future<Map<String, dynamic>> _json(
    _SpotAttempt attempt,
    Project project,
    String suffix, {
    bool feed = false,
  }) async {
    final response = await _get(attempt, project, suffix, feed: feed);
    final bytes = await _bytes(attempt, response, maxJsonPageBytes);
    try {
      final json = jsonDecode(utf8.decode(bytes));
      if (json is! Map<String, dynamic>) throw const FormatException();
      return json;
    } catch (_) {
      throw const SpotReadFailure(SpotFailureKind.malformed);
    }
  }

  Future<List<PublishedSpot>> list(Project project) => _read(project, (
    attempt,
  ) async {
    final result = <PublishedSpot>[];
    final observations = <String>{};
    String? cursor;
    do {
      final json = await _json(
        attempt,
        project,
        '/api/v1/spots?limit=$maxFeedPageItems${cursor == null ? '' : '&after=$cursor'}',
        feed: true,
      );
      if (json['installationId'] != project.installationId ||
          json['spots'] is! List ||
          !json.containsKey('nextCursor')) {
        throw const SpotReadFailure(SpotFailureKind.malformed);
      }
      final rows = json['spots'] as List;
      if (rows.length > maxFeedPageItems) {
        throw const SpotReadFailure(SpotFailureKind.malformed);
      }
      for (final row in rows) {
        if (row is! Map<String, dynamic>) {
          throw const SpotReadFailure(SpotFailureKind.malformed);
        }
        final spot = PublishedSpot.fromJson(row);
        if (result.isNotEmpty &&
            spot.spotId.compareTo(result.last.spotId) <= 0) {
          throw const SpotReadFailure(SpotFailureKind.malformed);
        }
        if (!observations.add(spot.observationId)) {
          throw const SpotReadFailure(SpotFailureKind.malformed);
        }
        result.add(spot);
      }
      if (result.length > maxFeedRefreshItems) {
        throw const SpotReadFailure(SpotFailureKind.malformed);
      }
      final next = json['nextCursor'];
      if (next != null &&
          (next is! String ||
              rows.isEmpty ||
              next != result.last.spotId ||
              (cursor != null && next.compareTo(cursor) <= 0))) {
        throw const SpotReadFailure(SpotFailureKind.malformed);
      }
      cursor = next as String?;
    } while (cursor != null);
    return result;
  });

  Future<List<RemovedSpot>> removedSpots(Project project, String secret) {
    setAdministratorSecret(project, secret);
    return _read(project, (attempt) async {
      final result = <RemovedSpot>[];
      String? cursor;
      do {
        final json = await _json(
          attempt,
          project,
          '/api/v1/admin/removed-spots?limit=$maxFeedPageItems${cursor == null ? '' : '&after=$cursor'}',
        );
        if (json['installationId'] != project.installationId ||
            json['spots'] is! List ||
            !json.containsKey('nextCursor')) {
          throw const SpotReadFailure(SpotFailureKind.malformed);
        }
        final rows = json['spots'] as List;
        if (rows.length > maxFeedPageItems) {
          throw const SpotReadFailure(SpotFailureKind.malformed);
        }
        for (final row in rows) {
          if (row is! Map<String, dynamic>) {
            throw const SpotReadFailure(SpotFailureKind.malformed);
          }
          final removed = RemovedSpot.fromJson(row);
          if (result.isNotEmpty &&
              removed.spot.spotId.compareTo(result.last.spot.spotId) <= 0) {
            throw const SpotReadFailure(SpotFailureKind.malformed);
          }
          result.add(removed);
        }
        if (result.length > maxFeedRefreshItems) {
          throw const SpotReadFailure(SpotFailureKind.malformed);
        }
        final next = json['nextCursor'];
        if (next != null &&
            (next is! String ||
                rows.isEmpty ||
                next != result.last.spot.spotId ||
                next == cursor)) {
          throw const SpotReadFailure(SpotFailureKind.malformed);
        }
        cursor = next as String?;
      } while (cursor != null);
      return result;
    });
  }

  Future<RemovedSpot> markRemoved(
    Project project,
    String spotId,
    String secret,
  ) async {
    final json = await _administratorPost(project, spotId, 'remove', secret);
    final removed = RemovedSpot.fromJson(json);
    if (removed.spot.spotId != spotId) {
      throw const SpotReadFailure(SpotFailureKind.malformed);
    }
    return removed;
  }

  Future<void> restore(Project project, String spotId, String secret) async {
    final json = await _administratorPost(project, spotId, 'restore', secret);
    if (json['spotId'] != spotId || json['restored'] != true) {
      throw const SpotReadFailure(SpotFailureKind.malformed);
    }
  }

  Future<void> permanentlyRemove(
    Project project,
    String spotId,
    String secret,
  ) async {
    final json = await _administratorPost(project, spotId, 'purge', secret);
    if (json['spotId'] != spotId || json['purging'] != true) {
      throw const SpotReadFailure(SpotFailureKind.malformed);
    }
  }

  Future<void> deletePhotograph(
    Project project,
    String spotId,
    String observationId,
    String secret,
  ) => _read(project, (attempt) async {
    final request = http.AbortableRequest(
      'DELETE',
      Uri.parse(
        '${project.baseUrl}/api/v1/admin/spots/$spotId/observations/$observationId',
      ),
      abortTrigger: attempt.cancelled.future,
    )..followRedirects = false;
    request.headers['X-Rewilding-Installation'] = project.installationId;
    request.headers['Authorization'] = administratorAuthorization(secret);
    final response = await attempt.client.send(request);
    attempt.check();
    if (response.statusCode == 401 || response.statusCode == 403) {
      throw const SpotReadFailure(SpotFailureKind.access);
    }
    if (response.statusCode == 404 || response.statusCode == 410) {
      throw const SpotReadFailure(SpotFailureKind.expired);
    }
    if (response.statusCode == 409) {
      throw const SpotReadFailure(SpotFailureKind.conflict);
    }
    if (response.statusCode != 204) {
      throw const SpotReadFailure(SpotFailureKind.unavailable);
    }
  });

  Future<Map<String, dynamic>> _administratorPost(
    Project project,
    String spotId,
    String action,
    String secret,
  ) => _read(project, (attempt) async {
    final request = http.AbortableRequest(
      'POST',
      Uri.parse('${project.baseUrl}/api/v1/admin/spots/$spotId/$action'),
      abortTrigger: attempt.cancelled.future,
    )..followRedirects = false;
    request.headers['X-Rewilding-Installation'] = project.installationId;
    request.headers['Authorization'] = administratorAuthorization(secret);
    final response = await attempt.client.send(request);
    attempt.check();
    if (response.statusCode == 401 || response.statusCode == 403) {
      throw const SpotReadFailure(SpotFailureKind.access);
    }
    if (response.statusCode == 410) {
      throw const SpotReadFailure(SpotFailureKind.expired);
    }
    if (response.statusCode != 200) {
      throw const SpotReadFailure(SpotFailureKind.unavailable);
    }
    final bytes = await _bytes(attempt, response, 8192);
    try {
      final json = jsonDecode(utf8.decode(bytes));
      if (json is! Map<String, dynamic>) throw const FormatException();
      return json;
    } catch (_) {
      throw const SpotReadFailure(SpotFailureKind.malformed);
    }
  });
  Future<List<int>> reference(Project project, PublishedSpot spot) =>
      _read(project, (attempt) async {
        final detail = await _json(
          attempt,
          project,
          '/api/v1/spots/${spot.spotId}',
        );
        try {
          final metadata = detail['metadata'] as Map<String, dynamic>,
              receipt = detail['receipt'] as Map<String, dynamic>;
          final actual = PublishedSpot.fromJson({
            'spotId': receipt['spotId'],
            'observationId': metadata['observationId'],
            'name': metadata['name'],
            'position': metadata['spotPosition'] ?? metadata['position'],
            'capturedAt': metadata['capturedAt'],
            'image': metadata['image'],
          });
          // Contributor attribution comes from the feed, outside the capture manifest.
          final expected = spot.toJson()..remove('contributorId');
          if (jsonEncode(actual.toJson()) != jsonEncode(expected) ||
              receipt['installationId'] != project.installationId ||
              receipt['observationId'] != spot.observationId ||
              receipt['checksum'] != spot.image.checksum ||
              receipt['length'] != spot.image.length ||
              receipt['mediaType'] != spot.image.mediaType ||
              receipt['state'] != 'complete') {
            throw const FormatException();
          }
        } catch (_) {
          throw const SpotReadFailure(SpotFailureKind.malformed);
        }
        final response = await _get(
          attempt,
          project,
          '/api/v1/observations/${spot.observationId}/image',
        );
        if (response.headers['content-type']?.split(';').first.trim() !=
            'image/jpeg') {
          throw const SpotReadFailure(SpotFailureKind.malformed);
        }
        final bytes = await _bytes(attempt, response, spot.image.length);
        if (!referenceMatches(bytes, spot)) {
          throw const SpotReadFailure(SpotFailureKind.malformed);
        }
        return bytes;
      });
  Future<List<PublishedObservation>> history(
    Project project,
    PublishedSpot spot,
  ) => _read(project, (attempt) async {
    final result = <PublishedObservation>[];
    final seen = <String>{};
    String? cursor;
    do {
      final json = await _json(
        attempt,
        project,
        '/api/v1/spots/${spot.spotId}/observations?limit=$maxFeedPageItems${cursor == null ? '' : '&after=$cursor'}',
        feed: true,
      );
      if (json['installationId'] != project.installationId ||
          json['spotId'] != spot.spotId ||
          json['referenceObservationId'] != spot.observationId ||
          json['observations'] is! List ||
          !json.containsKey('nextCursor')) {
        throw const SpotReadFailure(SpotFailureKind.malformed);
      }
      final rows = json['observations'] as List;
      if (rows.length > maxFeedPageItems || (cursor != null && rows.isEmpty)) {
        throw const SpotReadFailure(SpotFailureKind.malformed);
      }
      for (final row in rows) {
        if (row is! Map<String, dynamic>) {
          throw const SpotReadFailure(SpotFailureKind.malformed);
        }
        final observation = PublishedObservation.fromJson(row);
        if (!seen.add(observation.observationId) ||
            (result.isNotEmpty &&
                compareObservations(result.last, observation) >= 0)) {
          throw const SpotReadFailure(SpotFailureKind.malformed);
        }
        result.add(observation);
      }
      if (result.length > maxFeedRefreshItems) {
        throw const SpotReadFailure(SpotFailureKind.malformed);
      }
      final next = json['nextCursor'];
      if (next != null &&
          (next is! String ||
              rows.isEmpty ||
              next != result.last.observationId ||
              next == cursor)) {
        throw const SpotReadFailure(SpotFailureKind.malformed);
      }
      cursor = next as String?;
    } while (cursor != null);
    final reference = result.where(
      (observation) => observation.observationId == spot.observationId,
    );
    if (reference.length != 1 || !reference.single.matchesReference(spot)) {
      throw const SpotReadFailure(SpotFailureKind.malformed);
    }
    return result;
  });

  Future<List<int>> image(Project project, PublishedObservation observation) =>
      _read(project, (attempt) async {
        final response = await _get(
          attempt,
          project,
          '/api/v1/observations/${observation.observationId}/image',
        );
        if (response.headers['content-type']?.split(';').first.trim() !=
            'image/jpeg') {
          throw const SpotReadFailure(SpotFailureKind.malformed);
        }
        final bytes = await _bytes(attempt, response, observation.image.length);
        if (!publishedImageMatches(bytes, observation.image)) {
          throw const SpotReadFailure(SpotFailureKind.malformed);
        }
        return bytes;
      });

  Future<({List<int> bytes, String checksum})> displayImage(
    Project project,
    PublishedObservation observation,
  ) => _read(project, (attempt) async {
    final response = await _get(
      attempt,
      project,
      '/api/v1/observations/${observation.observationId}/display-image',
      feed: true,
    );
    final checksum = response.headers['x-arta-image-sha256'];
    final length = int.tryParse(response.headers['content-length'] ?? '');
    if (response.headers['content-type']?.split(';').first.trim() !=
            'image/jpeg' ||
        checksum == null ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(checksum) ||
        length == null ||
        length < 5 ||
        length > maxImageBytes) {
      throw const SpotReadFailure(SpotFailureKind.malformed);
    }
    final bytes = await _bytes(attempt, response, length);
    if (bytes.length != length ||
        bytes[0] != 255 ||
        bytes[1] != 216 ||
        bytes[2] != 255 ||
        bytes[bytes.length - 2] != 255 ||
        bytes.last != 217 ||
        sha256.convert(bytes).toString() != checksum) {
      throw const SpotReadFailure(SpotFailureKind.malformed);
    }
    return (bytes: bytes, checksum: checksum);
  });

  Future<StabilisationStatus> stabilisation(
    Project project,
    PublishedSpot spot,
  ) async {
    try {
      return await _read(project, (attempt) async {
        final observations = <String, Map<String, MethodStatus>>{};
        String? cursor;
        List<String>? methods;
        String? defaultMethod;
        do {
          final json = await _json(
            attempt,
            project,
            '/api/v1/spots/${spot.spotId}/stabilisation?limit=$maxFeedPageItems${cursor == null ? '' : '&after=$cursor'}',
            feed: true,
          );
          final page = StabilisationStatus.fromJson(
            json,
            project.installationId,
            spot.spotId,
          );
          if (methods != null &&
              (methods.join(',') != page.methods.join(',') ||
                  defaultMethod != page.defaultMethod)) {
            throw const SpotReadFailure(SpotFailureKind.malformed);
          }
          methods = page.methods;
          defaultMethod = page.defaultMethod;
          for (final entry in page.observations.entries) {
            if (observations.containsKey(entry.key) ||
                (cursor != null && entry.key.compareTo(cursor) <= 0)) {
              throw const SpotReadFailure(SpotFailureKind.malformed);
            }
            observations[entry.key] = entry.value;
          }
          if (observations.length > maxFeedRefreshItems) {
            throw const SpotReadFailure(SpotFailureKind.malformed);
          }
          final next = json['nextCursor'];
          if (next != null &&
              (next is! String ||
                  page.observations.isEmpty ||
                  next != page.observations.keys.last ||
                  next == cursor)) {
            throw const SpotReadFailure(SpotFailureKind.malformed);
          }
          cursor = next as String?;
        } while (cursor != null);
        return StabilisationStatus(
          methods: methods,
          defaultMethod: defaultMethod,
          observations: Map.unmodifiable(observations),
        );
      });
    } on SpotReadFailure catch (error) {
      if (error.kind == SpotFailureKind.unsupported) {
        return StabilisationStatus.disabled;
      }
      rethrow;
    }
  }

  Future<List<int>> stabilisedImage(
    Project project,
    PublishedObservation observation,
    String method,
    MethodStatus status,
  ) => _read(project, (attempt) async {
    if (!StabilisationConfiguration.supportedMethods.contains(method) ||
        status.state != 'ready' ||
        status.checksum == null) {
      throw const SpotReadFailure(SpotFailureKind.malformed);
    }
    final response = await _get(
      attempt,
      project,
      '/api/v1/observations/${observation.observationId}/stabilised/$method/image?format=webp',
    );
    final mediaType = response.headers['content-type']?.split(';').first.trim();
    if (mediaType != 'image/png' && mediaType != 'image/webp') {
      throw const SpotReadFailure(SpotFailureKind.malformed);
    }
    const maximumDerivedBytes = 96 * 1024 * 1024;
    final bytes = await _bytes(attempt, response, maximumDerivedBytes);
    if (mediaType == 'image/webp') {
      final checksum = response.headers['x-arta-image-sha256'];
      if (checksum == null ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(checksum) ||
          bytes.length < 12 ||
          bytes[0] != 82 ||
          bytes[1] != 73 ||
          bytes[2] != 70 ||
          bytes[3] != 70 ||
          bytes[8] != 87 ||
          bytes[9] != 69 ||
          bytes[10] != 66 ||
          bytes[11] != 80 ||
          sha256.convert(bytes).toString() != checksum) {
        throw const SpotReadFailure(SpotFailureKind.malformed);
      }
      return bytes;
    }
    if (bytes.length < 33 ||
        !bytes
            .take(8)
            .toList()
            .asMap()
            .entries
            .every(
              (entry) =>
                  entry.value ==
                  const [137, 80, 78, 71, 13, 10, 26, 10][entry.key],
            ) ||
        sha256.convert(bytes).toString() != status.checksum) {
      throw const SpotReadFailure(SpotFailureKind.malformed);
    }
    return bytes;
  });

  void close() {
    if (_closed) return;
    _closed = true;
    for (final attempt in _active.toList()) {
      attempt.close();
    }
  }
}
