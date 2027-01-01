// The real phone class against a pretend Android side. The names of the calls,
// values and error codes are written out here as they are in MainActivity.kt,
// so a wrong letter in the Dart code fails a test. Every id is invented.

import 'package:agent/debug_capture_screen.dart' show statusChannel;
import 'package:agent/pairing/pairing_phone.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const String _id = '01234567-89ab-4cde-8f01-23456789abcd';

/// Stands for anything Android might say in an error.
const String _errorText = 'invented error text';

const Map<String, Object?> _paired = {
  'capture_state': 'paired',
  'device_id': _id,
  'end_reason': null,
  'has_pending_start': false,
  'sms_permission': true,
};

Matcher _throws(PhoneFailure failure) => throwsA(
      isA<PairingPhoneException>().having((e) => e.failure, 'failure', failure),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const PairingPhone phone = ChannelPairingPhone();

  /// The calls Android received, on either channel.
  final calls = <MethodCall>[];

  /// Android answers every call on [channel] with [answer].
  void answer(Object? answer, {MethodChannel channel = pairingChannel}) {
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return answer;
    });
  }

  /// Android refuses every call on [channel] with [code].
  void refuse(String code, {MethodChannel channel = pairingChannel}) {
    messenger.setMockMethodCallHandler(channel, (call) async {
      throw PlatformException(
        code: code,
        message: _errorText,
        details: _errorText,
      );
    });
  }

  setUp(calls.clear);

  tearDown(() {
    messenger
      ..setMockMethodCallHandler(pairingChannel, null)
      ..setMockMethodCallHandler(statusChannel, null);
  });

  void expectCall(String method, Object? arguments) {
    expect(calls, hasLength(1));
    expect(calls.single.method, method);
    expect(calls.single.arguments, arguments);
  }

  test('the channel names', () {
    expect(pairingChannel.name, 'floatwatch/pairing');
    expect(statusChannel.name, 'floatwatch/status');
  });

  group('getPairing', () {
    test('a paired phone', () async {
      answer(_paired);
      final status = await phone.getPairing();

      expectCall('getPairing', null);
      expect(status.phase, PairingPhase.paired);
      expect(status.deviceId, _id);
      expect(status.endReason, isNull);
      expect(status.hasPendingStart, isFalse);
      expect(status.smsPermission, isTrue);
    });

    test('a phone that is not paired, with an unfinished pairing', () async {
      answer({
        'capture_state': 'not_paired',
        'device_id': null,
        'end_reason': null,
        'has_pending_start': true,
        'sms_permission': false,
      });
      final status = await phone.getPairing();

      expect(status.phase, PairingPhase.notPaired);
      expect(status.deviceId, isNull);
      expect(status.hasPendingStart, isTrue);
      expect(status.smsPermission, isFalse);
    });

    final reasons = <String?, EndReason?>{
      'unpaired': EndReason.unpaired,
      'sign_in_lost': EndReason.signInLost,
      'something_new': null,
      null: null,
    };
    reasons.forEach((stored, reason) {
      test('an ended phone, reason $stored', () async {
        answer({..._paired, 'capture_state': 'ended', 'end_reason': stored});
        final status = await phone.getPairing();

        expect(status.phase, PairingPhase.ended);
        expect(status.deviceId, _id);
        expect(status.endReason, reason);
      });
    });

    // Never "not paired": that would show the pairing screen on a paired
    // phone.
    final senseless = <String, Object?>{
      'an unknown state': {..._paired, 'capture_state': 'something_new'},
      'no state': {..._paired}..remove('capture_state'),
      'paired without a device id': {..._paired, 'device_id': null},
      'ended with an empty device id': {
        ..._paired,
        'capture_state': 'ended',
        'device_id': '',
      },
      'no answer': null,
      'an answer that is not a map': 'paired',
    };
    senseless.forEach((name, value) {
      test('$name is an error', () async {
        answer(value);
        await expectLater(
          phone.getPairing(),
          _throws(PhoneFailure.unavailable),
        );
      });
    });
  });

  group('getPhoneDetails', () {
    const details = {
      'model': 'Invented Phone',
      'android_version': '10',
      'app_version': '1.0.0',
    };

    test('the three texts', () async {
      answer(details);
      final read = await phone.getPhoneDetails();

      expectCall('getPhoneDetails', null);
      expect(read.model, 'Invented Phone');
      expect(read.androidVersion, '10');
      expect(read.appVersion, '1.0.0');
    });

    test('a missing one is an error', () async {
      answer({...details}..remove('app_version'));
      await expectLater(
        phone.getPhoneDetails(),
        _throws(PhoneFailure.unavailable),
      );
    });
  });

  group('the start position', () {
    // Different, and one too large for 32 bits, so a mix-up is noticed.
    const position = {'inbox_id': 40, 'date_millis': 1795000000000};

    test('is read', () async {
      answer(position);
      final start = await phone.readStart();

      expectCall('readStart', null);
      expect(start.inboxId, 40);
      expect(start.dateMillis, 1795000000000);
    });

    test('of an empty inbox is 0 and 0', () async {
      answer({'inbox_id': 0, 'date_millis': 0});
      final start = await phone.readStart();

      expect(start.inboxId, 0);
      expect(start.dateMillis, 0);
    });

    for (final name in ['inbox_id', 'date_millis']) {
      test('without $name is an error, never 0', () async {
        answer({...position}..remove(name));
        await expectLater(
          phone.readStart(),
          _throws(PhoneFailure.unavailable),
        );
      });
    }

    test('goes back to Android as it was read', () async {
      answer(position);
      final start = await phone.readStart();
      calls.clear();
      answer(null);
      await phone.preparePairing(start);

      expectCall('preparePairing', position);
    });
  });

  test('completePairing sends the device id', () async {
    answer(null);
    await phone.completePairing(_id);

    expectCall('completePairing', {'device_id': _id});
  });

  group('markEnded', () {
    final reasons = {
      EndReason.unpaired: 'unpaired',
      EndReason.signInLost: 'sign_in_lost',
    };
    reasons.forEach((reason, stored) {
      test('sends the device id and the reason $stored', () async {
        answer(true);
        expect(await phone.markEnded(_id, reason), isTrue);
        expectCall('markEnded', {'device_id': _id, 'reason': stored});
      });
    });

    test('says when there was nothing to end', () async {
      answer(false);
      expect(await phone.markEnded(_id, EndReason.unpaired), isFalse);
    });

    test('no answer is an error', () async {
      answer(null);
      await expectLater(
        phone.markEnded(_id, EndReason.unpaired),
        _throws(PhoneFailure.unavailable),
      );
    });
  });

  group('requestSmsPermission, on the status channel', () {
    for (final granted in [true, false]) {
      test('answered with $granted', () async {
        answer(granted, channel: statusChannel);
        expect(await phone.requestSmsPermission(), granted);
        expectCall('requestSmsPermission', null);
      });
    }

    test('an error', () async {
      refuse('something_new', channel: statusChannel);
      await expectLater(
        phone.requestSmsPermission(),
        _throws(PhoneFailure.unavailable),
      );
    });
  });

  test('openAppSettings', () async {
    answer(null);
    await phone.openAppSettings();

    expectCall('openAppSettings', null);
  });

  group('error codes', () {
    final failures = <String, PhoneFailure>{
      'already_paired': PhoneFailure.alreadyPaired,
      'no_permission': PhoneFailure.noPermission,
      'no_start': PhoneFailure.noStart,
      'bad_device': PhoneFailure.badDevice,
      'inbox_read_failed': PhoneFailure.inboxReadFailed,
      'store_failed': PhoneFailure.storeFailed,
      'bad_request': PhoneFailure.unavailable,
      'unavailable': PhoneFailure.unavailable,
      'something_new': PhoneFailure.unavailable,
    };
    failures.forEach((code, failure) {
      test(code, () async {
        refuse(code);
        await expectLater(phone.completePairing(_id), _throws(failure));
      });
    });

    test('no Android side at all', () async {
      await expectLater(
        phone.getPairing(),
        _throws(PhoneFailure.unavailable),
      );
    });

    test('Android\'s own text is not kept', () async {
      refuse('store_failed');
      Object? error;
      try {
        await phone.completePairing(_id);
      } catch (e) {
        error = e;
      }
      expect(error, isA<PairingPhoneException>());
      expect('$error', isNot(contains(_errorText)));
    });
  });
}
