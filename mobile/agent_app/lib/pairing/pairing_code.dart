// What counts as a pairing code, before the server is asked.

/// Spaces of every kind, line breaks, and the dashes a keyboard or a chat app
/// may put between groups: hyphen, Unicode hyphen, no-break hyphen, en dash,
/// em dash and minus sign.
final RegExp _separators = RegExp(r'[\s\-\u2010\u2011\u2013\u2014\u2212]');

/// The shape create_pairing_code gives: 32 hex characters.
final RegExp _code = RegExp(r'^[0-9a-fA-F]{32}$');

/// The code in [text] as the server expects it: no spaces or dashes, small
/// letters. Null when [text] is not a pairing code. Never throws.
///
/// The code is a secret until it is used: never log it, save it or put it in
/// an error message.
String? normalisePairingCode(String text) {
  final code = text.replaceAll(_separators, '');
  return _code.hasMatch(code) ? code.toLowerCase() : null;
}
