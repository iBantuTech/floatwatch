// Which screen the app opens on, and when it changes to another one. Runs the
// app's own start-up steps (prepareApp in main.dart) with a pretend server and
// phone (support/fake_pairing.dart) and a faked `floatwatch/status` channel.
// Every id and code is invented.

import 'dart:async';

import 'package:agent/debug_capture_screen.dart';
import 'package:agent/main.dart';
import 'package:agent/pairing/pairing_phone.dart';
import 'package:agent/pairing/pairing_server.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_pairing.dart';

const String _code = '0123456789abcdeffedcba9876543210';
const String _deviceId = '01234567-89ab-4cde-8f01-23456789abcd';

// The agreed sentences, written out here so that a change to one is noticed.
const String _starting = 'Starting…';
const String _unavailable = 'Status unavailable';
const String _noConnection = 'No connection. Try again when you\'re online.';
const String _notSetUp =
    'This app isn\'t set up correctly. Contact FloatWatch support.';
const String _endedUnpaired =
    'This phone was unpaired by the owner. Enter a new code to pair again.';

const _storeFailed = PairingPhoneException(PhoneFailure.storeFailed);

final Finder _captureStatus = find.text('Debug: capture');
final Finder _pairingScreen = find.text('Pairing code from the owner');

void main() {
  late FakePairing fake;
  late FakePairingServer server;
  late FakePairingPhone phone;

  /// How often the app started the sign-in service.
  late int connections;

  /// What `getStatus` answers, and how often it was asked.
  late Map<String, Object?> status;
  late int statusReads;

  /// Answers the status channel, and adds `enqueueCapture` to the calls of the
  /// fakes so that its place in the order can be checked.
  void fakeStatusChannel({Future<Object?> Function()? enqueue}) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(statusChannel, (MethodCall call) async {
      if (call.method == 'getStatus') {
        statusReads++;
        return status;
      }
      if (call.method == 'enqueueCapture') {
        fake.calls.add('enqueueCapture');
        return enqueue?.call();
      }
      return null;
    });
  }

  setUp(() {
    fake = FakePairing();
    server = fake.server;
    phone = fake.phone;
    connections = 0;
    status = {'sms_permission': true};
    statusReads = 0;
    fakeStatusChannel();
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(statusChannel, null);
  });

  /// A phone that was paired at an earlier start, and is still active.
  void pairedPhone() {
    server
      ..signedInBefore()
      ..addDevice(_deviceId);
    phone.pairedBefore(_deviceId);
  }

  /// The app's start-up steps. [connect] starts the sign-in service; it gives
  /// null when the app has no server address.
  Future<Widget> prepare({Future<PairingServer?> Function()? connect}) =>
      prepareApp(
        phone: phone,
        connect: () {
          connections++;
          return connect == null ? Future.value(server) : connect();
        },
      );

  /// Opens the app and lets everything finish.
  Future<void> open(
    WidgetTester tester, {
    Future<PairingServer?> Function()? connect,
  }) async {
    await tester.pumpWidget(await prepare(connect: connect));
    await tester.pumpAndSettle();
  }

  Future<void> tapText(WidgetTester tester, String text) async {
    await tester.tap(find.text(text));
    await tester.pumpAndSettle();
  }

  Future<void> tryToPair(WidgetTester tester) async {
    await tester.enterText(find.byType(TextField), _code);
    await tapText(tester, 'Pair');
  }

  void expectStillPaired() {
    expect(_captureStatus, findsOneWidget);
    expect(_pairingScreen, findsNothing);
    expect(phone.phase, PairingPhase.paired);
    expect(fake.count('markEnded'), 0);
  }

  group('a paired phone', () {
    testWidgets('shows the capture status at once, before the server is there',
        (tester) async {
      pairedPhone();
      final ready = Completer<PairingServer?>();
      await tester.pumpWidget(await prepare(connect: () => ready.future));

      expect(_captureStatus, findsOneWidget, reason: 'on the first frame');
      expect(find.text(_starting), findsNothing);

      ready.complete(server);
      await tester.pumpAndSettle();
      expectStillPaired();
      expect(fake.count('ownDevices'), 1, reason: 'checked in the background');
    });

    testWidgets('offline: stays paired, without a message', (tester) async {
      pairedPhone();
      server.offline = true;
      await open(tester);

      expectStillPaired();
      expect(find.text(_noConnection), findsNothing);
    });

    testWidgets('an app that is not set up: stays paired', (tester) async {
      pairedPhone();
      await open(tester, connect: () async => null);

      expectStillPaired();
    });

    testWidgets('the sign-in service does not start: stays paired',
        (tester) async {
      pairedPhone();
      await open(
        tester,
        connect: () async => throw const FormatException('invented'),
      );

      expectStillPaired();
      expect(find.text(_unavailable), findsNothing);
    });

    testWidgets('the start check can\'t read the saved state: stays paired',
        (tester) async {
      pairedPhone();
      final app = await prepare();
      phone.failBefore('getPairing', _storeFailed); // the check's own read
      await tester.pumpWidget(app);
      await tester.pumpAndSettle();

      expectStillPaired();
    });

    testWidgets('unpaired by the owner: moves to the pairing screen',
        (tester) async {
      pairedPhone();
      server.endDevice(_deviceId);
      await open(tester);

      expect(_captureStatus, findsNothing);
      expect(find.text(_endedUnpaired), findsOneWidget);
      expect(_pairingScreen, findsOneWidget);
    });
  });

  group('a phone that is not paired', () {
    testWidgets('"Starting…" until the sign-in service is there',
        (tester) async {
      final ready = Completer<PairingServer?>();
      await tester.pumpWidget(await prepare(connect: () => ready.future));
      await tester.pump();

      expect(find.text(_starting), findsOneWidget);
      expect(_pairingScreen, findsNothing);

      ready.complete(server);
      await tester.pumpAndSettle();
      expect(find.text(_starting), findsNothing);
      expect(_pairingScreen, findsOneWidget);
    });

    testWidgets('the pairing screen does not wait for the sign-in',
        (tester) async {
      final answer = server.holdBefore('signIn');
      await open(tester);

      expect(fake.count('signIn'), 1);
      expect(_pairingScreen, findsOneWidget);

      answer.complete();
      await tester.pumpAndSettle();
      expect(_pairingScreen, findsOneWidget);
    });

    testWidgets('ended at an earlier start: the reason and the field',
        (tester) async {
      server.signedInBefore();
      phone.endedBefore('device-old');
      await open(tester);

      expect(find.text(_endedUnpaired), findsOneWidget);
      expect(_pairingScreen, findsOneWidget);
      expect(_captureStatus, findsNothing);
    });

    testWidgets('an app that is not set up: says so', (tester) async {
      await open(tester, connect: () async => null);

      expect(find.text(_notSetUp), findsOneWidget);
      expect(find.text('Try again'), findsNothing);
      expect(fake.count('signIn'), 0);
    });

    testWidgets('offline: "Try again" asks again, on the same connection',
        (tester) async {
      server.offline = true;
      await open(tester);
      expect(find.text(_noConnection), findsOneWidget);

      server.offline = false;
      await tapText(tester, 'Try again');
      expect(find.text(_noConnection), findsNothing);
      expect(server.hasSession, isTrue);
      expect(connections, 1, reason: 'the service is started once');
    });

    testWidgets('"Capture status" on an ended phone, and back again',
        (tester) async {
      server.signedInBefore();
      phone.endedBefore('device-old');
      await open(tester);
      await tapText(tester, 'Capture status');
      expect(_captureStatus, findsOneWidget);

      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await tester.pumpAndSettle();
      expect(_captureStatus, findsNothing);
      expect(_pairingScreen, findsOneWidget);
    });
  });

  group('"Status unavailable"', () {
    testWidgets('the saved state can\'t be read: no sign-in, no claim',
        (tester) async {
      phone.failBefore('getPairing', _storeFailed);
      await open(tester);

      expect(find.text(_unavailable), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
      expect(connections, 0);
      // The catch-up run was still queued: the job reads the state itself.
      expect(fake.calls, ['enqueueCapture', 'getPairing']);
    });

    testWidgets('then "Try again" on a paired phone', (tester) async {
      pairedPhone();
      phone.failBefore('getPairing', _storeFailed);
      await open(tester);
      expect(_captureStatus, findsNothing);

      await tapText(tester, 'Try again');
      expect(find.text(_unavailable), findsNothing);
      expectStillPaired();
    });

    testWidgets('then "Try again" on a phone that is not paired',
        (tester) async {
      phone.failBefore('getPairing', _storeFailed);
      await open(tester);

      await tapText(tester, 'Try again');
      expect(_pairingScreen, findsOneWidget);
      expect(server.hasSession, isTrue);
    });

    testWidgets('the saved state gives no answer for 15 seconds',
        (tester) async {
      phone.holdBefore('getPairing');
      final prepared = prepare();
      await tester.pump(const Duration(seconds: 15));
      await tester.pumpWidget(await prepared);
      await tester.pumpAndSettle();

      expect(find.text(_unavailable), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
      expect(connections, 0);
    });

    testWidgets('the start check can\'t read the saved state', (tester) async {
      final app = await prepare();
      phone.failBefore('getPairing', _storeFailed); // the check's own read
      await tester.pumpWidget(app);
      await tester.pumpAndSettle();

      expect(find.text(_unavailable), findsOneWidget);
      expect(fake.count('signIn'), 0);

      await tapText(tester, 'Try again');
      expect(_pairingScreen, findsOneWidget);
    });

    testWidgets('the sign-in service does not start; "Try again" starts it',
        (tester) async {
      await open(
        tester,
        connect: () async => connections == 1
            ? throw const FormatException('invented')
            : server,
      );
      expect(find.text(_unavailable), findsOneWidget);
      expect(find.textContaining('invented'), findsNothing);
      expect(fake.count('signIn'), 0);

      await tapText(tester, 'Try again');
      expect(connections, 2);
      expect(_pairingScreen, findsOneWidget);
    });

    testWidgets('the sign-in service gives no answer for 15 seconds',
        (tester) async {
      final never = Completer<PairingServer?>();
      await tester.pumpWidget(await prepare(connect: () => never.future));
      await tester.pump(const Duration(seconds: 14));
      expect(find.text(_starting), findsOneWidget);

      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.text(_starting), findsNothing);
      expect(find.text(_unavailable), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
    });

    // A second start beside the first would come back without the saved
    // session, and the phone would sign in as a new account.
    testWidgets('a slow sign-in service: "Try again" waits for the same start',
        (tester) async {
      final slow = Completer<PairingServer?>();
      await tester.pumpWidget(await prepare(connect: () => slow.future));
      await tester.pump(const Duration(seconds: 15));
      await tester.pumpAndSettle();
      expect(find.text(_unavailable), findsOneWidget);

      await tapText(tester, 'Try again');
      expect(find.text(_starting), findsOneWidget);
      expect(connections, 1);

      slow.complete(server);
      await tester.pumpAndSettle();
      expect(_pairingScreen, findsOneWidget);
      expect(connections, 1);
    });
  });

  group('the catch-up run', () {
    testWidgets('is queued before anything else', (tester) async {
      pairedPhone();
      await open(tester);

      expect(fake.calls.take(2), ['enqueueCapture', 'getPairing']);
      expect(fake.count('enqueueCapture'), 1);
    });

    testWidgets('a failure does not stop the app', (tester) async {
      fakeStatusChannel(
        enqueue: () async => throw PlatformException(code: 'failed'),
      );
      await open(tester);

      expect(_pairingScreen, findsOneWidget);
    });

    testWidgets('no answer does not hold the app up', (tester) async {
      final never = Completer<Object?>();
      fakeStatusChannel(enqueue: () => never.future);
      await open(tester);

      expect(_pairingScreen, findsOneWidget);
    });
  });

  group('after a pairing', () {
    testWidgets('that works: the capture status', (tester) async {
      server.addCode(_code);
      await open(tester);
      await tryToPair(tester);

      expectStillPaired();
    });

    testWidgets('that the start check finished: the capture status',
        (tester) async {
      server
        ..signedInBefore()
        ..addDevice('device-new');
      phone.pendingStart = 20;
      await open(tester);

      expectStillPaired();
      expect(phone.deviceId, 'device-new');
    });

    testWidgets('when the saved state can\'t be read: "Try again" finds it',
        (tester) async {
      server.addCode(_code);
      await open(tester);
      final answer = server.holdBefore('claim');
      await tester.enterText(find.byType(TextField), _code);
      await tester.tap(find.text('Pair'));
      await tester.pump();

      phone.failBefore('getPairing', _storeFailed); // the app's next read
      answer.complete();
      await tester.pumpAndSettle();
      expect(find.text(_unavailable), findsOneWidget);

      await tapText(tester, 'Try again');
      expectStillPaired();
    });

    // The start check asked before the pairing and is answered after it.
    final lateAnswers = <String, void Function(Completer<void>)>{
      'no devices': (answer) => answer.complete(),
      'no connection': (answer) => answer.completeError(
            const PairingServerException(PairingFailure.noConnection),
          ),
    };
    lateAnswers.forEach((name, give) {
      testWidgets('a late start check ($name) does not undo it',
          (tester) async {
        server
          ..signedInBefore()
          ..addCode(_code);
        phone.pendingStart = 20;
        final answer = server.holdAfter('ownDevices');
        await open(tester);
        await tryToPair(tester);
        expectStillPaired();

        give(answer);
        await tester.pumpAndSettle();
        expectStillPaired();
        expect(find.text(_noConnection), findsNothing);
      });
    });

    // The app reads the saved state after the start check and again after the
    // pairing. Only the newest read may choose the screen.
    final olderReads = <String, void Function(Completer<void>)>{
      '"not paired"': (answer) => answer.complete(),
      'a failure': (answer) => answer.completeError(_storeFailed),
    };
    olderReads.forEach((name, give) {
      testWidgets('an older read answered last ($name) changes nothing',
          (tester) async {
        server
          ..signedInBefore()
          ..addCode(_code);
        phone.pendingStart = 20;
        final check = server.holdBefore('ownDevices');
        await open(tester);

        // The start check ends now; the app's read after it is held back.
        final older = phone.holdAfter('getPairing');
        check.complete();
        await tester.pumpAndSettle();
        await tryToPair(tester);
        expectStillPaired();

        give(older);
        await tester.pumpAndSettle();
        expectStillPaired();
        expect(find.text(_unavailable), findsNothing);
      });
    });

    testWidgets(
        'finished while "Capture status" is open: one status screen, which '
        'still refreshes', (tester) async {
      server
        ..signedInBefore()
        ..addDevice('device-new');
      phone
        ..endedBefore('device-old')
        ..pendingStart = 20;
      final check = server.holdBefore('ownDevices');
      await open(tester);
      await tapText(tester, 'Capture status');

      check.complete();
      await tester.pumpAndSettle();
      expect(phone.phase, PairingPhase.paired);
      expect(
        find.byType(DebugCaptureScreen, skipOffstage: false),
        findsOneWidget,
      );
      expect(
        tester.state<NavigatorState>(find.byType(Navigator)).canPop(),
        isFalse,
      );

      // The closed screen, removed last, must not stop this one listening.
      final before = statusReads;
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
        statusChannel.name,
        const StandardMethodCodec()
            .encodeMethodCall(const MethodCall('statusChanged')),
        (ByteData? _) {},
      );
      await tester.pumpAndSettle();
      expect(statusReads, before + 1);
    });

    testWidgets(
        'the capture status can close while Android asks for SMS access',
        (tester) async {
      final answer = Completer<Object?>();
      var asked = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(statusChannel, (MethodCall call) async {
        if (call.method == 'getStatus') return {'sms_permission': false};
        if (call.method == 'requestSmsPermission') {
          asked++;
          return answer.future;
        }
        return null;
      });
      await tester.pumpWidget(const MaterialApp(home: DebugCaptureScreen()));
      await tester.pumpAndSettle();
      await tapText(tester, 'Allow SMS access');
      expect(asked, 1);

      await tester.pumpWidget(const SizedBox());
      answer.complete(true);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });

  group('the "Paired" line on the capture status', () {
    // Local times, so the text is the same in every time zone.
    final pairedAt = DateTime(2026, 11, 18, 18, 49, 5).millisecondsSinceEpoch;
    final endedAt = DateTime(2026, 11, 19, 7, 5, 9).millisecondsSinceEpoch;

    testWidgets('paired: since when, and 8 characters of the device id',
        (tester) async {
      pairedPhone();
      status = {
        'sms_permission': true,
        'capture_state': 'paired',
        'paired_at': pairedAt,
        'device_id': _deviceId,
      };
      await open(tester);

      expect(
        find.text('Paired: yes, since 2026-11-18 18:49:05, device 01234567'),
        findsOneWidget,
      );
      expect(find.textContaining(_deviceId), findsNothing);
    });

    testWidgets('ended: when', (tester) async {
      server.signedInBefore();
      phone.endedBefore(_deviceId);
      status = {
        'sms_permission': true,
        'capture_state': 'ended',
        'paired_at': pairedAt,
        'ended_at': endedAt,
        'device_id': _deviceId,
      };
      await open(tester);
      await tapText(tester, 'Capture status');

      expect(
        find.text('Paired: ended at 2026-11-19 07:05:09'),
        findsOneWidget,
      );
      expect(find.textContaining(_deviceId), findsNothing);
    });

    testWidgets('a status without the pairing values shows "–"',
        (tester) async {
      pairedPhone();
      await open(tester);

      expect(find.text('Paired: –'), findsOneWidget);
    });
  });
}
