import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'sha512.dart';

typedef ForvalteJson = Map<String, Object?>;

class ForvalteError implements Exception {
  final int status;
  final String code, message, requestId;
  final String? nextAction;
  const ForvalteError(this.status, this.code, this.message, [this.requestId = '', this.nextAction]);
  bool get retryable => status == 0 || status >= 500 || nextAction == 'retry';
}

class ForvalteClient {
  final String baseUrl, apiKey;
  final String? userToken;
  final _http = HttpClient();
  ForvalteClient({required this.baseUrl, required this.apiKey, this.userToken});
  void close() => _http.close();

  /// Calls a v1 route. A body selects POST. Evidence submissions use a stable replay key.
  Future<ForvalteJson> request(String action, {String? customerId, ForvalteJson? body, bool replay = false}) async {
    final customer = customerId == null ? '' : '/customers/${Uri.encodeComponent(customerId)}';
    final path = '/v1$customer/$action';
    final uri = Uri.parse(baseUrl.replaceFirst(RegExp(r'/+$'), '') + path);
    try {
      final request = await _http.openUrl(body == null ? 'GET' : 'POST', uri);
      request.followRedirects = false;
      request.headers.set('Accept', 'application/json');
      request.headers.set('Authorization', 'Bearer $apiKey');
      if (userToken case final String token) request.headers.set('X-Forvalte-User-Token', token);
      if (body != null) {
        final payload = jsonEncode(body);
        final random = Random.secure();
        final key = replay ? sha512(utf8.encode('$path\n$payload')) : List.generate(16, (_) => random.nextInt(256));
        request.headers.set('Idempotency-Key', base64UrlEncode(key));
        request.headers.contentType = ContentType.json;
        request.write(payload);
      }
      final response = await request.close();
      final raw = await const Utf8Decoder(allowMalformed: true).bind(response).join();
      final status = response.statusCode;
      final requestId = response.headers.value('X-Request-Id') ?? '';
      Object? data;
      try { data = jsonDecode(raw); } on FormatException { /* A proxy may return an error page. */ }
      if (status >= 200 && status < 300) {
        if (data is ForvalteJson) return data;
        throw ForvalteError(0, 'decode_error', 'Expected a JSON object', requestId);
      }
      final error = data is ForvalteJson ? data['error'] : null;
      String? field(String key) => error is ForvalteJson && error[key] is String ? error[key] as String : null;
      throw ForvalteError(status, field('code') ?? 'http_$status', field('message') ?? response.reasonPhrase,
          field('requestId') ?? requestId, field('nextAction') ?? (status == 503 ? 'retry' : null));
    } on IOException {
      throw const ForvalteError(0, 'network_error', 'Request failed', '', 'retry');
    }
  }
}
