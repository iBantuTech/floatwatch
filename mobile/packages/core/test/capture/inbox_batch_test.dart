// The inbox batch processor: what one capture run reports.
//
// Every message here is an invented public fixture or an invented string. The
// test sender is in the reserved fake range. Failures show counts, inbox ids
// and the names of what went wrong, never message text.

import 'package:floatwatch_core/src/capture/inbox_batch.dart';
import 'package:floatwatch_core/src/parsing/sms_type.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fixture_loader.dart';

const _ecocash = '+263164USD';

/// Stands in for the owner's second phone. Invented, in the fake range.
const _testSender = '+263700000900';

/// Another invented number, never accepted.
const _stranger = '+263700000901';

/// An arbitrary inbox time (November 2026), in milliseconds.
const _baseDate = 1795000000000;

/// Every public fixture, the sequence's included.
final List<Map<String, Object?>> _fixtures = [
  for (final file in loadFixtureFiles(publicFixturesDir)) ...file.fixtures,
];

Map<String, Object?> _fixture(String id) =>
    _fixtures.firstWhere((f) => f['id'] == id);

String _body(String id) => _fixture(id)['sms'] as String;

String _reference(String id) =>
    (_fixture(id)['expect'] as Map<String, Object?>)['reference'] as String;

InboxMessage _message(
  int inboxId,
  String body, {
  int? dateMillis,
  String sender = _ecocash,
}) =>
    InboxMessage(
      inboxId: inboxId,
      dateMillis: dateMillis ?? _baseDate + inboxId * 1000,
      sender: sender,
      body: body,
    );

/// Every public fixture as one batch, in file order.
List<InboxMessage> _allFixturesBatch() => [
      for (var i = 0; i < _fixtures.length; i++)
        _message(i + 1, _fixtures[i]['sms'] as String),
    ];

const Set<String> _summaryKeys = {
  'received',
  'parsed',
  'unknown',
  'duplicates',
  'by_type',
  'last_reference',
  'newest_inbox_id',
  'newest_date_millis',
};

final RegExp _nineDigits = RegExp(r'(?<!\d)\d{9}(?!\d)');

/// The text between `- ` or `sent to ` and the next full stop: where the
/// templates put a name. The same rule as the parser's privacy test.
final RegExp _nameText = RegExp(r'(?:- |sent to )([^.]+)\.');
final RegExp _afterName = RegExp(r' (?:was|is) successful$');
final RegExp _word = RegExp(r'[A-Za-z]+');

/// Bodies that once tried to break the parser (Task 2), all from EcoCash.
final Map<String, String> _broken = {
  'empty': '',
  'only spaces': '   ',
  'only USD': 'USD',
  '10,000 letters': 'A' * 10000,
  '10,000 digits after USD': 'USD ${'1' * 10000}',
  'a 10,000-character name':
      _body('cash_in_present_01').replaceFirst('TAFADZWA', 'A. ' * 3333),
  'unicode': 'USD ３０.００ 💸 Cash-In sent to ÑANDÚ 中文 \u0000\u200B',
  'half a template': _body('cash_in_present_01')
      .substring(0, _body('cash_in_present_01').length ~/ 2),
  'every number removed':
      _body('cash_in_present_01').replaceAll(RegExp(r'\d'), ''),
};

void main() {
  test('the public fixtures are found', () {
    expect(_fixtures, isNotEmpty);
  });

  group('every public fixture in one batch', () {
    test('gives the right counts by type', () {
      final expected = <SmsType, int>{};
      for (final fixture in _fixtures) {
        final wire = (fixture['expect'] as Map<String, Object?>)['type'];
        final type = SmsType.fromWireName(wire as String)!;
        expected[type] = (expected[type] ?? 0) + 1;
      }
      // Guards the test itself: a batch with no unknown would prove less.
      expect(expected[SmsType.unknown], isNotNull);

      final summary = processInboxBatch(_allFixturesBatch());
      expect(summary.byType, expected);
      expect(summary.unknown, expected[SmsType.unknown]);
    });

    test('parsed + unknown equals the number of EcoCash messages', () {
      final summary = processInboxBatch(_allFixturesBatch());
      expect(summary.received, _fixtures.length);
      expect(summary.parsed + summary.unknown, _fixtures.length);
      expect(summary.duplicates, 0);
      final byTypeTotal = summary.byType.values.fold(0, (a, b) => a + b);
      expect(byTypeTotal, summary.parsed + summary.unknown);
    });
  });

  group('senders', () {
    test('a message from another sender is counted as received only', () {
      final summary = processInboxBatch([
        _message(1, _body('cash_in_present_01'), sender: _stranger),
      ]);
      expect(summary.received, 1);
      expect(summary.parsed, 0);
      expect(summary.unknown, 0);
      expect(summary.duplicates, 0);
      expect(summary.byType, isEmpty);
      expect(summary.lastReference, isNull);
    });

    test('an ignored message still moves the inbox position', () {
      final summary = processInboxBatch([
        _message(1, _body('cash_in_present_01'), sender: _stranger),
      ]);
      expect(summary.newestInboxId, 1);
      expect(summary.newestDateMillis, _baseDate + 1000);
    });

    test('with testSender set, its message parses as EcoCash', () {
      final summary = processInboxBatch(
        [_message(1, _body('cash_in_present_01'), sender: _testSender)],
        testSender: _testSender,
      );
      expect(summary.parsed, 1);
      expect(summary.byType, {SmsType.cashInPresent: 1});
      expect(summary.lastReference, _reference('cash_in_present_01'));
    });

    test('the test sender matches trimmed and in any case', () {
      final summary = processInboxBatch(
        [_message(1, _body('cash_in_present_01'), sender: ' $_testSender ')],
        testSender: _testSender,
      );
      expect(summary.parsed, 1);
    });

    test('without testSender, the same message is ignored', () {
      final summary = processInboxBatch([
        _message(1, _body('cash_in_present_01'), sender: _testSender),
      ]);
      expect(summary.received, 1);
      expect(summary.parsed, 0);
      expect(summary.byType, isEmpty);
    });

    test('an empty testSender accepts nothing extra', () {
      final summary = processInboxBatch(
        [
          _message(1, _body('cash_in_present_01'), sender: _testSender),
          _message(2, _body('cash_in_present_02'), sender: ''),
        ],
        testSender: '',
      );
      expect(summary.received, 2);
      expect(summary.parsed, 0);
      expect(summary.unknown, 0);
    });

    test('with testSender set, EcoCash is still accepted', () {
      final summary = processInboxBatch(
        [_message(1, _body('cash_in_present_01'))],
        testSender: _testSender,
      );
      expect(summary.parsed, 1);
    });

    test('with testSender set, another sender is still ignored', () {
      final summary = processInboxBatch(
        [_message(1, _body('cash_in_present_01'), sender: _stranger)],
        testSender: _testSender,
      );
      expect(summary.parsed, 0);
      expect(summary.byType, isEmpty);
    });
  });

  group('order', () {
    test('out-of-order input gives the newest position and reference', () {
      final summary = processInboxBatch([
        _message(3, _body('cash_in_present_02')),
        _message(1, _body('cash_in_present_01')),
        _message(4, _body('unknown_01')),
        _message(2, _body('cash_in_present_03')),
      ]);
      expect(summary.newestInboxId, 4);
      expect(summary.newestDateMillis, _baseDate + 4000);
      // The newest message is unknown and has no reference, so the newest
      // known one is reported.
      expect(summary.lastReference, _reference('cash_in_present_02'));
    });

    test('the inbox date decides first, then the inbox id', () {
      final summary = processInboxBatch([
        _message(9, _body('cash_in_present_01'), dateMillis: _baseDate),
        _message(8, _body('cash_in_present_02'), dateMillis: _baseDate + 5),
        _message(7, _body('cash_in_present_04'), dateMillis: _baseDate + 5),
      ]);
      expect(summary.newestInboxId, 8);
      expect(summary.newestDateMillis, _baseDate + 5);
      expect(summary.lastReference, _reference('cash_in_present_02'));
    });
  });

  group('duplicates', () {
    test('the same reference twice counts once as parsed, once as duplicate',
        () {
      final body = _body('cash_in_present_01');
      final summary = processInboxBatch([_message(1, body), _message(2, body)]);
      expect(summary.received, 2);
      expect(summary.parsed, 1);
      expect(summary.duplicates, 1);
      expect(summary.byType, {SmsType.cashInPresent: 1});
      expect(summary.lastReference, _reference('cash_in_present_01'));
      expect(summary.newestInboxId, 2);
    });
  });

  group('privacy', () {
    test('the map form holds only the summary fields', () {
      final map = processInboxBatch(_allFixturesBatch()).toMap();
      expect(map.keys.toSet(), _summaryKeys);
      expect(map['by_type'], isA<Map<String, int>>());
    });

    test('the map form holds no name and no 9-digit number', () {
      final summary = processInboxBatch(_allFixturesBatch());
      final nameWords = {
        for (final fixture in _fixtures)
          for (final m in _nameText.allMatches(fixture['sms'] as String))
            for (final w in _word
                .allMatches(m[1]!.replaceFirst(_afterName, '')))
              w[0]!.toLowerCase(),
      };
      // Guards the test itself: the fixtures do carry names.
      expect(nameWords, isNotEmpty);

      for (final output in ['${summary.toMap()}', '$summary']) {
        final text = output.toLowerCase();
        if (nameWords.any(text.contains)) {
          fail('the summary holds part of a name');
        }
        if (_nineDigits.hasMatch(text)) {
          fail('the summary holds a 9-digit number');
        }
      }
    });

    test('an InboxMessage never shows its body when printed', () {
      final body = _body('cash_out_local_01');
      final text = '${_message(1, body)}';
      final words = _word.allMatches(body).map((m) => m[0]!).toSet()
        ..removeAll(const ['InboxMessage', 'inboxId']);
      if (words.any((w) => w.length > 2 && text.contains(w))) {
        fail('the printed message holds a word of its body');
      }
      if (_nineDigits.hasMatch(text)) {
        fail('the printed message holds a 9-digit number');
      }
    });
  });

  // Some of these still parse (the parser accepts a very long name), so the
  // tests check only that each message is counted once and nothing throws.
  group('never throws', () {
    _broken.forEach((name, body) {
      test(name, () {
        final summary = processInboxBatch([_message(1, body)]);
        expect(summary.received, 1);
        expect(summary.parsed + summary.unknown, 1);
      });
    });

    test('all of them in one batch, mixed with a good message', () {
      final batch = [
        for (final (i, body) in _broken.values.indexed) _message(i + 1, body),
        _message(100, _body('cash_in_present_01')),
      ];
      final summary = processInboxBatch(batch);
      expect(summary.received, _broken.length + 1);
      // The long-name message shares the good message's reference, so one
      // of the two is a duplicate.
      expect(
        summary.parsed + summary.unknown + summary.duplicates,
        _broken.length + 1,
      );
      expect(summary.newestInboxId, 100);
    });

    test('an empty batch', () {
      final summary = processInboxBatch(const []);
      expect(summary.received, 0);
      expect(summary.parsed, 0);
      expect(summary.unknown, 0);
      expect(summary.duplicates, 0);
      expect(summary.byType, isEmpty);
      expect(summary.lastReference, isNull);
      expect(summary.newestInboxId, isNull);
      expect(summary.newestDateMillis, isNull);
    });
  });
}
