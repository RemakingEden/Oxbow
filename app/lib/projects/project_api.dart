import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../api_contract_limits.dart';
import 'project.dart';

enum ProjectFailureKind { invalidUrl, malformed, incompatible, unavailable }

class ProjectFailure implements Exception {
  const ProjectFailure(this.kind);
  final ProjectFailureKind kind;

  String get message => switch (kind) {
    ProjectFailureKind.invalidUrl =>
      'Enter a full HTTPS project URL, or enable insecure HTTP.',
    ProjectFailureKind.malformed =>
      'This address did not return valid project details.',
    ProjectFailureKind.incompatible =>
      'This project needs a different app version.',
    ProjectFailureKind.unavailable => 'Could not reach this project. Check the address and your connection, then retry.',
  };
}

class ProjectApi {
  ProjectApi(this._client, {required this.allowLocalHttp});
  final http.Client _client;
  final bool allowLocalHttp;

  Future<Project> discover(
    String input, {
    bool allowInsecureHttp = false,
  }) async {
    final baseUrl = _baseUrl(input, allowInsecureHttp: allowInsecureHttp);
    try {
      final body = await _readDiscoveryBody(baseUrl)
          .timeout(const Duration(seconds: 10));
      final json = jsonDecode(body);
      if (json is! Map<String, dynamic> || json['apiVersion'] is! int) {
        throw const FormatException();
      }
      if (json['apiVersion'] != 1) {
        throw const ProjectFailure(ProjectFailureKind.incompatible);
      }
      return Project.fromJson(json, baseUrl);
    } on ProjectFailure {
      rethrow;
    } on FormatException {
      throw const ProjectFailure(ProjectFailureKind.malformed);
    } on TimeoutException {
      throw const ProjectFailure(ProjectFailureKind.unavailable);
    } on http.ClientException {
      throw const ProjectFailure(ProjectFailureKind.unavailable);
    }
  }

  Future<String> _readDiscoveryBody(String baseUrl) async {
    final request = http.Request('GET', Uri.parse('$baseUrl/api/v1/project'))
      ..followRedirects = false;
    request.headers['Accept'] = 'application/json';
    final streamed = await _client.send(request);
    if (streamed.statusCode != 200) {
      throw const ProjectFailure(ProjectFailureKind.unavailable);
    }
    final builder = BytesBuilder(copy: false);
    await for (final chunk in streamed.stream) {
      if (builder.length + chunk.length > maxProjectDetailsBytes) {
        throw const ProjectFailure(ProjectFailureKind.malformed);
      }
      builder.add(chunk);
    }
    return http.Response.bytes(
      builder.takeBytes(),
      streamed.statusCode,
      headers: streamed.headers,
    ).body;
  }

  String _baseUrl(String input, {required bool allowInsecureHttp}) {
    try {
      final uri = Uri.parse(input.trim()).normalizePath();
      final isLocalHost = [
        'localhost',
        '127.0.0.1',
        '::1',
        '10.0.2.2',
      ].contains(uri.host);
      if (!uri.hasAuthority ||
          uri.host.isEmpty ||
          uri.host.contains(RegExp(r'[\s%]')) ||
          uri.userInfo.isNotEmpty ||
          uri.hasQuery ||
          uri.hasFragment ||
          uri.port < 1 ||
          uri.port > 65535 ||
          !(uri.scheme == 'https' ||
              (uri.scheme == 'http' &&
                  (allowInsecureHttp || (isLocalHost && allowLocalHttp))))) {
        throw const FormatException();
      }
      return uri.toString().replaceFirst(RegExp(r'/+$'), '');
    } on FormatException {
      throw const ProjectFailure(ProjectFailureKind.invalidUrl);
    }
  }
}
