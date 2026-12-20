// Proves that a masked skeleton never holds a name, a real digit or a word
// that is not on the allowlist.
//
// Every message written here is invented. Fixture failures name only the
// fixture's safe label, never any text, because private fixtures are masked
// real messages.

import 'dart:math';

import 'package:floatwatch_core/src/masking/skeleton_allowlist.dart';
import 'package:floatwatch_core/src/masking/sms_skeleton.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fixture_loader.dart';
import '../support/safe_label.dart';

/// Approved by the owner on 19 December 2026.
const Map<String, String> _approved = {
  'cash_in_present_01': 'USD 99.99 Cash-In sent to W W. COMM: USD 9.99. '
      'TXN ID:CI999999.9999.T9999999. New balance: USD 999.99',
  'cash_out_local_01': 'Ecocash CashOut Confirmation: USD 99.99 transfered '
      'from 999999999 - W W was successful. Txn ID: CO999999.9999.T9999999. '
      'New wallet balance: USD 999.99.',
  'commission_payout_01': 'Commission disbursement is successful from your '
      'Commission wallet to MMONEY wallet for an Amount of USD 99.99 and '
      'Txn ID. CP999999.9999.T9999999.',
};

/// Types whose messages carry no name.
const Set<String> _typesWithoutName = {'commission_payout', 'unknown'};

void main() {
  final publicFiles = loadFixtureFiles(publicFixturesDir);
  final publicMessages = {
    for (final file in publicFiles)
      for (final fixture in file.fixtures)
        fixture['id'] as String: fixture['sms'] as String,
  };

  group('approved skeletons', () {
    _approved.forEach((id, skeleton) {
      test(id, () {
        expect(maskSkeleton(publicMessages[id]!), skeleton);
      });
    });
  });

  group('public fixtures', () {
    test('are found', () {
      expect(publicMessages, isNotEmpty);
    });
    _testEveryFixture(publicFiles);
  });

  group(
    'private fixtures (owner\'s masked samples)',
    () {
      if (privateFixturesPresent) {
        _testEveryFixture(loadFixtureFiles(privateFixturesDir));
      } else {
        test('give safe skeletons', () {});
      }
    },
    skip: privateFixturesPresent
        ? false
        : 'no private fixtures: $ecocashUsdFixturesPath/private is absent '
            '(normal on a fresh clone)',
  );

  group('names', () {
    test('that are English words are masked', () {
      expect(
        maskSkeleton('Gift Blessing Never sent to Precious Moyo'),
        'W W W sent to W W',
      );
    });

    test('given as an initial are masked', () {
      expect(maskSkeleton('sent to A MOYO.'), 'sent to W W.');
    });

    test('with a hyphen or an apostrophe are masked part by part', () {
      expect(maskSkeleton("Rudo-Chipo N'Dlovu"), "W-W W'W");
    });
  });

  group('reference', () {
    test('keeps its two prefix letters, even an unknown prefix', () {
      expect(
        maskSkeleton('Ref RV261118.1849.T1000001.'),
        'Ref RV999999.9999.T9999999.',
      );
    });

    const notReferences = {
      'letters touching the front': (
        'MOYO261118.1849.T1000001',
        'W999999.9999.W9999999',
      ),
      'a digit touching the front': (
        '7CI261118.1849.T1000001',
        '9W999999.9999.W9999999',
      ),
      'letters touching the end': (
        'CI261118.1849.T1000001MOYO',
        'W999999.9999.W9999999W',
      ),
      'a digit touching the end': (
        'CI261118.1849.T10000012',
        'W999999.9999.W99999999',
      ),
      'lower-case letters': (
        'ci261118.1849.t1000001',
        'W999999.9999.W9999999',
      ),
    };
    notReferences.forEach((why, example) {
      test('with $why loses its letters', () {
        final (input, skeleton) = example;
        expect(maskSkeleton(input), skeleton);
      });
    });
  });

  group('characters', () {
    const examples = {
      'a thousands separator is kept': ('USD 1,040.00', 'USD 9,999.99'),
      'a word keeps the case it was written in': (
        'TXN Txn txn',
        'TXN Txn txn',
      ),
      'an accented letter is part of the word': ('Tafadzw\u00E1', 'W'),
      'a separate accent mark is part of the word': ('Tafadzwa\u0301', 'W'),
      'an allowed word with an accent mark is masked': ('In\u0301', 'W'),
      'letters of other alphabets are masked': ('中文 Мойо', 'W W'),
      'digits of other alphabets become 9': ('３０.００ \u0663', '99.99 9'),
      'an emoji becomes ?': ('paid 💸', 'paid ?'),
      'allowed punctuation is kept': (
        '. , : ; - / ( ) + % & \' "',
        '. , : ; - / ( ) + % & \' "',
      ),
      'any other symbol becomes ?': ('@#*=_[]\u200B\u0000', '?????????'),
    };
    examples.forEach((why, example) {
      test(why, () {
        final (input, skeleton) = example;
        expect(maskSkeleton(input), skeleton);
      });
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
        for (final message in publicMessages.values) {
          expect(
            maskSkeleton(message.replaceAll(' ', whitespace)),
            maskSkeleton(message),
          );
        }
      });
    });

    test('around the message is removed', () {
      expect(maskSkeleton(' \n paid \r\n'), 'paid');
    });
  });

  group('length', () {
    test('a 10,000-character message is cut', () {
      final message = 'Moyo ' * 2000;
      expect(message.length, 10000);
      final skeleton = maskSkeleton(message);
      expect(skeleton, '${'W ' * 250}[cut]');
      expect(skeleton.length, 505);
    });

    test('exactly 500 characters is not cut, 501 is', () {
      expect(maskSkeleton('1' * 500), '9' * 500);
      expect(maskSkeleton('1' * 501), '${'9' * 500}[cut]');
    });

    test('the cut never leaves part of a word', () {
      expect(
        maskSkeleton('successful ' * 100),
        '${'successful ' * 45}[cut]',
      );
    });

    test('the cut never leaves part of a reference', () {
      expect(
        maskSkeleton('CI261118.1849.T1000001 ' * 100),
        '${'CI999999.9999.T9999999 ' * 21}[cut]',
      );
    });

    test('a long name is masked before the cut, so no piece of it stays', () {
      final skeleton = maskSkeleton('${'1' * 498}Anesu');
      expect(skeleton, '${'9' * 498}W');
    });
  });

  test('the same message always gives the same skeleton', () {
    for (final message in publicMessages.values) {
      expect(maskSkeleton(message), maskSkeleton(message));
    }
  });

  group('never throws, and stays safe', () {
    final cashIn = publicMessages['cash_in_present_01']!;
    final cashOut = publicMessages['cash_out_local_01']!;
    final broken = {
      'empty': '',
      'only spaces': '   ',
      'only USD': 'USD',
      '10,000 letters': 'A' * 10000,
      '10,000 digits after USD': 'USD ${'1' * 10000}',
      'a 10,000-character name':
          cashIn.replaceFirst('TAFADZWA', 'A. ' * 3333),
      'unicode': 'USD ３０.００ 💸 Cash-In sent to ÑANDÚ 中文 \u0000\u200B',
      'half a template': cashOut.substring(0, cashOut.length ~/ 2),
      'every number removed': cashOut.replaceAll(RegExp(r'\d'), ''),
    };
    broken.forEach((name, message) {
      test(name, () {
        expect(_problems(maskSkeleton(message)), isEmpty);
      });
    });

    test('1,000 random strings', () {
      final random = Random(7);
      final pieces = [
        for (final message in publicMessages.values) ...message.split(' '),
      ];
      for (var i = 0; i < 1000; i++) {
        final length = random.nextInt(60);
        // Half are random characters, half are shuffled template words.
        final message = i.isEven
            ? String.fromCharCodes(
                List.generate(length, (_) => random.nextInt(0x10000)),
              )
            : List.generate(
                length,
                (_) => pieces[random.nextInt(pieces.length)],
              ).join(' ');
        expect(_problems(maskSkeleton(message)), isEmpty, reason: 'string $i');
      }
    });
  });
}

void _testEveryFixture(List<FixtureFile> files) {
  for (final file in files) {
    if (file.error != null) {
      test(file.name, () => fail('${file.name}: could not be read'));
      continue;
    }
    final entries = file.entries;
    for (var i = 0; i < entries.length; i++) {
      final entry = entries[i];
      final fixture =
          entry is Map<String, Object?> ? entry : const <String, Object?>{};
      final label = safeFixtureLabel(file.name, i, fixture['id']);
      test(label, () => _checkFixture(label, fixture));
    }
  }
}

/// The text between `- ` or `sent to ` and the next full stop.
final RegExp _nameText = RegExp(r'(?:- |sent to )([^.]+)\.');
final RegExp _afterName = RegExp(r'\s(?:was|is)\s+successful$');
final RegExp _word = RegExp(r'\p{L}+', unicode: true);

void _checkFixture(String label, Map<String, Object?> fixture) {
  final message = fixture['sms'];
  final expected = fixture['expect'];
  if (message is! String || expected is! Map<String, Object?>) {
    fail('$label: not a well-formed fixture');
  }

  final String skeleton;
  try {
    skeleton = maskSkeleton(message);
  } catch (e) {
    // The exception's own text could quote the message.
    fail('$label: maskSkeleton threw ${e.runtimeType}');
  }

  final problems = _problems(skeleton);
  if (problems.isNotEmpty) fail('$label: ${problems.join(', ')}');

  final nameWords = {
    for (final m in _nameText.allMatches(message))
      for (final w in _word.allMatches(m[1]!.replaceFirst(_afterName, '')))
        w[0]!.toLowerCase(),
  };
  // Guards the test itself: the other types always carry a name.
  if (nameWords.isEmpty && !_typesWithoutName.contains(expected['type'])) {
    fail('$label: the test found no name to look for');
  }

  // Whole words, so a short name is not "found" inside an allowed word. An
  // initial W looks the same as the mask, so it cannot be checked.
  final skeletonWords = {
    for (final w in _word.allMatches(skeleton)) w[0]!.toLowerCase(),
  };
  if (nameWords.difference({'w'}).any(skeletonWords.contains)) {
    fail('$label: the skeleton holds part of a name');
  }
}

/// A masked reference. Only its two prefix letters come from the message.
final RegExp _maskedReference =
    RegExp(r'(?<![A-Za-z9])[A-Z]{2}999999\.9999\.T9999999(?![A-Za-z9])');
final RegExp _allowedCharacters = RegExp(r'''^[A-Za-z9 .,:;\-/()+%&'"?]*$''');

const String _cutMark = '[cut]';

/// What is unsafe about [skeleton], without quoting it. Empty when it is
/// safe.
List<String> _problems(String skeleton) {
  final text = skeleton.endsWith(_cutMark)
      ? skeleton.substring(0, skeleton.length - _cutMark.length)
      : skeleton;
  final words = _word
      .allMatches(text.replaceAll(_maskedReference, ''))
      .map((m) => m[0]!);
  return [
    if (text.length > 500) 'longer than 500 characters',
    if (!_allowedCharacters.hasMatch(text)) 'a character that is not allowed',
    if (words.any((w) => w != 'W' && !isAllowedInSkeleton(w)))
      'a word that is not on the allowlist',
  ];
}
