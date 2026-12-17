part of 'spot_api.dart';

extension ReportApi on SpotApi {
  Future<List<PhotoReport>> reports(Project project, String secret) =>
      _read(project, (attempt) async {
        final response = await _get(
          attempt,
          project,
          '/api/v1/admin/reports',
          administratorSecret: secret,
        );
        final bytes = await _bytes(attempt, response, maxJsonPageBytes);
        try {
          return PhotoReport.parseQueue(jsonDecode(utf8.decode(bytes)));
        } on FormatException {
          throw const SpotReadFailure(SpotFailureKind.malformed);
        }
      });

  Future<Uint8List> reportImage(
    Project project,
    PhotoReport report,
    String secret,
  ) => photoPreview(project, report.observationId, administratorSecret: secret);

  Future<Uint8List> photoPreview(
    Project project,
    String observationId, {
    String? administratorSecret,
  }) async {
    if (!isCaptureId(observationId)) {
      throw const SpotReadFailure(SpotFailureKind.malformed);
    }
    return _read(project, (attempt) async {
      final response = await _get(
        attempt,
        project,
        '/api/v1/observations/$observationId/image',
        administratorSecret: administratorSecret,
        useSavedSecret: false,
        photoPreview: true,
      );
      if (response.headers['content-type']?.split(';').first.trim() !=
          'image/jpeg') {
        throw const SpotReadFailure(SpotFailureKind.malformed);
      }
      return _bytes(attempt, response, maxImageBytes);
    });
  }

  Future<void> reportPhoto(
    Project project,
    String observationId,
    ReportReason reason,
  ) async {
    if (!isCaptureId(observationId)) {
      throw const SpotReadFailure(SpotFailureKind.malformed);
    }
    await _reportAction(
      project,
      'POST',
      'observations/$observationId/reports',
      reason: reason,
    );
  }

  Future<void> dismissReport(
    Project project,
    PhotoReport report,
    String secret,
  ) => _reportAction(
    project,
    'DELETE',
    'admin/reports/${report.observationId}',
    secret: secret,
  );

  Future<void> blockUploads(
    Project project,
    PhotoReport report,
    String secret,
  ) => _reportAction(
    project,
    'POST',
    'admin/reports/${report.observationId}/block',
    secret: secret,
  );

  Future<void> _reportAction(
    Project project,
    String method,
    String path, {
    ReportReason? reason,
    String? secret,
  }) => _read(project, (attempt) async {
    final request = http.AbortableRequest(
      method,
      Uri.parse('${project.baseUrl}/api/v1/$path'),
      abortTrigger: attempt.cancelled.future,
    )..followRedirects = false;
    request.headers['X-Rewilding-Installation'] = project.installationId;
    if (secret != null) {
      request.headers['Authorization'] = administratorAuthorization(secret);
    }
    if (reason != null) {
      request.headers['Content-Type'] = 'application/json';
      request.body = jsonEncode({'reason': reason.label});
    }
    final response = await attempt.client.send(request);
    attempt.check();
    if (response.statusCode != 204) {
      throw SpotReadFailure(switch (response.statusCode) {
        401 || 403 => SpotFailureKind.access,
        409 => SpotFailureKind.conflict,
        _ => SpotFailureKind.unavailable,
      });
    }
  });
}
