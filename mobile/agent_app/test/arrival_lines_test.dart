// The deleted-message check on the debug capture screen (Task 4.5), with the
// `floatwatch/status` channel faked so no phone is needed. Every value here is
// invented; the reference is the one in the public fixture cash_in_present_01.

import 'dart:async';

import 'package:agent/debug_capture_screen.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/paired_app.dart';

/// An invented moment, in milliseconds since 1970.
const int _t = 1795000000000;

const Map<String, Object?> _base = {
  'sms_permission': true,
  'test_sender_set': false,
  'ecocash_in_inbox': 0,
  'has_position': true,
  'total_received': 1,
  'total_parsed': 1,
  'total_unknown': 0,
  'total_duplicates': 0,
  'total_by_type': {'cash_in_present': 1},
  'last_run_at': _t,
  'last_run_trigger': 'sms',
  'last_run_received': 1,
  'last_reference': 'CI261118.1849.T1000001',
  'last_capture_at': _t,
  'pending_arrivals': 0,
  'deleted_before_read': 0,
  'arrivals_overflow': 0,
};

Map<String, Object?> _with(Map<String, Object?> changes) => {
      ..._base,
      ...changes,
    };

/// The status `getStatus` answers with; tests may change it between calls.
Map<String, Object?> _current = _base;

void _fakeStatus(Map<String, Object?> status) {
  _current = status;
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(statusChannel, (MethodCall call) async {
    if (call.method != 'getStatus') return null;
    return _current;
  });
}

/// Opens the screen and scrolls to the deleted-message section at the bottom.
Future<void> _openAtSection(WidgetTester tester) async {
  await tester.pumpWidget(await pairedApp());
  await tester.pumpAndSettle();
  await tester.scrollUntilVisible(find.text('Waiting to confirm'), 200);
  await tester.pumpAndSettle();
}

/// The value text in the row labelled [label].
Text _valueOf(WidgetTester tester, String label) {
  final row = find
      .ancestor(of: find.text(label), matching: find.byType(Row))
      .first;
  return tester
      .widgetList<Text>(find.descendant(of: row, matching: find.byType(Text)))
      .last;
}

Color? _colorOf(WidgetTester tester, String label) =>
    tester.widget<Text>(find.text(label)).style?.color;

Color _errorColor(WidgetTester tester) =>
    Theme.of(tester.element(find.text('Deleted before reading')))
        .colorScheme
        .error;

void main() {
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(statusChannel, null);
  });

  testWidgets('1 deleted above 0: the count, the time and the warning colour',
      (tester) async {
    _fakeStatus(_with({
      'deleted_before_read': 2,
      'last_deleted_arrival_at': _t,
    }));
    await _openAtSection(tester);

    final value = _valueOf(tester, 'Deleted before reading');
    expect(value.data, startsWith('2 (last at '));
    expect(_colorOf(tester, 'Deleted before reading'), _errorColor(tester));
    expect(value.style?.color, _errorColor(tester));
  });

  testWidgets('2 deleted 0: "0" and no warning colour', (tester) async {
    _fakeStatus(_base);
    await _openAtSection(tester);

    final value = _valueOf(tester, 'Deleted before reading');
    expect(value.data, '0');
    expect(_colorOf(tester, 'Deleted before reading'),
        isNot(_errorColor(tester)));
    expect(value.style?.color, isNot(_errorColor(tester)));
  });

  testWidgets('3 "Waiting to confirm" shows the pending count',
      (tester) async {
    _fakeStatus(_with({'pending_arrivals': 3}));
    await _openAtSection(tester);

    expect(_valueOf(tester, 'Waiting to confirm').data, '3');
  });

  testWidgets('4 the overflow line is hidden at 0 and shown above 0',
      (tester) async {
    _fakeStatus(_base);
    await _openAtSection(tester);
    // To the very end, so a missing line is truly absent, not off screen.
    await tester.drag(find.byType(ListView), const Offset(0, -600));
    await tester.pumpAndSettle();
    expect(find.text('Arrivals dropped (list full)'), findsNothing);

    _fakeStatus(_with({'arrivals_overflow': 4}));
    await tester.pumpWidget(const SizedBox());
    await _openAtSection(tester);
    await tester.scrollUntilVisible(
      find.text('Arrivals dropped (list full)'),
      200,
    );
    expect(_valueOf(tester, 'Arrivals dropped (list full)').data, '4');
  });

  testWidgets('5 "statusChanged" from Android refreshes the screen',
      (tester) async {
    _fakeStatus(_base);
    await _openAtSection(tester);
    expect(_valueOf(tester, 'Deleted before reading').data, '0');

    // The check has run on the phone; Android says so, no button pressed.
    _current = _with({'deleted_before_read': 1, 'last_deleted_arrival_at': _t});
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
      statusChannel.name,
      const StandardMethodCodec()
          .encodeMethodCall(const MethodCall('statusChanged')),
      (ByteData? _) {},
    );
    await tester.pumpAndSettle();

    expect(
      _valueOf(tester, 'Deleted before reading').data,
      startsWith('1 (last at '),
    );
  });

  testWidgets('6 a status without the new values shows "–" and no warning',
      (tester) async {
    final old = Map<String, Object?>.of(_base)
      ..remove('pending_arrivals')
      ..remove('deleted_before_read')
      ..remove('arrivals_overflow');
    _fakeStatus(old);
    await _openAtSection(tester);

    expect(_valueOf(tester, 'Deleted before reading').data, '–');
    expect(_valueOf(tester, 'Waiting to confirm').data, '–');
    expect(_colorOf(tester, 'Deleted before reading'),
        isNot(_errorColor(tester)));
  });

  testWidgets(
      '7 "statusChanged" during a refresh gives exactly one more, '
      'and the screen shows its answer', (tester) async {
    final firstAnswer = Completer<Object?>();
    var calls = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(statusChannel, (MethodCall call) async {
      if (call.method != 'getStatus') return null;
      calls++;
      if (calls == 1) return firstAnswer.future; // held back below
      return _with({'deleted_before_read': 1, 'last_deleted_arrival_at': _t});
    });

    await tester.pumpWidget(await pairedApp());
    await tester.pump();
    expect(calls, 1);

    // Android reports a change while the first answer is still out.
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
      statusChannel.name,
      const StandardMethodCodec()
          .encodeMethodCall(const MethodCall('statusChanged')),
      (ByteData? _) {},
    );
    await tester.pump();
    expect(calls, 1, reason: 'refreshes never overlap');

    firstAnswer.complete(_base);
    await tester.pumpAndSettle();
    expect(calls, 2, reason: 'exactly one more refresh after the first');

    await tester.scrollUntilVisible(find.text('Waiting to confirm'), 200);
    await tester.pumpAndSettle();
    expect(
      _valueOf(tester, 'Deleted before reading').data,
      startsWith('1 (last at '),
    );
  });
}
