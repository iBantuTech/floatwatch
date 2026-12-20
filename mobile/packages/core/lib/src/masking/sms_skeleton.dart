import 'skeleton_allowlist.dart';

/// Turns an SMS into a skeleton that shows its wording but no name, number or
/// amount, so an unknown message can be studied safely.
///
/// `USD 30.00 Cash-In sent to TAFADZWA MOYO.` becomes
/// `USD 99.99 Cash-In sent to W W.`
///
/// - Words on the allowlist are kept. Every other word becomes `W`.
/// - Every digit becomes `9`.
/// - A transaction reference keeps its two prefix letters:
///   `CI999999.9999.T9999999`.
/// - Whitespace becomes single spaces. Common punctuation is kept, and any
///   other character becomes `?`.
/// - A skeleton over 500 characters is cut and ends in `[cut]`.
///
/// Never throws. The same [text] always gives the same skeleton.
String maskSkeleton(String text) {
  final skeleton = StringBuffer();
  final message = text.replaceAll(_whitespace, ' ').trim();
  for (final piece in _pieces.allMatches(message)) {
    final masked = _mask(piece);
    // Only whole masked pieces are added, so the cut cannot leave part of a
    // word or a reference.
    if (skeleton.length + masked.length > _maxLength) {
      skeleton.write('[cut]');
      break;
    }
    skeleton.write(masked);
  }
  return skeleton.toString();
}

const int _maxLength = 500;

final RegExp _whitespace = RegExp(r'\s+');
final RegExp _digit = RegExp(r'\d');

/// Splits a message into pieces, trying each kind in this order. The last
/// kind matches any character, so nothing is skipped.
///
/// A reference must not touch a letter or digit. Otherwise the last two
/// letters of a name stuck to it would be kept as its prefix.
///
/// A word includes its accent marks (`\p{M}`), so a mark cannot split a name
/// into pieces that look like allowed words.
final RegExp _pieces = RegExp(
  r'(?<reference>(?<![\p{L}\p{M}\p{N}])'
  r'[A-Z]{2}\d{6}\.\d{4}\.T\d{7}'
  r'(?![\p{L}\p{M}\p{N}]))'
  r'|(?<word>\p{L}[\p{L}\p{M}]*)'
  r'|(?<digit>\p{Nd})'
  r'''|(?<punctuation>[ .,:;/()+%&'"-])'''
  r'|.',
  unicode: true,
  dotAll: true,
);

String _mask(RegExpMatch piece) {
  final text = piece[0]!;
  if (piece.namedGroup('reference') != null) {
    return text.replaceAll(_digit, '9');
  }
  if (piece.namedGroup('word') != null) {
    return isAllowedInSkeleton(text) ? text : 'W';
  }
  if (piece.namedGroup('digit') != null) return '9';
  if (piece.namedGroup('punctuation') != null) return text;
  return '?';
}
