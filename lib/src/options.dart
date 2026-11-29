import 'dart:convert';

import 'types.dart';

/// Configuration options for database migrations.
///
/// This class defines how migrations are structured, located, and executed,
/// along with the safety policies applied before a migration runs.
/// It supports two organizational modes:
/// - **File-based**: Migration files are named with semantic versions
///   (e.g., `1.0.0.up.sql`, `1.2.0-alpha_added_users_table.up.sql`)
/// - **Directory-based**: Migrations are organized in version-named directories
///   (e.g., `migrations/1.0.0/init.up.sql`, `migrations/1.2.0/core_schema.up.sql`)
///
/// **Safety policies (since 0.4.0, safe by default):**
/// - [allowDowngrades] - whether downgrade migrations may run at all
/// - [onMissingHistory] - what to do when the database has no recorded version
/// - [missingDownPolicy] - what to do when a downgrade path is incomplete
/// - [validateOnMigrate] - whether to validate the migration state before executing
/// - [allowPrereleases] - whether pre-release versions are valid migration targets
///
/// **Note**: For file-based versioning, the default regex pattern expects files to:
/// - start with the version number
/// - end with the `.sql` file extension
/// - if there is additional text in the file name, the version part has to be
///   separated by underscode (`_`) (e.g. `1.0.0_any_additional_text.sql` or `1.0.0-alpha_any_additional_text.sql`).
///
/// **Example:**
/// ```dart
/// // File-based migrations
/// final options = MigrationOptions(
///   path: './migrations',
///   directoryBased: false,
///   versionTable: '_version',
/// );
///
/// // Directory-based migrations, downgrade-friendly development setup
/// final options = MigrationOptions(
///   path: './migrations',
///   directoryBased: true,
///   checksums: true,
///   allowDowngrades: true,
///   missingDownPolicy: MissingDownPolicy.warn,
/// );
/// ```
class MigrationOptions {
  MigrationOptions({
    required this.path,
    this.filesPattern,
    this.directoryBased = false,
    this.schema = '',
    this.versionTable = '_version',
    this.retries = 3,
    this.retryDelay = const Duration(seconds: 5),
    this.timeout = const Duration(seconds: 15),
    this.checksums = true,
    this.encoding = utf8,
    this.allowDowngrades = false,
    this.onMissingHistory = MissingHistoryPolicy.fail,
    this.baselineVersion,
    this.missingDownPolicy = MissingDownPolicy.fail,
    this.validateOnMigrate = true,
    this.allowPrereleases = true,
    this.executionScope = ExecutionScope.singleTransaction,
    this.placeholders = const {},
    this.autoCreateVersionTable = true,
    String? lockKey,
  }) : lockKey = lockKey ?? 'migration:${schema.isNotEmpty ? '$schema.$versionTable' : versionTable}',
       assert(retries >= 1, 'retries must be at least 1'),
       assert(
         filesPattern == null || directoryBased || RegExp(r'\(\?<version>').hasMatch(filesPattern.pattern),
         'filesPattern, when in file-based versioning mode, must contain a <version> variable in the regex pattern',
       ),
       assert(
         filesPattern == null || RegExp(r'\(\?<dir>').hasMatch(filesPattern.pattern),
         'filesPattern must contain a <dir> variable in the regex pattern matching either "up" or "down"',
       );

  // region Properties
  /// The full path to the directory containing migration files or versioned subdirectories.
  final String path;

  /// Optional custom regex pattern for matching migration file names.
  final RegExp? filesPattern;

  /// Whether migrations are organized in version-named subdirectories (true) or as versioned files (false).
  final bool directoryBased;

  /// Number of retry attempts for failed statement executions or migration operations,
  /// due to connection or lock acquisition reasons.
  final int retries;

  /// Duration to delay before retrying to execute a statement or migration operation,
  /// due to failure for connection or lock acquisition reasons.
  final Duration retryDelay;

  /// Maximum duration allowed for database metadata operations: lock
  /// acquisition/release, querying the current version and history ledger,
  /// saving a version, and repair updates.
  ///
  /// Enforced by the core (since 0.4.0): exceeding it throws a
  /// [MigrationTimeoutError]. **Not** applied to migration file execution,
  /// which may legitimately take longer.
  final Duration timeout;

  /// The database schema name where migrations should be applied.
  final String schema;

  /// The name of the table used to store version information.
  final String versionTable;

  /// Whether the framework calls `ensureVersionTable()` to provision the
  /// version (history) table before a mutating operation reads the history.
  ///
  /// The call happens right after `acquireLock()` in `migrate()`, `baseline()`
  /// and `repair()` — never in the read-only `plan()` and `validate()`, which
  /// therefore stay free of side effects and remain usable with a database role
  /// that has no CREATE privilege.
  ///
  /// When `false`, nothing is provisioned and a missing version table surfaces
  /// as an error, so that a misconfigured deployment is reported instead of
  /// being silently treated as "no version recorded".
  final bool autoCreateVersionTable;

  /// Whether to calculate and verify checksums for migration files.
  final bool checksums;

  /// The encoding used to read migration files.
  ///
  /// Defaults to [utf8], which covers the vast majority of use cases.
  final Encoding encoding;

  /// Placeholders substituted into migration file contents just before
  /// execution. Each occurrence of `${key}` in a file is replaced with the
  /// corresponding value; unknown placeholders are left untouched.
  ///
  /// Checksums are always calculated on the **original** file contents, so
  /// changing placeholder values does not invalidate the migration history.
  ///
  /// **Example:**
  /// ```dart
  /// MigrationOptions(path: './migrations', placeholders: {'app_schema': 'crm'})
  /// // "CREATE TABLE ${app_schema}.users (...)" runs as
  /// // "CREATE TABLE crm.users (...)"
  /// ```
  final Map<String, String> placeholders;

  /// Whether downgrade migrations (current version newer than target) are allowed.
  ///
  /// Defaults to `false` (safe by default, since 0.4.0): a downgrade attempt throws
  /// a [MigrationPolicyError] before anything is executed. Set to `true` in
  /// development environments or tooling where rolling back is intended.
  final bool allowDowngrades;

  /// What to do when the database has no recorded version (the history table is
  /// missing or has zero records) and an upgrade is requested.
  ///
  /// Defaults to [MissingHistoryPolicy.fail] (safe by default, since 0.4.0),
  /// which refuses to touch databases of unknown state. Use
  /// [MissingHistoryPolicy.fromScratch] for fresh-database workflows, or
  /// [MissingHistoryPolicy.baseline] to adopt existing non-empty databases.
  final MissingHistoryPolicy onMissingHistory;

  /// The version recorded when [onMissingHistory] is [MissingHistoryPolicy.baseline]
  /// and the database is not empty.
  ///
  /// Must be an existing version (one found in the migrations directory) and older
  /// than the migration target. When `null`, the oldest version found on disk is used.
  final String? baselineVersion;

  /// What to do when a version on the downgrade path has `up` files but no `down`
  /// files, i.e. the downgrade cannot fully revert the schema.
  ///
  /// Defaults to [MissingDownPolicy.fail] (safe by default, since 0.4.0), which
  /// refuses incomplete downgrades before executing anything.
  final MissingDownPolicy missingDownPolicy;

  /// Whether to run `validate()` before executing a migration, throwing a
  /// [MigrationValidationError] when error-severity issues are found.
  ///
  /// Defaults to `true` (since 0.4.0). Validation checks the history ledger
  /// against the files on disk (checksum mismatches, deleted migrations, etc.);
  /// see `Migratable.validate()`.
  final bool validateOnMigrate;

  /// Whether pre-release versions (e.g. `2.0.0-rc1`) are valid migration targets.
  ///
  /// Defaults to `true`. Set to `false` in production pipelines to guard against
  /// accidentally migrating to a pre-release.
  final bool allowPrereleases;

  /// The transaction granularity of a migration run.
  ///
  /// Defaults to [ExecutionScope.singleTransaction]. Use
  /// [ExecutionScope.perVersion] on databases without transactional DDL to make
  /// crashed runs resumable.
  final ExecutionScope executionScope;

  /// The key used by [acquireLock] / [releaseLock] to prevent concurrent migration execution in clustered environments.
  ///
  /// Defaults to `'migration:<schema>.<versionTable>'` when [schema] is
  /// non-empty, and to `'migration:<versionTable>'` otherwise.
  final String lockKey;
  // endregion

  /// Pattern to match migration file names based on semantic versioning.
  /// For directory-based migrations, the pattern matches the containing file names.
  ///
  /// If [filesPattern] is provided, it will be returned as the regex, otherwise the default pattern will be used.
  ///
  /// Default pattern:
  /// For file-based migrations, the pattern expects versioned `.sql` files with optional suffixes
  /// (e.g., "1.0.0.up.sql", "1.2.0_test.up.sql", "0.1.0-pre_test.up.sql", "0.1.0-pre-test.up.sql").
  ///
  /// For directory-based migrations, the pattern expects any `.sql` files.
  RegExp get regex =>
      filesPattern ??
      RegExp(
        directoryBased
            ? r'^([^.]+\.)?(?<dir>up|down)\.sql$'
            : r'^(?<version>[^_]+)([_\-][^.]+)?\.(?<dir>up|down)\.sql$',
        caseSensitive: false,
      );

  /// Creates a copy of this MigrationOptions instance with specified properties replaced.
  ///
  /// Returns a new [MigrationOptions] instance with the same values as this instance,
  /// except for any properties explicitly provided as parameters.
  ///
  /// **Example:**
  /// ```dart
  /// final options = MigrationOptions(path: './migrations');
  /// final newOptions = options.copyWith(checksums: false, retries: 5);
  /// ```
  MigrationOptions copyWith({
    String? path,
    RegExp? filesPattern,
    bool? directoryBased,
    String? schema,
    String? versionTable,
    int? retries,
    Duration? retryDelay,
    Duration? timeout,
    bool? checksums,
    Encoding? encoding,
    bool? allowDowngrades,
    MissingHistoryPolicy? onMissingHistory,
    String? baselineVersion,
    MissingDownPolicy? missingDownPolicy,
    bool? validateOnMigrate,
    bool? allowPrereleases,
    ExecutionScope? executionScope,
    Map<String, String>? placeholders,
    bool? autoCreateVersionTable,
    String? lockKey,
  }) {
    return MigrationOptions(
      path: path ?? this.path,
      filesPattern: filesPattern ?? this.filesPattern,
      directoryBased: directoryBased ?? this.directoryBased,
      schema: schema ?? this.schema,
      versionTable: versionTable ?? this.versionTable,
      retries: retries ?? this.retries,
      retryDelay: retryDelay ?? this.retryDelay,
      timeout: timeout ?? this.timeout,
      checksums: checksums ?? this.checksums,
      encoding: encoding ?? this.encoding,
      allowDowngrades: allowDowngrades ?? this.allowDowngrades,
      onMissingHistory: onMissingHistory ?? this.onMissingHistory,
      baselineVersion: baselineVersion ?? this.baselineVersion,
      missingDownPolicy: missingDownPolicy ?? this.missingDownPolicy,
      validateOnMigrate: validateOnMigrate ?? this.validateOnMigrate,
      allowPrereleases: allowPrereleases ?? this.allowPrereleases,
      executionScope: executionScope ?? this.executionScope,
      placeholders: placeholders ?? this.placeholders,
      autoCreateVersionTable: autoCreateVersionTable ?? this.autoCreateVersionTable,
      lockKey: lockKey ?? this.lockKey,
    );
  }
}
