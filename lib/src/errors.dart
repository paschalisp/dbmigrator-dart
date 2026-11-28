import 'types.dart';

/// The base error type for all migration failures.
class MigrationError extends Error {
  final String message;
  final String? failedFile;
  MigrationError({this.message = '', this.failedFile});

  @override
  String toString() {
    var message = this.message;
    return '$runtimeType${message.isNotEmpty ? ': $message' : ''}${(failedFile ?? '').isNotEmpty ? '. Failed file: $failedFile' : ''}';
  }
}

/// Thrown when a current or target version is not valid semver, or when the
/// target version doesn't exist in the migrations directory.
class MigrationInvalidVersionError extends MigrationError {
  MigrationInvalidVersionError({super.message = ''});
}

/// Thrown when the checksum stored in the database doesn't match the checksum
/// calculated from the migration files on disk.
class MigrationChecksumMismatchError extends MigrationError {
  final String queried;
  final String calculated;

  MigrationChecksumMismatchError({super.message = '', this.queried = '', this.calculated = ''});

  @override
  String toString() => '$message. Queried checksum: [$queried]. Calculated checksum: [$calculated]';
}

/// Thrown when a database metadata operation (lock acquisition/release,
/// querying the version or history, saving a version) exceeds
/// `MigrationOptions.timeout`. Not used for migration file execution, which
/// may legitimately take longer.
class MigrationTimeoutError extends MigrationError {
  /// The timeout that was exceeded.
  final Duration timeout;

  MigrationTimeoutError({super.message = '', required this.timeout});
}

/// Thrown when a mutating migration operation (`migrate()`, `baseline()` or
/// `repair()`) is started on an instance that already has one in progress.
/// Prevents in-process races; cross-process protection is the job of
/// `acquireLock()`.
class MigrationBusyError extends MigrationError {
  MigrationBusyError({super.message = ''});
}

/// Thrown when a migration would violate one of the configured policies of
/// `MigrationOptions` (e.g., a downgrade when `allowDowngrades` is `false`).
///
/// Policy errors are raised before anything is executed or recorded.
class MigrationPolicyError extends MigrationError {
  /// The policy that was violated.
  final MigrationPolicyKind policy;

  MigrationPolicyError({super.message = '', required this.policy});

  @override
  String toString() => '$runtimeType [${policy.name}]: $message';
}

/// Thrown by `migrate()` when `MigrationOptions.validateOnMigrate` is enabled
/// and `validate()` found one or more [ValidationSeverity.error] issues.
class MigrationValidationError extends MigrationError {
  /// The error-severity issues that blocked the migration.
  final List<MigrationValidationIssue> issues;

  MigrationValidationError({super.message = '', this.issues = const []});

  @override
  String toString() {
    final buffer = StringBuffer('$runtimeType${message.isNotEmpty ? ': $message' : ''}');
    for (final issue in issues) {
      buffer.write('\n  - [${issue.code.name}] ${issue.message}');
    }
    return buffer.toString();
  }
}
