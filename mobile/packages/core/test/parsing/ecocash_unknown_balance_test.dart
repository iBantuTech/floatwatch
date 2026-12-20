// Which balance the parser keeps from a message it does not recognise: only
// one labelled "New balance" or "New wallet balance", in any case. Any other
// balance could be an old one, or another wallet's.
//
// Every message here is invented.

import 'package:floatwatch_core/src/parsing/ecocash/ecocash_parser.dart';
import 'package:floatwatch_core/src/parsing/parsed_sms.dart';
import 'package:floatwatch_core/src/parsing/sms_parse_result.dart';
import 'package:floatwatch_core/src/parsing/sms_type.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fixture_loader.dart';

/// [body] must be unknown, with every field null except the balance.
void _expectUnknown(String body, {required int? balanceCents}) {
  final result =
      const EcocashParser().parse(sender: '+263164USD', body: body);
  expect(result, isA<SmsParsed>());
  expect(
    (result as SmsParsed).sms,
    ParsedSms(
      provider: 'ecocash',
      type: SmsType.unknown,
      balanceCents: balanceCents,
    ),
  );
}

void main() {
  group('is kept from', () {
    const kept = {
      'New balance: USD 12.00': 1200,
      'New wallet balance: USD 12.00': 1200,
      'New Wallet Balance: USD 12.00': 1200,
      'NEW WALLET BALANCE: USD 1,012.00': 101200,
    };
    kept.forEach((label, cents) {
      test('"$label"', () {
        _expectUnknown('Notice. $label.', balanceCents: cents);
      });
    });

    test('a label split by line breaks or extra spaces', () {
      _expectUnknown(
        'Notice. New\nwallet\r\nbalance:  USD\t12.00',
        balanceCents: 1200,
      );
    });
  });

  group('is not kept from', () {
    const notKept = [
      'Old balance: USD 10.00',
      'Commission wallet balance: USD 5.00',
      'Balance: USD 7.00',
      'Renew balance: USD 7.00',
      'New balance: ZWG 12.00',
    ];
    for (final label in notKept) {
      test('"$label"', () {
        _expectUnknown('Notice. $label.', balanceCents: null);
      });
    }
  });

  group('with more than one balance', () {
    test('an old balance beside the new one is ignored', () {
      _expectUnknown(
        'Old balance: USD 10.00. New balance: USD 20.00.',
        balanceCents: 2000,
      );
    });

    test('two different new balances give none', () {
      _expectUnknown(
        'New balance: USD 10.00. New wallet balance: USD 20.00.',
        balanceCents: null,
      );
    });

    test('the same new balance twice is kept', () {
      _expectUnknown(
        'New balance: USD 10.00. New wallet balance: USD 10.00.',
        balanceCents: 1000,
      );
    });
  });

  // Written out here as well, so that a change to a fixture's `expect` cannot
  // hide a change to the rule.
  group('from a public fixture is unchanged:', () {
    const balances = {
      'unknown_01': null,
      'unknown_02': 85200,
      'unknown_03': 79700,
      'unknown_04': null,
    };
    final messages = {
      for (final file in loadFixtureFiles(publicFixturesDir))
        for (final fixture in file.fixtures)
          fixture['id']: fixture['sms'] as String,
    };
    balances.forEach((id, cents) {
      test(id, () {
        _expectUnknown(messages[id]!, balanceCents: cents);
      });
    });
  });
}
