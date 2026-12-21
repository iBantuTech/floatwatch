import '../masking/sms_skeleton.dart';
import '../parsing/ecocash/ecocash_parser.dart';
import '../parsing/parsed_sms.dart';
import '../parsing/sms_parse_result.dart';
import '../parsing/sms_type.dart';

/// The EcoCash sender. Must match the sender `EcocashParser` accepts; a
/// message from the test sender is handed to the parser as if from this.
const String _ecocashSender = '+263164USD';

const EcocashParser _parser = EcocashParser();

/// One message read from the phone's SMS inbox.
///
/// Lives in memory only, between the inbox read and the end of parsing. It
/// is never stored, logged or sent anywhere.
class InboxMessage {
  const InboxMessage({
    required this.inboxId,
    required this.dateMillis,
    required this.sender,
    required this.body,
  });

  /// The inbox row's `_id`.
  final int inboxId;

  /// When the phone received the message, in milliseconds since 1970 (UTC).
  final int dateMillis;

  final String sender;

  /// The message text. Never put it in a log, an error or an exception.
  final String body;

  /// Shows the inbox id only, so printing a message by mistake leaks nothing.
  @override
  String toString() => 'InboxMessage(inboxId: $inboxId)';
}

/// What one capture run found. Counts, one reference and an inbox position;
/// no field holds message text, a name, a number or a skeleton.
///
/// `received` = `parsed` + `unknown` + `duplicates` + messages ignored
/// (not from an accepted sender).
class CaptureSummary {
  CaptureSummary({
    required this.received,
    required this.parsed,
    required this.unknown,
    required this.duplicates,
    required Map<SmsType, int> byType,
    this.lastReference,
    this.newestInboxId,
    this.newestDateMillis,
  }) : byType = Map.unmodifiable(byType);

  /// Messages in the batch.
  final int received;

  /// Known types, counting each reference once.
  final int parsed;

  /// From an accepted sender, but not recognised.
  final int unknown;

  /// A known reference seen again in the same batch.
  final int duplicates;

  /// Count per type seen, `unknown` included; totals `parsed` + `unknown`.
  final Map<SmsType, int> byType;

  /// The reference of the newest known message; null when there is none.
  final String? lastReference;

  /// The inbox position to save: the newest message in the batch, ignored
  /// ones included, so a skipped message is not read again. Null when the
  /// batch is empty.
  final int? newestInboxId;
  final int? newestDateMillis;

  /// For the method channel and the capture status. `by_type` is keyed by
  /// the types' wire names.
  Map<String, Object?> toMap() => {
        'received': received,
        'parsed': parsed,
        'unknown': unknown,
        'duplicates': duplicates,
        'by_type': <String, int>{
          for (final MapEntry(:key, :value) in byType.entries)
            key.wireName: value,
        },
        'last_reference': lastReference,
        'newest_inbox_id': newestInboxId,
        'newest_date_millis': newestDateMillis,
      };

  @override
  String toString() => 'CaptureSummary(${toMap()})';
}

/// Parses a batch of inbox messages and reports what it found.
///
/// Messages are taken oldest first (inbox date, then inbox id). A message
/// from [testSender], when given and not empty, is parsed as if sent by
/// EcoCash; this exists for debug builds only. Unknown messages are masked,
/// and the skeleton is thrown away for now.
///
/// Never throws: a message that breaks the parser counts as unknown.
CaptureSummary processInboxBatch(
  List<InboxMessage> batch, {
  String? testSender,
}) {
  final sorted = [...batch]..sort(_oldestFirst);
  final test = _normalised(testSender);

  var parsed = 0;
  var unknown = 0;
  var duplicates = 0;
  final byType = <SmsType, int>{};
  final seen = <String>{};
  String? lastReference;

  for (final message in sorted) {
    final sms = _parse(message, test);
    if (sms == null) continue; // ignored: received only

    final reference = sms.reference;
    if (sms.type == SmsType.unknown || reference == null) {
      unknown++;
      byType.update(SmsType.unknown, (n) => n + 1, ifAbsent: () => 1);
      _maskAndDiscard(message.body);
      continue;
    }

    lastReference = reference;
    if (!seen.add(reference)) {
      duplicates++;
      continue;
    }
    parsed++;
    byType.update(sms.type, (n) => n + 1, ifAbsent: () => 1);
  }

  final newest = sorted.isEmpty ? null : sorted.last;
  return CaptureSummary(
    received: sorted.length,
    parsed: parsed,
    unknown: unknown,
    duplicates: duplicates,
    byType: byType,
    lastReference: lastReference,
    newestInboxId: newest?.inboxId,
    newestDateMillis: newest?.dateMillis,
  );
}

int _oldestFirst(InboxMessage a, InboxMessage b) {
  final byDate = a.dateMillis.compareTo(b.dateMillis);
  return byDate != 0 ? byDate : a.inboxId.compareTo(b.inboxId);
}

/// Trimmed and in capitals; null when absent or empty.
String? _normalised(String? sender) {
  final value = sender?.trim().toUpperCase();
  return (value == null || value.isEmpty) ? null : value;
}

/// The parsed message, or null when it is not from an accepted sender.
ParsedSms? _parse(InboxMessage message, String? testSender) {
  final fromTest =
      testSender != null && _normalised(message.sender) == testSender;
  final sender = fromTest ? _ecocashSender : message.sender;
  if (!_parser.acceptsSender(sender)) return null;

  try {
    return switch (_parser.parse(sender: sender, body: message.body)) {
      SmsParsed(:final sms) => sms,
      SmsIgnored() => null,
    };
  } catch (_) {
    // The error is dropped unread: its text could quote the message.
    return ParsedSms(provider: _parser.id, type: SmsType.unknown);
  }
}

/// Masks an unknown message. Storing the skeleton comes with the
/// transaction store; for now it is thrown away.
void _maskAndDiscard(String body) {
  try {
    maskSkeleton(body);
  } catch (_) {
    // Never let masking break a capture run.
  }
}
