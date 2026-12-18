import 'parsed_sms.dart';

/// What a provider's parser answers for one SMS: [SmsIgnored] or [SmsParsed].
sealed class SmsParseResult {
  const SmsParseResult();
}

/// The SMS is not from this provider's sender. Carries nothing, so no trace
/// of a personal message is kept.
final class SmsIgnored extends SmsParseResult {
  const SmsIgnored();
}

/// The SMS is from the provider. [sms] has type `unknown` when the message
/// was not recognised.
final class SmsParsed extends SmsParseResult {
  const SmsParsed(this.sms);

  final ParsedSms sms;
}
