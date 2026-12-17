import 'dart:convert';

import '../api_contract_limits.dart';

Future<String?> captureErrorCode(Stream<List<int>> stream) async {
  final bytes = <int>[];
  await for (final chunk in stream) {
    if (bytes.length + chunk.length > maxUploadReceiptBytes) return null;
    bytes.addAll(chunk);
  }
  try {
    final body = jsonDecode(utf8.decode(bytes));
    if (body case {'code': final String code}) return code;
  } on FormatException {
    // Fall back to the HTTP status when the server sent a non-JSON error.
  }
  return null;
}
