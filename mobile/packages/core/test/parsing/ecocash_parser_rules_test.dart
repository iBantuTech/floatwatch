// The EcoCash parser's rules that the fixtures do not cover.
//
// Every message here is invented and uses only the reserved fake ranges,
// except where a test needs a number of the wrong shape.

import 'dart:math';

import 'package:floatwatch_core/src/parsing/ecocash/ecocash_parser.dart';
import 'package:floatwatch_core/src/parsing/parsed_sms.dart';
import 'package:floatwatch_core/src/parsing/sms_parse_result.dart';
import 'package:floatwatch_core/src/parsing/sms_type.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fixture_loader.dart';
import '../support/safe_label.dart';

const _sender = '+263164USD';
const _parser = EcocashParser();

const _cashInPresent = 'USD 30.00 Cash-In sent to TAFADZWA MOYO. '
    'COMM: USD 0.12. TXN ID:CI261118.1849.T1000001. New balance: USD 827.00';
const _cashOutLocal = 'Ecocash CashOut Confirmation: USD 50.00 transfered from '
    '700000201 - MAKANAKA DUBE was successful. '
    'Txn ID: CO261118.0905.T1000008. New wallet balance: USD 877.00.';
const _agentTransferReceived = 'EcoCash: Transfer Confirmation. USD 300.00 '
    'from 099901 - RUMBIDZAI MOYO. Approval Code: PP261118.0730.T1000014. '
    'New Wallet Balance: USD 812.50.';
const _agentTransferSent = 'USD 200.00 was sent to 099911 - KUDAKWASHE '
    'MAPFUMO. Approval Code: PP261118.1530.T1000017 '
    'New Wallet Balance:  USD 627.00';
const _commissionPayout = 'Commission disbursement is successful from your '
    'Commission wallet to MMONEY wallet for an Amount of USD 42.60 and '
    'Txn ID. CP261201.0600.T1000020.';

/// One valid message per known type.
const Map<SmsType, String> _valid = {
  SmsType.cashInPresent: _cashInPresent,
  SmsType.cashInRemote: 'Send Money to other Confirmation: Amount: USD 240.00. '
      'Sent: USD 232.08 to 700000101 - Nyasha Chikore. '
      'Approval Code: CI261118.1415.T1000005. New balance: USD 585.50.',
  SmsType.cashOutLocal: _cashOutLocal,
  SmsType.cashOutDiaspora: 'USD 200.00 Diaspora Funds cash-out from 700000301 '
      '- SIMBARASHE NCUBE is successful. Txn ID: CO261118.1005.T1000011. '
      'New wallet balance: USD 1,150.00.',
  SmsType.agentTransferReceived: _agentTransferReceived,
  SmsType.agentTransferSent: _agentTransferSent,
  SmsType.commissionPayout: _commissionPayout,
};

/// Parses [body] as an EcoCash message.
ParsedSms _parse(String body) {
  final result = _parser.parse(sender: _sender, body: body);
  expect(result, isA<SmsParsed>());
  return (result as SmsParsed).sms;
}

/// [body] must be unknown, with every field null except the balance.
void _expectUnknown(String body, {required int? balanceCents}) {
  expect(
    _parse(body),
    ParsedSms(
      provider: 'ecocash',
      type: SmsType.unknown,
      balanceCents: balanceCents,
    ),
  );
}

void main() {
  test('the messages in this file are valid before they are altered', () {
    _valid.forEach((type, body) {
      expect(_parse(body).type, type);
    });
  });

  group('sender', () {
    for (final sender in ['', 'EcoCash', '+263164ZWG', '+263164USDX']) {
      test('"$sender" is ignored, even with an EcoCash body', () {
        expect(_parser.acceptsSender(sender), isFalse);
        expect(
          _parser.parse(sender: sender, body: _cashInPresent),
          isA<SmsIgnored>(),
        );
      });
    }

    test('case and surrounding spaces do not matter', () {
      const sender = '  +263164usd ';
      expect(_parser.acceptsSender(sender), isTrue);
      expect(
        _parser.parse(sender: sender, body: _cashInPresent),
        isA<SmsParsed>(),
      );
    });
  });

  group('whitespace', () {
    const replacements = {
      'a line break': '\n',
      'a Windows line break': '\r\n',
      'a tab': '\t',
      'two spaces': '  ',
    };
    replacements.forEach((name, whitespace) {
      test('$name in place of each space changes nothing', () {
        for (final body in _valid.values) {
          expect(_parse(body.replaceAll(' ', whitespace)), _parse(body));
        }
      });
    });

    test('around the message changes nothing', () {
      expect(_parse(' \n$_cashInPresent\r\n '), _parse(_cashInPresent));
    });
  });

  test('the final full stop is optional on every type', () {
    _valid.forEach((type, body) {
      final without =
          body.endsWith('.') ? body.substring(0, body.length - 1) : body;
      expect(_parse(without).type, type);
      expect(_parse('$without.'), _parse(without));
    });
  });

  group('reference', () {
    String cashOutWith(String reference) =>
        _cashOutLocal.replaceFirst('CO261118.0905.T1000008', reference);

    const invalid = {
      'a prefix that disagrees with the wording': 'CI261118.0905.T1000008',
      'month 13': 'CO261318.0905.T1000008',
      'month 00': 'CO260018.0905.T1000008',
      'day 00': 'CO261100.0905.T1000008',
      '31 November': 'CO261131.0905.T1000008',
      '29 February outside a leap year': 'CO270229.0905.T1000008',
      'hour 24': 'CO261118.2400.T1000008',
      'minute 60': 'CO261118.0960.T1000008',
      'lower-case letters': 'co261118.0905.t1000008',
      'six digits after T': 'CO261118.0905.T100000',
    };
    invalid.forEach((why, reference) {
      test('$why makes the message unknown', () {
        _expectUnknown(cashOutWith(reference), balanceCents: 87700);
      });
    });

    test('29 February is valid in a leap year', () {
      expect(
        _parse(cashOutWith('CO280229.0905.T1000008')).referenceTime,
        DateTime.utc(2028, 2, 29, 7, 5),
      );
    });

    test('time is stored in UTC', () {
      final sms = _parse(_cashInPresent);
      expect(sms.referenceTime, DateTime.utc(2026, 11, 18, 16, 49));
      expect(sms.toMap()['reference_time'], '2026-11-18T16:49:00.000Z');
    });

    test('time just after midnight falls on the day before in UTC', () {
      final body = _commissionPayout.replaceFirst('.0600.', '.0008.');
      expect(_parse(body).referenceTime, DateTime.utc(2026, 11, 30, 22, 8));
    });
  });

  group('counterparty', () {
    test('a 10-digit customer number makes the message unknown', () {
      _expectUnknown(
        _cashOutLocal.replaceFirst('700000201', '7000002010'),
        balanceCents: 87700,
      );
    });

    test('a customer number not starting with 7 makes it unknown', () {
      _expectUnknown(
        _cashOutLocal.replaceFirst('700000201', '000000201'),
        balanceCents: 87700,
      );
    });

    test('a 5-digit agent code makes the message unknown', () {
      _expectUnknown(
        _agentTransferReceived.replaceFirst('099901', '99901'),
        balanceCents: 81250,
      );
      _expectUnknown(
        _agentTransferSent.replaceFirst('099911', '99911'),
        balanceCents: 62700,
      );
    });
  });

  group('unknown', () {
    test('present cash-in wording without COMM keeps its balance', () {
      _expectUnknown(
        _cashInPresent.replaceFirst(' COMM: USD 0.12.', ''),
        balanceCents: 82700,
      );
    });

    test('a ZWG message has no balance', () {
      _expectUnknown(
        _cashInPresent.replaceAll('USD', 'ZWG'),
        balanceCents: null,
      );
    });

    test('the balance label matches in any case', () {
      _expectUnknown('Notice. NEW BALANCE: usd 10.00', balanceCents: 1000);
    });

    test('two different balances give no balance', () {
      _expectUnknown(
        'New balance: USD 10.00. New balance: USD 20.00.',
        balanceCents: null,
      );
    });

    test('the same balance twice is read', () {
      _expectUnknown(
        'Balance: USD 10.00. New balance: USD 10.00.',
        balanceCents: 1000,
      );
    });

    for (final figure in ['1,04.00', '10.0', '10.005', '10.00.5', '10']) {
      test('a malformed balance "$figure" is not read', () {
        _expectUnknown('New balance: USD $figure', balanceCents: null);
      });
    }

    test('two messages stuck together are not read as one', () {
      for (final first in _valid.values) {
        for (final second in _valid.values) {
          expect(_parse('$first $second').type, SmsType.unknown);
        }
      }
    });
  });

  group('privacy', () {
    for (final file in loadFixtureFiles(publicFixturesDir)) {
      for (var i = 0; i < file.fixtures.length; i++) {
        final fixture = file.fixtures[i];
        final label = safeFixtureLabel(file.name, i, fixture['id']);
        test(label, () {
          _checkPrivacy(label, fixture['sms'] as String);
        });
      }
    }
  });

  group('never throws', () {
    final broken = {
      'empty': '',
      'only spaces': '   ',
      'only USD': 'USD',
      '10,000 letters': 'A' * 10000,
      '10,000 digits after USD': 'USD ${'1' * 10000}',
      'a 10,000-character name':
          _cashInPresent.replaceFirst('TAFADZWA', 'A. ' * 3333),
      'unicode': 'USD ３０.００ 💸 Cash-In sent to ÑANDÚ 中文 \u0000\u200B',
      'half a template': _cashOutLocal.substring(0, _cashOutLocal.length ~/ 2),
      'every number removed': _cashOutLocal.replaceAll(RegExp(r'\d'), ''),
    };
    broken.forEach((name, body) {
      test(name, () {
        _parse(body);
      });
    });

    test('1,000 random strings', () {
      final random = Random(42);
      final pieces = [
        for (final body in _valid.values) ...body.split(' '),
      ];
      for (var i = 0; i < 1000; i++) {
        final length = random.nextInt(60);
        // Half are random characters, half are shuffled template words, which
        // get further into the patterns.
        final body = i.isEven
            ? String.fromCharCodes(
                List.generate(length, (_) => random.nextInt(0x10000)),
              )
            : List.generate(
                length,
                (_) => pieces[random.nextInt(pieces.length)],
              ).join(' ');
        _parse(body);
      }
    });
  });
}

const Set<String> _modelKeys = {
  'provider',
  'type',
  'currency',
  'amount_cents',
  'net_sent_cents',
  'balance_cents',
  'commission_cents',
  'reference',
  'reference_time',
  'counterparty',
  'counterparty_agent_code',
};

final RegExp _nineDigits = RegExp(r'(?<!\d)\d{9}(?!\d)');

/// The text between `- ` or `sent to ` and the next full stop.
final RegExp _nameText = RegExp(r'(?:- |sent to )([^.]+)\.');
final RegExp _afterName = RegExp(r' (?:was|is) successful$');
final RegExp _word = RegExp(r'[A-Za-z]+');

/// Fails naming only the fixture and what leaked, never the leaked text.
void _checkPrivacy(String label, String body) {
  final sms = _parse(body);
  final map = sms.toMap();
  expect(map.keys.toSet(), _modelKeys, reason: label);

  for (final MapEntry(:key, :value) in map.entries) {
    if (_nineDigits.hasMatch('$value')) {
      fail('$label: "$key" holds a 9-digit number');
    }
  }

  final nameWords = [
    for (final m in _nameText.allMatches(body))
      for (final w in _word.allMatches(m[1]!.replaceFirst(_afterName, '')))
        w[0]!.toLowerCase(),
  ];
  // Guards the test itself: these types always carry a name.
  if (sms.type != SmsType.unknown &&
      sms.type != SmsType.commissionPayout &&
      nameWords.isEmpty) {
    fail('$label: the test found no name to look for');
  }
  final customerNumbers = _nineDigits.allMatches(body).map((m) => m[0]!);

  for (final output in ['$map', '$sms']) {
    final text = output.toLowerCase();
    if (nameWords.any(text.contains)) {
      fail('$label: the output holds part of a name');
    }
    if (customerNumbers.any(text.contains)) {
      fail('$label: the output holds a customer number');
    }
  }
}
