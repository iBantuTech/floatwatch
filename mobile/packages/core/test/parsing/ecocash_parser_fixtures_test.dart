// Runs every fixture through the EcoCash parser and compares the result with
// the fixture's `expect`.
//
// Failures name the fixture's safe label and the fields that differ. They
// never show a value or any message text, because private fixtures hold real
// amounts.

import 'package:floatwatch_core/src/parsing/ecocash/ecocash_parser.dart';
import 'package:floatwatch_core/src/parsing/parsed_sms.dart';
import 'package:floatwatch_core/src/parsing/sms_parse_result.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fixture_loader.dart';
import '../support/safe_label.dart';

/// The fields of `expect`. The parser's `toMap()` uses the same names.
const List<String> _expectFields = [
  'type',
  'currency',
  'amount_cents',
  'net_sent_cents',
  'balance_cents',
  'commission_cents',
  'reference',
  'counterparty',
  'counterparty_agent_code',
];

void main() {
  group('public fixtures', () {
    final files = loadFixtureFiles(publicFixturesDir);
    test('are found', () {
      expect(files, isNotEmpty);
    });
    _testEveryFixture(files);
  });

  group(
    'private fixtures (owner\'s masked samples)',
    () {
      if (privateFixturesPresent) {
        _testEveryFixture(loadFixtureFiles(privateFixturesDir));
      } else {
        test('parse to their expected results', () {});
      }
    },
    skip: privateFixturesPresent
        ? false
        : 'no private fixtures: $ecocashUsdFixturesPath/private is absent '
            '(normal on a fresh clone)',
  );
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

void _checkFixture(String label, Map<String, Object?> fixture) {
  final sender = fixture['sender'];
  final body = fixture['sms'];
  final expected = fixture['expect'];
  if (sender is! String ||
      body is! String ||
      expected is! Map<String, Object?>) {
    fail('$label: not a well-formed fixture');
  }

  final sms = _parse(label, sender, body);
  final actual = sms.toMap();
  final expectedTime = _expectedTime(expected['reference']);

  final wrong = [
    if (sms.provider != 'ecocash') 'provider',
    for (final field in _expectFields)
      if (actual[field] != expected[field]) field,
    if (sms.referenceTime != expectedTime) 'reference_time',
  ];
  if (wrong.isNotEmpty) {
    fail('$label: wrong ${wrong.join(', ')}');
  }
}

/// Parses without letting an exception's text, which could quote the
/// message, reach the test output.
ParsedSms _parse(String label, String sender, String body) {
  final SmsParseResult result;
  try {
    result = const EcocashParser().parse(sender: sender, body: body);
  } catch (e) {
    fail('$label: the parser threw ${e.runtimeType}');
  }
  return switch (result) {
    SmsParsed(:final sms) => sms,
    SmsIgnored() => fail('$label: the message was ignored'),
  };
}

/// The UTC time inside [reference], worked out separately from the parser by
/// writing it as Zimbabwe local time (+02:00). Null when there is no
/// reference.
DateTime? _expectedTime(Object? reference) {
  if (reference is! String) return null;
  final m = RegExp(r'^[A-Z]{2}(\d{2})(\d{2})(\d{2})\.(\d{2})(\d{2})\.')
      .firstMatch(reference);
  if (m == null) return null;
  return DateTime.parse(
    '20${m[1]}-${m[2]}-${m[3]}T${m[4]}:${m[5]}:00+02:00',
  );
}
