/// The shape of a money figure: `1,040.00` or `1040.00`, always with two
/// decimals. Has no capturing groups, so it can be placed inside a larger
/// pattern.
const String moneyPattern = r'(?:\d{1,3}(?:,\d{3})+|\d+)\.\d{2}';

final RegExp _wholeText = RegExp('^$moneyPattern\$');
final RegExp _separators = RegExp('[,.]');

/// Converts a money figure to whole cents: `1,040.00` becomes 104000.
///
/// Returns null when [text] is not exactly one money figure, or is too large
/// for an int. Never goes through a `double`, so nothing is rounded.
int? parseMoneyCents(String text) {
  if (!_wholeText.hasMatch(text)) return null;
  return int.tryParse(text.replaceAll(_separators, ''));
}
