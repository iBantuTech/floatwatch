import 'sms_parse_result.dart';

/// One mobile-money provider whose SMS messages can be parsed.
abstract interface class SmsProvider {
  /// Short fixed name, for example `ecocash`. Stored with every result.
  String get id;

  /// True when messages from [sender] belong to this provider.
  bool acceptsSender(String sender);

  /// Parses one SMS.
  ///
  /// Every implementation must:
  /// - return [SmsIgnored] when [acceptsSender] is false for [sender];
  /// - return an `unknown` result for a message it does not recognise, rather
  ///   than guess;
  /// - never throw, whatever the input;
  /// - never keep, log or return [body], a name or a customer number.
  SmsParseResult parse({required String sender, required String body});
}
