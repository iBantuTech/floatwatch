// The background Dart entry point. The capture job (CaptureWorker.kt) runs
// `captureMain` in a headless Flutter engine: Dart with no screen.
//
// Message text exists here only in memory, for the length of one call. This
// file never prints or logs anything.

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:floatwatch_core/floatwatch_core.dart';

const MethodChannel _channel = MethodChannel('floatwatch/capture');

/// Started by the capture job, never by the app's screen. The pragma keeps it
/// in release builds even though no Dart code calls it.
@pragma('vm:entry-point')
Future<void> captureMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  _channel.setMethodCallHandler(_handle);
  await _channel.invokeMethod<void>('ready');
}

Future<Object?> _handle(MethodCall call) async {
  if (call.method != 'processBatch') {
    throw MissingPluginException();
  }
  final args = call.arguments;
  if (args is! Map) return processInboxBatch(const []).toMap();

  final testSender = args['test_sender'];
  final summary = processInboxBatch(
    _messages(args['messages']),
    testSender: testSender is String ? testSender : null,
  );
  return summary.toMap();
}

/// The messages Kotlin sent. An entry that is not well formed is skipped;
/// Kotlin always sends well-formed entries, so this is only a guard.
List<InboxMessage> _messages(Object? value) {
  if (value is! List) return const [];
  return [
    for (final entry in value)
      if (entry is Map &&
          entry['inbox_id'] is int &&
          entry['date_millis'] is int &&
          entry['sender'] is String &&
          entry['body'] is String)
        InboxMessage(
          inboxId: entry['inbox_id'] as int,
          dateMillis: entry['date_millis'] as int,
          sender: entry['sender'] as String,
          body: entry['body'] as String,
        ),
  ];
}
