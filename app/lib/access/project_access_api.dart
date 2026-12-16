import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../api_contract_limits.dart';
import '../projects/project.dart';
import '../projects/project_api.dart';
import 'administrator_secret_format.dart';
import 'project_access.dart';

enum AccessFailureKind { credentials, identity, unavailable, malformed }

class AccessFailure implements Exception {
  const AccessFailure(this.kind);
  final AccessFailureKind kind;
  String get message => switch (kind) {
    AccessFailureKind.credentials =>
      'Administrator secret is invalid or has been revoked.',
    AccessFailureKind.identity => 'Project identity changed. Reconnect before entering administrator credentials.',
    AccessFailureKind.unavailable =>
      'Could not verify access. Check your connection and retry.',
    AccessFailureKind.malformed =>
      'This project returned invalid access details. Check its server version.',
  };
}

class ProjectAccessApi {
  ProjectAccessApi(this._discovery, this._client);
  final ProjectApi _discovery;
  final http.Client _client;

  Future<ProjectAccess> check(Project project, {String? secret}) async {
    if (secret != null && !isAdministratorSecret(secret)) {
      throw const AccessFailure(AccessFailureKind.credentials);
    }
    try {
      return await _check(project, secret).timeout(const Duration(seconds: 10));
    } on AccessFailure {
      rethrow;
    } on ProjectFailure catch (failure) {
      throw AccessFailure(
        failure.kind == ProjectFailureKind.unavailable
            ? AccessFailureKind.unavailable
            : AccessFailureKind.malformed,
      );
    } on FormatException {
      throw const AccessFailure(AccessFailureKind.malformed);
    } on TimeoutException {
      throw const AccessFailure(AccessFailureKind.unavailable);
    } on http.ClientException {
      throw const AccessFailure(AccessFailureKind.unavailable);
    }
  }

  Future<ProjectAccess> _check(Project project, String? secret) async {
    final discovered = await _discovery.discover(
      project.baseUrl,
      allowInsecureHttp: project.baseUrl.startsWith('http://'),
    );
    if (discovered.installationId != project.installationId ||
        discovered.baseUrl != project.baseUrl) {
      throw const AccessFailure(AccessFailureKind.identity);
    }
    final request = http.Request(
      'GET',
      Uri.parse('${project.baseUrl}/api/v1/access'),
    )..followRedirects = false;
    request.headers['Accept'] = 'application/json';
    request.headers['X-Rewilding-Installation'] = project.installationId;
    if (secret != null) {
      request.headers['Authorization'] = administratorAuthorization(secret);
    }
    final response = await _client.send(request);
    if (response.statusCode == 401) {
      throw const AccessFailure(AccessFailureKind.credentials);
    }
    if (response.statusCode == 409) {
      throw const AccessFailure(AccessFailureKind.identity);
    }
    if (response.statusCode != 200) {
      throw const AccessFailure(AccessFailureKind.unavailable);
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.stream) {
      if (bytes.length + chunk.length > maxAccessResponseBytes) {
        throw const AccessFailure(AccessFailureKind.malformed);
      }
      bytes.add(chunk);
    }
    final json = jsonDecode(utf8.decode(bytes.takeBytes()));
    if (json is! Map<String, dynamic>) throw const FormatException();
    final installationId = json['installationId'];
    final admin = json['isAdministrator'];
    final create = json['canCreateSpots'];
    if (installationId != project.installationId) {
      throw const AccessFailure(AccessFailureKind.identity);
    }
    if (admin is! bool ||
        create is! bool ||
        (admin && !create) ||
        admin != (secret != null)) {
      throw const FormatException();
    }
    return ProjectAccess(
      installationId: project.installationId,
      isAdministrator: admin,
      canCreateSpots: create,
    );
  }
}
