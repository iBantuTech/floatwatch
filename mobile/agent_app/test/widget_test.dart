// The debug capture screen, with the `floatwatch/status` channel faked so no
// phone is needed. Every value here is invented; the reference is the one in
// the public fixture cash_in_present_01.

import 'package:agent/debug_capture_screen.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/paired_app.dart';

const Map<String, Object?> _beforePermission = {
  'sms_permission': false,
  'test_sender_set': true,
  'ecocash_in_inbox': null,
  'has_position': false,
  'total_received': 0,
  'total_parsed': 0,
  'total_unknown': 0,
  'total_duplicates': 0,
  'total_by_type': <String, int>{},
  'last_run_at': null,
};

const Map<String, Object?> _afterCapture = {
  'sms_permission': true,
  'test_sender_set': true,
  'ecocash_in_inbox': 0,
  'has_position': true,
  'total_received': 1,
  'total_parsed': 1,
  'total_unknown': 0,
  'total_duplicates': 0,
  'total_by_type': {'cash_in_present': 1},
  'last_run_at': 1795000000000,
  'last_run_trigger': 'sms',
  'last_run_received': 1,
  'last_reference': 'CI261118.1849.T1000001',
  'last_capture_at': 1795000000000,
};

/// As [_beforePermission], but with no test sender (as in a release build).
final Map<String, Object?> _noTestSender = {
  ..._beforePermission,
  'test_sender_set': false,
};

/// Answers `getStatus` with [status], or fails when [status] is null.
void _fakeStatus(Map<String, Object?>? status) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(statusChannel, (MethodCall call) async {
    if (call.method != 'getStatus') return null;
    if (status == null) throw PlatformException(code: 'failed');
    return status;
  });
}

void main() {
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(statusChannel, null);
  });

  testWidgets('before permission: the button and "No runs yet"',
      (tester) async {
    _fakeStatus(_beforePermission);
    await tester.pumpWidget(await pairedApp());
    await tester.pumpAndSettle();

    expect(find.text('Debug: capture'), findsOneWidget);
    expect(find.text('Allow SMS access'), findsOneWidget);
    expect(find.text('No runs yet'), findsOneWidget);
  });

  testWidgets('after a capture: the reference and the type, no button',
      (tester) async {
    _fakeStatus(_afterCapture);
    await tester.pumpWidget(await pairedApp());
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(find.text('CI261118.1849.T1000001'), 200);
    expect(find.text('CI261118.1849.T1000001'), findsOneWidget);
    expect(find.textContaining('cash_in_present'), findsOneWidget);
    expect(find.text('Allow SMS access'), findsNothing);
    expect(find.text('No runs yet'), findsNothing);
  });

  testWidgets('a channel failure shows "Status unavailable"', (tester) async {
    _fakeStatus(null);
    await tester.pumpWidget(await pairedApp());
    await tester.pumpAndSettle();

    expect(find.text('Status unavailable'), findsOneWidget);
  });

  testWidgets('a test sender built in: the warning is shown', (tester) async {
    _fakeStatus(_beforePermission);
    await tester.pumpWidget(await pairedApp());
    await tester.pumpAndSettle();

    expect(find.text(testSenderWarning), findsOneWidget);
  });

  testWidgets('no test sender: no warning', (tester) async {
    _fakeStatus(_noTestSender);
    await tester.pumpWidget(await pairedApp());
    await tester.pumpAndSettle();

    expect(find.text(testSenderWarning), findsNothing);
    expect(find.text('Allow SMS access'), findsOneWidget);
  });
}
