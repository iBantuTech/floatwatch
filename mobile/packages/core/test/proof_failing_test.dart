// Proof for Task 7.5 only: a failing test must block a merge. Never merge this.
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('fails on purpose', () => fail('This must block the merge.'));
}
