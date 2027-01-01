// The order of the pairing steps, and the check at app start.
//
// One rule is behind most of this: after a claim with no clear answer, the
// server may hold this phone as paired. The inbox position is therefore saved
// before the claim and kept until the outcome is known.
//
// Nothing here is logged.

import 'dart:async';

import 'pairing_code.dart';
import 'pairing_phone.dart';
import 'pairing_server.dart';

/// What came of a tap on "Pair".
enum PairResult {
  paired,
  notACode,
  smsAccessNeeded,
  inboxUnreadable,
  codeInvalid,
  alreadyPaired,
  notAllowed,
  noConnection,
  failed,

  /// The app was built without a usable server address.
  notSetUp,
}

/// What came of the check at app start.
enum StartResult {
  unchanged,

  /// A pairing that was cut off has been finished.
  paired,

  /// This phone is no longer paired.
  ended,
  noConnection,
  failed,

  /// The app was built without a usable server address.
  notSetUp,

  /// The phone did not give its saved state.
  statusUnavailable,
}

class PairingService {
  PairingService({
    required this._server,
    required this._phone,
    this.timeout = defaultTimeout,
  });

  static const Duration defaultTimeout = Duration(seconds: 15);

  /// How long to wait for one answer, from the server or the phone.
  final Duration timeout;

  /// Null when the app was built without a usable server address.
  final PairingServer? _server;
  final PairingPhone _phone;

  Future<PairResult>? _pairing;
  Future<void>? _signingIn;

  /// Pairs this phone with the code in [text]. Never throws. A second call
  /// while one is running gets the result of the first.
  Future<PairResult> pair(String text) =>
      _pairing ??= _pair(text).whenComplete(() => _pairing = null);

  Future<PairResult> _pair(String text) async {
    try {
      return await _pairSteps(text);
    } on PairingServerException catch (e) {
      return switch (e.failure) {
        PairingFailure.codeInvalid => PairResult.codeInvalid,
        PairingFailure.alreadyPaired => PairResult.alreadyPaired,
        PairingFailure.notAllowed => PairResult.notAllowed,
        PairingFailure.noConnection => PairResult.noConnection,
        PairingFailure.failed => PairResult.failed,
      };
    } on PairingPhoneException catch (e) {
      return switch (e.failure) {
        PhoneFailure.noPermission => PairResult.smsAccessNeeded,
        PhoneFailure.inboxReadFailed => PairResult.inboxUnreadable,
        _ => PairResult.failed,
      };
    } catch (_) {
      return PairResult.failed;
    }
  }

  Future<PairResult> _pairSteps(String text) async {
    final status = await _askPhone(_phone.getPairing);
    if (status.phase == PairingPhase.paired) return PairResult.paired;
    final server = _server;
    if (server == null) return PairResult.notSetUp;

    // An earlier claim may have worked. If so, capture starts from the position
    // saved then, and the code is not needed. If not, this try needs a new
    // position. It is read before the question: should the earlier claim land
    // after the answer, messages from that moment on are still captured.
    InboxStart? start;
    PairingPhoneException? unreadable;
    if (status.hasPendingStart && server.hasSession) {
      try {
        start = await _askPhone(_phone.readStart);
      } on PairingPhoneException catch (e) {
        unreadable = e;
      }
      final id = await _activeDevice(server);
      if (id != null) return _complete(id);
    }

    final code = normalisePairingCode(text);
    if (code == null) return PairResult.notACode;
    if (!status.smsPermission) return PairResult.smsAccessNeeded;
    if (unreadable != null) throw unreadable;

    if (!server.hasSession) await _signIn(server);
    final details = await _askPhone(_phone.getPhoneDetails);

    final from = start ?? await _askPhone<InboxStart>(_phone.readStart);
    try {
      await _askPhone(() => _phone.preparePairing(from));
    } on PairingPhoneException catch (e) {
      // The app start check may have finished an earlier pairing meanwhile.
      if (e.failure == PhoneFailure.alreadyPaired) {
        final now = await _askPhone(_phone.getPairing);
        if (now.phase == PairingPhase.paired) return PairResult.paired;
      }
      rethrow;
    }

    final String id;
    try {
      id = await _askServer(() => server.claim(code: code, details: details));
    } on PairingServerException {
      // Whatever the answer was, this claim or an earlier one may have worked.
      final String? active;
      try {
        active = await _activeDevice(server);
      } on PairingServerException {
        return PairResult.noConnection;
      }
      if (active != null) return _complete(active);
      rethrow;
    }
    return _complete(id);
  }

  Future<PairResult> _complete(String id) async {
    await _askPhone(() => _phone.completePairing(id));
    return PairResult.paired;
  }

  /// Compares what the phone has saved with what the server knows. Never
  /// throws. Without a clear answer, nothing changes.
  Future<StartResult> checkAtStart() async {
    final PairingStatus status;
    try {
      status = await _askPhone(_phone.getPairing);
    } on PairingPhoneException {
      return StartResult.statusUnavailable;
    }
    final server = _server;
    if (server == null) return StartResult.notSetUp;

    try {
      return status.phase == PairingPhase.paired
          ? await _checkPaired(server, status.deviceId)
          : await _checkUnpaired(server, status);
    } on PairingServerException catch (e) {
      return e.failure == PairingFailure.noConnection
          ? StartResult.noConnection
          : StartResult.failed;
    } catch (_) {
      return StartResult.failed;
    }
  }

  Future<StartResult> _checkPaired(PairingServer server, String? id) async {
    if (id == null) return StartResult.failed;
    if (!server.hasSession) return _end(id, EndReason.signInLost);

    final devices = await _askServer(server.ownDevices);
    for (final device in devices) {
      if (device.id != id) continue;
      return device.status == 'active'
          ? StartResult.unchanged
          : _end(id, EndReason.unpaired);
    }

    final result = await _end(id, EndReason.signInLost);
    // An account without devices is of no use. One with other devices stays,
    // for late uploads. If the phone did not end now, it may have been paired
    // again meanwhile, and that pairing needs its account.
    if (result == StartResult.ended && devices.isEmpty) {
      try {
        await _askServer(server.signOut);
      } on PairingServerException {
        // The phone has ended all the same.
      }
    }
    return result;
  }

  Future<StartResult> _end(String id, EndReason reason) async {
    final ended = await _askPhone(() => _phone.markEnded(id, reason));
    return ended ? StartResult.ended : StartResult.unchanged;
  }

  Future<StartResult> _checkUnpaired(
    PairingServer server,
    PairingStatus status,
  ) async {
    if (!server.hasSession) {
      // A new account has no devices, so there is nothing to ask.
      await _signIn(server);
      return StartResult.unchanged;
    }
    if (!status.hasPendingStart) return StartResult.unchanged;

    final id = await _activeDevice(server);
    if (id == null) return StartResult.unchanged;
    await _complete(id);
    return StartResult.paired;
  }

  /// The id of this account's active device. The server allows only one.
  Future<String?> _activeDevice(PairingServer server) async {
    final devices = await _askServer(server.ownDevices);
    return devices
        .where((device) => device.status == 'active')
        .firstOrNull
        ?.id;
  }

  /// Waits for a sign-in that is already under way instead of starting another:
  /// each one makes a new account, and the last to answer would win.
  Future<void> _signIn(PairingServer server) => _askServer(
        () => _signingIn ??=
            server.signIn().whenComplete(() => _signingIn = null),
      );

  /// One question to the server, with the time limit. Throws only a
  /// [PairingServerException].
  Future<T> _askServer<T>(Future<T> Function() question) async {
    try {
      return await question().timeout(timeout);
    } on PairingServerException {
      rethrow;
    } on TimeoutException {
      throw const PairingServerException(PairingFailure.noConnection);
    } catch (_) {
      throw const PairingServerException(PairingFailure.failed);
    }
  }

  /// One question to the phone, with the time limit. Throws only a
  /// [PairingPhoneException].
  Future<T> _askPhone<T>(Future<T> Function() question) async {
    try {
      return await question().timeout(timeout);
    } on PairingPhoneException {
      rethrow;
    } catch (_) {
      throw const PairingPhoneException(PhoneFailure.unavailable);
    }
  }
}
