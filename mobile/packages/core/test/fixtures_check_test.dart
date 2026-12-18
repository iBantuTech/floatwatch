// Checks that keep the EcoCash fixtures correct and safe.
//
// Public fixtures (invented, committed) get checks 1 to 8.
// Private fixtures (the owner's masked real samples, git-ignored) get checks
// 1, 2, 4, 5, 6 and 7 when their folder exists, and are skipped otherwise.
//
// Failure messages name the file, position and fixture id only. They never
// repeat message text, the numbers found in it, unexpected field names, or an
// id that is not a known type followed by two digits, so a failing private
// fixture cannot leak anything into the test output.

import 'package:flutter_test/flutter_test.dart';

import 'support/fixture_loader.dart';

const String _ecocashSender = '+263164USD';

const List<String> _knownTypes = [
  'cash_in_present',
  'cash_in_remote',
  'cash_out_local',
  'cash_out_diaspora',
  'agent_transfer_received',
  'agent_transfer_sent',
  'commission_payout',
];

const List<String> _allTypes = [..._knownTypes, 'unknown'];

const Set<String> _fixtureFields = {'id', 'note', 'sender', 'sms', 'expect'};

const Set<String> _expectFields = {
  'type',
  'currency',
  'amount_cents',
  'net_sent_cents',
  'balance_cents',
  'commission_cents',
  'reference',
  'counterparty',
  'counterparty_agent_code',
};

const Set<String> _sequenceFields = {
  'id',
  'note',
  'opening_balance_cents',
  'fixtures',
};

/// The reference prefix each known type must carry.
const Map<String, String> _referencePrefix = {
  'cash_in_present': 'CI',
  'cash_in_remote': 'CI',
  'cash_out_local': 'CO',
  'cash_out_diaspora': 'CO',
  'agent_transfer_received': 'PP',
  'agent_transfer_sent': 'PP',
  'commission_payout': 'CP',
};

const Map<String, String> _counterpartyFor = {
  'cash_in_present': 'customer',
  'cash_in_remote': 'customer',
  'cash_out_local': 'customer',
  'cash_out_diaspora': 'customer',
  'agent_transfer_received': 'agent',
  'agent_transfer_sent': 'agent',
  'commission_payout': 'none',
};

/// How each known type moves the float: -1 subtracts the amount, +1 adds it.
const Map<String, int> _floatDirection = {
  'cash_in_present': -1,
  'cash_in_remote': -1,
  'agent_transfer_sent': -1,
  'cash_out_local': 1,
  'cash_out_diaspora': 1,
  'agent_transfer_received': 1,
  'commission_payout': 1,
};

// Reserved fake ranges (CLAUDE.md, hard rule 3).
const int _fakeCustomerMin = 700000000;
const int _fakeCustomerMax = 700000999;
const int _fakeAgentMin = 99900; // written 099900
const int _fakeAgentMax = 99999; // written 099999

final RegExp _referencePattern =
    RegExp(r'^(CI|CO|PP|CP)\d{6}\.\d{4}\.T\d{7}$');
final RegExp _idPattern = RegExp(r'^([a-z_]+)_(\d{2})$');
final RegExp _sixDigits = RegExp(r'^\d{6}$');

/// Reference-shaped tokens, removed before the privacy scan.
final RegExp _referenceToken = RegExp(r'[A-Z]{2}\d{6}\.\d{4}\.T\d{7}');

/// Money figures such as 827.00, 1,040.00 or 100000.00, removed before the
/// privacy scan. Plain figures are capped at 6 whole digits, so a 9-digit
/// number followed by ".00" is still scanned.
final RegExp _moneyFigure =
    RegExp(r'(?<![\d,.])(?:\d{1,3}(?:,\d{3})+|\d{1,6})\.\d{2}(?!\d)');

final RegExp _digitRun = RegExp(r'\d+');

void main() {
  final publicFiles = loadFixtureFiles(publicFixturesDir);
  final privateFiles = privateFixturesPresent
      ? loadFixtureFiles(privateFixturesDir)
      : const <FixtureFile>[];

  group('public fixtures', () {
    test('1. every file decodes and every fixture is well formed', () {
      _expectNone(_checkShape(publicFiles, mustHaveFiles: true));
    });
    test('2. every id is unique across all files', () {
      _expectNone(_checkUniqueIds(publicFiles));
    });
    test('3. every type is allowed and each type has at least 3 fixtures', () {
      _expectNone(_checkTypesAndCounts(publicFiles));
    });
    test('4. sender is $_ecocashSender', () {
      _expectNone(_checkSender(publicFiles));
    });
    test('5. references are well formed and agree with the type', () {
      _expectNone(_checkReferences(publicFiles));
    });
    test('6. the message contains the reference and every money figure', () {
      _expectNone(_checkTextMatchesExpect(publicFiles));
    });
    test('7. privacy guard: only fake customer numbers and agent codes', () {
      _expectNone(_checkPrivacy(publicFiles));
    });
    test('8. sequence balances follow exactly from the opening balance', () {
      _expectNone(_checkSequences(publicFiles));
    });
  });

  group(
    'private fixtures (owner\'s masked samples)',
    () {
      test('1. every file decodes and every fixture is well formed', () {
        _expectNone(_checkShape(privateFiles, mustHaveFiles: false));
      });
      test('2. every id is unique across public and private files', () {
        _expectNone(_checkUniqueIds([...publicFiles, ...privateFiles]));
      });
      test('4. sender is $_ecocashSender', () {
        _expectNone(_checkSender(privateFiles));
      });
      test('5. references are well formed and agree with the type', () {
        _expectNone(_checkReferences(privateFiles));
      });
      test('6. the message contains the reference and every money figure',
          () {
        _expectNone(_checkTextMatchesExpect(privateFiles));
      });
      test('7. privacy guard: only fake customer numbers and agent codes', () {
        _expectNone(_checkPrivacy(privateFiles));
      });
    },
    skip: privateFixturesPresent
        ? false
        : 'no private fixtures: $ecocashUsdFixturesPath/private is absent '
            '(normal on a fresh clone)',
  );
}

void _expectNone(List<String> problems) {
  expect(
    problems,
    isEmpty,
    reason: '${problems.length} problem(s):\n${problems.join('\n')}',
  );
}

bool _isSequenceFile(FixtureFile file) => file.name.startsWith('sequence_');

/// Calls [action] for every fixture that is a JSON object, with a label
/// such as `cash_in_present.json[2] cash_in_present_03` and its `expect`
/// object (null when that is not an object).
void _forEachFixture(
  List<FixtureFile> files,
  void Function(
    String at,
    Map<String, Object?> fixture,
    Map<String, Object?>? expected,
  ) action,
) {
  for (final file in files) {
    final entries = file.entries;
    for (var i = 0; i < entries.length; i++) {
      final fixture = entries[i];
      if (fixture is! Map<String, Object?>) continue;
      final id = _safeId(fixture['id']);
      final at = '${file.name}[$i]${id != null ? ' $id' : ''}';
      final expected = fixture['expect'];
      action(at, fixture, expected is Map<String, Object?> ? expected : null);
    }
  }
}

/// Prefixes an id may have and still be printed: fixed words from this file.
const Set<String> _safeIdPrefixes = {..._allTypes, 'sequence'};

/// The id, only when it is a known type (or `sequence`) followed by `_` and
/// two digits. Anything else could hold text from a private file, such as a
/// name, so it is never printed.
String? _safeId(Object? id) {
  if (id is! String) return null;
  final m = _idPattern.firstMatch(id);
  return m != null && _safeIdPrefixes.contains(m.group(1)) ? id : null;
}

/// Missing fields are named (the names come from this file). Unexpected
/// fields are only counted: their names come from the fixture file and could
/// hold private text.
List<String> _keyProblems(String at, Iterable<String> keys, Set<String> want) {
  final have = keys.toSet();
  final unexpected = have.difference(want).length;
  return [
    for (final k in want.difference(have)) '$at: missing field "$k"',
    if (unexpected > 0) '$at: $unexpected unexpected field(s)',
  ];
}

// ---------------------------------------------------------------- check 1

List<String> _checkShape(
  List<FixtureFile> files, {
  required bool mustHaveFiles,
}) {
  final problems = <String>[];
  if (mustHaveFiles && files.isEmpty) {
    problems.add('no fixture files found in ${publicFixturesDir.path}');
  }
  for (final file in files) {
    if (file.error != null) {
      problems.add('${file.name}: ${file.error}');
      continue;
    }
    final value = file.decoded;
    final inSequence = _isSequenceFile(file);
    if (inSequence) {
      if (value is! Map<String, Object?>) {
        problems.add('${file.name}: a sequence file must be one JSON object');
        continue;
      }
      problems.addAll(_keyProblems(file.name, value.keys, _sequenceFields));
      for (final k in ['id', 'note']) {
        final v = value[k];
        if (v is! String || v.trim().isEmpty) {
          problems.add('${file.name}: "$k" must be a non-empty string');
        }
      }
      final opening = value['opening_balance_cents'];
      if (opening is! int || opening < 0) {
        problems.add('${file.name}: "opening_balance_cents" must be a whole '
            'number of cents, 0 or more');
      }
      if (value['fixtures'] is! List || file.entries.isEmpty) {
        problems.add('${file.name}: "fixtures" must be a non-empty array');
      }
    } else {
      if (value is! List) {
        problems.add('${file.name}: must be a JSON array of fixtures');
        continue;
      }
      if (value.isEmpty) problems.add('${file.name}: has no fixtures');
    }
    final entries = file.entries;
    for (var i = 0; i < entries.length; i++) {
      final entry = entries[i];
      if (entry is! Map<String, Object?>) {
        problems.add('${file.name}[$i]: must be a JSON object');
        continue;
      }
      problems.addAll(
        _checkFixture('${file.name}[$i]', entry, inSequence: inSequence),
      );
    }
  }
  return problems;
}

List<String> _checkFixture(
  String position,
  Map<String, Object?> fixture, {
  required bool inSequence,
}) {
  final problems = <String>[];
  final id = fixture['id'];
  final safeId = _safeId(id);
  final at = safeId != null ? '$position $safeId' : position;
  void add(String message) => problems.add('$at: $message');

  problems.addAll(_keyProblems(at, fixture.keys, _fixtureFields));
  for (final k in ['id', 'note', 'sender', 'sms']) {
    final v = fixture[k];
    if (v is! String || v.trim().isEmpty) {
      add('"$k" must be a non-empty string');
    }
  }

  final e = fixture['expect'];
  if (e is! Map<String, Object?>) {
    add('"expect" must be an object');
    return problems;
  }
  problems.addAll(_keyProblems('$at expect', e.keys, _expectFields));

  final type = e['type'];
  if (type is! String || !_allTypes.contains(type)) {
    add('"type" must be one of: ${_allTypes.join(', ')}');
    return problems;
  }
  if (id is String) {
    final m = _idPattern.firstMatch(id);
    if (m == null || m.group(1) != type) {
      add('"id" must be "${type}_" followed by two digits');
    }
  }

  void mustBeNull(String k) {
    if (e[k] != null) add('"$k" must be null for $type');
  }

  void mustBeCents(String k, {bool allowZero = false}) {
    final v = e[k];
    if (v is! int || v < (allowZero ? 0 : 1)) {
      add('"$k" must be a whole number of cents, '
          '${allowZero ? '0 or more' : 'more than 0'}');
    }
  }

  if (type == 'unknown') {
    for (final k in _expectFields.difference({'type', 'balance_cents'})) {
      mustBeNull(k);
    }
    if (e['balance_cents'] != null) mustBeCents('balance_cents', allowZero: true);
    if (inSequence) {
      add('unknown messages cannot be in a sequence (no defined float effect)');
    }
    return problems;
  }

  if (e['currency'] != 'USD') add('"currency" must be "USD"');
  mustBeCents('amount_cents');

  if (type == 'cash_in_remote') {
    mustBeCents('net_sent_cents');
    final net = e['net_sent_cents'];
    final amount = e['amount_cents'];
    if (net is int && amount is int && net > amount) {
      add('"net_sent_cents" cannot be more than "amount_cents"');
    }
  } else {
    mustBeNull('net_sent_cents');
  }

  if (type == 'commission_payout') {
    mustBeNull('balance_cents');
  } else {
    mustBeCents('balance_cents', allowZero: true);
  }

  if (type == 'cash_in_present') {
    if (e['commission_cents'] != null) {
      mustBeCents('commission_cents', allowZero: true);
    }
  } else {
    mustBeNull('commission_cents');
  }

  if (e['reference'] is! String) add('"reference" must be a string');

  final counterparty = _counterpartyFor[type];
  if (e['counterparty'] != counterparty) {
    add('"counterparty" must be "$counterparty" for $type');
  }

  if (type.startsWith('agent_transfer_')) {
    final code = e['counterparty_agent_code'];
    if (code is! String || !_sixDigits.hasMatch(code)) {
      add('"counterparty_agent_code" must be a 6-digit string');
    }
  } else {
    mustBeNull('counterparty_agent_code');
  }

  return problems;
}

// ---------------------------------------------------------------- check 2

List<String> _checkUniqueIds(List<FixtureFile> files) {
  final problems = <String>[];
  final firstSeen = <String, String>{};
  void see(String id, String at) {
    final earlier = firstSeen[id];
    if (earlier != null) {
      final shown = _safeId(id) != null ? 'id "$id"' : 'its id';
      problems.add('$at: $shown is already used at $earlier');
    } else {
      firstSeen[id] = at;
    }
  }

  for (final file in files) {
    final value = file.decoded;
    if (value is Map && value['id'] is String) {
      see(value['id'] as String, file.name);
    }
  }
  _forEachFixture(files, (at, fixture, _) {
    final id = fixture['id'];
    if (id is String) see(id, at);
  });
  return problems;
}

// ---------------------------------------------------------------- check 3

List<String> _checkTypesAndCounts(List<FixtureFile> files) {
  final problems = <String>[];
  final counts = {for (final t in _allTypes) t: 0};

  for (final file in files) {
    final perTypeFile = !_isSequenceFile(file);
    final fileType = file.name.replaceAll(RegExp(r'\.json$'), '');
    _forEachFixture([file], (at, _, e) {
      final type = e?['type'];
      if (type is! String || !_allTypes.contains(type)) {
        problems.add('$at: type is not one of the allowed types');
        return;
      }
      if (!perTypeFile) return;
      counts[type] = counts[type]! + 1;
      if (type != fileType) {
        problems.add('$at: a $type fixture does not belong in ${file.name}');
      }
    });
  }

  counts.forEach((type, count) {
    if (count < 3) {
      problems.add('$type: needs at least 3 fixtures in $type.json, has $count');
    }
  });
  return problems;
}

// ---------------------------------------------------------------- check 4

List<String> _checkSender(List<FixtureFile> files) {
  final problems = <String>[];
  _forEachFixture(files, (at, fixture, _) {
    if (fixture['sender'] != _ecocashSender) {
      problems.add('$at: "sender" must be "$_ecocashSender"');
    }
  });
  return problems;
}

// ---------------------------------------------------------------- check 5

List<String> _checkReferences(List<FixtureFile> files) {
  final problems = <String>[];
  _forEachFixture(files, (at, _, e) {
    final type = e?['type'];
    if (type is! String || !_knownTypes.contains(type)) return;
    final reference = e!['reference'];
    if (reference is! String || !_referencePattern.hasMatch(reference)) {
      problems.add('$at: "reference" must look like '
          'CI261118.1849.T1000001 (prefix, YYMMDD.HHMM.T and 7 digits)');
      return;
    }
    final want = _referencePrefix[type]!;
    if (!reference.startsWith(want)) {
      problems.add('$at: a $type reference must start with $want');
    }
  });
  return problems;
}

// ---------------------------------------------------------------- check 6

List<String> _checkTextMatchesExpect(List<FixtureFile> files) {
  final problems = <String>[];
  _forEachFixture(files, (at, fixture, e) {
    final sms = fixture['sms'];
    final type = e?['type'];
    if (sms is! String || type is! String) return;

    final reference = e!['reference'];
    if (reference is String && !sms.contains(reference)) {
      problems.add('$at: the message does not contain "reference"');
    }
    for (final k in const [
      'amount_cents',
      'net_sent_cents',
      'balance_cents',
      'commission_cents',
    ]) {
      final cents = e[k];
      if (cents is int && !_containsMoney(sms, cents)) {
        problems.add('$at: "$k" does not appear in the message as written');
      }
    }
    final code = e['counterparty_agent_code'];
    if (code is String &&
        !RegExp('(?<!\\d)${RegExp.escape(code)}(?!\\d)').hasMatch(sms)) {
      problems.add('$at: "counterparty_agent_code" does not appear in the '
          'message');
    }
  });
  return problems;
}

/// True when [sms] contains [cents] written as money, with or without a
/// thousands separator: 104000 matches "1040.00" or "1,040.00".
bool _containsMoney(String sms, int cents) {
  final whole = cents ~/ 100;
  final fraction = (cents % 100).toString().padLeft(2, '0');
  final forms = {'$whole.$fraction', '${_withCommas(whole)}.$fraction'};
  return forms.any(
    (form) =>
        RegExp('(?<![\\d,.])${RegExp.escape(form)}(?!\\d)').hasMatch(sms),
  );
}

String _withCommas(int n) {
  final digits = n.toString();
  final out = StringBuffer();
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) out.write(',');
    out.write(digits[i]);
  }
  return out.toString();
}

// ---------------------------------------------------------------- check 7

List<String> _checkPrivacy(List<FixtureFile> files) {
  final problems = <String>[];
  _forEachFixture(files, (at, fixture, e) {
    final sms = fixture['sms'];
    if (sms is String) {
      final scanned = sms
          .replaceAll(_referenceToken, ' ')
          .replaceAll(_moneyFigure, ' ');
      for (final match in _digitRun.allMatches(scanned)) {
        final run = match.group(0)!;
        if (run.length == 9) {
          final n = int.parse(run);
          if (n < _fakeCustomerMin || n > _fakeCustomerMax) {
            problems.add('$at: a 9-digit number in the message is outside '
                'the fake customer range 700000000-700000999');
          }
        } else if (run.length == 6) {
          final n = int.parse(run);
          if (n < _fakeAgentMin || n > _fakeAgentMax) {
            problems.add('$at: a 6-digit number in the message is outside '
                'the fake agent-code range 099900-099999');
          }
        } else if (run.length >= 7) {
          problems.add('$at: a ${run.length}-digit number in the message is '
              'not allowed (only 9-digit fake customer numbers and 6-digit '
              'fake agent codes)');
        }
      }
    }

    final code = e?['counterparty_agent_code'];
    if (code is String && _sixDigits.hasMatch(code)) {
      final n = int.parse(code);
      if (n < _fakeAgentMin || n > _fakeAgentMax) {
        problems.add('$at: "counterparty_agent_code" is outside the fake '
            'agent-code range 099900-099999');
      }
    }
  });
  return problems;
}

// ---------------------------------------------------------------- check 8

List<String> _checkSequences(List<FixtureFile> files) {
  final sequences = files.where(_isSequenceFile).toList();
  if (sequences.isEmpty) return ['no sequence_*.json file found'];

  final problems = <String>[];
  for (final file in sequences) {
    final value = file.decoded;
    final opening = value is Map ? value['opening_balance_cents'] : null;
    if (opening is! int) {
      problems.add('${file.name}: cannot check, no whole-cents opening '
          'balance');
      continue;
    }

    var running = opening;
    String? previousStamp;
    final seenTypes = <String>{};
    var stopped = false;

    _forEachFixture([file], (at, _, e) {
      if (stopped) return;
      final type = e?['type'];
      final amount = e?['amount_cents'];
      final direction = _floatDirection[type];
      if (direction == null || amount is! int) {
        problems.add('$at: cannot follow the balance past this fixture '
            '(needs a known type and a whole-cents amount)');
        stopped = true;
        return;
      }
      seenTypes.add(type as String);
      running += direction * amount;
      if (running < 0) {
        problems.add('$at: the running balance goes below zero');
      }

      final balance = e!['balance_cents'];
      if (balance is int && balance != running) {
        problems.add('$at: "balance_cents" is $balance but the running '
            'balance is $running');
        running = balance; // report each mistake once, not every line after
      }

      final reference = e['reference'];
      if (reference is String && _referencePattern.hasMatch(reference)) {
        final stamp = reference.substring(2, 13); // YYMMDD.HHMM
        if (previousStamp != null && stamp.compareTo(previousStamp!) < 0) {
          problems.add('$at: out of time order (earlier than the fixture '
              'before it)');
        }
        previousStamp = stamp;
      }
    });

    for (final type in _knownTypes) {
      if (!seenTypes.contains(type)) {
        problems.add('${file.name}: needs at least one $type fixture');
      }
    }
  }
  return problems;
}
