import '../money_text.dart';
import '../parsed_sms.dart';
import '../sms_parse_result.dart';
import '../sms_provider.dart';
import '../sms_type.dart';

/// Parses EcoCash USD agent-line messages.
///
/// Names and customer numbers are matched to confirm the format but never
/// captured, so they cannot reach the result.
class EcocashParser implements SmsProvider {
  const EcocashParser();

  static const String _acceptedSender = '+263164USD';

  @override
  String get id => 'ecocash';

  @override
  bool acceptsSender(String sender) =>
      sender.trim().toUpperCase() == _acceptedSender;

  @override
  SmsParseResult parse({required String sender, required String body}) {
    if (!acceptsSender(sender)) return const SmsIgnored();
    final text = body.replaceAll(_whitespace, ' ').trim();
    for (final format in _formats) {
      final match = format.pattern.firstMatch(text);
      if (match == null) continue;
      final sms = _read(format, match);
      if (sms != null) return SmsParsed(sms);
    }
    return SmsParsed(
      ParsedSms(
        provider: id,
        type: SmsType.unknown,
        balanceCents: _unknownBalance(text),
      ),
    );
  }

  /// Null when the wording matched but the reference is not valid for this
  /// type, or a figure is too large to hold.
  ParsedSms? _read(_Format format, RegExpMatch match) {
    String? group(String name) =>
        match.groupNames.contains(name) ? match.namedGroup(name) : null;

    final reference = group('reference')!;
    final referenceTime = _referenceTime(reference, format.prefix);
    if (referenceTime == null) return null;

    final cents = <String, int>{};
    for (final name in const ['amount', 'net', 'balance', 'commission']) {
      final figure = group(name);
      if (figure == null) continue; // this type does not show it
      final value = parseMoneyCents(figure);
      if (value == null) return null;
      cents[name] = value;
    }

    return ParsedSms(
      provider: id,
      type: format.type,
      currency: 'USD',
      amountCents: cents['amount'],
      netSentCents: cents['net'],
      balanceCents: cents['balance'],
      commissionCents: cents['commission'],
      reference: reference,
      referenceTime: referenceTime,
      counterparty: format.counterparty,
      counterpartyAgentCode: group('agentCode'),
    );
  }
}

/// One known message type and its exact wording.
class _Format {
  _Format(this.type, this.prefix, this.counterparty, String wording)
      : pattern = RegExp('^$wording\\.?\$', caseSensitive: false);

  final SmsType type;

  /// The two letters its reference must start with.
  final String prefix;

  final Counterparty counterparty;

  /// Matches the whole message, with an optional final full stop.
  final RegExp pattern;
}

final RegExp _whitespace = RegExp(r'\s+');

/// A name cannot hold a colon. Every label after a name has one, so two
/// messages stuck together are never read as a single message.
const String _name = '[^:]+?';
const String _customer = '7\\d{8} - $_name';
const String _agent = '(?<agentCode>\\d{6}) - $_name';
const String _reference = r'(?<reference>[A-Z]{2}\d{6}\.\d{4}\.T\d{7})';
const String _amount = 'USD (?<amount>$moneyPattern)';
const String _net = 'USD (?<net>$moneyPattern)';
const String _commission = 'USD (?<commission>$moneyPattern)';
const String _balance = 'USD (?<balance>$moneyPattern)';

/// The wordings, including EcoCash's own spelling ("transfered") and
/// punctuation.
final List<_Format> _formats = [
  _Format(
    SmsType.cashInPresent,
    'CI',
    Counterparty.customer,
    '$_amount Cash-In sent to $_name\\. COMM: $_commission\\. '
        'TXN ID:$_reference\\. New balance: $_balance',
  ),
  _Format(
    SmsType.cashInRemote,
    'CI',
    Counterparty.customer,
    'Send Money to other Confirmation: Amount: $_amount\\. '
        'Sent: $_net to $_customer\\. '
        'Approval Code: $_reference\\. New balance: $_balance',
  ),
  _Format(
    SmsType.cashOutLocal,
    'CO',
    Counterparty.customer,
    'Ecocash CashOut Confirmation: $_amount transfered from $_customer '
        'was successful\\. Txn ID: $_reference\\. '
        'New wallet balance: $_balance',
  ),
  _Format(
    SmsType.cashOutDiaspora,
    'CO',
    Counterparty.customer,
    '$_amount Diaspora Funds cash-out from $_customer is successful\\. '
        'Txn ID: $_reference\\. New wallet balance: $_balance',
  ),
  _Format(
    SmsType.agentTransferReceived,
    'PP',
    Counterparty.agent,
    'EcoCash: Transfer Confirmation\\. $_amount from $_agent\\. '
        'Approval Code: $_reference\\. New Wallet Balance: $_balance',
  ),
  _Format(
    SmsType.agentTransferSent,
    'PP',
    Counterparty.agent,
    // No full stop after the reference.
    '$_amount was sent to $_agent\\. '
        'Approval Code: $_reference New Wallet Balance: $_balance',
  ),
  _Format(
    SmsType.commissionPayout,
    'CP',
    Counterparty.none,
    'Commission disbursement is successful from your Commission wallet to '
        'MMONEY wallet for an Amount of $_amount and Txn ID\\. $_reference',
  ),
];

/// Case-sensitive, unlike the wordings: the reference identifies the
/// transaction, so it must have exactly one spelling.
final RegExp _referenceParts =
    RegExp(r'^([A-Z]{2})(\d{2})(\d{2})(\d{2})\.(\d{2})(\d{2})\.T\d{7}$');

/// Zimbabwe is UTC+2 all year, with no daylight saving.
const Duration _zimbabweOffset = Duration(hours: 2);

/// The date and time in [reference], in UTC. Null when its prefix is not
/// [prefix] or the date or time is not real.
DateTime? _referenceTime(String reference, String prefix) {
  final match = _referenceParts.firstMatch(reference);
  if (match == null || match[1] != prefix) return null;
  final year = 2000 + int.parse(match[2]!);
  final month = int.parse(match[3]!);
  final day = int.parse(match[4]!);
  final hour = int.parse(match[5]!);
  final minute = int.parse(match[6]!);

  // DateTime rolls impossible values over (31 November becomes 1 December),
  // so a date that comes back changed was not real.
  final local = DateTime.utc(year, month, day, hour, minute);
  final isReal = local.month == month &&
      local.day == day &&
      local.hour == hour &&
      local.minute == minute;
  return isReal ? local.subtract(_zimbabweOffset) : null;
}

/// A "New balance" or "New wallet balance" figure that is not cut out of a
/// longer, malformed number. Only the label is checked, so the figure could
/// still belong to another wallet.
final RegExp _newBalance = RegExp(
  '\\bnew (?:wallet )?balance: USD ($moneyPattern)(?![.,]?\\d)',
  caseSensitive: false,
);

/// The balance in an unrecognised message. Null when there is none, or when
/// the figures differ, because the parser cannot tell which is the float.
int? _unknownBalance(String text) {
  final figures = {
    for (final match in _newBalance.allMatches(text))
      parseMoneyCents(match[1]!),
  };
  return figures.length == 1 ? figures.single : null;
}
