import 'sms_type.dart';

/// What the parser keeps from one SMS.
///
/// There is deliberately no field for the message text, a name or a customer
/// number. Money is whole cents.
class ParsedSms {
  const ParsedSms({
    required this.provider,
    required this.type,
    this.currency,
    this.amountCents,
    this.netSentCents,
    this.balanceCents,
    this.commissionCents,
    this.reference,
    this.referenceTime,
    this.counterparty,
    this.counterpartyAgentCode,
  });

  /// The provider's id, for example `ecocash`.
  final String provider;

  final SmsType type;

  /// `USD`; null for unknown.
  final String? currency;

  /// The amount that moves the float; null for unknown.
  final int? amountCents;

  /// Remote cash-in only: what the recipient receives. The float moves by
  /// [amountCents], not by this.
  final int? netSentCents;

  /// The float after the transaction. Null for a commission payout, which
  /// shows none.
  ///
  /// On an unknown message this is unverified: it was labelled "New balance"
  /// or "New wallet balance", but the rest of the wording was not recognised,
  /// so it could be another wallet's. Do not treat it as the current float
  /// without checking it.
  final int? balanceCents;

  /// Present cash-in only.
  final int? commissionCents;

  /// The transaction reference, for example `CI261118.1849.T1000001`; null
  /// for unknown.
  final String? reference;

  /// The date and time in [reference], in UTC; null for unknown.
  final DateTime? referenceTime;

  /// Null for unknown: the parser cannot tell who the other side is.
  final Counterparty? counterparty;

  /// Agent transfers only: six digits, kept as text because it can start
  /// with 0.
  final String? counterpartyAgentCode;

  /// Every field, with the key names the fixtures use. Enums become their
  /// wire names and [referenceTime] becomes ISO 8601 text.
  Map<String, Object?> toMap() => {
        'provider': provider,
        'type': type.wireName,
        'currency': currency,
        'amount_cents': amountCents,
        'net_sent_cents': netSentCents,
        'balance_cents': balanceCents,
        'commission_cents': commissionCents,
        'reference': reference,
        'reference_time': referenceTime?.toIso8601String(),
        'counterparty': counterparty?.wireName,
        'counterparty_agent_code': counterpartyAgentCode,
      };

  /// For debugging on a developer's machine only. It contains amounts and the
  /// agent code, so never put it in a log, an alert or an error report.
  @override
  String toString() => 'ParsedSms(${toMap()})';

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ParsedSms &&
          other.provider == provider &&
          other.type == type &&
          other.currency == currency &&
          other.amountCents == amountCents &&
          other.netSentCents == netSentCents &&
          other.balanceCents == balanceCents &&
          other.commissionCents == commissionCents &&
          other.reference == reference &&
          other.referenceTime == referenceTime &&
          other.counterparty == counterparty &&
          other.counterpartyAgentCode == counterpartyAgentCode;

  @override
  int get hashCode => Object.hash(
        provider,
        type,
        currency,
        amountCents,
        netSentCents,
        balanceCents,
        commissionCents,
        reference,
        referenceTime,
        counterparty,
        counterpartyAgentCode,
      );
}
