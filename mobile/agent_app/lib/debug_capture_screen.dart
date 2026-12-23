// Debug screen for Task 4: asks for SMS access and shows the capture status
// that the capture job saves. The status holds counts, times and the last
// reference only; never message content. Not the real consent screen.

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// Answered by MainActivity.kt while the app is open.
const MethodChannel statusChannel = MethodChannel('floatwatch/status');

/// Shown when a debug build has a test sender built in.
const String testSenderWarning =
    'Debug build: messages from the built-in test number are read too, '
    'personal ones included. Use a phone that only sends test messages.';

class DebugCaptureScreen extends StatefulWidget {
  const DebugCaptureScreen({super.key});

  @override
  State<DebugCaptureScreen> createState() => _DebugCaptureScreenState();
}

class _DebugCaptureScreenState extends State<DebugCaptureScreen> {
  Map<Object?, Object?>? _status;
  bool _loading = true;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    Map<Object?, Object?>? status;
    try {
      status = await statusChannel.invokeMapMethod<Object?, Object?>(
        'getStatus',
      );
    } on PlatformException {
      status = null;
    } on MissingPluginException {
      status = null;
    }
    if (!mounted) return;
    setState(() {
      _status = status;
      _failed = status == null;
      _loading = false;
    });
  }

  void _onRefresh() {
    setState(() => _loading = true);
    _refresh();
  }

  Future<void> _requestPermission() async {
    try {
      await statusChannel.invokeMethod<bool>('requestSmsPermission');
    } on PlatformException {
      // Shown as "SMS permission: no" after the refresh.
    } on MissingPluginException {
      // Same.
    }
    _onRefresh();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Debug: capture'),
        actions: [
          IconButton(
            onPressed: _loading ? null : _onRefresh,
            icon: const Icon(Icons.refresh),
            tooltip: 'Refresh',
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'FloatWatch reads only EcoCash messages, to track the line\'s '
            'float. Message text is never stored.',
          ),
          const SizedBox(height: 16),
          ..._body(context),
        ],
      ),
    );
  }

  List<Widget> _body(BuildContext context) {
    final status = _status;
    if (status == null) {
      return [
        if (_loading)
          const Center(child: CircularProgressIndicator())
        else if (_failed)
          const Text('Status unavailable'),
      ];
    }

    final granted = status['sms_permission'] == true;
    final byType = status['total_by_type'];
    final typeRows = byType is Map
        ? (byType.entries.toList()
            ..sort((a, b) => '${a.key}'.compareTo('${b.key}')))
        : const <MapEntry<Object?, Object?>>[];
    final lastError = status['last_error'];

    return [
      // The opening sentence describes the real app; in a debug build with
      // a test sender it is not the whole truth, so say so before access
      // is granted, and keep saying it after.
      if (status['test_sender_set'] == true) ...[
        const Text(testSenderWarning),
        const SizedBox(height: 16),
      ],
      if (!granted) ...[
        FilledButton(
          onPressed: _requestPermission,
          child: const Text('Allow SMS access'),
        ),
        const SizedBox(height: 16),
      ],
      _heading(context, 'Setup'),
      _row('SMS permission', _yesNo(status['sms_permission'])),
      _row('Test sender built in', _yesNo(status['test_sender_set'])),
      _row(
        'Inbox messages from +263164USD',
        _number(status['ecocash_in_inbox']),
      ),
      _heading(context, 'Last run'),
      if (status['last_run_at'] == null)
        const Text('No runs yet')
      else ...[
        _row('Time', _time(status['last_run_at'])),
        _row('Trigger', _text(status['last_run_trigger'])),
        _row('Received', _number(status['last_run_received'])),
        if (lastError != null) _row('Error', _text(lastError)),
      ],
      _heading(context, 'Totals since install'),
      _row('Received', _number(status['total_received'])),
      _row('Parsed', _number(status['total_parsed'])),
      _row('Unknown', _number(status['total_unknown'])),
      _row('Duplicates', _number(status['total_duplicates'])),
      for (final entry in typeRows)
        _row('  ${entry.key}', _number(entry.value)),
      _heading(context, 'Last capture'),
      _row('Reference', _text(status['last_reference'])),
      _row('Time', _time(status['last_capture_at'])),
    ];
  }

  Widget _heading(BuildContext context, String text) => Padding(
        padding: const EdgeInsets.only(top: 16, bottom: 8),
        child: Text(text, style: Theme.of(context).textTheme.titleMedium),
      );

  Widget _row(String label, String value) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          children: [
            Expanded(child: Text(label)),
            Text(value),
          ],
        ),
      );
}

String _yesNo(Object? value) => value == true ? 'yes' : 'no';

String _number(Object? value) => value is int ? '$value' : '–';

String _text(Object? value) => value is String ? value : '–';

/// Milliseconds since 1970 as local time, `2026-12-21 14:05:09`.
String _time(Object? millis) {
  if (millis is! int) return '–';
  final t = DateTime.fromMillisecondsSinceEpoch(millis);
  String two(int n) => n.toString().padLeft(2, '0');
  return '${t.year}-${two(t.month)}-${two(t.day)} '
      '${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
}
