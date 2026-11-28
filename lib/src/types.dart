import 'package:pub_semver/pub_semver.dart';

/// The lowest possible migration version, used as the implicit "from" version
/// of fresh databases that have no recorded version yet.
const String minMigrationVersion = '0.0.1-alpha+0';

/// The result record returned after executing a database migration.
///
/// **Properties:**
/// - [started] - The [DateTime] when the migration process began execution
/// - [completed] - The [DateTime] when the migration process finished execution
/// - [message] - A human-readable description of the migration result, including
///   duration and version transition (e.g., "Migrated from 1.0.0 ➡ 2.0.0 in 3 seconds.")
/// - [direction] - Whether the migration was an upgrade ([MigrationDirection.up]),
///   a downgrade ([MigrationDirection.down]) or a no-op ([MigrationDirection.none])
/// - [path] - The name of the migrations directory that was processed
/// - [fromVersion] - The database version before migration started (empty string if no prior version)
/// - [toVersion] - The database version after migration completed
/// - [files] - The complete list of all the migration files that were successfully executed, each containing:
///   - `name` - The file name (with relative path from the migrations directory)
///   - `checksum` - The SHA-256 checksum of the file contents (if checksums are enabled)
/// - [checksum] - The migration files' checksum of the target database version ([toVersion]). Empty if checksums are not enabled.
/// - [warnings] - Non-fatal notes collected during the migration (e.g., skipped items with invalid
///   semantic versions, versions missing `down` files when [MissingDownPolicy.warn] is configured,
///   or validation warnings).
///
/// **Example:**
/// ```dart
/// final result = await db.migrate(version: '2.0.0');
/// print('Migrated from ${result.fromVersion} to ${result.toVersion} (${result.direction.name})');
/// print('Executed files: ${result.files.map((f) => f.name).join(", ")}');
/// print('Duration: ${result.completed.difference(result.started).inSeconds} seconds');
/// ```
typedef MigrationResult = ({
  DateTime started,
  DateTime completed,
  String message,
  MigrationDirection direction,
  String path,
  String fromVersion,
  String toVersion,
  String checksum,
  List<({String name, String checksum})> files,
  List<String> warnings,
});

/// A single record of the migration history ledger, as stored in the database's
/// version (history) table.
///
/// Rows are returned oldest-first. Implementations of `queryHistory()` must
/// return an empty list when the history table doesn't exist or has no records.
///
/// [version] is required; [checksum] and [comment] default to empty strings.
/// The audit fields [appliedAt], [direction] and [duration] are optional —
/// leave them `null` when the history table doesn't store them. The core
/// doesn't functionally depend on the audit fields, but they enable full audit
/// trails and future validations.
///
/// Instances compare by value (all fields), so ordinary equality works in
/// tests and callers.
///
/// **Example:**
/// ```dart
/// MigrationHistoryRecord(version: '1.0.0')
/// MigrationHistoryRecord(
///   version: '1.0.0',
///   checksum: 'abc123...',
///   comment: 'deploy',
///   appliedAt: DateTime.utc(2026),
///   direction: MigrationDirection.up,
///   duration: Duration(seconds: 2),
/// )
/// ```
class MigrationHistoryRecord {
  const MigrationHistoryRecord({
    required this.version,
    this.checksum = '',
    this.comment = '',
    this.appliedAt,
    this.direction,
    this.duration,
  });

  /// The version recorded by the migration.
  final String version;

  /// The stored checksum (empty if checksums were not enabled when recorded).
  final String checksum;

  /// The stored comment (empty if none).
  final String comment;

  /// When the migration was applied (`null` when not stored).
  final DateTime? appliedAt;

  /// Whether the recorded migration was an upgrade, downgrade or a no-op
  /// (baseline/repair); `null` when not stored.
  final MigrationDirection? direction;

  /// How long the migration took to execute (`null` when not stored).
  final Duration? duration;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MigrationHistoryRecord &&
          other.version == version &&
          other.checksum == checksum &&
          other.comment == comment &&
          other.appliedAt == appliedAt &&
          other.direction == direction &&
          other.duration == duration;

  @override
  int get hashCode => Object.hash(version, checksum, comment, appliedAt, direction, duration);

  @override
  String toString() =>
      'MigrationHistoryRecord(version: $version, checksum: $checksum, comment: $comment'
      '${appliedAt != null ? ', appliedAt: $appliedAt' : ''}'
      '${direction != null ? ', direction: ${direction!.name}' : ''}'
      '${duration != null ? ', duration: ${duration!.inMilliseconds}ms' : ''})';
}

/// A read-only description of what a [Migratable.migrate] call would execute,
/// produced by `Migratable.plan()`.
///
/// - [direction] - The detected migration direction
/// - [fromVersion] - The current database version (empty if none is recorded)
/// - [toVersion] - The resolved target version
/// - [path] - The name of the migrations directory
/// - [files] - The migration files that would be executed, in order
/// - [missingDownVersions] - Versions on the downgrade path that have `up` but no `down` files
/// - [warnings] - Non-fatal notes (e.g., skipped items with invalid semantic versions)
/// - [baselineVersion] - The version that an automatic baseline would record first
///   (empty when no automatic baseline applies; see `MissingHistoryPolicy.baseline`)
/// - [checksum] - The checksum of the target version's `up` files (empty if checksums are disabled)
typedef MigrationPlan = ({
  MigrationDirection direction,
  String fromVersion,
  String toVersion,
  String path,
  List<({String name, String checksum})> files,
  List<String> missingDownVersions,
  List<String> warnings,
  String baselineVersion,
  String checksum,
});

/// A single finding produced by `Migratable.validate()`.
///
/// - [severity] - Whether the issue blocks migration ([ValidationSeverity.error])
///   or is informational ([ValidationSeverity.warning])
/// - [code] - The category of the issue
/// - [message] - A human-readable description
/// - [version] - The migration version the issue refers to (empty if not version-specific)
typedef MigrationValidationIssue = ({ValidationSeverity severity, ValidationCode code, String message, String version});

/// The outcome of a `Migratable.repair()` call.
///
/// - [repaired] - The number of issues that were fixed
/// - [remaining] - The issues that could not be fixed: checksum mismatches of
///   older rows when `updateHistoryChecksum()` is not implemented (appending a
///   corrected row would rewind the current version), plus all non-checksum
///   issues, which require implementation-specific handling
/// - [message] - A human-readable summary
typedef MigrationRepairReport = ({int repaired, List<MigrationValidationIssue> remaining, String message});

/// What `Migratable.migrate()` should do when the database has no recorded
/// version (the history table is missing or has zero records).
enum MissingHistoryPolicy {
  /// Run every migration from the oldest available version up to the target.
  /// Appropriate for fresh databases.
  fromScratch,

  /// Refuse to migrate and throw a [MigrationPolicyError]. The caller must then
  /// either opt into [fromScratch]/[baseline] explicitly, or record a starting
  /// point with `Migratable.baseline()`.
  fail,

  /// Consult `Migratable.isDatabaseEmpty()`:
  /// - database empty (or unknown): behave as [fromScratch]
  /// - database non-empty: record a baseline row for
  ///   `MigrationOptions.baselineVersion` (default: the oldest version found on
  ///   disk) without executing its files, then migrate from that version to the
  ///   target.
  baseline,
}

/// What to do when a version on the downgrade path has `up` files but no
/// `down` files, i.e. the downgrade cannot fully revert the schema.
enum MissingDownPolicy {
  /// Skip the version silently (the pre-0.4 behavior). The database is still
  /// recorded at the target version even though the schema was not fully reverted.
  ignore,

  /// Perform the downgrade but add a note to the result's `warnings`.
  warn,

  /// Refuse to downgrade and throw a [MigrationPolicyError] before anything is
  /// executed.
  fail,
}

/// The transaction granularity of a migration run.
enum ExecutionScope {
  /// All migration files of all versions, plus the history records, run inside a
  /// single transaction. A failure rolls everything back (on databases with
  /// transactional DDL).
  singleTransaction,

  /// Each version runs in its own transaction and records itself in the history
  /// ledger as soon as it completes. On databases without transactional DDL
  /// (e.g. MySQL, MSSQL), a crashed run can resume from the last fully applied
  /// version instead of re-executing everything.
  ///
  /// Ignored (with a warning) when the caller passes an external transaction
  /// context (`ctx`) to `Migratable.migrate()`.
  perVersion,
}

/// The severity of a [MigrationValidationIssue].
enum ValidationSeverity {
  /// Blocks migration when `MigrationOptions.validateOnMigrate` is enabled.
  error,

  /// Informational; reported in the result's `warnings` but never blocking.
  warning,
}

/// The category of a [MigrationValidationIssue].
enum ValidationCode {
  /// A version string in the database or the migrations directory is not valid semver.
  invalidVersion,

  /// The checksum stored in the history ledger doesn't match the checksum
  /// calculated from the migration files on disk.
  checksumMismatch,

  /// The history ledger references a version that has no migration files on disk
  /// (deleted or renamed migrations).
  missingMigration,

  /// A version on disk is older than the current database version but is not
  /// covered by any history ledger row; if it was added after the fact, it will
  /// never be executed.
  outOfOrder,

  /// The database has a current version but the history ledger is empty.
  emptyHistory,
}

/// The policy that a [MigrationPolicyError] refers to.
enum MigrationPolicyKind {
  /// `MigrationOptions.allowDowngrades` is `false`.
  downgrade,

  /// `MigrationOptions.onMissingHistory` is [MissingHistoryPolicy.fail].
  missingHistory,

  /// `MigrationOptions.missingDownPolicy` is [MissingDownPolicy.fail].
  missingDown,

  /// `MigrationOptions.allowPrereleases` is `false` and the target is a pre-release.
  prerelease,

  /// A `baseline` / `repair` precondition was violated (e.g., baselining a
  /// database that already has a version without `force: true`).
  baseline,
}

/// Represents the direction of a database migration operation.
///
/// Migration direction indicates whether the database schema is moving forward
/// to a newer version ([up], upgrade) or backward to an older version ([down], downgrade).
///
/// **Example:**
/// ```dart
/// final direction = MigrationDirection.fromVersions(
///   Version.parse('1.0.0'),
///   Version.parse('2.0.0'),
/// );
/// print(direction); // MigrationDirection.up
/// ```
enum MigrationDirection {
  /// Indicates an upgrade migration to a newer version.
  up,

  /// Indicates a downgrade migration to an older version.
  down,

  /// Indicates no migration due to source/target version match.
  none;

  /// Creates a [MigrationDirection] by comparing two versions.
  ///
  /// Returns [down] if [from] is greater than [to] (downgrade),
  /// otherwise returns [up] (upgrade).
  ///
  /// **Parameters:**
  /// - [from] - The current/starting version
  /// - [to] - The target/destination version
  factory MigrationDirection.fromVersions(Version? from, Version to) {
    final fromVersion = from ?? Version.parse(minMigrationVersion);
    if (fromVersion == to) return none;

    return fromVersion < to ? up : down;
  }

  /// Creates a [MigrationDirection] from a string code ('up', 'down', or 'none').
  ///
  /// Returns [none] if the provided code doesn't match any valid direction.
  ///
  /// **Parameters:**
  /// - [code] - The string representation of the migration direction
  factory MigrationDirection.fromCode(String code) {
    return MigrationDirection.values.firstWhere((e) => e.name == code, orElse: () => MigrationDirection.none);
  }
}
