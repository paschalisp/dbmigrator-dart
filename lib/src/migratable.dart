import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:pub_semver/pub_semver.dart';

import 'errors.dart';
import 'options.dart';
import 'types.dart';
import 'utils.dart';

/// Internal, fully-resolved execution plan: the public [MigrationPlan] record
/// plus everything [_execute] needs (grouping per version, parsed versions,
/// automatic baseline target and up-file checksums).
class _ExecutionPlan {
  _ExecutionPlan({
    required this.plan,
    required this.filesByVersion,
    required this.currentRecord,
    required this.currVer,
    required this.targVer,
    required this.baselineAt,
    required this.upChecksums,
    required this.skippedNote,
  });

  final MigrationPlan plan;

  /// Files to execute, grouped and ordered by version (names already normalized).
  final Map<String, List<({String name, String checksum})>> filesByVersion;

  /// The database version/checksum record the plan was built from.
  final ({String version, String checksum})? currentRecord;

  /// The parsed current database version (`null` when none is recorded).
  final Version? currVer;

  /// The parsed target version.
  final Version targVer;

  /// The version an automatic baseline records first (empty when none).
  final String baselineAt;

  /// Combined `up`-files checksum per version (empty when checksums are disabled).
  final Map<String, String> upChecksums;

  /// Note about skipped items with invalid semantic versions (empty when none).
  final String skippedNote;
}

/// A mixin that provides database migration functionality with support for semantic versioning.
///
/// This mixin enables database migration capabilities for any class that implements the required
/// abstract methods. It supports both upgrade and downgrade operations, version tracking with
/// optional checksums, safety policies, validation, and two organizational modes for migration files.
///
/// **Migration Organization:**
/// - **File-based**: Migration files named with semantic versions (e.g., `1.0.0.up.sql`, `1.2.0-beta_schema.up.sql`)
/// - **Directory-based**: Migrations organized in version-named directories (e.g., `migrations/1.0.0/init.up.sql`)
///
/// **Key Features:**
/// - Semantic versioning support using the [pub_semver](https://pub.dev/packages/pub_semver) package
/// - Automatic detection of upgrade/downgrade paths based on current and target versions
/// - Safety policies (since 0.4.0, safe by default): downgrade permission, missing-history handling
///   (including baseline adoption of existing databases), incomplete-downgrade protection,
///   pre-release targets and pre-migration validation — see [MigrationOptions]
/// - Dry-run planning via [plan], integrity checks via [validate], existing-database adoption via
///   [baseline] and checksum realignment via [repair]
/// - Optional SHA-256 checksum verification for migration integrity
/// - Transaction-based execution (single transaction or per version, see [ExecutionScope])
/// - Configurable retry logic and timeouts
/// - Lifecycle callbacks: [beforeMigrate], [afterMigrate], [beforeEachFile], [afterEachFile]
/// - Support for custom file naming patterns via regex
///
/// **Implementation Requirements:**
/// Classes using this mixin must implement:
/// - [migrationOptions] - Configuration for migration behavior and safety policies
/// - [queryVersion] - Retrieve current database version and checksum
/// - [queryHistory] - Retrieve the full migration history ledger (oldest-first)
/// - [saveVersion] - Store the new migration history status to the database
/// - [transaction] - Execute operations within a database transaction
/// - [execute] - Execute a command or statement against the database
///
/// Classes using this mixin can optionally override:
/// - [isDatabaseEmpty] - Report whether the database has no user objects (enables
///   [MissingHistoryPolicy.baseline] to distinguish fresh from existing databases)
/// - [updateHistoryChecksum] - Update a history row's checksum in place (enables
///   [repair] to fix older rows)
/// - [isRetryable] - Determine if an error should trigger a retry
/// - [acquireLock] - Acquire a migration lock for clustered environments
/// - [releaseLock] - Release the migration lock
/// - [beforeMigrate], [afterMigrate], [beforeEachFile], [afterEachFile] - Lifecycle callbacks
/// - [onMigrateFailed] - Notified with the error and plan when [migrate] fails
///
/// **Important:** Lock/unlock, version queries, and migration execution
/// must all run on the **same database connection** (session). Using a
/// connection pool may cause advisory locks or session state to be lost
/// between calls. Use a dedicated connection for the entire migration
/// lifecycle.
///
/// **Example:**
/// ```dart
/// class MyDatabase with Migratable {
///   @override
///   final MigrationOptions migrationsOptions = MigrationOptions(
///     path: './migrations',
///     directoryBased: false,
///     checksums: true,
///   );
///
///   @override
///   Future<({String version, String checksum})> queryVersion() async {
///     // Query the latest version from your database's history table
///     return (version: '1.0.0', checksum: 'abc123...');
///   }
///
///   @override
///   Future<List<MigrationHistoryRecord>> queryHistory() async {
///     // Query every history row, oldest-first ([] when the table is missing or empty)
///     return [(version: '1.0.0', checksum: 'abc123...', comment: '')];
///   }
///
///   @override
///   Future<void> transaction(Future<void> Function(dynamic ctx) fn) async {
///     // Begin transaction, execute fn, commit or rollback
///   }
///
///   @override
///   Future<void> execute(String file, {ctx}) async {
///     // Execute migration file SQL statements
///   }
/// }
///
/// // Usage
/// final db = MyDatabase();
/// final result = await db.migrate(version: '2.0.0');
/// print(result.message); // "Migrated from 1.0.0 ➡ 2.0.0 in 3 seconds."
/// ```
///
/// **Version Comparison:**
/// - Current version < Target version → Executes upgrade migrations
/// - Current version > Target version → Executes downgrade migrations (when allowed)
/// - Current version = Target version → Verifies checksums (if enabled) and skips migration
/// - No current version → Applies [MigrationOptions.onMissingHistory]
///
/// **Error Handling:**
/// - Throws [MigrationInvalidVersionError] for invalid version formats
/// - Throws [MigrationPolicyError] when a configured policy forbids the migration
/// - Throws [MigrationValidationError] when pre-migration validation finds errors
/// - Throws [MigrationChecksumMismatchError] when checksums don't match
/// - Throws [MigrationTimeoutError] when a database metadata operation exceeds
///   [MigrationOptions.timeout]
/// - Throws [MigrationBusyError] when a mutating operation is already running on
///   the same instance
/// - Throws [MigrationError] when migration file execution fails
/// - Automatically rolls back transactions on failure
///
/// See also:
/// - [MigrationOptions] for configuration details
/// - [MigrationResult] for migration execution results
mixin Migratable {
  static const minVersion = minMigrationVersion;

  /// Whether a mutating operation (migrate/baseline/repair) is currently
  /// running on this instance. Guards against in-process concurrency;
  /// cross-process protection is the job of [acquireLock].
  bool _busy = false;

  /// Gets the configuration options for database migrations.
  MigrationOptions get migrationOptions;

  // region Overridable methods
  /// Whether the given error is transient and the migration should be retried.
  ///
  /// Return `true` for recoverable errors such as connection failures, lock
  /// timeouts, and deadlocks.
  ///
  /// Defaults to `false` (no retry).
  bool isRetryable(Object error) => false;

  /// Queries and returns the current database version and checksum.
  ///
  /// Returns a version/checksum strings record representing the current version
  /// in semantic versioning format (e.g., "1.2.3").
  ///
  /// Returns a record of empty strings if no version has been set.
  Future<({String version, String checksum})?> queryVersion();

  /// Queries and returns the full migration history ledger, oldest-first.
  ///
  /// Return every row of the configured
  /// [MigrationOptions.versionTable], and an **empty list** when the table
  /// doesn't exist or has no records. The framework uses the ledger for
  /// [validate] (checksum drift, deleted migrations), [repair] and
  /// [ExecutionScope.perVersion] crash-resume.
  ///
  /// **Example:**
  /// ```dart
  /// @override
  /// Future<List<MigrationHistoryRecord>> queryHistory() async {
  ///   final rows = await _conn.execute(
  ///     'SELECT version, checksum, comment FROM ${migrationOptions.versionTable} ORDER BY id ASC',
  ///   );
  ///   return [
  ///     for (final row in rows.map((r) => r.toColumnMap()))
  ///       MigrationHistoryRecord(
  ///         version: row['version'] as String? ?? '',
  ///         checksum: row['checksum'] as String? ?? '',
  ///         comment: row['comment'] as String? ?? '',
  ///         // Audit fields — omit the ones your table doesn't store
  ///         // appliedAt: ..., direction: ..., duration: ...
  ///       ),
  ///   ];
  /// }
  /// ```
  Future<List<MigrationHistoryRecord>> queryHistory();

  /// Whether the database has no user objects (tables, views, etc.) at all.
  ///
  /// Only consulted when [MigrationOptions.onMissingHistory] is
  /// [MissingHistoryPolicy.baseline] and no version is recorded:
  /// - `false` (non-empty database): a baseline row is recorded for
  ///   [MigrationOptions.baselineVersion] (default: the oldest version on disk)
  ///   and migrations run from there.
  /// - `true` (empty database): all migrations run from scratch.
  /// - `null` (default, unknown): treated as empty, with a warning.
  ///
  /// Detect existing user tables (excluding the version table itself),
  /// e.g. via `information_schema`.
  Future<bool?> isDatabaseEmpty() async => null;

  /// Commits the new database migration version to the migration history table.
  ///
  /// This method persists the current migration state to the database by recording
  /// the version and checksum (if enabled) in the version tracking table. It is
  /// executed within the same transaction as the migration file statements, just
  /// before the transaction is committed.
  ///
  /// **Parameters:**
  /// - [result] - The migration result with important information about the migration, such as the the applied target version and its checksum.
  /// - [ctx] - The transaction context in which to execute the version update in the migration history table.
  /// - [comment] - An optional comment to store with the history record.
  ///
  /// **Notes:**
  /// - Insert or update the version record in the configured [MigrationOptions.versionTable]
  /// - Store the current migration version and checksum (if checksums are enabled)
  /// - Use the provided transaction context to ensure atomic execution
  ///
  /// Note that [result] may be an intermediate record when
  /// [ExecutionScope.perVersion] is configured (one record per applied version),
  /// or a baseline/repair record with `direction: MigrationDirection.none` and
  /// no files (distinguishable by the `comment`).
  ///
  /// **Throws:**
  /// May throw database-specific exceptions if the version update fails.
  ///
  /// **Example:**
  /// ```dart
  /// @override
  /// Future<void> saveVersion({required MigrationResult result, dynamic ctx, String? comment}) async {
  ///   await execute(
  ///     'INSERT INTO ${migrationOptions.versionTable} (version, checksum, comment) VALUES (?, ?, ?)',
  ///     ctx: ctx,
  ///   );
  /// }
  /// ```
  Future<void> saveVersion({required MigrationResult result, dynamic ctx, String? comment});

  /// Updates the checksum stored for [version] in the history ledger in place,
  /// returning `true` on success.
  ///
  /// Optional. Used by [repair] to fix checksum mismatches of **any** history
  /// row, including older rows that cannot be fixed by appending a new row
  /// (appending would rewind the current version). The default implementation
  /// returns `false` (unsupported), in which case [repair] falls back to
  /// appending a corrected row for the current version only, and reports other
  /// mismatches as remaining issues.
  ///
  /// Update **all** rows of [version] (or the latest row of that version),
  /// consistent with your ledger semantics.
  Future<bool> updateHistoryChecksum(String version, String checksum) async => false;

  /// Executes a command or statement within a transaction context.
  ///
  /// **Parameters:**
  /// - [cmd] - The SQL command string to execute
  /// - [ctx] - Optional transaction context
  ///
  /// **Throws:**
  /// May throw database-specific exceptions on execution failure.
  Future<dynamic> execute(Object cmd, {dynamic ctx});

  // region Locking/transaction methods
  /// Acquires a migration lock to prevent concurrent migration execution
  /// in clustered environments.
  ///
  /// The lock should be held for the duration of the migration and released
  /// by [releaseLock]. If locking is not needed, simply leave the default
  /// no-op implementation.
  ///
  /// **Throws:** if the lock cannot be acquired within the configured timeout.
  Future<void> acquireLock() async {}

  /// Releases the migration lock acquired by [acquireLock].
  ///
  /// This is called in a `finally` block, so it will execute even if the
  /// migration fails.
  Future<void> releaseLock() async {}

  /// Ensures the backing storage for the migration history exists — typically
  /// the schema, the [MigrationOptions.versionTable] and its indexes.
  ///
  /// Called by [migrate], [baseline] and [repair] immediately after
  /// [acquireLock] and before any history is read, so the DDL is serialized
  /// under the lock. It is **never** called by the read-only [plan] and
  /// [validate], which therefore stay free of side effects and work with a
  /// database role that has no CREATE privilege.
  ///
  /// Only called when [MigrationOptions.autoCreateVersionTable] is `true`; the
  /// framework gates the call, so implementations don't have to re-check it.
  ///
  /// Because it is public, it can also be invoked directly — for example by a
  /// deploy step running under a privileged role, before the application
  /// migrates under a least-privilege one.
  ///
  /// The default does nothing. Implementations must treat an existing table as
  /// already correct: create only, never `ALTER`.
  Future<void> ensureVersionTable() async {}

  /// Executes a function within a database transaction context.
  ///
  /// This method wraps the provided function in a database transaction, ensuring
  /// that all operations within the function are executed atomically. If the function
  /// completes successfully, the transaction is committed. If an error occurs, the
  /// transaction is automatically rolled back.
  ///
  /// **Parameters:**
  /// - [fn] - An asynchronous function that receives a transaction context object
  ///   and performs database operations within the transaction scope.
  ///
  /// **Behavior:**
  /// - Begins a new database transaction
  /// - Executes the provided function with the transaction context
  /// - Commits the transaction if the function completes successfully
  /// - Rolls back the transaction if an exception occurs
  ///
  /// With [ExecutionScope.perVersion], this is called once per migrated version
  /// (plus once for an automatic baseline row, when applicable).
  ///
  /// **Throws:**
  /// May throw exceptions from the provided function or underlying database
  /// transaction operations.
  /// ```
  Future<void> transaction(Future<void> Function(dynamic ctx) fn);
  // endregion

  // region Lifecycle callbacks
  /// Called after the migration plan is built and validated, before any file is
  /// executed. Also called for no-op migrations. The default implementation does nothing.
  Future<void> beforeMigrate(MigrationPlan plan) async {}

  /// Called after a migration completed successfully and its history was saved.
  /// Also called for no-op migrations. Not called when the migration fails.
  /// The default implementation does nothing.
  Future<void> afterMigrate(MigrationResult result) async {}

  /// Called before each migration file is executed, with the transaction context
  /// it will run under. The default implementation does nothing.
  Future<void> beforeEachFile(String file, {dynamic ctx}) async {}

  /// Called after each migration file was executed successfully, with the
  /// transaction context it ran under. The default implementation does nothing.
  Future<void> afterEachFile(String file, {dynamic ctx}) async {}

  /// Called when a [migrate] call fails, with the causing [error] and — when
  /// the failure happened after the plan was built — the [plan] that failed.
  /// [plan] is `null` for failures before planning (e.g., a non-existent target
  /// version or a policy violation).
  ///
  /// Useful for alerting/telemetry. Errors thrown by this callback are
  /// suppressed; the original migration error always propagates.
  /// The default implementation does nothing.
  Future<void> onMigrateFailed(Object error, MigrationPlan? plan) async {}
  // endregion
  // endregion

  // region Migration directory querying methods
  /// Returns a list of available migration versions found in the migrations directory,
  /// along with each version's checksum (if enabled). See [queryMigrationFiles] for the meaning of the parameters.
  ///
  /// Returns a list of available migration versions and their checksums (if enabled),
  /// sorted from oldest to newest, or newest to oldest if downgrading. Empty if none found.
  Future<List<({String name, String checksum})>> queryMigrationVersions(
    String targetVersions, {
    ({String version, String checksum})? current,
    MigrationDirection direction = MigrationDirection.up,
  }) async {
    final versions = (await queryMigrationFiles(targetVersions, current: current, direction: direction));

    return versions.keys.map((v) => (name: v, checksum: versions[v]!.checksum())).toList();
  }

  /// Returns the available migration files found in the migrations directory, grouped by version.
  ///
  /// - [targetVersion] - The version to migrate to. If empty, there is no target boundary.
  /// - [current] - The current database version. If not provided, it is queried using [queryVersion].
  /// - [direction]:
  ///   - [MigrationDirection.up]: `up` files with `current < version <= target`
  ///     (or every version newer than current if [targetVersion] is empty).
  ///   - [MigrationDirection.down]: `down` files with `target < version <= current`
  ///     (or every version down to the oldest if [targetVersion] is empty).
  ///   - [MigrationDirection.none] with a [targetVersion]: auto-mode; behaves as `up` if the target is newer than
  ///     current, as `down` if older, and returns an empty map if equal.
  ///   - [MigrationDirection.none] without a [targetVersion]: lists every version, with both `up` and `down`
  ///     files, without checksums, and ignoring [current].
  ///
  /// Returns a map of migration files with the version as key, empty if none found.
  /// Keys (versions) are sorted from oldest to newest, or newest to oldest for downgrades;
  /// files within a version are sorted in natural order.
  Future<Map<String, List<({String name, String checksum})>>> queryMigrationFiles(
    String targetVersion, {
    ({String version, String checksum})? current,
    MigrationDirection direction = MigrationDirection.up,
    List<String>? skipped,
  }) async {
    // Check if migrations directory exists
    final dir = Directory(migrationOptions.path);
    if (!await dir.exists()) return {};

    Version? currVer;
    Version? targVer;

    // No target with [MigrationDirection.none] lists all versions, of any direction
    final listAll = direction == MigrationDirection.none && targetVersion.isEmpty;

    if (!listAll) {
      current = current ?? await _retry(() => _withTimeout(queryVersion, 'querying the current version'));
      try {
        currVer = (current?.version ?? '').isNotEmpty ? Version.parse(current!.version) : null;
      } catch (_) {
        throw MigrationInvalidVersionError(
          message: 'Current version "${current!.version}" has not a valid version format.',
        );
      }
      if (targetVersion.isNotEmpty) {
        try {
          targVer = Version.parse(targetVersion);
        } catch (_) {
          throw MigrationInvalidVersionError(
            message: 'Target version "$targetVersion" has not a valid version format.',
          );
        }
      }
    }

    // Auto-mode: identify the direction by comparing the current and target versions
    if (direction == MigrationDirection.none && targVer != null) {
      if (currVer != null && currVer == targVer) return {};
      direction = (currVer == null || currVer < targVer) ? MigrationDirection.up : MigrationDirection.down;
    }

    if (direction == MigrationDirection.down && currVer == null) return {};
    if (direction == MigrationDirection.up && targVer != null && currVer != null && targVer <= currVer) return {};
    if (direction == MigrationDirection.down && targVer != null && targVer >= currVer!) return {};

    // Whether a version lies within the requested range
    bool inRange(Version ver) {
      if (listAll) return true;
      if (direction == MigrationDirection.up) {
        return (currVer == null || ver > currVer) && (targVer == null || ver <= targVer);
      }
      return ver <= currVer! && (targVer == null || ver > targVer);
    }

    final versions = <Version, List<({String name, String checksum})>>{};

    // Iterate through all files/dirs in the migrations directory
    if (migrationOptions.directoryBased) {
      await for (final file in dir.list()) {
        // We're only looking for versioned directories; ignore files
        if (file is! Directory) continue;
        final versionStr = p.basename(file.path);

        final Version ver;
        try {
          ver = Version.parse(versionStr);
        } on FormatException {
          if (_looksLikeVersion(versionStr)) skipped?.add(versionStr);
          continue;
        }

        if (!inRange(ver)) continue;

        final files = <({String name, String checksum})>[];

        await for (final item in file.list()) {
          // We're only looking for files; ignore directories
          if (item is! File) continue;
          final name = p.basename(item.path);

          // Check file's name and extract its version info
          final match = migrationOptions.regex.firstMatch(name);
          if (match == null) continue;

          final dir = match.namedGroup('dir');
          if (!_matchesDirection(dir, direction, listAll)) continue;

          String checksum = '';
          if (migrationOptions.checksums && !listAll) {
            checksum = await _fileChecksum(item);
          }

          files.add((name: name, checksum: checksum));
        }

        // Versions without any matching file don't exist
        if (files.isEmpty) continue;

        versions[ver] = (versions[ver] ?? [])
          ..addAll(files)
          ..sort(
            direction == MigrationDirection.down
                ? (a, b) => naturalCompare(b.name, a.name)
                : (a, b) => naturalCompare(a.name, b.name),
          );
      }
    } else {
      await for (final file in dir.list()) {
        // We're only looking for files; ignore directories
        if (file is! File) continue;
        final name = p.basename(file.path);

        // Check file's name and extract its version info
        final match = migrationOptions.regex.firstMatch(name);
        if (match == null) continue;

        final versionStr = match.namedGroup('version');
        if (versionStr == null) continue;

        if (!_matchesDirection(match.namedGroup('dir'), direction, listAll)) continue;

        final Version ver;
        try {
          ver = Version.parse(versionStr);
        } on FormatException {
          skipped?.add(name);
          continue;
        }

        if (!inRange(ver)) continue;

        String checksum = '';
        if (migrationOptions.checksums && !listAll) {
          checksum = await _fileChecksum(file);
        }

        versions[ver] = (versions[ver] ?? [])
          ..add((name: name, checksum: checksum))
          ..sort((a, b) => naturalCompare(a.name, b.name));
      }
    }

    final sortFn = (direction == MigrationDirection.down) ? (a, b) => b.compareTo(a) : (a, b) => a.compareTo(b);

    // Return properly sorted map entries
    return Map.fromEntries(
      (versions.entries.toList()..sort((a, b) => sortFn(a.key, b.key))).map((e) => MapEntry(e.key.toString(), e.value)),
    );
  }
  // endregion

  // region Migration planning, validation and execution
  /// Builds a read-only plan of what [migrate] would execute, without locking,
  /// validating or running anything.
  ///
  /// Applies the same policy guards as [migrate] (downgrades, missing history,
  /// pre-releases, incomplete downgrade paths), so it throws the same
  /// [MigrationPolicyError] / [MigrationInvalidVersionError] when the migration
  /// would be refused.
  ///
  /// **Parameters:** see [migrate]; [current] avoids re-querying the database version.
  Future<MigrationPlan> plan({
    String version = '',
    bool latest = false,
    ({String version, String checksum})? current,
  }) async {
    final all = await queryMigrationFiles('', direction: MigrationDirection.none);
    final target = all.resolveTarget(version, latest: latest);
    final ep = await _buildPlan(target: target, all: all, current: current);
    return ep.plan;
  }

  /// Performs database migration to the specified target version.
  ///
  /// This method handles both upgrade (migrating to a newer version) and downgrade
  /// (reverting to an older version) operations by comparing the current database
  /// version with the target version and executing the appropriate migration files,
  /// subject to the safety policies of [MigrationOptions].
  ///
  /// **Parameters:**
  /// - [version] - The target version to migrate to. It must be an existing version, i.e. one having
  ///   at least one migration file (`up` or `down`), otherwise [MigrationInvalidVersionError] is thrown
  ///   before anything is executed.
  /// - [latest] - If `true`, migrates to the newest existing version. [version] must then be left empty.
  /// - [current] - Optional current database version and checksum. If not provided,
  ///   will be queried using [queryVersion].
  /// - [ctx] - The database transaction context in which all migration executions will run through.
  /// - [comment] - A comment to optionally add to the migration history table.
  ///
  /// **Returns:**
  /// A [MigrationResult] record containing the direction, version transition,
  /// executed files, checksum, warnings and timing of the migration.
  ///
  /// **Behavior:**
  /// - Fails early (before locking) if the target version doesn't exist
  /// - Acquires a lock before querying for the current version
  /// - Applies the configured policies: [MigrationOptions.allowDowngrades],
  ///   [MigrationOptions.onMissingHistory] (including automatic baseline),
  ///   [MigrationOptions.allowPrereleases] and [MigrationOptions.missingDownPolicy]
  /// - Runs [validate] first when [MigrationOptions.validateOnMigrate] is enabled
  /// - Executes migration files within a transaction context (single transaction,
  ///   or one per version when [ExecutionScope.perVersion] is configured)
  /// - Automatically rolls back on failure and throws [MigrationError]
  /// - Releases the lock acquired when starting the migration process
  /// - Returns early if no migration files are found
  /// - Retries command executions as dictated by the [MigrationOptions.retries] and
  ///   [MigrationOptions.retryDelay] options
  ///
  /// **Throws:**
  /// - [MigrationInvalidVersionError] if current or target version format is invalid, or the target version doesn't exist
  /// - [MigrationPolicyError] if a configured policy forbids the migration
  /// - [MigrationValidationError] if pre-migration validation finds errors
  /// - [MigrationTimeoutError] if a database metadata operation exceeds [MigrationOptions.timeout]
  /// - [MigrationBusyError] if another mutating operation is already running on this instance
  /// - [MigrationError] if any migration file execution fails
  ///
  /// On any failure, [onMigrateFailed] is notified before the error propagates.
  ///
  /// **Example:**
  /// ```dart
  /// final result = await migrate(version: '2.0.0');
  /// print(result.message); // "Migrated from 1.0.0 ➡ 2.0.0 in 3 seconds."
  /// ```
  Future<MigrationResult> migrate({
    String version = '',
    bool latest = false,
    ({String version, String checksum})? current,
    dynamic ctx,
    String? comment,
  }) {
    return _guard(() async {
      _ExecutionPlan? ep;
      try {
        // Fail early, before locking, if the target version doesn't exist
        final all = await queryMigrationFiles('', direction: MigrationDirection.none);
        final target = all.resolveTarget(version, latest: latest);

        await _retry(() => _withTimeout(acquireLock, 'acquiring the migration lock'));
        try {
          await _ensureStorage();
          ep = await _buildPlan(target: target, all: all, current: current);
          return await _execute(ep, ctx: ctx, comment: comment);
        } finally {
          try {
            await _retry(() => _withTimeout(releaseLock, 'releasing the migration lock'));
          } catch (_) {}
        }
      } catch (e) {
        await _notifyFailure(e, ep?.plan);
        rethrow;
      }
    });
  }

  /// Records a version in the migration history **without executing any
  /// migration files**, so that an existing database can be adopted by the
  /// migration framework.
  ///
  /// Typical use: a database that already has the schema of version `X` (created
  /// before migrations were introduced) is baselined at `X`, and subsequent
  /// `migrate()` calls only run versions newer than `X`.
  ///
  /// The recorded checksum is the one calculated from the target version's `up`
  /// files (when checksums are enabled), so later [validate] calls pass.
  ///
  /// **Parameters:**
  /// - [version] - The version to baseline at. Must exist on disk.
  ///   Defaults to the newest existing version when both [version] and [latest] are empty.
  /// - [latest] - Baseline at the newest existing version.
  /// - [force] - Allow baselining even when the database already has a recorded
  ///   version (a new history row is appended).
  /// - [comment] - Comment for the history record. Defaults to `'baseline'`.
  /// - [ctx] - Optional external transaction context.
  ///
  /// **Throws:**
  /// - [MigrationInvalidVersionError] if the version doesn't exist or is invalid
  /// - [MigrationPolicyError] if the database already has a version and [force] is `false`
  /// - [MigrationBusyError] if another mutating operation is already running on this instance
  Future<MigrationResult> baseline({
    String version = '',
    bool latest = false,
    bool force = false,
    String? comment,
    dynamic ctx,
  }) {
    return _guard(() async {
      if (version.isEmpty && !latest) latest = true;

      final all = await queryMigrationFiles('', direction: MigrationDirection.none);
      final target = all.resolveTarget(version, latest: latest);

      await _retry(() => _withTimeout(acquireLock, 'acquiring the migration lock'));
      try {
        await _ensureStorage();
        final current = await _retry(() => _withTimeout(queryVersion, 'querying the current version'));
        if ((current?.version ?? '').isNotEmpty && !force) {
          throw MigrationPolicyError(
            policy: MigrationPolicyKind.baseline,
            message:
                'Database already has a recorded version (${current!.version}); pass force: true to baseline anyway.',
          );
        }

        final targVer = Version.parse(target);
        final started = DateTime.now();
        final checksum = migrationOptions.checksums ? (await _allUpChecksums())[targVer.toString()] ?? '' : '';

        final result = _buildRecord(
          message: 'Baselined database at version $targVer; no migration files were executed.',
          direction: MigrationDirection.none,
          fromVersion: current?.version ?? '',
          toVersion: targVer.toString(),
          checksum: checksum,
          files: const [],
          started: started,
        );

        if (ctx != null) {
          await _withTimeout(
            () => saveVersion(result: result, ctx: ctx, comment: comment ?? 'baseline'),
            'saving the baseline version',
          );
        } else {
          await transaction(
            (txCtx) => _withTimeout(
              () => saveVersion(result: result, ctx: txCtx, comment: comment ?? 'baseline'),
              'saving the baseline version',
            ),
          );
        }

        return result;
      } finally {
        try {
          await _retry(() => _withTimeout(releaseLock, 'releasing the migration lock'));
        } catch (_) {}
      }
    });
  }

  /// Performs a read-only integrity check of the database state against the
  /// migrations directory, without locking or changing anything.
  ///
  /// **Checks performed:**
  /// - The current version and every history row are valid semver
  ///   ([ValidationCode.invalidVersion], error)
  /// - Every history row's stored checksum matches the checksum calculated from
  ///   the version's `up` files on disk, when checksums are enabled and a
  ///   checksum was stored ([ValidationCode.checksumMismatch], error)
  /// - Every history row's version still exists on disk
  ///   ([ValidationCode.missingMigration], error)
  /// - A current version exists but the history ledger is empty
  ///   ([ValidationCode.emptyHistory], warning)
  /// - A version on disk older than the current version is not covered by any
  ///   history row ([ValidationCode.outOfOrder], warning)
  ///
  /// Returns the list of found issues (empty when everything is consistent).
  /// [migrate] runs this automatically when [MigrationOptions.validateOnMigrate]
  /// is enabled, throwing [MigrationValidationError] for error-severity issues.
  ///
  /// **Parameters:**
  /// - [current] - Optional current database version and checksum; queried when not provided.
  Future<List<MigrationValidationIssue>> validate({({String version, String checksum})? current}) async {
    final issues = <MigrationValidationIssue>[];

    final cur =
        current ??
        await _retry(() => _withTimeout(queryVersion, 'querying the current version')) ??
        (version: '', checksum: '');
    final history = await _retry(() => _withTimeout(queryHistory, 'querying the migration history'));
    final disk = await queryMigrationFiles('', direction: MigrationDirection.none);
    final upChecksums = migrationOptions.checksums ? await _allUpChecksums() : const <String, String>{};

    Version? currVer;
    if (cur.version.isNotEmpty) {
      try {
        currVer = Version.parse(cur.version);
      } catch (e) {
        issues.add((
          severity: ValidationSeverity.error,
          code: ValidationCode.invalidVersion,
          message: 'Current version "${cur.version}" is not valid semver: $e',
          version: cur.version,
        ));
      }
    }

    if (history.isEmpty && currVer != null) {
      issues.add((
        severity: ValidationSeverity.warning,
        code: ValidationCode.emptyHistory,
        message: 'Database has current version $currVer but the migration history ledger is empty.',
        version: currVer.toString(),
      ));
    }

    final rowVersions = <Version>[];
    for (final row in history) {
      final Version rowVer;
      try {
        rowVer = Version.parse(row.version);
      } catch (e) {
        issues.add((
          severity: ValidationSeverity.error,
          code: ValidationCode.invalidVersion,
          message: 'History row version "${row.version}" is not valid semver: $e',
          version: row.version,
        ));
        continue;
      }
      rowVersions.add(rowVer);

      final key = rowVer.toString();
      if (!disk.containsKey(key)) {
        issues.add((
          severity: ValidationSeverity.error,
          code: ValidationCode.missingMigration,
          message: 'History references version $key but no migration files exist on disk for it.',
          version: key,
        ));
        continue;
      }

      if (migrationOptions.checksums && row.checksum.isNotEmpty) {
        final calculated = upChecksums[key] ?? '';
        if (calculated != row.checksum) {
          issues.add((
            severity: ValidationSeverity.error,
            code: ValidationCode.checksumMismatch,
            message: 'Checksum mismatch for version $key. Stored: [${row.checksum}]. Calculated: [$calculated].',
            version: key,
          ));
        }
      }
    }

    // Conservative out-of-order check: flags versions on disk that are older than
    // the current version and are not covered by any history row at or above them.
    if (currVer != null && history.isNotEmpty) {
      for (final key in disk.keys) {
        final Version ver;
        try {
          ver = Version.parse(key);
        } catch (_) {
          continue;
        }
        if (ver >= currVer) continue;
        final covered = rowVersions.any((r) => r >= ver);
        if (!covered) {
          issues.add((
            severity: ValidationSeverity.warning,
            code: ValidationCode.outOfOrder,
            message:
                'Version $key on disk is older than the current version $currVer but is not covered by any history '
                'row; if it was added after that version was applied, it will never be executed.',
            version: key,
          ));
        }
      }
    }

    return issues;
  }

  /// Repairs the migration history after intentional changes, realigning stored
  /// checksums with the files on disk.
  ///
  /// Repairs [ValidationCode.checksumMismatch] issues:
  /// - via an in-place update of **any** row when [updateHistoryChecksum] is
  ///   implemented (returns `true`)
  /// - otherwise, only for the **current** version, by appending a corrected
  ///   history row (appending a row for an older version would rewind the
  ///   database's current version)
  ///
  /// Issues that cannot be repaired here (older-row mismatches without in-place
  /// update support, deleted migrations, invalid versions) are returned in
  /// [MigrationRepairReport.remaining] for implementation-specific handling.
  ///
  /// Runs [validate] first and acquires the migration lock.
  ///
  /// **Parameters:**
  /// - [comment] - Comment for appended history records. Defaults to `'repair'`.
  Future<MigrationRepairReport> repair({String? comment}) {
    return _guard(() async {
      await _retry(() => _withTimeout(acquireLock, 'acquiring the migration lock'));
      try {
        await _ensureStorage();
        final current = await _retry(() => _withTimeout(queryVersion, 'querying the current version'));
        final issues = await validate(current: current);

        String currKey = '';
        if ((current?.version ?? '').isNotEmpty) {
          try {
            currKey = Version.parse(current!.version).toString();
          } catch (_) {}
        }

        final upChecksums = migrationOptions.checksums ? await _allUpChecksums() : const <String, String>{};
        final remaining = <MigrationValidationIssue>[];
        var repaired = 0;

        for (final issue in issues) {
          if (issue.code == ValidationCode.checksumMismatch) {
            final correct = upChecksums[issue.version] ?? '';
            if (correct.isNotEmpty) {
              // Prefer the in-place update: it can fix any row, including older ones
              final updated = await _withTimeout(
                () => updateHistoryChecksum(issue.version, correct),
                'updating the stored checksum of version ${issue.version}',
              );
              if (updated) {
                repaired++;
                continue;
              }

              // Fallback: append a corrected row, only safe for the current version
              if (currKey.isNotEmpty && issue.version == currKey) {
                final result = _buildRecord(
                  message: 'Repaired the stored checksum of version $currKey.',
                  direction: MigrationDirection.none,
                  fromVersion: currKey,
                  toVersion: currKey,
                  checksum: correct,
                  files: const [],
                  started: DateTime.now(),
                );
                await transaction(
                  (ctx) => _withTimeout(
                    () => saveVersion(result: result, ctx: ctx, comment: comment ?? 'repair'),
                    'saving the repaired version',
                  ),
                );
                repaired++;
                continue;
              }
            }
          }
          remaining.add(issue);
        }

        return (
          repaired: repaired,
          remaining: remaining,
          message:
              'Repaired $repaired issue(s).${remaining.isEmpty ? '' : ' ${remaining.length} issue(s) remain and require implementation-specific handling.'}',
        );
      } finally {
        try {
          await _retry(() => _withTimeout(releaseLock, 'releasing the migration lock'));
        } catch (_) {}
      }
    });
  }
  // endregion

  // region Internal methods
  /// Builds the full execution plan for a resolved, existing [target] version.
  ///
  /// [all] is the listAll view of the migrations directory
  /// (`queryMigrationFiles('', direction: none)`), used for target resolution,
  /// baseline defaults and downgrade-path completeness checks.
  ///
  /// Applies all policy guards and throws before anything is executed.
  Future<_ExecutionPlan> _buildPlan({
    required String target,
    required Map<String, List<({String name, String checksum})>> all,
    ({String version, String checksum})? current,
  }) async {
    final options = migrationOptions;
    final warnings = <String>[];

    // region Current/target versions and direction
    current ??= await _retry(() => _withTimeout(queryVersion, 'querying the current version'));

    final Version? currVer;
    if ((current?.version ?? '').isNotEmpty) {
      try {
        currVer = Version.parse(current!.version);
      } catch (e) {
        throw MigrationInvalidVersionError(message: 'Invalid current version ${current!.version}: $e');
      }
    } else {
      currVer = null;
    }

    final Version targVer;
    try {
      targVer = Version.parse(target);
    } catch (e) {
      throw MigrationInvalidVersionError(message: 'Invalid target version "$target": $e');
    }

    if (!options.allowPrereleases && targVer.preRelease.isNotEmpty) {
      throw MigrationPolicyError(
        policy: MigrationPolicyKind.prerelease,
        message: 'Target version $targVer is a pre-release and MigrationOptions.allowPrereleases is disabled.',
      );
    }

    final direction = MigrationDirection.fromVersions(currVer, targVer);

    if (direction == MigrationDirection.down && !options.allowDowngrades) {
      throw MigrationPolicyError(
        policy: MigrationPolicyKind.downgrade,
        message: 'Downgrading from $currVer to $targVer is not allowed (MigrationOptions.allowDowngrades is false).',
      );
    }
    // endregion

    // region Missing-history policy (fresh or unknown-state databases)
    var baselineAt = '';
    var effectiveFrom = currVer;
    if (currVer == null && direction == MigrationDirection.up) {
      switch (options.onMissingHistory) {
        case MissingHistoryPolicy.fail:
          throw MigrationPolicyError(
            policy: MigrationPolicyKind.missingHistory,
            message:
                'Database has no recorded version and MigrationOptions.onMissingHistory is set to fail. '
                'Use MissingHistoryPolicy.fromScratch for fresh databases, MissingHistoryPolicy.baseline to adopt '
                'existing ones, or record a starting point with baseline().',
          );
        case MissingHistoryPolicy.fromScratch:
          break;
        case MissingHistoryPolicy.baseline:
          final empty = await _retry(() => _withTimeout(isDatabaseEmpty, 'checking whether the database is empty'));
          if (empty == false) {
            Version baselineVer;
            final configured = options.baselineVersion;
            if (configured == null || configured.isEmpty) {
              if (all.isEmpty) {
                throw MigrationInvalidVersionError(message: 'No migration versions found to baseline at.');
              }
              // The listAll map is sorted oldest-first
              baselineVer = Version.parse(all.keys.first);
            } else {
              try {
                baselineVer = Version.parse(configured);
              } catch (e) {
                throw MigrationInvalidVersionError(message: 'Invalid baselineVersion "$configured": $e');
              }
              if (!all.containsKey(baselineVer.toString())) {
                throw MigrationInvalidVersionError(
                  message: 'baselineVersion "$configured" not found. Available versions: ${all.keys.join(', ')}.',
                );
              }
            }
            if (baselineVer >= targVer) {
              throw MigrationPolicyError(
                policy: MigrationPolicyKind.baseline,
                message: 'The baseline version $baselineVer must be older than the target version $targVer.',
              );
            }
            baselineAt = baselineVer.toString();
            effectiveFrom = baselineVer;
          } else if (empty == null) {
            warnings.add(
              'isDatabaseEmpty() is not implemented (state unknown); assuming an empty database and running all '
              'migrations from scratch.',
            );
          }
      }
    }
    // endregion

    // region Extract all files to be processed, in the correct order
    final skipped = <String>[];
    final Map<String, List<({String name, String checksum})>> filesByVersion;

    // Combined up-files checksum per version, computed at most once per plan
    Map<String, String>? upChecksumsCache;
    Future<Map<String, String>> upChecksums() async =>
        upChecksumsCache ??= options.checksums ? await _allUpChecksums() : <String, String>{};

    if (effectiveFrom == null || effectiveFrom < targVer) {
      // Upgrade database
      filesByVersion = await queryMigrationFiles(
        target,
        current: (version: effectiveFrom?.toString() ?? '', checksum: ''),
        direction: MigrationDirection.up,
        skipped: skipped,
      );
    } else if (effectiveFrom > targVer) {
      // Downgrade database
      filesByVersion = await queryMigrationFiles(
        target,
        current: (version: effectiveFrom.toString(), checksum: ''),
        direction: MigrationDirection.down,
        skipped: skipped,
      );
    } else {
      // Current and target versions match: verify the stored checksum of the
      // target version against the files on disk, when checksums are enabled
      if (options.checksums && current != null) {
        final checksum = (await upChecksums())[targVer.toString()];
        if (checksum != null && current.checksum != checksum) {
          throw MigrationChecksumMismatchError(
            message: 'Migration version checksum failed',
            calculated: checksum,
            queried: current.checksum,
          );
        }
      }
      filesByVersion = {};
    }
    // endregion

    // region Downgrade path completeness
    var missingDown = const <String>[];
    if (effectiveFrom != null && effectiveFrom > targVer) {
      missingDown = _missingDownVersions(all, effectiveFrom, targVer);
      if (missingDown.isNotEmpty) {
        switch (options.missingDownPolicy) {
          case MissingDownPolicy.fail:
            throw MigrationPolicyError(
              policy: MigrationPolicyKind.missingDown,
              message:
                  'Cannot fully downgrade from $effectiveFrom to $targVer: version(s) ${missingDown.join(', ')} '
                  'have up but no down migration files (MigrationOptions.missingDownPolicy is fail).',
            );
          case MissingDownPolicy.warn:
            warnings.add(
              'Version(s) ${missingDown.join(', ')} on the downgrade path have no down files; '
              'their changes will not be reverted.',
            );
          case MissingDownPolicy.ignore:
            break;
        }
      }
    }
    // endregion

    final skippedNote = skipped.isEmpty
        ? ''
        : ' Skipped ${skipped.length} item(s) with invalid semantic version: ${skipped.join(', ')}.';
    if (skipped.isNotEmpty) warnings.add(skippedNote.trim());

    // Normalize file names (directory-based: prefix with the version directory)
    final normalized = <String, List<({String name, String checksum})>>{};
    for (final entry in filesByVersion.entries) {
      normalized[entry.key] = entry.value
          .map((f) => (name: options.directoryBased ? '${entry.key}/${f.name}' : f.name, checksum: f.checksum))
          .toList();
    }

    final checksums = await upChecksums();
    final plan = (
      direction: direction,
      fromVersion: currVer?.toString() ?? '',
      toVersion: targVer.toString(),
      path: p.basename(Directory(options.path).path),
      files: [for (final files in normalized.values) ...files],
      missingDownVersions: missingDown,
      warnings: warnings,
      baselineVersion: baselineAt,
      checksum: checksums[targVer.toString()] ?? '',
    );

    return _ExecutionPlan(
      plan: plan,
      filesByVersion: normalized,
      currentRecord: current,
      currVer: currVer,
      targVer: targVer,
      baselineAt: baselineAt,
      upChecksums: checksums,
      skippedNote: skippedNote,
    );
  }

  /// Validates (when enabled), then executes a built plan and records its history.
  Future<MigrationResult> _execute(_ExecutionPlan ep, {dynamic ctx, String? comment}) async {
    final options = migrationOptions;
    final warnings = [...ep.plan.warnings];
    final started = DateTime.now();
    final executed = <({String name, String checksum})>[];

    // region Pre-migration validation
    if (options.validateOnMigrate) {
      final issues = await validate(current: ep.currentRecord);
      final errors = issues.where((i) => i.severity == ValidationSeverity.error).toList();
      if (errors.isNotEmpty) {
        throw MigrationValidationError(
          message: 'Migration validation failed with ${errors.length} error(s). Fix them or run repair() first.',
          issues: errors,
        );
      }
      warnings.addAll(issues.where((i) => i.severity == ValidationSeverity.warning).map((i) => i.message));
    }
    // endregion

    await beforeMigrate(ep.plan);

    MigrationResult buildResult({
      required String message,
      required List<({String name, String checksum})> files,
      String? fromVersion,
      String? toVersion,
      String checksum = '',
      MigrationDirection? direction,
    }) => _buildRecord(
      message: message,
      direction: direction ?? ep.plan.direction,
      fromVersion: fromVersion ?? ep.plan.fromVersion,
      toVersion: toVersion ?? ep.plan.toVersion,
      checksum: checksum,
      files: files,
      warnings: warnings,
      started: started,
    );

    MigrationResult baselineResult() => buildResult(
      message: 'Baselined database at version ${ep.baselineAt}; no migration files were executed for it.',
      files: const [],
      toVersion: ep.baselineAt,
      checksum: ep.upChecksums[ep.baselineAt] ?? '',
      direction: MigrationDirection.none,
    );

    Future<void> save(MigrationResult result, dynamic txCtx, String? cmt) => _withTimeout(
      () => saveVersion(result: result, ctx: txCtx, comment: cmt),
      'saving version ${result.toVersion} to the migration history',
    );

    String migratedMessage() =>
        'Migrated from ${ep.plan.fromVersion} ➡ ${ep.plan.toVersion} '
        'in ${DateTime.now().difference(started).inSeconds} seconds.${ep.skippedNote}';

    Future<void> runFiles(dynamic txCtx, Iterable<String> versions) async {
      for (final version in versions) {
        for (final file in ep.filesByVersion[version]!) {
          await beforeEachFile(file.name, ctx: txCtx);
          try {
            await _processFile(file.name, ctx: txCtx);
          } catch (e) {
            throw MigrationError(message: e.toString(), failedFile: file.name);
          }
          executed.add(file);
          await afterEachFile(file.name, ctx: txCtx);
        }
      }
    }

    // region Nothing to execute: baseline-only or no-op
    if (ep.filesByVersion.isEmpty) {
      final MigrationResult result;
      if (ep.baselineAt.isNotEmpty) {
        // Automatic baseline whose version is already the target: record it and finish
        result = baselineResult();
        if (ctx != null) {
          await save(result, ctx, 'baseline');
        } else {
          await transaction((txCtx) => save(result, txCtx, 'baseline'));
        }
      } else {
        result = buildResult(message: 'No migration files found to process.${ep.skippedNote}', files: const []);
      }
      await afterMigrate(result);
      return result;
    }
    // endregion

    // region Per-version execution (crash-resumable on non-transactional DDL)
    if (options.executionScope == ExecutionScope.perVersion && ctx == null) {
      if (ep.baselineAt.isNotEmpty) {
        final bResult = baselineResult();
        await transaction((txCtx) => save(bResult, txCtx, 'baseline'));
      }

      var previous = ep.baselineAt.isNotEmpty ? ep.baselineAt : (ep.currVer?.toString() ?? '');
      for (final version in ep.filesByVersion.keys) {
        await transaction((txCtx) async {
          final before = executed.length;
          await runFiles(txCtx, [version]);
          final stepResult = buildResult(
            message: 'Migrated from $previous ➡ $version.',
            files: executed.sublist(before),
            fromVersion: previous,
            toVersion: version,
            checksum: ep.upChecksums[version] ?? '',
          );
          await save(stepResult, txCtx, comment);
        });
        previous = version;
      }

      // Guarantee the recorded version is the target, even when the target
      // itself contributed no files (e.g. it only has down files).
      final MigrationResult result;
      if (previous != ep.plan.toVersion) {
        result = buildResult(message: migratedMessage(), files: executed, checksum: ep.plan.checksum);
        await transaction((txCtx) => save(result, txCtx, comment));
      } else {
        result = buildResult(message: migratedMessage(), files: executed, checksum: ep.plan.checksum);
      }
      await afterMigrate(result);
      return result;
    }

    if (ctx != null && options.executionScope == ExecutionScope.perVersion) {
      warnings.add('ExecutionScope.perVersion was ignored because an external transaction context (ctx) was provided.');
    }
    // endregion

    // region Single-transaction execution
    late final MigrationResult result;

    Future<void> run(dynamic txCtx) async {
      if (ep.baselineAt.isNotEmpty) {
        await save(baselineResult(), txCtx, 'baseline');
      }

      await runFiles(txCtx, ep.filesByVersion.keys);

      result = buildResult(message: migratedMessage(), files: executed, checksum: ep.plan.checksum);

      // Save the new version to the migration history table
      await save(result, txCtx, comment);
    }

    // Use the caller's context when provided, otherwise open a new transaction
    if (ctx != null) {
      await run(ctx);
    } else {
      await transaction(run);
    }

    await afterMigrate(result);
    return result;
    // endregion
  }

  /// Builds a [MigrationResult] record from its parts, filling in defaults for
  /// the path and completion time.
  MigrationResult _buildRecord({
    required String message,
    required MigrationDirection direction,
    required String fromVersion,
    required String toVersion,
    required String checksum,
    required List<({String name, String checksum})> files,
    required DateTime started,
    List<String> warnings = const [],
  }) => (
    started: started,
    completed: DateTime.now(),
    message: message,
    direction: direction,
    path: p.basename(Directory(migrationOptions.path).path),
    fromVersion: fromVersion,
    toVersion: toVersion,
    checksum: checksum,
    files: List.of(files),
    warnings: List.of(warnings),
  );

  /// Combined `up`-files checksum of every version found on disk.
  Future<Map<String, String>> _allUpChecksums() async {
    final ups = await queryMigrationFiles('', current: (version: '', checksum: ''), direction: MigrationDirection.up);
    return {for (final e in ups.entries) e.key: e.value.checksum()};
  }

  /// Versions on the downgrade path (`to` < v <= `from`) that have `up` files
  /// but no `down` files, newest-first. [all] is the listAll view of the
  /// migrations directory.
  List<String> _missingDownVersions(Map<String, List<({String name, String checksum})>> all, Version from, Version to) {
    final missing = <String>[];
    for (final entry in all.entries) {
      final Version ver;
      try {
        ver = Version.parse(entry.key);
      } catch (_) {
        continue;
      }
      if (ver > from || ver <= to) continue;
      final hasUp = entry.value.any((f) => _dirOf(f.name) == 'up');
      final hasDown = entry.value.any((f) => _dirOf(f.name) == 'down');
      if (hasUp && !hasDown) missing.add(entry.key);
    }
    missing.sort((a, b) => Version.parse(b).compareTo(Version.parse(a)));
    return missing;
  }

  /// The `up`/`down` direction encoded in a migration file's name, per the
  /// configured regex, or `null` when it cannot be determined.
  String? _dirOf(String name) => migrationOptions.regex.firstMatch(name)?.namedGroup('dir')?.toLowerCase();

  /// Whether a file's `dir` group (`up`/`down`) is wanted for the given [direction].
  /// With [listAll] any valid direction matches.
  static bool _matchesDirection(String? dir, MigrationDirection direction, bool listAll) {
    if (dir == null) return false;
    final code = MigrationDirection.fromCode(dir);
    if (listAll) return code != MigrationDirection.none;
    return code == direction;
  }

  static bool _looksLikeVersion(String s) => RegExp(r'^v?\d').hasMatch(s);

  /// SHA-256 of the file's content, ignoring BOM and line-ending differences.
  Future<String> _fileChecksum(File f) async {
    var text = utf8.decode(await f.readAsBytes(), allowMalformed: true).replaceAll('\r\n', '\n');
    if (text.startsWith('\uFEFF')) text = text.substring(1);
    return sha256.convert(utf8.encode(text)).toString();
  }

  /// Processes (executes all statements in) a migration file within the context
  /// of a database transaction.
  ///
  /// **Parameters:**
  /// - [file] - The path or name of the migration file to execute
  /// - [ctx] - Optional transaction context
  ///
  /// **Throws:**
  /// May throw exceptions if the migration file cannot be executed or contains
  /// failing SQL statements.
  Future<void> _processFile(String file, {dynamic ctx}) async {
    final path = '${migrationOptions.path}/$file';
    var content = await File(path).readAsString(encoding: migrationOptions.encoding);
    if (content.trim().isEmpty) return;

    content = _applyPlaceholders(content);

    await _retry(() async => await execute(content, ctx: ctx));
  }

  static final _placeholderPattern = RegExp(r'\$\{([^{}]*)\}');

  /// Replaces `${key}` placeholders in [content] with the values configured in
  /// [MigrationOptions.placeholders]. Unknown placeholders are left untouched.
  /// Applied just before execution; checksums are always calculated on the
  /// original file contents, so changing placeholder values never invalidates
  /// the migration history.
  String _applyPlaceholders(String content) {
    final placeholders = migrationOptions.placeholders;
    if (placeholders.isEmpty) return content;
    return content.replaceAllMapped(_placeholderPattern, (m) {
      final key = m.group(1)!;
      return placeholders.containsKey(key) ? placeholders[key]! : m[0]!;
    });
  }

  /// Executes an async operation with retry logic for transient failures.
  ///
  /// Retries the operation up to [MigrationOptions.retries] times with a
  /// [MigrationOptions.retryDelay] delay between attempts when [isRetryable]
  /// returns true for the caught error.
  Future<T> _retry<T>(Future<T> Function() fn) async {
    for (var attempt = 1; attempt <= migrationOptions.retries; attempt++) {
      try {
        return await fn();
      } catch (e) {
        if (!isRetryable(e) || attempt == migrationOptions.retries) {
          rethrow;
        }
        await Future.delayed(migrationOptions.retryDelay);
      }
    }

    // for type safety
    throw StateError('Unreachable');
  }

  /// Runs [fn] under the [MigrationOptions.timeout] limit, throwing a
  /// [MigrationTimeoutError] when it is exceeded.
  ///
  /// Only used for database metadata operations (locking, version/history
  /// queries and saves) — never for migration file execution, which may
  /// legitimately take longer.
  Future<T> _withTimeout<T>(Future<T> Function() fn, String operation) async {
    try {
      return await fn().timeout(migrationOptions.timeout);
    } on TimeoutException {
      throw MigrationTimeoutError(
        message: '$operation timed out after ${migrationOptions.timeout.inMilliseconds} ms.',
        timeout: migrationOptions.timeout,
      );
    }
  }

  /// Provisions the history storage under the lock, when
  /// [MigrationOptions.autoCreateVersionTable] is enabled.
  ///
  /// Callers must place this **inside** the `try` whose `finally` releases the
  /// lock: [acquireLock] itself sits outside it, so a provisioning failure
  /// there would leak the lock for the life of the session.
  Future<void> _ensureStorage() {
    if (!migrationOptions.autoCreateVersionTable) return Future.value();
    return _withTimeout(ensureVersionTable, 'creating the version table');
  }

  /// Serializes mutating operations ([migrate], [baseline], [repair]) on this
  /// instance, throwing [MigrationBusyError] when one is already in progress.
  /// Cross-process protection remains the job of [acquireLock].
  Future<T> _guard<T>(Future<T> Function() fn) async {
    if (_busy) {
      throw MigrationBusyError(message: 'Another migration operation is already in progress on this instance.');
    }
    _busy = true;
    try {
      return await fn();
    } finally {
      _busy = false;
    }
  }

  /// Notifies [onMigrateFailed], suppressing any error thrown by the callback
  /// itself so the original [error] always propagates.
  Future<void> _notifyFailure(Object error, MigrationPlan? plan) async {
    try {
      await onMigrateFailed(error, plan);
    } catch (_) {}
  }
  // endregion
}
