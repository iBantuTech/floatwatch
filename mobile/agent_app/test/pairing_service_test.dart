// The order of the pairing steps and what happens when one goes wrong, with a
// pretend server and phone (support/fake_pairing.dart). Every code and id is
// invented.
//
// In the fakes, an inbox position is one number: 40 at first, and a test
// raises it when an SMS arrives. `phone.start` is where capture starts.

import 'package:agent/pairing/pairing_phone.dart';
import 'package:agent/pairing/pairing_server.dart';
import 'package:agent/pairing/pairing_service.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_pairing.dart';

const String _code = '0123456789abcdeffedcba9876543210';
const String _otherCode = 'ffffffffffffffffffffffffffffffff';

const _noConnection = PairingServerException(PairingFailure.noConnection);

/// Short enough for a test that waits for "no answer at all".
const Duration _short = Duration(milliseconds: 50);

void main() {
  late FakePairing fake;
  late FakePairingServer server;
  late FakePairingPhone phone;
  late PairingService service;

  setUp(() {
    fake = FakePairing();
    server = fake.server;
    phone = fake.phone;
    service = PairingService(server: server, phone: phone);
  });

  PairingService impatient() =>
      PairingService(server: server, phone: phone, timeout: _short);

  /// Lets everything that can go on without the clock go on.
  Future<void> settle() => Future<void>.delayed(Duration.zero);

  void expectNotPaired() {
    expect(phone.phase, isNot(PairingPhase.paired));
    expect(phone.start, isNull);
  }

  void expectPairedFrom(int start) {
    expect(phone.phase, PairingPhase.paired);
    expect(phone.deviceId, server.activeDevice);
    expect(phone.deviceId, isNotNull);
    expect(phone.start, start);
    expect(phone.pendingStart, isNull);
  }

  group('a normal pairing', () {
    test('snapshot, then claim, then save', () async {
      server
        ..signedInBefore()
        ..addCode(_code);

      expect(await service.pair(_code), PairResult.paired);
      expect(fake.calls, [
        'getPairing',
        'getPhoneDetails',
        'readStart',
        'preparePairing',
        'claim',
        'completePairing',
      ]);
      expectPairedFrom(40);
    });

    test('the server gets the cleaned-up code and the phone details', () async {
      server
        ..signedInBefore()
        ..addCode(_code);

      final typed = ' ${_code.substring(0, 16).toUpperCase()} - '
          '${_code.substring(16)} ';
      expect(await service.pair(typed), PairResult.paired);
      expect(server.receivedCodes, [_code]);
      expect(server.receivedDetails.single.model, 'Invented Phone');
      expect(server.receivedDetails.single.androidVersion, '10');
      expect(server.receivedDetails.single.appVersion, '1.0.0');
    });

    test('an SMS that arrives during the claim comes after the start',
        () async {
      server
        ..signedInBefore()
        ..addCode(_code);
      final answer = server.holdAfter('claim');

      final result = service.pair(_code);
      await settle();
      phone.inboxPosition = 41;
      answer.complete();

      expect(await result, PairResult.paired);
      expectPairedFrom(40);
    });

    test('without a sign-in, "Pair" signs in first', () async {
      server.addCode(_code);

      expect(await service.pair(_code), PairResult.paired);
      expect(fake.count('signIn'), 1);
      expect(
        fake.calls.indexOf('signIn'),
        lessThan(fake.calls.indexOf('preparePairing')),
      );
      expectPairedFrom(40);
    });

    test('an ended phone pairs again as a new device', () async {
      server
        ..signedInBefore()
        ..addDevice('device-old', status: 'unpaired')
        ..addCode(_code);
      phone.endedBefore('device-old');

      expect(await service.pair(_code), PairResult.paired);
      expectPairedFrom(40);
      expect(phone.deviceId, isNot('device-old'));
      expect(phone.earlierDevices, ['device-old']);
      expect(fake.count('signIn'), 0, reason: 'the same account is used');
    });

    test('a phone that is already paired asks nobody', () async {
      server.signedInBefore();
      phone.pairedBefore('device-old');

      expect(await service.pair(_code), PairResult.paired);
      expect(fake.calls, ['getPairing']);
      expect(phone.start, 10);
    });
  });

  group('refused on the phone, with no call to the server', () {
    test('a text that is not a code', () async {
      for (final text in ['', '   ', _code.substring(1), '${_code}0']) {
        expect(await service.pair(text), PairResult.notACode);
      }
      expect(fake.calls.toSet(), {'getPairing'});
      expect(phone.pendingStart, isNull);
    });

    test('no SMS access', () async {
      server.addCode(_code);
      phone.smsPermission = false;

      expect(await service.pair(_code), PairResult.smsAccessNeeded);
      expect(fake.calls, ['getPairing']);
      expectNotPaired();
    });

    test('SMS access taken away just before the snapshot', () async {
      server
        ..signedInBefore()
        ..addCode(_code);
      phone.failBefore(
        'readStart',
        const PairingPhoneException(PhoneFailure.noPermission),
      );

      expect(await service.pair(_code), PairResult.smsAccessNeeded);
      expect(fake.count('claim'), 0);
    });

    test('an inbox that cannot be read', () async {
      server
        ..signedInBefore()
        ..addCode(_code);
      phone.failBefore(
        'readStart',
        const PairingPhoneException(PhoneFailure.inboxReadFailed),
      );

      expect(await service.pair(_code), PairResult.inboxUnreadable);
      expect(fake.count('claim'), 0);
    });

    test('a snapshot that could not be saved', () async {
      server
        ..signedInBefore()
        ..addCode(_code);
      phone.failBefore(
        'preparePairing',
        const PairingPhoneException(PhoneFailure.storeFailed),
      );

      expect(await service.pair(_code), PairResult.failed);
      expect(fake.count('claim'), 0);
    });

    test('an app without a server address', () async {
      final notSetUp = PairingService(server: null, phone: phone);

      expect(await notSetUp.pair(_code), PairResult.notSetUp);
      expectNotPaired();
    });
  });

  group('a refusal by the server', () {
    final results = {
      PairingFailure.codeInvalid: PairResult.codeInvalid,
      PairingFailure.alreadyPaired: PairResult.alreadyPaired,
      PairingFailure.notAllowed: PairResult.notAllowed,
      PairingFailure.noConnection: PairResult.noConnection,
      PairingFailure.failed: PairResult.failed,
    };
    results.forEach((failure, result) {
      test('${failure.name} gives ${result.name}', () async {
        server.signedInBefore();
        server.failBefore('claim', PairingServerException(failure));

        expect(await service.pair(_code), result);
        expect(fake.count('ownDevices'), 1, reason: 'it may be paired');
        expectNotPaired();
      });
    });

    test('a code that was never made', () async {
      server.signedInBefore();
      expect(await service.pair(_otherCode), PairResult.codeInvalid);
      expectNotPaired();
    });

    test('an unexpected error gives only "failed"', () async {
      server.signedInBefore();
      server.failBefore('claim', const FormatException('invented server text'));

      expect(await service.pair(_code), PairResult.failed);
      expectNotPaired();
    });

    test('a refused sign-in makes no claim', () async {
      server.failBefore(
        'signIn',
        const PairingServerException(PairingFailure.failed),
      );

      expect(await service.pair(_code), PairResult.failed);
      expect(fake.count('claim'), 0);
      expect(phone.pendingStart, isNull);
    });
  });

  group('the claim worked, but the phone did not hear it', () {
    test('the answer is lost: the check afterwards finishes it', () async {
      server
        ..signedInBefore()
        ..addCode(_code)
        ..failAfter('claim', _noConnection);

      expect(await service.pair(_code), PairResult.paired);
      expectPairedFrom(40);
    });

    test('the answer is lost and the check fails too: the next tap finishes it',
        () async {
      server
        ..signedInBefore()
        ..addCode(_code)
        ..failAfter('claim', _noConnection)
        ..failBefore('ownDevices', _noConnection);

      expect(await service.pair(_code), PairResult.noConnection);
      expectNotPaired();
      expect(phone.pendingStart, 40, reason: 'the snapshot is kept');

      // Messages arrive meanwhile. The code is not needed any more, so it
      // also works with an empty field.
      phone.inboxPosition = 45;
      expect(await service.pair(''), PairResult.paired);
      expectPairedFrom(40);
      expect(fake.count('claim'), 1);
    });

    test('a refusal is not believed when the check fails', () async {
      server
        ..signedInBefore()
        ..failBefore('ownDevices', _noConnection);

      expect(await service.pair(_otherCode), PairResult.noConnection);
      expect(phone.pendingStart, 40);
    });

    test('the phone could not save it: the next tap finishes it', () async {
      server
        ..signedInBefore()
        ..addCode(_code);
      phone.failBefore(
        'completePairing',
        const PairingPhoneException(PhoneFailure.storeFailed),
      );

      expect(await service.pair(_code), PairResult.failed);
      expectNotPaired();

      expect(await service.pair(''), PairResult.paired);
      expectPairedFrom(40);
      expect(fake.count('claim'), 1);
    });

    test('the phone is paired, but its save failed: the next tap says so',
        () async {
      server
        ..signedInBefore()
        ..addCode(_code);
      phone.failAfter(
        'completePairing',
        const PairingPhoneException(PhoneFailure.storeFailed),
      );

      expect(await service.pair(_code), PairResult.failed);
      fake.calls.clear();

      // Reading the saved state is what makes the phone save it again.
      expect(await service.pair(_code), PairResult.paired);
      expect(fake.calls, ['getPairing']);
      expectPairedFrom(40);
    });

    test('a claim that lands after the phone gave up', () async {
      final late = impatient();
      server
        ..signedInBefore()
        ..addCode(_code);
      final arrives = server.holdBefore('claim');

      expect(await late.pair(_code), PairResult.noConnection);
      arrives.complete();
      await settle();
      phone.inboxPosition = 45;

      expect(await late.pair(''), PairResult.paired);
      expectPairedFrom(40);
    });

    test('a claim that lands during the second try', () async {
      final late = impatient();
      server
        ..signedInBefore()
        ..addCode(_code);
      final first = server.holdBefore('claim');
      expect(await late.pair(_code), PairResult.noConnection);

      phone.inboxPosition = 45;
      final second = server.holdBefore('claim');
      final result = late.pair(_code);
      await settle();
      first.complete();
      await settle();
      second.complete();

      expect(await result, PairResult.paired);
      expectPairedFrom(45);
      expect(server.receivedCodes, [_code, _code]);
    });

    test('a claim that lands while the check\'s answer is on its way',
        () async {
      final late = impatient();
      server
        ..signedInBefore()
        ..addCode(_code);
      final first = server.holdBefore('claim');
      expect(await late.pair(_code), PairResult.noConnection);

      phone.inboxPosition = 45;
      final answer = server.holdAfter('ownDevices');
      final result = late.pair(_code);
      await settle();
      // The check has found no device. Now the first claim lands, so the
      // phone is paired, and then an SMS arrives.
      first.complete();
      await settle();
      expect(server.activeDevice, isNotNull);
      phone.inboxPosition = 46;
      answer.complete();

      expect(await result, PairResult.paired);
      expectPairedFrom(45); // 46 itself would leave that SMS out
    });

    test('app start finishes the pairing while "Pair" is running', () async {
      server.signedInBefore();
      phone.pendingStart = 20;
      final prepare = phone.holdBefore('preparePairing');
      final result = service.pair(_code);
      await settle();

      // The earlier claim lands now, and an app start sees it.
      server.addDevice('device-late');
      expect(await service.checkAtStart(), StartResult.paired);
      prepare.complete();

      expect(await result, PairResult.paired);
      expect(fake.count('claim'), 0);
      expectPairedFrom(20);
    });

    test('an unreadable inbox does not stop an unfinished pairing', () async {
      server
        ..signedInBefore()
        ..addDevice('device-new');
      phone
        ..pendingStart = 20
        ..failBefore(
          'readStart',
          const PairingPhoneException(PhoneFailure.inboxReadFailed),
        );

      expect(await service.pair(''), PairResult.paired);
      expectPairedFrom(20);
    });

    test('an unreadable inbox is reported when there is no device', () async {
      server
        ..signedInBefore()
        ..addCode(_code);
      phone
        ..pendingStart = 20
        ..failBefore(
          'readStart',
          const PairingPhoneException(PhoneFailure.inboxReadFailed),
        );

      expect(await service.pair(_code), PairResult.inboxUnreadable);
      expect(fake.count('claim'), 0);
      expect(phone.pendingStart, 20);
    });

    test('an active device the phone does not know, and no snapshot', () async {
      server
        ..signedInBefore()
        ..addDevice('device-unknown');

      // Any code: the check after the refusal finds the device.
      expect(await service.pair(_otherCode), PairResult.paired);
      expect(phone.deviceId, 'device-unknown');
      expectPairedFrom(40);
    });

    test('an old snapshot is replaced when the server knows no device',
        () async {
      server
        ..signedInBefore()
        ..addCode(_code);
      phone
        ..pendingStart = 20
        ..inboxPosition = 60;

      expect(await service.pair(_code), PairResult.paired);
      expectPairedFrom(60);
    });

    test('with a snapshot and no connection, no new claim is made', () async {
      server
        ..signedInBefore()
        ..addCode(_code)
        ..offline = true;
      phone.pendingStart = 20;

      expect(await service.pair(_code), PairResult.noConnection);
      expect(fake.count('claim'), 0);
      expect(phone.pendingStart, 20);
    });

    test('with a snapshot, a text that is not a code is still refused',
        () async {
      server.signedInBefore();
      phone.pendingStart = 20;

      expect(await service.pair('not a code'), PairResult.notACode);
      expect(fake.count('claim'), 0);
      expect(phone.pendingStart, 20);
    });
  });

  group('no answer at all', () {
    test('the limit is 15 seconds', () {
      expect(PairingService.defaultTimeout, const Duration(seconds: 15));
      expect(service.timeout, PairingService.defaultTimeout);
    });

    for (final call in ['signIn', 'claim']) {
      test('$call gives up', () async {
        if (call != 'signIn') server.signedInBefore();
        server.holdBefore(call);

        expect(await impatient().pair(_code), PairResult.noConnection);
        expectNotPaired();
      });
    }

    test('the check before a new claim gives up', () async {
      server
        ..signedInBefore()
        ..addCode(_code)
        ..holdBefore('ownDevices');
      phone.pendingStart = 20;

      expect(await impatient().pair(_code), PairResult.noConnection);
      expect(fake.count('claim'), 0);
    });

    test('the check after a refusal gives up', () async {
      server
        ..signedInBefore()
        ..holdBefore('ownDevices');

      expect(await impatient().pair(_otherCode), PairResult.noConnection);
      expect(phone.pendingStart, 40);
    });
  });

  group('two at once', () {
    test('two taps on "Pair" send one claim', () async {
      server
        ..signedInBefore()
        ..addCode(_code);
      final answer = server.holdAfter('claim');

      final first = service.pair(_code);
      final second = service.pair(_code);
      await settle();
      answer.complete();

      expect(await first, PairResult.paired);
      expect(await second, PairResult.paired);
      expect(fake.count('preparePairing'), 1);
      expect(fake.count('claim'), 1);
    });

    test('a new try is possible after the first has ended', () async {
      server.signedInBefore();
      expect(await service.pair(_code), PairResult.codeInvalid);

      server.addCode(_code);
      expect(await service.pair(_code), PairResult.paired);
      expect(fake.count('claim'), 2);
    });

    test('a slow sign-in is waited for, never started twice', () async {
      final late = impatient();
      server.addCode(_code);
      final answer = server.holdBefore('signIn');

      expect(await late.checkAtStart(), StartResult.noConnection);
      final result = late.pair(_code);
      await settle();
      answer.complete();

      expect(await result, PairResult.paired);
      expect(fake.count('signIn'), 1);
      expect(server.user, 'user-1');
      expectPairedFrom(40);
    });

    test('a sign-in that failed can be started again', () async {
      server
        ..addCode(_code)
        ..failBefore('signIn', _noConnection);

      expect(await service.checkAtStart(), StartResult.noConnection);
      expect(await service.pair(_code), PairResult.paired);
      expect(fake.count('signIn'), 2);
    });
  });

  group('app start, paired', () {
    setUp(() {
      server
        ..signedInBefore()
        ..addDevice('device-a');
      phone.pairedBefore('device-a');
    });

    void expectUnchanged() {
      expect(phone.phase, PairingPhase.paired);
      expect(phone.deviceId, 'device-a');
      expect(phone.start, 10);
      expect(server.hasSession, isTrue);
      expect(fake.count('markEnded'), 0);
      expect(fake.count('signOut'), 0);
    }

    test('the device is still active: nothing changes', () async {
      expect(await service.checkAtStart(), StartResult.unchanged);
      expect(fake.calls, ['getPairing', 'ownDevices']);
      expectUnchanged();
    });

    for (final status in ['unpaired', 'replaced']) {
      test('the device is $status: ended, and the sign-in is kept', () async {
        server.endDevice('device-a', status: status);

        expect(await service.checkAtStart(), StartResult.ended);
        expect(phone.phase, PairingPhase.ended);
        expect(phone.endReason, EndReason.unpaired);
        expect(phone.deviceId, 'device-a');
        expect(server.hasSession, isTrue, reason: 'for late uploads');
      });
    }

    test('another own device is active: only ended, not paired again',
        () async {
      server
        ..endDevice('device-a')
        ..addDevice('device-b');

      expect(await service.checkAtStart(), StartResult.ended);
      expect(phone.endReason, EndReason.unpaired);
      expect(fake.count('completePairing'), 0);
    });

    test('only other devices are known: ended, and the sign-in is kept',
        () async {
      phone.pairedBefore('device-x');

      expect(await service.checkAtStart(), StartResult.ended);
      expect(phone.endReason, EndReason.signInLost);
      expect(server.hasSession, isTrue);
    });

    test('no devices at all: ended, then signed out', () async {
      server.signedInBefore(); // another account, with no device rows

      expect(await service.checkAtStart(), StartResult.ended);
      expect(phone.endReason, EndReason.signInLost);
      expect(server.hasSession, isFalse);
      expect(
        fake.calls,
        ['getPairing', 'ownDevices', 'markEnded', 'signOut'],
      );
    });

    test('the end could not be saved: the sign-in is kept', () async {
      server.signedInBefore();
      phone.failBefore(
        'markEnded',
        const PairingPhoneException(PhoneFailure.storeFailed),
      );

      expect(await service.checkAtStart(), StartResult.failed);
      expect(server.hasSession, isTrue);
      expect(phone.phase, PairingPhase.paired);
    });

    test('no session: ended, without asking or signing in', () async {
      server.user = null;

      expect(await service.checkAtStart(), StartResult.ended);
      expect(phone.endReason, EndReason.signInLost);
      expect(fake.calls, ['getPairing', 'markEnded']);
    });

    test('no connection: nothing changes', () async {
      server.offline = true;
      expect(await service.checkAtStart(), StartResult.noConnection);
      expectUnchanged();
    });

    test('no answer: nothing changes', () async {
      server.holdBefore('ownDevices');
      expect(await impatient().checkAtStart(), StartResult.noConnection);
      expectUnchanged();
    });

    test('an error from the server: nothing changes', () async {
      server.failBefore(
        'ownDevices',
        const PairingServerException(PairingFailure.failed),
      );
      expect(await service.checkAtStart(), StartResult.failed);
      expectUnchanged();
    });

    test('an app without a server address: nothing changes', () async {
      final notSetUp = PairingService(server: null, phone: phone);
      expect(await notSetUp.checkAtStart(), StartResult.notSetUp);
      expectUnchanged();
    });

    test('two starts at once end it once', () async {
      server.endDevice('device-a');
      final results = await Future.wait([
        PairingService(server: server, phone: phone).checkAtStart(),
        PairingService(server: server, phone: phone).checkAtStart(),
      ]);

      // Only one of them really ended it; the other found it done.
      expect(
        results,
        unorderedEquals([StartResult.ended, StartResult.unchanged]),
      );
      expect(phone.phase, PairingPhase.ended);
      expect(phone.endReason, EndReason.unpaired);
    });

    test('an old "ended" answer does not end a newer pairing', () async {
      server.endDevice('device-a');
      final answer = server.holdAfter('ownDevices');
      final result = service.checkAtStart();
      await settle();

      // Meanwhile the phone was ended and paired again.
      phone.pairedBefore('device-b', start: 70);
      answer.complete();

      expect(await result, StartResult.unchanged);
      expect(phone.phase, PairingPhase.paired);
      expect(phone.deviceId, 'device-b');
      expect(phone.start, 70);
    });

    test('an old empty answer does not sign a newer pairing out', () async {
      server.signedInBefore(); // another account, with no device rows
      final answer = server.holdAfter('ownDevices');
      final result = service.checkAtStart();
      await settle();

      phone.pairedBefore('device-b', start: 70);
      answer.complete();

      expect(await result, StartResult.unchanged);
      expect(phone.phase, PairingPhase.paired);
      expect(server.hasSession, isTrue);
      expect(fake.count('signOut'), 0);
    });
  });

  group('app start, not paired or ended', () {
    test('no session: signs in once', () async {
      expect(await service.checkAtStart(), StartResult.unchanged);
      expect(fake.calls, ['getPairing', 'signIn']);
      expect(server.hasSession, isTrue);
    });

    test('a session and no snapshot: asks nothing', () async {
      server.signedInBefore();
      expect(await service.checkAtStart(), StartResult.unchanged);
      expect(fake.calls, ['getPairing']);
    });

    test('an ended phone keeps its sign-in', () async {
      server
        ..signedInBefore()
        ..addDevice('device-old', status: 'unpaired');
      phone.endedBefore('device-old');

      expect(await service.checkAtStart(), StartResult.unchanged);
      expect(server.user, 'user-1');
      expect(phone.phase, PairingPhase.ended);
    });

    test('killed before the pairing was saved: finished from the snapshot',
        () async {
      server
        ..signedInBefore()
        ..addDevice('device-new');
      phone
        ..pendingStart = 40
        ..inboxPosition = 55;

      expect(await service.checkAtStart(), StartResult.paired);
      expect(phone.deviceId, 'device-new');
      expectPairedFrom(40);
    });

    test('the same for a phone that had ended before', () async {
      server
        ..signedInBefore()
        ..addDevice('device-old', status: 'replaced')
        ..addDevice('device-new');
      phone
        ..endedBefore('device-old')
        ..pendingStart = 40;

      expect(await service.checkAtStart(), StartResult.paired);
      expect(phone.deviceId, 'device-new');
      expect(phone.earlierDevices, ['device-old']);
      expectPairedFrom(40);
    });

    test('a snapshot, but no active device: nothing changes', () async {
      server.signedInBefore();
      phone.pendingStart = 40;

      expect(await service.checkAtStart(), StartResult.unchanged);
      expect(fake.count('completePairing'), 0);
      expect(phone.pendingStart, 40);
    });

    test('a snapshot and no connection: nothing changes', () async {
      server
        ..signedInBefore()
        ..offline = true;
      phone.pendingStart = 40;

      expect(await service.checkAtStart(), StartResult.noConnection);
      expect(phone.pendingStart, 40);
      expectNotPaired();
    });

    test('an app without a server address: nothing changes', () async {
      final notSetUp = PairingService(server: null, phone: phone);
      expect(await notSetUp.checkAtStart(), StartResult.notSetUp);
      expectNotPaired();
    });
  });

  group('the phone does not give its state', () {
    setUp(() {
      server.addCode(_code);
      phone.failBefore(
        'getPairing',
        const PairingPhoneException(PhoneFailure.unavailable),
      );
    });

    test('app start: no sign-in', () async {
      expect(await service.checkAtStart(), StartResult.statusUnavailable);
      expect(fake.calls, ['getPairing']);
    });

    test('"Pair": no sign-in and no claim', () async {
      expect(await service.pair(_code), PairResult.failed);
      expect(fake.calls, ['getPairing']);
    });
  });
}
