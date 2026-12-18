/// What kind of message an SMS is.
///
/// [wireName] is the fixed spelling used in fixtures and in
/// `ParsedSms.toMap()`. Renaming a Dart value must not change its wire name.
enum SmsType {
  /// Customer at the counter hands over cash and receives e-money.
  cashInPresent('cash_in_present'),

  /// Cash taken at the counter, e-money sent to someone elsewhere.
  cashInRemote('cash_in_remote'),

  /// Customer withdraws cash.
  cashOutLocal('cash_out_local'),

  /// Customer withdraws money received from abroad (Diaspora Funds).
  cashOutDiaspora('cash_out_diaspora'),

  /// Float received from another agent. Cannot be told apart from a float
  /// purchase.
  agentTransferReceived('agent_transfer_received'),

  /// Float sent to another agent.
  agentTransferSent('agent_transfer_sent'),

  /// EcoCash pays the line its commission. Shows no balance.
  commissionPayout('commission_payout'),

  /// From the provider, but not a message the parser recognises.
  unknown('unknown');

  const SmsType(this.wireName);

  final String wireName;

  /// The type spelled [wireName], or null when there is none. It never falls
  /// back to [unknown], so a misspelling cannot pass as a real type.
  static SmsType? fromWireName(String wireName) {
    for (final type in values) {
      if (type.wireName == wireName) return type;
    }
    return null;
  }
}

/// Who is on the other side of a transaction. Only the kind is kept, never a
/// name or a customer number.
enum Counterparty {
  customer('customer'),
  agent('agent'),

  /// There is no other side (commission payout). This is not the same as "not
  /// known", which is a null counterparty on an unknown message.
  none('none');

  const Counterparty(this.wireName);

  final String wireName;

  /// The counterparty spelled [wireName], or null when there is none.
  static Counterparty? fromWireName(String wireName) {
    for (final counterparty in values) {
      if (counterparty.wireName == wireName) return counterparty;
    }
    return null;
  }
}
