// The guard between supabase_flutter and the network. The package deletes the
// phone's sign-in after almost any answer to a refresh that is not a good one,
// even "too many requests" or a redirect. The guard turns such an answer into a
// 503, which the package treats as temporary, unless the sign-in is really gone.
//
// No server is used, and every token, id and text here is invented.

import 'dart:convert';

import 'package:agent/pairing/session_guard_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const String _server = 'http://127.0.0.1:54421';
const String _refresh = '$_server/auth/v1/token?grant_type=refresh_token';

/// Leaves the guard out of the tests with the package's own sign-in client, to
/// show that they fail without it. Off unless asked for:
/// `--dart-define=WITHOUT_GUARD=true --plain-name "the sign-in is kept"`.
const bool _withoutGuard = bool.fromEnvironment('WITHOUT_GUARD');

/// Stands for anything the server might say in an error.
const String _serverText = 'invented server text';

/// The server's newer form: `code` is the error code.
String _newForm(String code) =>
    jsonEncode({'code': code, 'message': _serverText});

/// The older form: `code` is the HTTP status, the error code is beside it.
String _oldForm(int status, String code) =>
    jsonEncode({'code': status, 'error_code': code, 'msg': _serverText});

/// Sends one request through the guard to a server that answers with
/// [status] and [body].
Future<http.Response> _answer(
  int status,
  String body, {
  String url = _refresh,
}) =>
    SessionGuardClient(
      MockClient(
        (request) async => http.Response(
          body,
          status,
          headers: {
            'content-type': 'application/json',
            'x-supabase-api-version': '2024-01-01',
          },
        ),
      ),
    ).post(Uri.parse(url), body: '{}');

/// A signed-in session as the package stores it.
final String _session = jsonEncode({
  'access_token': 'invented-access-token',
  'token_type': 'bearer',
  'expires_in': 3600,
  'refresh_token': 'invented-refresh-token',
  'user': {'id': 'cccccccc-0000-4000-8000-000000000003'},
});

void main() {
  group('becomes "try again later" (503)', () {
    final temporary = <String, (int, String)>{
      'too many requests': (429, _newForm('over_request_rate_limit')),
      'too many requests, older form': (
        429,
        _oldForm(429, 'over_request_rate_limit'),
      ),
      '403 with an empty body': (403, ''),
      '400 with an unknown code': (400, _newForm('something_new')),
      'a request that is not valid': (400, _newForm('validation_failed')),
      'too many refreshes at once': (409, _newForm('conflict')),
      'a banned user': (400, _newForm('user_banned')),
      'a body that is not JSON': (400, '<html>$_serverText</html>'),
      'a JSON body that is a list': (400, '["refresh_token_not_found"]'),
      'a status without an error code': (401, '{"code":401}'),
      'a final code named only in the message': (
        400,
        '{"code":"something_new","message":"refresh_token_not_found"}',
      ),
      // Not refusals, but the package deletes the sign-in after these too.
      'a redirect with an empty body': (302, ''),
      'a redirect with a web page': (302, '<html>$_serverText</html>'),
      'a success with an empty body': (200, ''),
      'a success without an access token': (200, '{}'),
      'a success without a refresh token': (
        200,
        '{"access_token":"invented-access-token"}',
      ),
      'a success with no content': (204, ''),
    };
    temporary.forEach((name, answer) {
      test(name, () async {
        final (status, body) = answer;
        expect((await _answer(status, body)).statusCode, 503);
      });
    });
  });

  group('passes unchanged, because the sign-in is gone', () {
    for (final code in [
      'refresh_token_not_found',
      'refresh_token_already_used',
      'session_not_found',
      'session_expired',
      'user_not_found',
    ]) {
      final forms = {
        'newer form': _newForm(code),
        'older form': _oldForm(400, code),
      };
      forms.forEach((form, body) {
        test('$code, $form', () async {
          final response = await _answer(400, body);
          expect(response.statusCode, 400);
          expect(response.body, body);
          // The package needs this header to know which form it is reading.
          expect(response.headers['x-supabase-api-version'], '2024-01-01');
        });
      });
    }
  });

  group('is never touched', () {
    final untouched = <String, (String, int, String)>{
      'a refresh that worked': (_refresh, 200, _session),
      'a server error': (_refresh, 500, _newForm('unexpected_failure')),
      'a real 503': (_refresh, 503, _serverText),
      'a refused anonymous sign-in': (
        '$_server/auth/v1/signup',
        429,
        _newForm('over_request_rate_limit'),
      ),
      'a refused user request': (
        '$_server/auth/v1/user',
        403,
        _newForm('bad_jwt'),
      ),
      'a refused pairing code': (
        '$_server/rest/v1/rpc/claim_pairing_code',
        400,
        '{"code":"P0001","message":"pairing_code_invalid"}',
      ),
      'another address that ends in token': (
        '$_server/rest/v1/token',
        400,
        _newForm('something_new'),
      ),
    };
    untouched.forEach((name, answer) {
      test(name, () async {
        final (url, status, body) = answer;
        final response = await _answer(status, body, url: url);
        expect(response.statusCode, status);
        expect(response.body, body);
        expect(response.headers['x-supabase-api-version'], '2024-01-01');
      });
    });
  });

  test('the request reaches the server unchanged', () async {
    http.Request? seen;
    final guard = SessionGuardClient(
      MockClient((request) async {
        seen = request;
        return http.Response(_session, 200);
      }),
    );
    await guard.post(
      Uri.parse(_refresh),
      headers: {'apikey': 'sb_publishable_invented'},
      body: '{"refresh_token":"invented-refresh-token"}',
    );

    expect(seen?.method, 'POST');
    expect(seen?.url, Uri.parse(_refresh));
    expect(seen?.headers['apikey'], 'sb_publishable_invented');
    expect(seen?.body, '{"refresh_token":"invented-refresh-token"}');
  });

  test('a network failure passes through as it is', () async {
    final failure = http.ClientException('no network');
    final guard = SessionGuardClient(MockClient((_) async => throw failure));

    await expectLater(
      guard.post(Uri.parse(_refresh)),
      throwsA(same(failure)),
    );
  });

  test('the replacement answer holds none of the server\'s text', () async {
    final response = await _answer(429, _newForm('over_request_rate_limit'));

    expect(response.statusCode, 503);
    expect(response.body, isNot(contains(_serverText)));
    expect(response.body, isNot(contains('over_request_rate_limit')));
  });

  // The package's own sign-in client, with the guard under it. Without the
  // guard, the first two tests must fail: the package would delete the session.
  // testWidgets is used for its simulated clock, because the package waits
  // between its tries.
  group('with the package\'s own sign-in client', () {
    /// Refreshes the session against a server that always gives this answer,
    /// and lets the package finish all its tries.
    Future<GoTrueClient> refresh(
      WidgetTester tester,
      int status,
      String body,
    ) async {
      final server = MockClient(
        (_) async => http.Response(
          body,
          status,
          headers: {'x-supabase-api-version': '2024-01-01'},
        ),
      );
      final client = GoTrueClient(
        url: '$_server/auth/v1',
        autoRefreshToken: false,
        httpClient: _withoutGuard ? server : SessionGuardClient(server),
      );
      final events = client.onAuthStateChange.listen(
        (_) {},
        onError: (Object _) {},
      );
      await client.setInitialSession(_session);
      expect(client.currentSession, isNotNull, reason: 'signed in at first');

      var done = false;
      Object? error;
      client.refreshSession().then<void>(
        (_) => done = true,
        onError: (Object e) {
          error = e;
          done = true;
        },
      );
      for (var second = 0; second < 120 && !done; second++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(done, isTrue, reason: 'the package has given up');
      expect(error, isA<AuthException>());

      events.cancel();
      return client;
    }

    testWidgets('too many requests: the sign-in is kept', (tester) async {
      final client = await refresh(
        tester,
        429,
        _newForm('over_request_rate_limit'),
      );
      expect(client.currentSession?.refreshToken, 'invented-refresh-token');
      client.dispose();
    });

    testWidgets('a success without an access token: the sign-in is kept',
        (tester) async {
      final client = await refresh(tester, 200, '{}');
      expect(client.currentSession?.refreshToken, 'invented-refresh-token');
      client.dispose();
    });

    testWidgets('refresh token not found: the sign-in is gone',
        (tester) async {
      final client = await refresh(
        tester,
        400,
        _newForm('refresh_token_not_found'),
      );
      expect(client.currentSession, isNull);
      client.dispose();
    });
  });
}
