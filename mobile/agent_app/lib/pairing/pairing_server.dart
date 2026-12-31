// The server's part of a pairing. The only file that talks to Supabase.
//
// Nothing here is logged. An error says only what kind of failure it was: the
// original could hold text from the server, so it is not kept.

import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';

import 'pairing_phone.dart' show PhoneDetails;
import 'session_guard_client.dart';
import 'supabase_config.dart';

/// One device row of this phone's own account.
class OwnDevice {
  const OwnDevice({required this.id, required this.status});

  final String id;

  /// `active`, `replaced` or `unpaired`, as in the table `devices`.
  final String status;
}

enum PairingFailure {
  /// Unknown, used, cancelled or expired: the server doesn't say which.
  codeInvalid,

  /// This phone's account already has an active device.
  alreadyPaired,
  notAllowed,

  /// No answer, or a server that can't work just now. Whether the request was
  /// carried out is not known.
  noConnection,

  /// Anything else, an answer that makes no sense included.
  failed,
}

/// A call to the server that did not work. Says only what kind of failure.
class PairingServerException implements Exception {
  const PairingServerException(this.failure);

  final PairingFailure failure;

  @override
  String toString() => 'PairingServerException(${failure.name})';
}

/// Every call may throw a [PairingServerException], and nothing else. None has
/// a time limit of its own.
abstract interface class PairingServer {
  /// Whether this phone has its own account. Asks nobody.
  bool get hasSession;

  /// Makes a new anonymous account for this phone.
  Future<void> signIn();

  /// Uses up a pairing code and gives the id of the new device.
  Future<String> claim({required String code, required PhoneDetails details});

  /// All devices of this phone's account, ended ones included. Empty only when
  /// the server really knows none.
  Future<List<OwnDevice>> ownDevices();

  /// Forgets this phone's account. Works without a connection.
  Future<void> signOut();
}

/// The real server.
class SupabasePairingServer implements PairingServer {
  const SupabasePairingServer(this._client);

  final SupabaseClient _client;

  static final RegExp _uuid = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
  );

  static const Set<String> _statuses = {'active', 'replaced', 'unpaired'};

  /// The API can't reach its database.
  static const Set<String> _databaseAway = {
    'PGRST000',
    'PGRST001',
    'PGRST002',
    'PGRST003',
  };

  /// An HTTP status of 500 to 599. Postgres's own codes have five characters.
  static final RegExp _serverError = RegExp(r'^5\d\d$');

  static const _failed = PairingServerException(PairingFailure.failed);

  @override
  bool get hasSession => _client.auth.currentSession != null;

  @override
  Future<void> signIn() => _guarded(() async {
        final answer = await _client.auth.signInAnonymously();
        if (answer.session == null) throw _failed;
      });

  @override
  Future<String> claim({
    required String code,
    required PhoneDetails details,
  }) =>
      _guarded(() async {
        final id = await _client.rpc<Object?>(
          'claim_pairing_code',
          params: {
            'p_code': code,
            'p_device_model': details.model,
            'p_android_version': details.androidVersion,
            'p_app_version': details.appVersion,
          },
        );
        return _isId(id) ? id! as String : throw _failed;
      });

  @override
  Future<List<OwnDevice>> ownDevices() => _guarded(() async {
        // Without an account the question makes no sense. An empty list would
        // look like "the server knows no device" and end the pairing.
        final account = _client.auth.currentSession?.user.id;
        if (account == null) throw _failed;

        // The package would try three more times, with pauses that use up half
        // of the caller's time limit.
        final rows = await _client
            .from('devices')
            .select('id, status')
            .eq('auth_user_id', account)
            .retry(enabled: false);
        return [for (final row in rows) _device(row)];
      });

  static OwnDevice _device(Map<String, dynamic> row) {
    final id = row['id'];
    final status = row['status'];
    // An unknown status is an error, never "ended".
    if (!_isId(id) || !_statuses.contains(status)) throw _failed;
    return OwnDevice(id: id as String, status: status as String);
  }

  static bool _isId(Object? value) => value is String && _uuid.hasMatch(value);

  @override
  Future<void> signOut() async {
    try {
      // The package forgets the account first and tells the server after that.
      await _client.auth.signOut();
    } catch (_) {
      if (hasSession) throw _failed;
    }
  }

  static Future<T> _guarded<T>(Future<T> Function() work) async {
    try {
      return await work();
    } on PairingServerException {
      rethrow;
    } on PostgrestException catch (e) {
      throw PairingServerException(_failureOf(e));
    } on AuthRetryableFetchException {
      throw const PairingServerException(PairingFailure.noConnection);
    } on TimeoutException {
      throw const PairingServerException(PairingFailure.noConnection);
    } on http.ClientException {
      throw const PairingServerException(PairingFailure.noConnection);
    } on IOException {
      throw const PairingServerException(PairingFailure.noConnection);
    } catch (_) {
      // Errors too, not only exceptions: the package gives a type error for an
      // answer of the wrong shape.
      throw _failed;
    }
  }

  static PairingFailure _failureOf(PostgrestException e) {
    final code = e.code ?? '';
    // P0001 is an error that our own database functions raise by name.
    if (code == 'P0001') {
      return switch (e.message) {
        'pairing_code_invalid' => PairingFailure.codeInvalid,
        'already_paired' => PairingFailure.alreadyPaired,
        'not_allowed' => PairingFailure.notAllowed,
        _ => PairingFailure.failed,
      };
    }
    // The package gives the HTTP status only when the answer has no code.
    if (_serverError.hasMatch(code) || _databaseAway.contains(code)) {
      return PairingFailure.noConnection;
    }
    return PairingFailure.failed;
  }
}

/// Starts the server connection once and keeps it.
///
/// Starting Supabase a second time, during a start or after a failed one, gives
/// a client that looks ready but has not read the saved sign-in. So there is
/// never a second start at the same time, and a failed one is closed first.
class ServerStarter {
  ServerStarter({required this._start, required this._close});

  final Future<PairingServer> Function() _start;
  final Future<void> Function() _close;

  /// The start under way, or the one that worked.
  Future<PairingServer>? _running;

  /// An earlier start failed and has not been closed yet.
  bool _mustClose = false;

  /// Throws a [PairingServerException] when the start failed; it may then be
  /// called again.
  Future<PairingServer> connect() {
    final running = _running;
    if (running != null) return running;
    return _running = _connect().onError<Object>((_, _) {
      _running = null;
      throw const PairingServerException(PairingFailure.failed);
    });
  }

  Future<PairingServer> _connect() async {
    if (_mustClose) await _close();
    _mustClose = true;
    final server = await _start();
    _mustClose = false;
    return server;
  }
}

ServerStarter? _starter;

/// The server this app was built for, or null when it has no usable address.
///
/// Only the open app may call this, never the background capture: two copies of
/// the app refreshing one sign-in could lose it.
Future<PairingServer?> connectToServer() async {
  final config = SupabaseConfig.fromBuild();
  if (config == null) return null;
  final starter = _starter ??= ServerStarter(
    start: () => _startSupabase(config),
    close: () => Supabase.instance.dispose(),
  );
  return starter.connect();
}

Future<PairingServer> _startSupabase(SupabaseConfig config) async {
  final supabase = await Supabase.initialize(
    url: config.url,
    publishableKey: config.publishableKey,
    httpClient: SessionGuardClient(http.Client()),
    authOptions: FlutterAuthClientOptions(
      // The app has no links that sign in.
      detectSessionInUri: false,
      // A fixed name: the package's own name depends on the server address.
      localStorage: SharedPreferencesLocalStorage(
        persistSessionKey: 'floatwatch-agent-session',
      ),
    ),
    // Otherwise a debug build prints the package's messages.
    debug: false,
  );
  return SupabasePairingServer(supabase.client);
}
