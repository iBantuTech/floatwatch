// The phone's part of a pairing: what is saved on the phone, the inbox position
// and SMS access. MainActivity.kt answers; its rules are in PairingState.kt.
//
// Nothing here is logged, and no error carries a text.

import 'package:flutter/services.dart';

import '../debug_capture_screen.dart' show statusChannel;

/// Answered by MainActivity.kt while the app is open.
const MethodChannel pairingChannel = MethodChannel('floatwatch/pairing');

enum PairingPhase { notPaired, paired, ended }

enum EndReason {
  /// The owner unpaired this phone or paired another one.
  unpaired,

  /// The phone's own sign-in, or its device on the server, is gone.
  signInLost,
}

/// What the phone has saved about its pairing, and whether it may read SMS.
class PairingStatus {
  const PairingStatus({
    required this.phase,
    required this.deviceId,
    required this.endReason,
    required this.hasPendingStart,
    required this.smsPermission,
  });

  final PairingPhase phase;

  /// The current device; still set after it has ended. At most its first 8
  /// characters may be shown or logged.
  final String? deviceId;

  /// Null also when the phone ended for a reason this version doesn't know.
  final EndReason? endReason;

  /// A claim was made whose outcome is not known yet.
  final bool hasPendingStart;

  final bool smsPermission;
}

/// What the owner sees about this phone.
class PhoneDetails {
  const PhoneDetails({
    required this.model,
    required this.androidVersion,
    required this.appVersion,
  });

  final String model;
  final String androidVersion;
  final String appVersion;
}

/// Where capture will start: the inbox position at one moment.
class InboxStart {
  const InboxStart({required this.inboxId, required this.dateMillis});

  final int inboxId;
  final int dateMillis;
}

enum PhoneFailure {
  alreadyPaired,
  noPermission,
  noStart,
  badDevice,
  inboxReadFailed,
  storeFailed,

  /// Anything else, an answer that makes no sense included.
  unavailable,
}

/// A call to the phone that did not work. Says only what kind of failure.
class PairingPhoneException implements Exception {
  const PairingPhoneException(this.failure);

  final PhoneFailure failure;

  @override
  String toString() => 'PairingPhoneException(${failure.name})';
}

/// Every call may throw a [PairingPhoneException], and nothing else.
abstract interface class PairingPhone {
  Future<PairingStatus> getPairing();

  Future<PhoneDetails> getPhoneDetails();

  /// Reads the inbox position now; saves nothing.
  Future<InboxStart> readStart();

  /// Saves [start], just before a claim.
  Future<void> preparePairing(InboxStart start);

  /// The claim worked: this phone is now device [id], and capture begins.
  Future<void> completePairing(String id);

  /// Ends device [id]. True only when this call ended it.
  Future<bool> markEnded(String id, EndReason reason);

  /// Asks for SMS access and waits for the worker's answer, however long it
  /// takes.
  Future<bool> requestSmsPermission();

  Future<void> openAppSettings();
}

/// The real phone, through MainActivity.kt.
class ChannelPairingPhone implements PairingPhone {
  const ChannelPairingPhone();

  @override
  Future<PairingStatus> getPairing() async {
    final answer = await _map('getPairing');
    // An unknown state is an error, never "not paired": that would show the
    // pairing screen on a phone that is paired.
    final phase = switch (answer['capture_state']) {
      'not_paired' => PairingPhase.notPaired,
      'paired' => PairingPhase.paired,
      'ended' => PairingPhase.ended,
      _ => throw _unavailable,
    };
    final id = answer['device_id'];
    if (phase != PairingPhase.notPaired && (id is! String || id.isEmpty)) {
      throw _unavailable;
    }
    return PairingStatus(
      phase: phase,
      deviceId: id is String ? id : null,
      endReason: switch (answer['end_reason']) {
        'unpaired' => EndReason.unpaired,
        'sign_in_lost' => EndReason.signInLost,
        _ => null,
      },
      hasPendingStart: answer['has_pending_start'] == true,
      smsPermission: answer['sms_permission'] == true,
    );
  }

  @override
  Future<PhoneDetails> getPhoneDetails() async {
    final answer = await _map('getPhoneDetails');
    String text(String name) {
      final value = answer[name];
      return value is String ? value : throw _unavailable;
    }

    return PhoneDetails(
      model: text('model'),
      androidVersion: text('android_version'),
      appVersion: text('app_version'),
    );
  }

  @override
  Future<InboxStart> readStart() async {
    final answer = await _map('readStart');
    // Never 0 in place of a missing number: 0 would read the whole inbox.
    int number(String name) {
      final value = answer[name];
      return value is int ? value : throw _unavailable;
    }

    return InboxStart(
      inboxId: number('inbox_id'),
      dateMillis: number('date_millis'),
    );
  }

  @override
  Future<void> preparePairing(InboxStart start) => _call('preparePairing', {
        'inbox_id': start.inboxId,
        'date_millis': start.dateMillis,
      });

  @override
  Future<void> completePairing(String id) =>
      _call('completePairing', {'device_id': id});

  @override
  Future<bool> markEnded(String id, EndReason reason) async {
    final ended = await _call('markEnded', {
      'device_id': id,
      'reason': switch (reason) {
        EndReason.unpaired => 'unpaired',
        EndReason.signInLost => 'sign_in_lost',
      },
    });
    return ended is bool ? ended : throw _unavailable;
  }

  @override
  Future<bool> requestSmsPermission() async =>
      await _call('requestSmsPermission', null, statusChannel) == true;

  @override
  Future<void> openAppSettings() => _call('openAppSettings');

  static const _unavailable = PairingPhoneException(PhoneFailure.unavailable);

  static Future<Map<Object?, Object?>> _map(String method) async {
    final answer = await _call(method);
    return answer is Map<Object?, Object?> ? answer : throw _unavailable;
  }

  /// One call. Of an error only the code is used: its text is not kept.
  static Future<Object?> _call(
    String method, [
    Map<String, Object>? arguments,
    MethodChannel channel = pairingChannel,
  ]) async {
    try {
      return await channel.invokeMethod<Object?>(method, arguments);
    } on PlatformException catch (e) {
      throw PairingPhoneException(
        switch (e.code) {
          'already_paired' => PhoneFailure.alreadyPaired,
          'no_permission' => PhoneFailure.noPermission,
          'no_start' => PhoneFailure.noStart,
          'bad_device' => PhoneFailure.badDevice,
          'inbox_read_failed' => PhoneFailure.inboxReadFailed,
          'store_failed' => PhoneFailure.storeFailed,
          _ => PhoneFailure.unavailable,
        },
      );
    } on MissingPluginException {
      throw _unavailable;
    }
  }
}
