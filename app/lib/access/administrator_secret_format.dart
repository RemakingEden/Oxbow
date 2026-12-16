import 'dart:convert';

bool isAdministratorSecret(String value) => value.runes.length >= 8;

String administratorAuthorization(String secret) =>
    _legacySecret.hasMatch(secret)
        ? 'Bearer $secret'
        : 'Oxbow ${base64UrlEncode(utf8.encode(secret))}';

final _legacySecret = RegExp(
  r'^(?:[a-fA-F0-9]{64}|[A-Za-z0-9+/]{43}=|(?:[a-z]{3,} ){3,}[a-z]{3,})$',
);
