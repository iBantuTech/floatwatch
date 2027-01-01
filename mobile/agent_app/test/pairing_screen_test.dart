// What the worker sees and can tap on the pairing screen, with a pretend
// server and phone (support/fake_pairing.dart). Every code is invented.

import 'package:agent/pairing/pairing_phone.dart';
import 'package:agent/pairing/pairing_screen.dart';
import 'package:agent/pairing/pairing_server.dart';
import 'package:agent/pairing/pairing_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_pairing.dart';

const String _code = '0123456789abcdeffedcba9876543210';

// The agreed sentences, written out here so that a change to one is noticed.
const String _notACode = 'That doesn\'t look like a pairing code';
const String _codeInvalid =
    'This code didn\'t work. It may be used, expired or mistyped. '
    'Ask the owner for a new one.';
const String _alreadyPaired = 'This phone is already paired.';
const String _notAllowed = 'This phone can\'t be paired with this account.';
const String _noConnection = 'No connection. Try again when you\'re online.';
const String _failed = 'Pairing failed. Try again.';
const String _inboxUnreadable =
    'This phone\'s messages couldn\'t be read. '
    'Allow SMS access and try again.';
const String _smsNeeded =
    'FloatWatch needs SMS access to read EcoCash messages. '
    'If Android no longer asks, open the app settings and allow SMS.';
const String _notSetUp =
    'This app isn\'t set up correctly. Contact FloatWatch support.';
const String _endedUnpaired =
    'This phone was unpaired by the owner. Enter a new code to pair again.';
const String _endedSignInLost =
    'This phone\'s sign-in was lost. Enter a new code to pair again.';
const String _endedUnknown = 'Enter a new code to pair again.';

const _phoneOffline = PairingServerException(PairingFailure.noConnection);

void main() {
  late FakePairing fake;
  late FakePairingServer server;
  late FakePairingPhone phone;

  /// How often the screen reported each thing to the app around it.
  late int changed;
  late int retried;
  late int statusOpened;

  setUp(() {
    fake = FakePairing();
    server = fake.server..signedInBefore();
    phone = fake.phone;
    changed = 0;
    retried = 0;
    statusOpened = 0;
  });

  /// Opens the screen for the phone as it is now.
  Future<void> open(
    WidgetTester tester, {
    StartResult? startResult = StartResult.unchanged,
    bool setUpCorrectly = true,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: PairingScreen(
          service: PairingService(
            server: setUpCorrectly ? server : null,
            phone: phone,
          ),
          phone: phone,
          status: PairingStatus(
            phase: phone.phase,
            deviceId: phone.deviceId,
            endReason: phone.endReason,
            hasPendingStart: phone.pendingStart != null,
            smsPermission: phone.smsPermission,
          ),
          startResult: startResult,
          onRetryStart: () => retried++,
          onChanged: () => changed++,
          onShowStatus: () => statusOpened++,
        ),
      ),
    );
    await tester.pumpAndSettle();
    fake.calls.clear();
  }

  bool enabled(WidgetTester tester, String label) => tester
      .widget<ButtonStyleButton>(
        find.ancestor(
          of: find.text(label),
          matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
        ),
      )
      .enabled;

  String fieldText(WidgetTester tester) =>
      tester.widget<EditableText>(find.byType(EditableText)).controller.text;

  /// Types [text] and taps "Pair".
  Future<void> tryToPair(WidgetTester tester, [String text = _code]) async {
    await tester.enterText(find.byType(TextField), text);
    await tester.tap(find.text('Pair'));
    await tester.pumpAndSettle();
  }

  testWidgets('a new phone: the field and "Pair", no message', (tester) async {
    await open(tester);

    expect(find.text('Pairing code from the owner'), findsOneWidget);
    expect(enabled(tester, 'Pair'), isTrue);
    expect(find.text('Try again'), findsNothing);
    expect(find.text('Allow SMS access'), findsNothing);
    expect(find.text('Capture status'), findsNothing);
    expect(find.text(_endedUnknown), findsNothing);
  });

  testWidgets('the keyboard neither suggests, corrects nor learns the code',
      (tester) async {
    await open(tester);
    final field = tester.widget<TextField>(find.byType(TextField));

    expect(field.autocorrect, isFalse);
    expect(field.enableSuggestions, isFalse);
    expect(field.enableIMEPersonalizedLearning, isFalse);
  });

  testWidgets('a pairing that works: reported once, and the field is empty',
      (tester) async {
    server.addCode(_code);
    await open(tester);
    await tryToPair(tester);

    expect(phone.phase, PairingPhase.paired);
    expect(changed, 1);
    expect(fieldText(tester), isEmpty);
  });

  // The field is emptied after every result except "No connection": the code
  // may still be good, and 32 characters are slow to type again.
  group('each result shows its sentence', () {
    void refuse(PairingFailure failure) =>
        server.failBefore('claim', PairingServerException(failure));
    void phoneFails(PhoneFailure failure) =>
        phone.failBefore('readStart', PairingPhoneException(failure));

    final sentences = <String, (void Function(), String)>{
      'a code that does not work': (
        () => refuse(PairingFailure.codeInvalid),
        _codeInvalid,
      ),
      'already paired': (
        () => refuse(PairingFailure.alreadyPaired),
        _alreadyPaired,
      ),
      'not allowed': (() => refuse(PairingFailure.notAllowed), _notAllowed),
      'no connection': (
        () => refuse(PairingFailure.noConnection),
        _noConnection,
      ),
      'anything else': (() => refuse(PairingFailure.failed), _failed),
      'an unexpected error': (
        () => server.failBefore(
              'claim',
              const FormatException('invented server text'),
            ),
        _failed,
      ),
      'an unreadable inbox': (
        () => phoneFails(PhoneFailure.inboxReadFailed),
        _inboxUnreadable,
      ),
    };
    sentences.forEach((name, expected) {
      testWidgets(name, (tester) async {
        final (arrange, sentence) = expected;
        await open(tester);
        arrange();
        await tryToPair(tester);

        final kept = sentence == _noConnection;
        expect(find.text(sentence), findsOneWidget);
        expect(fieldText(tester), kept ? _code : isEmpty);
        // At most in the field itself, never in a message.
        expect(
          find.textContaining(_code),
          kept ? findsOneWidget : findsNothing,
        );
        expect(find.textContaining('invented server text'), findsNothing);
        // A sentence about SMS access always comes with a way to the settings.
        expect(
          find.text('Open app settings'),
          sentence == _inboxUnreadable ? findsOneWidget : findsNothing,
        );
        expect(changed, 0);
        expect(enabled(tester, 'Pair'), isTrue, reason: 'ready to try again');
      });
    });

    testWidgets('a text that is not a code', (tester) async {
      await open(tester);
      await tryToPair(tester, 'hello');

      expect(find.text(_notACode), findsOneWidget);
      expect(fieldText(tester), isEmpty);
      expect(find.textContaining('hello'), findsNothing);
      expect(fake.count('claim'), 0);
    });
  });

  testWidgets(
      'while a try is running: "Pairing…", "Pair" is off, the field is '
      'read-only and old messages go', (tester) async {
    bool readOnly() =>
        tester.widget<TextField>(find.byType(TextField)).readOnly;

    await open(tester);
    await tryToPair(tester);
    expect(find.text(_codeInvalid), findsOneWidget);
    expect(find.text('Pairing…'), findsNothing);
    expect(readOnly(), isFalse);

    server.addCode(_code);
    final answer = server.holdBefore('claim');
    await tester.enterText(find.byType(TextField), _code);
    await tester.tap(find.text('Pair'));
    await tester.pump();

    expect(enabled(tester, 'Pair'), isFalse);
    expect(find.text('Pairing…'), findsOneWidget);
    // Otherwise a code typed now would be wiped when this try ends.
    expect(readOnly(), isTrue);
    expect(find.text(_codeInvalid), findsNothing);

    await tester.tap(find.text('Pair'), warnIfMissed: false);
    await tester.pump();
    answer.complete();
    await tester.pumpAndSettle();
    expect(changed, 1);
    expect(fake.count('claim'), 2, reason: 'one per try');
    expect(find.text('Pairing…'), findsNothing);
    expect(readOnly(), isFalse);
  });

  testWidgets('a small phone with the keyboard open: "Pair" can be reached',
      (tester) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(320, 480)
      ..viewInsets = const FakeViewPadding(bottom: 260);
    addTearDown(tester.view.reset);
    server.addCode(_code);
    phone.endedBefore('device-old');

    // The fullest screen; a layout that does not fit fails the test by itself.
    await open(tester, startResult: StartResult.noConnection);
    await tester.enterText(find.byType(TextField), _code);
    await tester.ensureVisible(find.text('Pair'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pair'));
    await tester.pumpAndSettle();

    expect(changed, 1);
  });

  testWidgets('after "No connection", a second tap pairs without retyping',
      (tester) async {
    server
      ..addCode(_code)
      ..failBefore('claim', _phoneOffline);
    await open(tester);
    final typed = '${_code.substring(0, 16)} ${_code.substring(16)}';
    await tryToPair(tester, typed);
    expect(find.text(_noConnection), findsOneWidget);
    expect(fieldText(tester), typed, reason: 'exactly as it was typed');

    await tester.tap(find.text('Pair'));
    await tester.pumpAndSettle();

    expect(changed, 1);
    expect(phone.phase, PairingPhase.paired);
    expect(server.receivedCodes, [_code, _code]);
    expect(fieldText(tester), isEmpty);
  });

  testWidgets('an unfinished pairing is finished with an empty field',
      (tester) async {
    server.addDevice('device-new');
    phone.pendingStart = 20;
    await open(tester);

    expect(enabled(tester, 'Pair'), isTrue);
    await tester.tap(find.text('Pair'));
    await tester.pumpAndSettle();

    expect(changed, 1);
    expect(phone.deviceId, 'device-new');
    expect(phone.start, 20);
  });

  testWidgets('the screen can close while a try is running', (tester) async {
    server.addCode(_code);
    await open(tester);
    final answer = server.holdBefore('claim');
    await tester.enterText(find.byType(TextField), _code);
    await tester.tap(find.text('Pair'));
    await tester.pump();

    await tester.pumpWidget(const SizedBox());
    answer.complete();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(changed, 1, reason: 'the app must still hear of the pairing');
  });

  group('SMS access', () {
    testWidgets('missing: "Allow SMS access" is shown and "Pair" is off',
        (tester) async {
      phone.smsPermission = false;
      await open(tester);

      expect(enabled(tester, 'Allow SMS access'), isTrue);
      expect(enabled(tester, 'Pair'), isFalse);
      expect(find.text('Open app settings'), findsNothing);
    });

    testWidgets('given: "Pair" is on and the button is gone', (tester) async {
      phone.smsPermission = false;
      await open(tester);
      await tester.tap(find.text('Allow SMS access'));
      await tester.pumpAndSettle();

      expect(fake.count('requestSmsPermission'), 1);
      expect(find.text('Allow SMS access'), findsNothing);
      expect(enabled(tester, 'Pair'), isTrue);
    });

    testWidgets('refused: the reason and a way to the settings',
        (tester) async {
      phone
        ..smsPermission = false
        ..grantsWhenAsked = false;
      await open(tester);
      await tester.tap(find.text('Allow SMS access'));
      await tester.pumpAndSettle();

      expect(find.text(_smsNeeded), findsOneWidget);
      expect(enabled(tester, 'Pair'), isFalse);

      await tester.tap(find.text('Open app settings'));
      await tester.pumpAndSettle();
      expect(fake.count('openAppSettings'), 1);
    });

    testWidgets('taken away while the screen is open: noticed by "Pair"',
        (tester) async {
      await open(tester);
      phone.smsPermission = false;
      await tryToPair(tester);

      expect(find.text(_smsNeeded), findsOneWidget);
      expect(enabled(tester, 'Allow SMS access'), isTrue);
      expect(enabled(tester, 'Open app settings'), isTrue);
      expect(enabled(tester, 'Pair'), isFalse);
      expect(fake.count('claim'), 0);
      expect(fieldText(tester), isEmpty);
    });

    testWidgets('given in the settings: noticed on coming back',
        (tester) async {
      phone
        ..smsPermission = false
        ..grantsWhenAsked = false;
      await open(tester);
      await tester.tap(find.text('Allow SMS access'));
      await tester.pumpAndSettle();

      tester.binding
          .handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      phone.smsPermission = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(enabled(tester, 'Pair'), isTrue);
      expect(find.text('Allow SMS access'), findsNothing);
      expect(find.text('Open app settings'), findsNothing);
      expect(find.text(_smsNeeded), findsNothing);
    });
  });

  group('the check at app start', () {
    testWidgets('no connection: says so, and "Try again" asks again',
        (tester) async {
      await open(tester, startResult: StartResult.noConnection);

      expect(find.text(_noConnection), findsOneWidget);
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(retried, 1);
    });

    testWidgets('another failure: says so, with "Try again"', (tester) async {
      await open(tester, startResult: StartResult.failed);

      expect(find.text(_failed), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
    });

    testWidgets('still running: no message', (tester) async {
      await open(tester, startResult: null);

      expect(find.text(_noConnection), findsNothing);
      expect(find.text('Try again'), findsNothing);
      expect(enabled(tester, 'Pair'), isTrue);
    });

    testWidgets('offline, then "Pair": only one "No connection"',
        (tester) async {
      await open(tester, startResult: StartResult.noConnection);
      server.failBefore('claim', _phoneOffline);
      await tryToPair(tester);

      expect(find.text(_noConnection), findsOneWidget);
    });

    testWidgets('an app that is not set up: says so, and "Pair" is off',
        (tester) async {
      await open(
        tester,
        startResult: StartResult.notSetUp,
        setUpCorrectly: false,
      );

      expect(find.text(_notSetUp), findsOneWidget);
      expect(enabled(tester, 'Pair'), isFalse);
      expect(find.text('Try again'), findsNothing);
    });

    // The check asks the phone first. When that fails, it does not get as far
    // as "not set up", so "Pair" must say it.
    testWidgets('not set up, but the check could not tell: "Pair" says so',
        (tester) async {
      await open(
        tester,
        startResult: StartResult.statusUnavailable,
        setUpCorrectly: false,
      );
      await tryToPair(tester);

      expect(find.text(_notSetUp), findsOneWidget);
    });
  });

  group('an ended phone', () {
    final sentences = <EndReason?, String>{
      EndReason.unpaired: _endedUnpaired,
      EndReason.signInLost: _endedSignInLost,
      null: _endedUnknown,
    };
    sentences.forEach((reason, sentence) {
      testWidgets('${reason?.name ?? 'unknown reason'}: its sentence',
          (tester) async {
        phone.endedBefore('device-old', reason: reason);
        await open(tester);

        expect(find.text(sentence), findsOneWidget);
        expect(enabled(tester, 'Pair'), isTrue);
      });
    });

    testWidgets('"Capture status" opens the status', (tester) async {
      phone.endedBefore('device-old');
      await open(tester);
      await tester.tap(find.text('Capture status'));
      await tester.pumpAndSettle();

      expect(statusOpened, 1);
    });
  });
}
