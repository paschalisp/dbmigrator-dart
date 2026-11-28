import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:pub_semver/pub_semver.dart';

import 'errors.dart';

extension MigrationFilesMapExtensions on Map<String, List<({String name, String checksum})>> {
  /// Resolves the migration target against the existing versions (the map keys).
  ///
  /// Returns [version] if it exists, or the newest existing version if [latest] is `true`.
  ///
  /// Throws [MigrationInvalidVersionError] if both or neither of [version] and [latest] are given,
  /// if [version] is not a valid semantic version, or if the target doesn't exist.
  String resolveTarget(String version, {bool latest = false}) {
    if (latest && version.isNotEmpty) {
      throw MigrationInvalidVersionError(message: 'Provide either a target version or latest: true, not both.');
    }
    if (!latest && version.isEmpty) {
      throw MigrationInvalidVersionError(message: 'Target version "$version" has not a valid version format.');
    }

    final existing = keys.map(Version.parse).toList()..sort();
    if (latest) {
      if (existing.isEmpty) throw MigrationInvalidVersionError(message: 'No migration versions found.');
      return existing.last.toString();
    }

    final Version parsed;
    try {
      parsed = Version.parse(version);
    } catch (e) {
      throw MigrationInvalidVersionError(message: 'Invalid target version "$version": $e');
    }
    if (!existing.contains(parsed)) {
      throw MigrationInvalidVersionError(
        message:
            'Target version "$version" not found. Available versions: ${existing.isEmpty ? 'none' : existing.join(', ')}.',
      );
    }
    return version;
  }
}

extension NameChecksumListExtensions on List<({String name, String checksum})> {
  /// Calculates and returns a combined SHA-256 checksum of all version checksums in the list.
  String checksum() {
    // If the list contains only one file, return the file's checksum
    if (length == 1) return first.checksum;

    // Combine both the names and the content checksums of all files
    final bytes = utf8.encode(map((e) => '${e.name}:${e.checksum}').join('\n'));
    return sha256.convert(bytes).toString();
  }

  /// Returns a list with all the names found in the list of name/checksum records.
  List<String> names() => map((v) => v.name).toList();
}

/// Compares two strings in natural order: digit runs are compared numerically
/// (`2_x` < `10_x`) and everything else case-insensitively (`a_` < `b_`).
int naturalCompare(String a, String b) {
  // Splits a string into tokens: either a whole run of digits, or a single non-digit character
  final re = RegExp(r'\d+|\D');

  // Tokens of the first string (lower-cased, so letters compare case-insensitively)
  final x = re.allMatches(a.toLowerCase()).map((m) => m[0]!).toList();

  // Tokens of the second string (lower-cased)
  final y = re.allMatches(b.toLowerCase()).map((m) => m[0]!).toList();

  // Whether a token is a digit run (its first character is a digit '0'-'9')
  bool isNum(String s) => s.codeUnitAt(0) >= 48 && s.codeUnitAt(0) <= 57;

  // Compare token by token, up to the length of the shorter token list
  for (var i = 0; i < x.length && i < y.length; i++) {
    // Comparison result of the current token pair: numeric if both are digit runs
    // (BigInt avoids overflow on long runs), otherwise plain string comparison
    final c = (isNum(x[i]) && isNum(y[i])) ? BigInt.parse(x[i]).compareTo(BigInt.parse(y[i])) : x[i].compareTo(y[i]);
    // The first differing token decides the order
    if (c != 0) return c;
  }

  // All shared tokens are equal: the string with fewer tokens sorts first
  final c = x.length.compareTo(y.length);

  // If still equal, fall back to the original strings to keep the order deterministic (e.g. case differences)
  return c != 0 ? c : a.compareTo(b);
}
