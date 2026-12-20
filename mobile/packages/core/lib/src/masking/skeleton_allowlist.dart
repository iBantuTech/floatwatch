/// The only words a masked skeleton may keep. Every other word is masked.
///
/// Case does not matter, so each word appears once. Before adding a word,
/// check that it is not also a person's name: a name on this list would be
/// uploaded. Single letters are left out because they could be initials.
///
/// A list, not a set, so the tests can catch a word entered twice.
const List<String> skeletonAllowlist = [
  // The seven known message types, including EcoCash's own spelling
  // ("transfered").
  'USD', 'Cash', 'In', 'sent', 'to', 'COMM', 'TXN', 'ID', 'New', 'balance', //
  'Send', 'Money', 'other', 'Confirmation', 'Amount', 'Approval', 'Code',
  'EcoCash', 'CashOut', 'transfered', 'from', 'was', 'successful', 'wallet',
  'Diaspora', 'Funds', 'out', 'is', 'Transfer', 'Commission', 'disbursement',
  'your', 'MMONEY', 'for', 'an', 'of', 'and',

  // Likely in EcoCash wording not seen yet, such as reversals and fees.
  'ZWG', 'ZiG', 'reversal', 'reversed', 'reverse', 'failed', 'transaction',
  'debited', 'credited', 'fee', 'fees', 'charge', 'charges', 'tax', 'IMTT',
  'available', 'old', 'previous', 'current', 'date', 'time', 'reference',
  'ref', 'agent', 'float', 'purchase', 'received', 'receive', 'payment',
  'paid', 'pay', 'account', 'the', 'has', 'been', 'not', 'on', 'at', 'by',
  'with', 'please', 'dial', 'call', 'help', 'error', 'insufficient', 'limit',
  'cancelled', 'pending',
];

final Set<String> _lowerCaseWords = {
  for (final word in skeletonAllowlist) word.toLowerCase(),
};

/// True when [word], in any case, may stay in a skeleton.
bool isAllowedInSkeleton(String word) =>
    _lowerCaseWords.contains(word.toLowerCase());
