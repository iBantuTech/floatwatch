import 'package:floatwatch_core/src/parsing/sms_type.dart';

final RegExp _idPattern = RegExp(r'^([a-z_]+)_\d{2}$');

/// Names a fixture in test output without leaking private text:
/// `cash_out_local.json[0] cash_out_local_70`.
///
/// The [id] is shown only when it is a known type followed by two digits.
/// Anything else could hold text from a private file, such as a name, so only
/// the file name and position are shown. This is the rule
/// `fixtures_check_test.dart` uses.
String safeFixtureLabel(String fileName, int index, Object? id) {
  final position = '$fileName[$index]';
  if (id is! String) return position;
  final type = _idPattern.firstMatch(id)?.group(1);
  if (type == null || SmsType.fromWireName(type) == null) return position;
  return '$position $id';
}
