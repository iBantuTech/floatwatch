// Checks that no two fixtures share a transaction reference.
//
// Failures name the two fixtures by their safe labels and never show the
// reference, which in a private file could be a real one missed in masking.

import 'package:flutter_test/flutter_test.dart';

import 'support/fixture_loader.dart';
import 'support/safe_label.dart';

void main() {
  test('no two public fixtures share a reference', () {
    _expectUniqueReferences(loadFixtureFiles(publicFixturesDir));
  });

  test(
    'no two fixtures share a reference, public and private together',
    () {
      _expectUniqueReferences([
        ...loadFixtureFiles(publicFixturesDir),
        ...loadFixtureFiles(privateFixturesDir),
      ]);
    },
    skip: privateFixturesPresent
        ? false
        : 'no private fixtures: $ecocashUsdFixturesPath/private is absent '
            '(normal on a fresh clone)',
  );
}

void _expectUniqueReferences(List<FixtureFile> files) {
  final firstSeen = <String, String>{};
  final problems = <String>[];

  for (final file in files) {
    final entries = file.entries;
    for (var i = 0; i < entries.length; i++) {
      final fixture = entries[i];
      if (fixture is! Map<String, Object?>) continue;
      final expected = fixture['expect'];
      final reference =
          expected is Map<String, Object?> ? expected['reference'] : null;
      if (reference is! String) continue; // unknown messages have none

      final label = safeFixtureLabel(file.name, i, fixture['id']);
      final earlier = firstSeen[reference];
      if (earlier != null) {
        problems.add('$label: same reference as $earlier');
      } else {
        firstSeen[reference] = label;
      }
    }
  }

  // Guards the test itself: with nothing loaded it would always pass.
  expect(firstSeen, isNotEmpty, reason: 'no references found');
  if (problems.isNotEmpty) fail(problems.join('\n'));
}
