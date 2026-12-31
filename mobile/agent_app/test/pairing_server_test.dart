// The real server class, with a real Supabase client over a pretend network. So
// the paths, names and error shapes are those the package really uses.
//
// The names of the function, its parameters and the columns are copied by hand
// from the migrations. No server is used; every id, code and text is invented.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:agent/pairing/pairing_phone.dart';
import 'package:agent/pairing/pairing_server.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const String _address = 'http://127.0.0.1:54421';
const String _code = '0123456789abcdeffedcba9876543210';
const String _user = 'cccccccc-0000-4000-8000-000000000003';
const String _deviceA = 'aaaaaaaa-0000-4000-8000-000000000001';
const String _deviceB = 'bbbbbbbb-0000-4000-8000-000000000002';

/// Stands for anything the server might say in an error.
const String _serverText = 'invented server text';

const _details = PhoneDetails(
  model: 'Invented Phone',
  androidVersion: '10',
  appVersion: '1.0.0',
);

/// A signed-in session as the package stores it.
final String _session = jsonEncode({
  'access_token': 'invented-access-token',
  'token_type': 'bearer',
  'expires_in': 3600,
  'refresh_token': 'invented-refresh-token',
  'user': {'id': _user},
});

/// The same session with an access token that ran out in 1970. The package only
/// decodes the middle part; the rest is not a real token.
final String _expiredSession = jsonEncode({
  ...jsonDecode(_session) as Map<String, dynamic>,
  'access_token':
      'invented.${base64Url.encode(utf8.encode('{"exp":1}'))}.invented',
});

/// An error answer of the database API.
String _error(String code, [String message = _serverText]) => jsonEncode(
      {'code': code, 'message': message, 'details': null, 'hint': null},
    );

Matcher _throwsFailure(PairingFailure failure) => throwsA(
      isA<PairingServerException>()
          .having((e) => e.failure, 'failure', failure)
          .having((e) => '$e', 'text', isNot(contains(_serverText))),
    );

void main() {
  late List<http.Request> requests;

  /// The answer to every request, unless [refreshAnswer] is for it.
  late (int, String) answer;

  /// The answer when the package refreshes the sign-in.
  (int, String)? refreshAnswer;

  /// When set, every request fails with it instead.
  Object? networkError;

  Future<SupabasePairingServer> open({
    bool signedIn = true,
    String? session,
  }) async {
    final client = SupabaseClient(
      _address,
      'sb_publishable_invented',
      httpClient: MockClient((request) async {
        requests.add(request);
        final error = networkError;
        if (error != null) throw error;
        final refresh =
            request.url.path == '/auth/v1/token' ? refreshAnswer : null;
        final (status, body) = refresh ?? answer;
        return http.Response(
          body,
          status,
          request: request,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }),
      authOptions: const AuthClientOptions(
        autoRefreshToken: false,
        authFlowType: AuthFlowType.implicit,
      ),
    );
    addTearDown(client.dispose);
    if (signedIn) await client.auth.setInitialSession(session ?? _session);
    return SupabasePairingServer(client);
  }

  setUp(() {
    requests = [];
    answer = (200, 'null');
    refreshAnswer = null;
    networkError = null;
  });

  group('sign-in', () {
    test('makes an anonymous account', () async {
      final server = await open(signedIn: false);
      expect(server.hasSession, isFalse);

      answer = (200, _session);
      await server.signIn();

      expect(server.hasSession, isTrue);
      expect(requests.single.method, 'POST');
      expect(requests.single.url.path, '/auth/v1/signup');
      final body = jsonDecode(requests.single.body) as Map<String, dynamic>;
      expect(body.keys, isNot(contains('email')));
      expect(body.keys, isNot(contains('phone')));
    });

    test('an answer without a session is a failure', () async {
      final server = await open(signedIn: false);
      answer = (200, jsonEncode({'id': _user}));

      await expectLater(
        server.signIn(),
        _throwsFailure(PairingFailure.failed),
      );
      expect(server.hasSession, isFalse);
    });

    final failures = <String, ((int, String), PairingFailure)>{
      'refused': (
        (422, _error('anonymous_provider_disabled')),
        PairingFailure.failed,
      ),
      'too many requests': (
        (429, _error('over_request_rate_limit')),
        PairingFailure.failed,
      ),
      'a server error': ((500, _serverText), PairingFailure.noConnection),
    };
    failures.forEach((name, failure) {
      test(name, () async {
        final server = await open(signedIn: false);
        answer = failure.$1;
        await expectLater(server.signIn(), _throwsFailure(failure.$2));
        expect(server.hasSession, isFalse);
      });
    });

    test('no network', () async {
      final server = await open(signedIn: false);
      networkError = http.ClientException(_serverText);
      await expectLater(
        server.signIn(),
        _throwsFailure(PairingFailure.noConnection),
      );
    });
  });

  group('claim', () {
    Future<String> claim() async =>
        (await open()).claim(code: _code, details: _details);

    test('calls the database function by its own names', () async {
      answer = (200, jsonEncode(_deviceA));

      expect(await claim(), _deviceA);
      final request = requests.single;
      expect(request.method, 'POST');
      expect(request.url, Uri.parse('$_address/rest/v1/rpc/claim_pairing_code'));
      expect(request.headers['Authorization'], 'Bearer invented-access-token');
      expect(jsonDecode(request.body), {
        'p_code': _code,
        'p_device_model': 'Invented Phone',
        'p_android_version': '10',
        'p_app_version': '1.0.0',
      });
    });

    final failures = <String, ((int, String), PairingFailure)>{
      // Refusals by the function itself.
      'pairing_code_invalid': (
        (400, _error('P0001', 'pairing_code_invalid')),
        PairingFailure.codeInvalid,
      ),
      'already_paired': (
        (400, _error('P0001', 'already_paired')),
        PairingFailure.alreadyPaired,
      ),
      'not_allowed': (
        (400, _error('P0001', 'not_allowed')),
        PairingFailure.notAllowed,
      ),
      'a named error this version does not know': (
        (400, _error('P0001')),
        PairingFailure.failed,
      ),
      'a known name inside a longer text': (
        (400, _error('P0001', 'not pairing_code_invalid')),
        PairingFailure.failed,
      ),
      'a known name with another code': (
        (400, _error('42501', 'not_allowed')),
        PairingFailure.failed,
      ),
      // Other refusals.
      'no such function': (
        (404, _error('PGRST202')),
        PairingFailure.failed,
      ),
      'too many requests': ((429, _serverText), PairingFailure.failed),
      'a database error with a code of its own': (
        (500, _error('57014')),
        PairingFailure.failed,
      ),
      // A server that can't work just now.
      '500 with a web page': (
        (500, '<html>$_serverText</html>'),
        PairingFailure.noConnection,
      ),
      '502 with no body': ((502, ''), PairingFailure.noConnection),
      '503 with a message only': (
        (503, jsonEncode({'message': _serverText})),
        PairingFailure.noConnection,
      ),
      for (final code in ['PGRST000', 'PGRST001', 'PGRST002', 'PGRST003'])
        'the database is away, $code': (
          (503, _error(code)),
          PairingFailure.noConnection,
        ),
      // A success that makes no sense.
      'no id': ((200, 'null'), PairingFailure.failed),
      'an empty answer': ((200, ''), PairingFailure.failed),
      'a number': ((200, '7'), PairingFailure.failed),
      'a text that is not an id': (
        (200, jsonEncode('not an id')),
        PairingFailure.failed,
      ),
      'a list': ((200, jsonEncode([_deviceA])), PairingFailure.failed),
      'a web page': (
        (200, '<html>$_serverText</html>'),
        PairingFailure.failed,
      ),
    };
    failures.forEach((name, failure) {
      test('$name gives ${failure.$2.name}', () async {
        answer = failure.$1;
        await expectLater(claim(), _throwsFailure(failure.$2));
        expect(requests, hasLength(1), reason: 'a claim is never repeated');
      });
    });

    final networkErrors = <String, Object>{
      'ClientException': http.ClientException(_serverText),
      'SocketException': const SocketException(_serverText),
      'HandshakeException': const HandshakeException(_serverText),
      'TimeoutException': TimeoutException(_serverText),
    };
    networkErrors.forEach((name, error) {
      test('$name gives noConnection', () async {
        networkError = error;
        await expectLater(
          claim(),
          _throwsFailure(PairingFailure.noConnection),
        );
      });
    });
  });

  group('own devices', () {
    test('asks for this account\'s devices only', () async {
      final server = await open();
      answer = (
        200,
        jsonEncode([
          {'id': _deviceA, 'status': 'replaced'},
          {'id': _deviceB, 'status': 'active'},
        ]),
      );

      final devices = await server.ownDevices();
      expect(
        [for (final device in devices) (device.id, device.status)],
        [(_deviceA, 'replaced'), (_deviceB, 'active')],
      );
      final request = requests.single;
      expect(request.method, 'GET');
      expect(request.url.path, '/rest/v1/devices');
      expect(request.url.queryParameters, {
        'select': 'id,status',
        'auth_user_id': 'eq.$_user',
      });
      expect(request.headers['Authorization'], 'Bearer invented-access-token');
    });

    test('an unpaired device', () async {
      final server = await open();
      answer = (200, jsonEncode([{'id': _deviceA, 'status': 'unpaired'}]));
      expect((await server.ownDevices()).single.status, 'unpaired');
    });

    test('really none', () async {
      final server = await open();
      answer = (200, '[]');
      expect(await server.ownDevices(), isEmpty);
    });

    test('without a session: an error, and nobody is asked', () async {
      final server = await open(signedIn: false);
      answer = (200, '[]');
      await expectLater(
        server.ownDevices(),
        _throwsFailure(PairingFailure.failed),
      );
      expect(requests, isEmpty);
    });

    // None of these may look like "no devices" or "ended".
    final oddAnswers = <String, String>{
      'an unknown status': jsonEncode([
        {'id': _deviceA, 'status': 'paused'},
      ]),
      'one good row and one bad': jsonEncode([
        {'id': _deviceA, 'status': 'unpaired'},
        {'id': _deviceB},
      ]),
      'a missing id': jsonEncode([
        {'status': 'active'},
      ]),
      'an id of the wrong form': jsonEncode([
        {'id': '7', 'status': 'active'},
      ]),
      'rows that are not rows': '[1]',
      'an object': '{}',
      'null': 'null',
      'an empty answer': '',
      'a web page': '<html>$_serverText</html>',
    };
    oddAnswers.forEach((name, body) {
      test('$name is an error', () async {
        final server = await open();
        answer = (200, body);
        await expectLater(
          server.ownDevices(),
          _throwsFailure(PairingFailure.failed),
        );
      });
    });

    test('a refusal is an error', () async {
      final server = await open();
      answer = (401, _error('42501'));
      await expectLater(
        server.ownDevices(),
        _throwsFailure(PairingFailure.failed),
      );
    });

    test('a busy server is asked once, not four times', () async {
      final server = await open();
      answer = (503, _serverText);
      await expectLater(
        server.ownDevices(),
        _throwsFailure(PairingFailure.noConnection),
      );
      expect(requests, hasLength(1));
    });

    test('no network: asked once', () async {
      final server = await open();
      networkError = http.ClientException(_serverText);
      await expectLater(
        server.ownDevices(),
        _throwsFailure(PairingFailure.noConnection),
      );
      expect(requests, hasLength(1));
    });
  });

  // A temporary refusal (503) is left out: the package would wait in real time.
  group('an expired sign-in', () {
    Iterable<http.Request> deviceRequests() =>
        requests.where((request) => request.url.path == '/rest/v1/devices');

    test('is refreshed first, and the new one is used', () async {
      final server = await open(session: _expiredSession);
      refreshAnswer = (
        200,
        jsonEncode({
          ...jsonDecode(_session) as Map<String, dynamic>,
          'access_token': 'invented-new-token',
        }),
      );
      answer = (200, '[]');

      expect(await server.ownDevices(), isEmpty);
      expect(requests.first.url.path, '/auth/v1/token');
      expect(
        deviceRequests().single.headers['Authorization'],
        'Bearer invented-new-token',
      );
    });

    test('that is gone for good: an error, and nothing is asked', () async {
      final server = await open(session: _expiredSession);
      refreshAnswer = (400, _error('refresh_token_not_found'));
      answer = (200, '[]');

      await expectLater(
        server.ownDevices(),
        _throwsFailure(PairingFailure.failed),
      );
      expect(deviceRequests(), isEmpty);
      expect(server.hasSession, isFalse);
    });
  });

  group('sign-out', () {
    test('of this phone only', () async {
      final server = await open();
      answer = (204, '');
      await server.signOut();

      expect(server.hasSession, isFalse);
      expect(requests.single.url.path, '/auth/v1/logout');
      expect(requests.single.url.queryParameters, {'scope': 'local'});
    });

    test('works without a network', () async {
      final server = await open();
      networkError = http.ClientException(_serverText);
      await server.signOut();
      expect(server.hasSession, isFalse);
    });
  });

  group('starting the connection', () {
    late SupabasePairingServer server;
    late List<String> calls;

    setUp(() async {
      server = await open();
      calls = [];
    });

    test('two calls at once share one start', () async {
      final ready = Completer<PairingServer>();
      final starter = ServerStarter(
        start: () {
          calls.add('start');
          return ready.future;
        },
        close: () async => calls.add('close'),
      );

      final first = starter.connect();
      final second = starter.connect();
      ready.complete(server);

      expect(await first, same(server));
      expect(await second, same(server));
      expect(calls, ['start']);
    });

    test('after a success, the same server again', () async {
      final starter = ServerStarter(
        start: () async {
          calls.add('start');
          return server;
        },
        close: () async => calls.add('close'),
      );

      expect(await starter.connect(), same(server));
      expect(await starter.connect(), same(server));
      expect(calls, ['start']);
    });

    test('after a failure, closed first and then started again', () async {
      final starter = ServerStarter(
        start: () async {
          calls.add('start');
          if (calls.length == 1) throw StateError(_serverText);
          return server;
        },
        close: () async => calls.add('close'),
      );

      await expectLater(
        starter.connect(),
        _throwsFailure(PairingFailure.failed),
      );
      expect(await starter.connect(), same(server));
      expect(calls, ['start', 'close', 'start']);
    });

    // The close fails at once here, before anything is waited for.
    test('when closing fails, it is not started again', () async {
      final starter = ServerStarter(
        start: () async {
          calls.add('start');
          throw StateError(_serverText);
        },
        close: () {
          calls.add('close');
          throw StateError(_serverText);
        },
      );

      for (var attempt = 0; attempt < 3; attempt++) {
        await expectLater(
          starter.connect(),
          _throwsFailure(PairingFailure.failed),
        );
      }
      expect(calls, ['start', 'close', 'close']);
    });

    test('an app without a server address has no server', () async {
      expect(await connectToServer(), isNull);
    });
  });
}
