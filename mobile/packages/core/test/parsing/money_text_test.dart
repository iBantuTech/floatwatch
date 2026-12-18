import 'package:floatwatch_core/src/parsing/money_text.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('parseMoneyCents accepts', () {
    const accepted = {
      '0.00': 0,
      '0.02': 2,
      '30.00': 3000,
      '1040.00': 104000,
      '1,040.00': 104000,
      '1,200,000.00': 120000000,
    };
    accepted.forEach((text, cents) {
      test('"$text" as $cents', () {
        expect(parseMoneyCents(text), cents);
      });
    });
  });

  group('parseMoneyCents rejects', () {
    const rejected = {
      'empty text': '',
      'letters': 'abc',
      'no cents': '10',
      'one decimal': '10.0',
      'three decimals': '10.005',
      'no whole part': '.50',
      'a short group after a comma': '1,04.00',
      'a missing comma': '1040,000.00',
      'a leading comma': ',100.00',
      'a minus sign': '-5.00',
      'a currency': 'USD 5.00',
      'spaces around it': ' 5.00 ',
      'a line break after it': '5.00\n',
      'a number too large for an int': '99999999999999999999.00',
    };
    rejected.forEach((why, text) {
      test(why, () {
        expect(parseMoneyCents(text), isNull);
      });
    });
  });
}
