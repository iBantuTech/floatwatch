// Debug screen for Tasks 4 and 4.5: asks for SMS access and shows the capture
// status that the capture job saves, and the deleted-message check. The status
// holds counts, times and the last reference only; never message content.
// Refreshes when MainActivity says a background job changed (no timer). Not
// the real consent screen.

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
  /// The screen that listens to [statusChannel]: the one opened last. The
  /// channel holds one listener only.
  static _DebugCaptureScreenState? _listener;

  Map<Object?, Object?>? _status;
  bool _loading = true;
  bool _failed = false;

  /// A refresh is running; [_refreshAgain] asks for one more after it.
  bool _refreshing = false;
  bool _refreshAgain = false;

  @override
  void initState() {
    super.initState();
    _listener = this;
    statusChannel.setMethodCallHandler(_onNativeCall);
    _refresh();
  }

  @override
  void dispose() {
    // A closed screen is removed only after its closing animation, when a new
    // one may already be listening.
    if (identical(_listener, this)) {
      _listener = null;
      statusChannel.setMethodCallHandler(null);
    }
    super.dispose();
  }

  /// MainActivity calls `statusChanged` when a background job changes state.
  Future<Object?> _onNativeCall(MethodCall call) async {
    if (call.method == 'statusChanged') _refresh();
    return null;
  }

  /// Reads the status. Calls during a refresh lead to one more refresh after
  /// it, so refreshes never overlap and never pile up.
  Future<void> _refresh() async {
    if (_refreshing) {
      _refreshAgain = true;
      return;
    }
    _refreshing = true;
    try {
      do {
        _refreshAgain = false;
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
      } while (_refreshAgain);
    } finally {
      _refreshing = false;
    }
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
    // The app may have closed this screen while Android was asking.
    if (!mounted) return;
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
    final deleted = status['deleted_before_read'];
    final deletedCount = deleted is int ? deleted : 0;
    final overflow = status['arrivals_overflow'];
    final warning = Theme.of(context).colorScheme.error;

    return [
      Text(_pairedText(status)),
      const SizedBox(height: 16),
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
      _heading(context, 'Totals since pairing'),
      _row('Received', _number(status['total_received'])),
      _row('Parsed', _number(status['total_parsed'])),
      _row('Unknown', _number(status['total_unknown'])),
      _row('Duplicates', _number(status['total_duplicates'])),
      for (final entry in typeRows)
        _row('  ${entry.key}', _number(entry.value)),
      _heading(context, 'Last capture'),
      _row('Reference', _text(status['last_reference'])),
      _row('Time', _time(status['last_capture_at'])),
      _heading(context, 'Deleted-message check'),
      _row(
        'Deleted before reading',
        _deletedText(deleted, status['last_deleted_arrival_at']),
        color: deletedCount > 0 ? warning : null,
      ),
      _row('Waiting to confirm', _number(status['pending_arrivals'])),
      if (overflow is int && overflow > 0)
        _row('Arrivals dropped (list full)', _number(overflow)),
    ];
  }

  Widget _heading(BuildContext context, String text) => Padding(
        padding: const EdgeInsets.only(top: 16, bottom: 8),
        child: Text(text, style: Theme.of(context).textTheme.titleMedium),
      );

  /// A label and its value; [color], when given, colours both.
  Widget _row(String label, String value, {Color? color}) {
    final style = color == null ? null : TextStyle(color: color);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Expanded(child: Text(label, style: style)),
          Text(value, style: style),
        ],
      ),
    );
  }
}

/// One text that wraps: too wide for a row on a small phone. Of the device id
/// only the first 8 characters are shown.
String _pairedText(Map<Object?, Object?> status) {
  switch (status['capture_state']) {
    case 'paired':
      final id = status['device_id'];
      final short = id is! String
          ? '–'
          : id.length > 8
              ? id.substring(0, 8)
              : id;
      return 'Paired: yes, since ${_time(status['paired_at'])}, device $short';
    case 'ended':
      return 'Paired: ended at ${_time(status['ended_at'])}';
    default:
      return 'Paired: –';
  }
}

/// `2 (last at 2026-12-24 14:05:09)`, or the bare count when it is 0 or the
/// time is missing.
String _deletedText(Object? count, Object? lastAt) {
  if (count is! int) return '–';
  if (count > 0 && lastAt is int) return '$count (last at ${_time(lastAt)})';
  return '$count';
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
