// What counts as a pairing code, checked on the phone before any call to the
// server. Every code here is invented.
//
// Special characters are written as \u escapes, so they can be seen here.

import 'package:agent/pairing/pairing_code.dart';
import 'package:flutter_test/flutter_test.dart';

/// An invented code: 32 characters, with every hex digit in it.
const String _code = '0123456789abcdeffedcba9876543210';

/// [_code] in groups of four, joined by [separator].
String _grouped(String separator) => [
      for (var i = 0; i < _code.length; i += 4) _code.substring(i, i + 4),
    ].join(separator);

void main() {
  test('the invented code has 32 characters', () {
    expect(_code, hasLength(32));
  });

  group('accepted', () {
    final accepted = <String, String>{
      'a plain code': _code,
      'capitals': _code.toUpperCase(),
      'mixed case': _code.replaceAll('a', 'A').replaceAll('f', 'F'),
      'spaces between groups': _grouped(' '),
      'two spaces between groups': _grouped('  '),
      'dashes between groups': _grouped('-'),
      'a space and a dash between groups': _grouped(' - '),
      'spaces and a line break around it': '  $_code \r\n',
      'a line break inside': _grouped('\n'),
      'tabs inside': _grouped('\t'),
      'no-break spaces inside': _grouped('\u00A0'),
      'Unicode hyphens inside': _grouped('\u2010'),
      'no-break hyphens inside': _grouped('\u2011'),
      'en dashes inside': _grouped('\u2013'),
      'em dashes inside': _grouped('\u2014'),
      'minus signs inside': _grouped('\u2212'),
      'capitals, spaces and dashes together': ' ${_grouped('- ').toUpperCase()} ',
    };
    accepted.forEach((name, text) {
      test(name, () => expect(normalisePairingCode(text), _code));
    });
  });

  group('refused', () {
    final refused = <String, String>{
      'empty text': '',
      'only spaces': '   ',
      'only dashes': '----',
      '31 characters': _code.substring(1),
      '33 characters': '${_code}0',
      '31 characters and a space': '${_code.substring(1)} ',
      'two codes': '$_code $_code',
      'the letter g': 'g${_code.substring(1)}',
      'the letter O in place of 0': 'O${_code.substring(1)}',
      'the letter l in place of 1': _code.replaceFirst('1', 'l'),
      'a full stop': '.${_code.substring(1)}',
      'an underscore': '_${_code.substring(1)}',
      'a word before the code': 'code $_code',
      'a label before the code': 'Code: $_code',
      'a full stop after the code': '$_code.',
      'quotes around the code': '"$_code"',
      'Arabic digits': _code.replaceAll('0', '\u0660'),
      'full-width digits': _code.replaceAll('0', '\uFF10'),
      'a Cyrillic letter that looks like a': _code.replaceAll('a', '\u0430'),
      'an emoji': '\u{1F600}${_code.substring(2)}',
    };
    refused.forEach((name, text) {
      test(name, () => expect(normalisePairingCode(text), isNull));
    });
  });

  test('a very long text is refused', () {
    expect(normalisePairingCode('a' * 100000), isNull);
  });

  test('normalising twice gives the same code', () {
    final once = normalisePairingCode(' ${_grouped('-').toUpperCase()} ');
    expect(once, _code);
    expect(normalisePairingCode(once!), once);
  });
}
