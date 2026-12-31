// Keeps a busy or confused server from costing the phone its sign-in.
//
// The sign-in is the phone's identity: once it is lost, the phone must be
// paired again. When supabase_flutter 2.18.6 refreshes it, the package deletes
// it after every refusal except a server error (500 and above), even after
// "too many requests", and also after an answer it cannot read.

import 'dart:convert';

import 'package:http/http.dart' as http;

/// Passes every request to [_inner] and changes one kind of answer: when the
/// sign-in could not be refreshed, but the server does not clearly say that
/// it is gone, the answer becomes a 503. The package treats that as temporary,
/// keeps the sign-in and tries again.
///
/// Logs nothing and keeps nothing.
class SessionGuardClient extends http.BaseClient {
  SessionGuardClient(this._inner);

  final http.Client _inner;

  /// Where the package refreshes the sign-in. The app uses it for nothing
  /// else: it has no passwords, and an anonymous sign-in goes elsewhere.
  static const String _refreshPath = '/auth/v1/token';

  /// The only refusals that mean the sign-in is really gone.
  static const Set<String> _finalCodes = {
    'refresh_token_not_found',
    'refresh_token_already_used',
    'session_not_found',
    'session_expired',
    'user_not_found',
  };

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final response = await _inner.send(request);
    if (request.url.path != _refreshPath || response.statusCode >= 500) {
      return response;
    }

    // Read in full to judge it, so it is passed on as a new stream.
    final bytes = await response.stream.toBytes();
    if (_isClear(response.statusCode, bytes)) {
      return http.StreamedResponse(
        Stream.value(bytes),
        response.statusCode,
        contentLength: bytes.length,
        request: response.request,
        headers: response.headers,
        isRedirect: response.isRedirect,
        persistentConnection: response.persistentConnection,
        reasonPhrase: response.reasonPhrase,
      );
    }

    // None of the server's own text: the package may log what it is given.
    final body = utf8.encode('{}');
    return http.StreamedResponse(
      Stream.value(body),
      503,
      contentLength: body.length,
      request: response.request,
      headers: const {'content-type': 'application/json'},
    );
  }

  /// Whether the package may act on this answer: a new sign-in, or a refusal
  /// that says the old one is gone.
  static bool _isClear(int status, List<int> bytes) {
    final Object? body;
    try {
      body = jsonDecode(utf8.decode(bytes));
    } on FormatException {
      return false;
    }
    if (body is! Map) return false;

    if (status >= 200 && status < 300) {
      // Both are needed: a sign-in saved without a refresh token would be
      // lost at the next refresh.
      return _isText(body['access_token']) && _isText(body['refresh_token']);
    }
    if (status >= 400) {
      // Newer servers put the error code in `code`; older ones put the HTTP
      // status there and the error code in `error_code`.
      final code = body['code'];
      return _finalCodes.contains(code is String ? code : body['error_code']);
    }
    return false;
  }

  static bool _isText(Object? value) => value is String && value.isNotEmpty;

  @override
  void close() => _inner.close();
}
