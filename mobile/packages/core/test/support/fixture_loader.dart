/// Reads EcoCash fixture files for tests.
///
/// The loader only finds and decodes files. It does not judge them: a file
/// that is not valid JSON, or has the wrong shape, is still returned (with
/// [FixtureFile.error] or odd [FixtureFile.decoded] content) so that the
/// fixture checks can report it instead of the loader hiding it.
///
/// Paths are relative to the package folder, so run tests from
/// `mobile/packages/core`.
library;

import 'dart:convert';
import 'dart:io';

/// Where the EcoCash USD fixtures live, relative to the package folder.
const String ecocashUsdFixturesPath = 'test/fixtures/ecocash_usd';

/// Invented samples, committed to the repository.
final Directory publicFixturesDir =
    Directory('$ecocashUsdFixturesPath/public');

/// The owner's masked real samples. Git-ignored and usually absent.
final Directory privateFixturesDir =
    Directory('$ecocashUsdFixturesPath/private');

/// True when the private fixtures folder exists on this machine.
bool get privateFixturesPresent => privateFixturesDir.existsSync();

/// One fixture file, decoded but not yet checked.
class FixtureFile {
  FixtureFile({required this.path, this.decoded, this.error});

  /// File path, for error messages.
  final String path;

  /// The decoded JSON: a list of fixtures (per-type file) or a map with
  /// `opening_balance_cents` and `fixtures` (sequence file).
  final Object? decoded;

  /// Why the file could not be read or decoded; null when it decoded.
  final String? error;

  /// The file's name without its folder, for example `cash_in_present.json`.
  String get name => path.split(RegExp(r'[\\/]')).last;

  /// A sequence file is a single JSON object; a per-type file is an array.
  bool get isSequence => decoded is Map;

  /// The fixture entries, whatever their shape. Empty when the file does not
  /// decode to a list, or to a map with a `fixtures` list.
  List<Object?> get entries {
    final value = decoded;
    if (value is List) return value;
    if (value is Map && value['fixtures'] is List) {
      return value['fixtures'] as List<Object?>;
    }
    return const [];
  }

  /// The entries that are JSON objects, ready for field checks.
  List<Map<String, Object?>> get fixtures =>
      entries.whereType<Map<String, Object?>>().toList();
}

/// Loads every `.json` file directly inside [dir], sorted by name so the
/// order is the same on every machine. Returns an empty list when [dir]
/// does not exist.
List<FixtureFile> loadFixtureFiles(Directory dir) {
  if (!dir.existsSync()) return const [];
  final files = dir
      .listSync()
      .whereType<File>()
      .where((f) => f.path.toLowerCase().endsWith('.json'))
      .toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  return files.map(_loadOne).toList();
}

FixtureFile _loadOne(File file) {
  try {
    final text = file.readAsStringSync();
    return FixtureFile(path: file.path, decoded: jsonDecode(text));
  } on FormatException catch (e) {
    return FixtureFile(path: file.path, error: 'invalid JSON: ${e.message}');
  } on FileSystemException catch (e) {
    return FixtureFile(path: file.path, error: 'cannot read: ${e.message}');
  }
}
