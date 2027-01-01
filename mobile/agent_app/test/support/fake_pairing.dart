// A pretend server and a pretend phone for the pairing tests, so they need no
// network and no Android. Both follow the rules of the real ones: the server
// those of claim_pairing_code (Task 5), the phone those of PairingState.kt.
// The Kotlin tests and the device check cover the real phone side.
//
// Every id and code is invented.

import 'dart:async';

import 'package:agent/pairing/pairing_phone.dart';
import 'package:agent/pairing/pairing_server.dart';

/// Both fakes, with one list of calls, so a test can check the order across
/// them: `['readStart', 'preparePairing', 'claim', 'completePairing']`.
class FakePairing {
  FakePairing() {
    server = FakePairingServer(calls);
    phone = FakePairingPhone(calls);
  }

  /// The names of the calls made, oldest first.
  final List<String> calls = [];

  late final FakePairingServer server;
  late final FakePairingPhone phone;

  /// How often [name] was called.
  int count(String name) => calls.where((call) => call == name).length;
}

/// Lets a test make a call fail or wait. Each instruction is used once, by the
/// next call with that name; several for one name are used in turn.
///
/// "Before" means nothing has happened yet, as when the request never arrives.
/// "After" means the work is done but the answer is lost or late.
mixin _Scripted {
  List<String> get calls;

  final Map<String, List<Future<void> Function()>> _before = {};
  final Map<String, List<Future<void> Function()>> _after = {};

  /// The next [call] fails with [error] and does nothing.
  void failBefore(String call, Exception error) =>
      _add(_before, call, () async => throw error);

  /// The next [call] does its work, then fails with [error].
  void failAfter(String call, Exception error) =>
      _add(_after, call, () async => throw error);

  /// The next [call] waits before doing its work, until the test completes
  /// the returned completer. Never completed: no answer at all.
  Completer<void> holdBefore(String call) => _hold(_before, call);

  /// The next [call] does its work, then waits before it answers.
  Completer<void> holdAfter(String call) => _hold(_after, call);

  Completer<void> _hold(
    Map<String, List<Future<void> Function()>> steps,
    String call,
  ) {
    final gate = Completer<void>();
    _add(steps, call, () => gate.future);
    return gate;
  }

  void _add(
    Map<String, List<Future<void> Function()>> steps,
    String call,
    Future<void> Function() step,
  ) =>
      steps.putIfAbsent(call, () => []).add(step);

  Future<void> Function()? _take(
    Map<String, List<Future<void> Function()>> steps,
    String call,
  ) {
    final waiting = steps[call];
    if (waiting == null || waiting.isEmpty) return null;
    return waiting.removeAt(0);
  }

  /// Records the call, then does [work] between its two instructions. Both are
  /// taken at once, so one that is not reached is not left for the next call.
  Future<T> _call<T>(String name, T Function() work) async {
    calls.add(name);
    final before = _take(_before, name);
    final after = _take(_after, name);
    await before?.call();
    final result = work();
    await after?.call();
    return result;
  }
}

class _Device {
  _Device(this.id, this.user, this.status);

  final String id;
  final String user;
  String status;
}

class FakePairingServer with _Scripted implements PairingServer {
  FakePairingServer(this.calls);

  @override
  final List<String> calls;

  /// While true, every call fails with `noConnection` and does nothing.
  bool offline = false;

  /// The signed-in account, or null.
  String? user;

  int _users = 0;
  int _devices = 0;
  final Set<String> _openCodes = {};
  final Set<String> _usedCodes = {};
  final List<_Device> _rows = [];

  /// The codes and phone details the server was sent, for checking.
  final List<String> receivedCodes = [];
  final List<PhoneDetails> receivedDetails = [];

  // --- For setting up a test -------------------------------------------------

  /// A code the owner has just made.
  void addCode(String code) => _openCodes.add(code);

  /// Gives this phone an account without a call, as at an earlier app start.
  void signedInBefore() => user = 'user-${++_users}';

  /// A device row of the signed-in account, as from an earlier pairing.
  void addDevice(String id, {String status = 'active'}) =>
      _rows.add(_Device(id, user!, status));

  /// The owner unpairs the phone ('unpaired') or pairs another ('replaced').
  void endDevice(String id, {String status = 'unpaired'}) =>
      _rows.firstWhere((row) => row.id == id).status = status;

  /// The id of the signed-in account's active device, or null.
  String? get activeDevice => _active(user)?.id;

  _Device? _active(String? account) => _rows
      .where((row) => row.user == account && row.status == 'active')
      .firstOrNull;

  // --- The interface ---------------------------------------------------------

  @override
  bool get hasSession => user != null;

  @override
  Future<void> signIn() => _online('signIn', () {
        // Like the real client: whichever sign-in ends last is the session.
        user = 'user-${++_users}';
      });

  @override
  Future<String> claim({
    required String code,
    required PhoneDetails details,
  }) {
    receivedCodes.add(code);
    receivedDetails.add(details);
    // The account that sends the request, however late it is handled.
    final caller = user;
    return _online('claim', () {
      // Without a session Postgres refuses the call before the function runs.
      if (caller == null) throw _error(PairingFailure.failed);
      // From here, the same order as claim_pairing_code.
      if (!_openCodes.contains(code) && !_usedCodes.contains(code)) {
        throw _error(PairingFailure.codeInvalid);
      }
      if (_active(caller) != null) throw _error(PairingFailure.alreadyPaired);
      if (!_openCodes.remove(code)) throw _error(PairingFailure.codeInvalid);
      _usedCodes.add(code);
      final id = 'device-${++_devices}';
      _rows.add(_Device(id, caller, 'active'));
      return id;
    });
  }

  @override
  Future<List<OwnDevice>> ownDevices() {
    final caller = user;
    return _online('ownDevices', () {
      // Without a session the real server refuses; it gives no empty list.
      if (caller == null) throw _error(PairingFailure.failed);
      return [
        for (final row in _rows)
          if (row.user == caller) OwnDevice(id: row.id, status: row.status),
      ];
    });
  }

  /// On the phone only, so it works offline too.
  @override
  Future<void> signOut() => _call('signOut', () => user = null);

  Future<T> _online<T>(String name, T Function() work) => _call(name, () {
        if (offline) throw _error(PairingFailure.noConnection);
        return work();
      });

  static PairingServerException _error(PairingFailure failure) =>
      PairingServerException(failure);
}

class FakePairingPhone with _Scripted implements PairingPhone {
  FakePairingPhone(this.calls);

  @override
  final List<String> calls;

  // --- What the phone has saved; a test may set these first ------------------

  PairingPhase phase = PairingPhase.notPaired;
  String? deviceId;
  EndReason? endReason;
  final List<String> earlierDevices = [];

  /// Where capture starts, once paired.
  int? start;

  /// The snapshot of a claim that is under way or whose outcome is unknown.
  int? pendingStart;

  // --- What the phone is like now --------------------------------------------

  /// The newest message in the inbox. A test raises it when an SMS arrives.
  int inboxPosition = 40;
  bool smsPermission = true;

  /// What the worker answers when Android asks for SMS access.
  bool grantsWhenAsked = true;

  /// A phone that was paired at an earlier app start.
  void pairedBefore(String id, {int start = 10}) {
    phase = PairingPhase.paired;
    deviceId = id;
    this.start = start;
  }

  /// A phone that ended at an earlier app start.
  void endedBefore(String id, {EndReason? reason = EndReason.unpaired}) {
    phase = PairingPhase.ended;
    deviceId = id;
    endReason = reason;
  }

  // --- The interface ---------------------------------------------------------

  @override
  Future<PairingStatus> getPairing() => _call(
        'getPairing',
        () => PairingStatus(
          phase: phase,
          deviceId: deviceId,
          endReason: endReason,
          hasPendingStart: pendingStart != null,
          smsPermission: smsPermission,
        ),
      );

  @override
  Future<PhoneDetails> getPhoneDetails() => _call(
        'getPhoneDetails',
        () => const PhoneDetails(
          model: 'Invented Phone',
          androidVersion: '10',
          appVersion: '1.0.0',
        ),
      );

  @override
  Future<InboxStart> readStart() => _call('readStart', () {
        if (!smsPermission) {
          throw const PairingPhoneException(PhoneFailure.noPermission);
        }
        return InboxStart(inboxId: inboxPosition, dateMillis: inboxPosition);
      });

  @override
  Future<void> preparePairing(InboxStart start) =>
      _call('preparePairing', () {
        if (phase == PairingPhase.paired) {
          throw const PairingPhoneException(PhoneFailure.alreadyPaired);
        }
        pendingStart = start.inboxId;
      });

  @override
  Future<void> completePairing(String id) => _call('completePairing', () {
        if (phase == PairingPhase.paired && deviceId == id) return;
        if (id.trim().isEmpty ||
            deviceId == id ||
            earlierDevices.contains(id)) {
          throw const PairingPhoneException(PhoneFailure.badDevice);
        }
        final snapshot = pendingStart;
        if (snapshot == null) {
          throw const PairingPhoneException(PhoneFailure.noStart);
        }
        final old = deviceId;
        if (old != null) earlierDevices.add(old);
        phase = PairingPhase.paired;
        deviceId = id;
        endReason = null;
        start = snapshot;
        pendingStart = null;
      });

  @override
  Future<bool> markEnded(String id, EndReason reason) =>
      _call('markEnded', () {
        if (phase != PairingPhase.paired || deviceId != id) return false;
        phase = PairingPhase.ended;
        endReason = reason;
        return true;
      });

  @override
  Future<bool> requestSmsPermission() => _call('requestSmsPermission', () {
        if (grantsWhenAsked) smsPermission = true;
        return smsPermission;
      });

  @override
  Future<void> openAppSettings() => _call('openAppSettings', () {});
}
