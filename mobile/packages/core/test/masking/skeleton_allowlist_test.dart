// Guards the list of words a masked skeleton may keep.
//
// Many Zimbabwean given names are English words, so a word on this list could
// let a name through. Never remove a name from the guard list to make a new
// word pass: leave the word off the allowlist instead.

import 'package:floatwatch_core/src/masking/skeleton_allowlist.dart';
import 'package:flutter_test/flutter_test.dart';

/// Common given names, in lower case.
const Set<String> _givenNames = {
  'gift', 'blessing', 'precious', 'faith', 'hope', 'grace', 'patience', //
  'memory', 'charity', 'mercy', 'talent', 'trust', 'knowledge', 'prosper',
  'fortunate', 'privilege', 'innocent', 'beauty', 'brilliant', 'clever',
  'delight', 'rejoice', 'pride', 'lucky', 'success', 'never', 'last', 'ever',
  'given', 'welcome', 'wish', 'lovemore', 'givemore', 'learnmore', 'godknows',
  'nomatter', 'tinashe', 'tendai', 'farai', 'rudo', 'chipo',
};

/// The fixed wording of the seven known message types, without any values.
const List<String> _templateWordings = [
  'USD Cash-In sent to COMM: USD TXN ID: New balance: USD',
  'Send Money to other Confirmation: Amount: USD Sent: USD to '
      'Approval Code: New balance: USD',
  'Ecocash CashOut Confirmation: USD transfered from was successful '
      'Txn ID: New wallet balance: USD',
  'USD Diaspora Funds cash-out from is successful Txn ID: '
      'New wallet balance: USD',
  'EcoCash: Transfer Confirmation. USD from Approval Code: '
      'New Wallet Balance: USD',
  'USD was sent to Approval Code: New Wallet Balance: USD',
  'Commission disbursement is successful from your Commission wallet to '
      'MMONEY wallet for an Amount of USD and Txn ID.',
];

final RegExp _lettersOnly = RegExp(r'^[A-Za-z]+$');
final RegExp _word = RegExp(r'[A-Za-z]+');

void main() {
  test('no allowed word is also a given name', () {
    final names = [
      for (final word in skeletonAllowlist)
        if (_givenNames.contains(word.toLowerCase())) word,
    ];
    expect(names, isEmpty);
  });

  test('every entry is one word of plain letters', () {
    final malformed = [
      for (final word in skeletonAllowlist)
        if (!_lettersOnly.hasMatch(word)) word,
    ];
    expect(malformed, isEmpty);
  });

  test('no entry is a single letter, which could be an initial', () {
    expect(skeletonAllowlist.where((word) => word.length == 1), isEmpty);
  });

  test('no entry appears twice, ignoring case', () {
    final seen = <String>{};
    final repeated = [
      for (final word in skeletonAllowlist)
        if (!seen.add(word.toLowerCase())) word,
    ];
    expect(repeated, isEmpty);
  });

  test('every word of the seven known wordings is allowed', () {
    final missing = {
      for (final wording in _templateWordings)
        for (final match in _word.allMatches(wording))
          if (!isAllowedInSkeleton(match[0]!)) match[0]!,
    };
    expect(missing, isEmpty);
  });

  test('matching ignores case', () {
    for (final word in ['balance', 'BALANCE', 'Balance', 'ecoCASH']) {
      expect(isAllowedInSkeleton(word), isTrue, reason: word);
    }
  });

  test('only a whole word matches', () {
    for (final word in ['', 'a', 'balances', 'bal', 'Moyo']) {
      expect(isAllowedInSkeleton(word), isFalse, reason: word);
    }
  });
}
