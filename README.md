A database-agnostic database migration framework for building file-based migration tools and solutions in Dart.

[![pub package](https://img.shields.io/pub/v/dbmigrator.svg)](https://pub.dev/packages/dbmigrator)
[![package publisher](https://img.shields.io/pub/publisher/dbmigrator.svg)](https://pub.dev/packages/dbmigrator/publisher)

This package provides the **core database migration orchestration logic** — current/target version resolution,
migration file discovery, ordering, checksum validation, upgrade/downgrade detection, safety policies, dry-run
planning, history validation, baselining, repair and retry logic — leaving only the database-specific command
execution to derived packages or implementations.

> **This package is not intended to be used directly unless the migration logic requires high-level of customization.**
> 
> For database-specific migration tools in Dart, visit derived packages such as:
> - [dbmigrator_psql](https://pub.dev/packages/dbmigrator_psql) - Migrations for PostgreSQL databases.
> - [dbmigrator_mysql](https://pub.dev/packages/dbmigrator_mysql) - Migrations for MySQL and MariaDB databases.
> - [dbmigrator_mssql](https://pub.dev/packages/dbmigrator_mssql) - Migrations for Microsoft SQL Server databases.
> - [dbmigrator_doris](https://pub.dev/packages/dbmigrator_doris) - Migrations for Apache Doris databases.

> **Status:** production-ready in intent and behavior — safe-by-default policies, pre-migration validation, locking,
> retries and a fully covered behavior-level test checklist (see [CHECKLIST.md](CHECKLIST.md)) — but while the package
> is on 0.x, **its interface is still stabilizing**. Pin your dependency version and read the
> [CHANGELOG](CHANGELOG.md) before upgrading.

## AI agent skills

This package ships [Agent Skills](https://agentskills.io/) under [`skills/`](skills), following the
[Dart package-skills convention](https://dart.dev/tools/pub/package-skills). They are bundled automatically by
`dart pub publish` and installed into a consuming project with:

```bash
dart run skills@ get        # add --agent <name> when your agent is not auto-detected
```

| Skill | Use it when |
|-------|-------------|
| [`dbmigrator-implement-migratable`](skills/dbmigrator-implement-migratable/SKILL.md) | Implementing the `Migratable` mixin for a database backend |
| [`dbmigrator-configure-options`](skills/dbmigrator-configure-options/SKILL.md) | Configuring `MigrationOptions`, migration file layout or safety policies |
| [`dbmigrator-diagnose-errors`](skills/dbmigrator-diagnose-errors/SKILL.md) | A migration throws or returns warnings |

## Out-of-the-box features

The `Migratable` mixin and `MigrationOptions` class orchestrate all database-independent migration logic.

#### Core migration logic

| Feature | What it does |
| --- | --- |
| Semantic version resolution | Versions are parsed, compared, and ordered using [pub_semver](https://pub.dev/packages/pub_semver), with full pre-release support (e.g., `2.0.0-rc1`). |
| Automatic direction detection | Determines whether to upgrade or downgrade based on the current vs. target version. |
| Migration file discovery | Scans a migrations directory and resolves which files need to run, in the correct order. |
| Two file organization modes | File-based or directory-based layouts; multiple files per version run in alphabetical order. See [Migration directory organization](#migration-directory-organization). |
| Custom file patterns | Configurable regex for non-standard file naming conventions. |

#### Safety & integrity

| Feature | What it does |
| --- | --- |
| Safety policies (safe by default since 0.4.0) | Explicit control over downgrades, databases with no recorded version (including baseline adoption), incomplete downgrade paths, and pre-release targets. |
| SHA-256 checksum verification | Optional integrity checks detect migration files modified after applying the migration. |
| Dry-run planning | `plan()` returns exactly what `migrate()` would execute, without touching the database. |
| Integrity validation | `validate()` checks the history ledger against the files on disk (checksum drift, deleted migrations, invalid versions), optionally before every migration (`validateOnMigrate`). |
| Baseline & repair | `baseline()` adopts existing databases by recording a starting version without executing files; `repair()` realigns stored checksums, in place or by appending a corrected row. |
| Migration locks | Acquire and release locks so no other migration can run at the same time (essential in clustered environments). |

#### Execution & resilience

| Feature | What it does |
| --- | --- |
| Resumable execution | `ExecutionScope.perVersion` records each version in its own transaction, so crashed runs on databases without transactional DDL (MySQL, MSSQL) resume instead of re-executing. |
| Transaction-safe execution | Provides the foundation to execute all migration files under a single transaction context. |
| Retry logic | Configurable retry attempts and delays for failed migration operations. |
| Timeout enforcement | `timeout` is enforced for database metadata operations (locking, querying and saving versions/history), throwing `MigrationTimeoutError`; migration file execution is exempt. |
| In-process concurrency guard | Concurrent `migrate()`/`baseline()`/`repair()` calls on the same instance are refused with `MigrationBusyError` (cross-process protection is the job of migration locks). |
| Placeholders | `${key}` tokens in file contents are substituted just before execution (`placeholders` option); checksums are always calculated on the original files. |

#### Observability & extensibility

| Feature | What it does |
| --- | --- |
| Lifecycle callbacks | `beforeMigrate`, `afterMigrate`, `beforeEachFile`, `afterEachFile` hooks, plus `onMigrateFailed` for alerting/telemetry on failures. |
| Structured result reporting | Every `migrate()` call returns a detailed `MigrationResult` record, including warnings. |
| Standardized error types | `MigrationError`, `MigrationInvalidVersionError`, `MigrationChecksumMismatchError`, `MigrationPolicyError`, `MigrationValidationError`, `MigrationTimeoutError`, and `MigrationBusyError`. |

## Migration directory organization 

### File-based (default)

Place all `.sql` files in a single directory. By default, when not a custom `Regex` is provided, each file name
**must start** with a valid semver version. An optional suffix separated by `_` is allowed.
Multiple files can share the same version prefix and will be executed in alphabetical order.

```
migrations/ (or a custom directory name)
    ├── 0.0.1.down.sql
    ├── 0.0.1.up.sql
    ├── 0.1.0_create_users.down.sql
    ├── 0.1.0_create_users.up.sql
    ├── 1.0.0.down.sql
    ├── 1.0.0.up.sql
    ├── 1.0.0-pre_experimental.down.sql
    ├── 1.0.0-pre_experimental.up.sql
    ├── 1.1.0_add_index.down.sql
    ├── 1.1.0_add_index.up.sql
    ├── 1.2.0_change.down.sql
    ├── 1.2.0_change.up.sql
    ├── 1.2.0_crm_tables.down.sql
    ├── 1.2.0_crm_tables.up.sql
    └── 2.0.0.down.sql
    └── 2.0.0.up.sql
```

### Directory-based

Each version gets its own subdirectory, and all `.[up|down].sql` files within it are executed in alphabetical order.

```
migrations/ (or a custom directory name)
    ├── 0.0.1/
    │   └── down.sql
    │   └── up.sql
    ├── 1.0.0/
    │   └── schema_changes.down.sql
    │   └── schema_changes.up.sql
    ├── 1.1.1/
    │   ├── a_create_tables.down.sql
    │   ├── a_create_tables.up.sql
    │   ├── b_add_indexes.down.sql
    │   ├── b_add_indexes.up.sql
    │   └── c_seed_data.down.sql
    │   └── c_seed_data.up.sql
    └── 2.0.0/
        └── upgrade.down.sql
        └── upgrade.up.sql
```


## Migration behavior

### Direction detection

| Condition                        | Action                                                                          |
|----------------------------------|---------------------------------------------------------------------------------|
| Current version < target version | **Upgrade** — executes migration files from current → target.                   |
| Current version > target version | **Downgrade** — executes migration files from current → target (reverse order), if `allowDowngrades` is enabled. |
| Current version = target version | **No-op** — verifies checksums (if enabled) and returns.                        |
| No current version recorded      | Applies the `onMissingHistory` policy: fail (default), run from scratch, or baseline-then-migrate. |

### How versioning works

- Versions are semantic versions (`pub_semver`), including pre-release and build metadata (e.g. `1.0.0-pre`, `1.0.0+1`).
  Names that look like versions but are not valid semver (e.g. `1.0`, `v1.0.0`) are skipped and listed in the result's `message`.
- The target version **must exist**, i.e. at least one migration file (`up` or `down`) must belong to it. Otherwise
  `migrate()` throws `MigrationInvalidVersionError` before locking or executing anything.
  Use `migrate(latest: true)` to migrate to the newest existing version.
- An upgrade runs every `up` file with `current < version <= target`; a downgrade runs the `down` files with
  `target < version <= current`.
- The version **recorded** is always the target version, which is guaranteed to exist on disk.
- Files within a version run in natural order (`2_x` before `10_x`, `a_` before `b_`); in directory-based mode downgrades run a version's files in reverse.
- An `up` file doesn't need a matching `down` file. Missing `down` files only matter on a downgrade path, where the
  `missingDownPolicy` option applies (refused by default, since 0.4.0).
- Empty or whitespace-only files are skipped.
- Failed files are retried (only when `isRetryable` returns `true`) up to `retries` times.
- If `ctx` is passed to `migrate()`, it is used for all executions instead of opening a new transaction.

### Checksum verification

When `checksums: true`, the migrator computes an SHA-256 hash of each migration file's contents (ignoring BOM and
CRLF/LF differences). For versions with multiple files, the version checksum combines the names and contents of all its files.
If the current and target versions are the same, the stored checksum is compared against the calculated one.
A mismatch raises `MigrationChecksumMismatchError`.


## Migration Options

The `MigrationOptions` class accepts the following parameters:

| Parameter           | Type                  | Default                          | Description                                                                                                                             |
|---------------------|-----------------------|----------------------------------|------------------------------------------------------------------------------------------------------------------------------------------|
| `path`              | `String`              | **(required)**                   | Path to the migrations directory.                                                                                                        |
| `directoryBased`    | `bool`                | `false`                          | Use version-named directories instead of version-prefixed files.                                                                         |
| `checksums`         | `bool`                | `true`                           | Enable SHA-256 checksum calculation and verification.                                                                                    |
| `allowDowngrades`   | `bool`                | `false`                          | Whether downgrade migrations may run. When `false`, a downgrade attempt throws `MigrationPolicyError` before anything is executed.       |
| `onMissingHistory`  | `MissingHistoryPolicy`| `fail`                           | What to do when no version is recorded: `fail`, `fromScratch` (run everything), or `baseline` (adopt existing databases, see below).     |
| `baselineVersion`   | `String?`             | `null` (oldest version on disk)  | The version recorded when `onMissingHistory: baseline` applies to a non-empty database.                                                  |
| `missingDownPolicy` | `MissingDownPolicy`   | `fail`                           | What to do when a version on the downgrade path has `up` but no `down` files: `fail`, `warn`, or `ignore`.                                |
| `validateOnMigrate` | `bool`                | `true`                           | Run `validate()` before executing; error-severity issues abort the migration with `MigrationValidationError`.                            |
| `allowPrereleases`  | `bool`                | `true`                           | Whether pre-release versions (e.g. `2.0.0-rc1`) are valid migration targets.                                                             |
| `executionScope`    | `ExecutionScope`      | `singleTransaction`              | `singleTransaction` (all files in one transaction) or `perVersion` (one transaction and history row per version; resumable on non-transactional DDL). |
| `placeholders`      | `Map<String, String>` | `{}`                             | Values substituted into `${key}` tokens in file contents just before execution; unknown placeholders are left untouched. Checksums are always calculated on the original files. |
| `filesPattern`      | `RegExp?`             | `null`                           | Custom regex for matching migration files. Must contain a `(?<version>[^_]+)` named group in file-based mode.                            |
| `encoding`          | `Encoding`            | `utf8`                           | The encoding used to read migration files.                                                                                               |
| `schema`            | `String`              | `''`                             | Database schema name.                                                                                                                     |
| `versionTable`      | `String`              | `'_version'`                     | Name of the version-tracking table.                                                                                                       |
| `autoCreateVersionTable` | `bool`         | `true`                           | Whether `ensureVersionTable()` is called before a mutating operation reads the history. |
| `retries`           | `int`                 | `3`                              | Number of retry attempts for failed statement executions and migration operations.                                                        |
| `retryDelay`        | `Duration`            | `5 seconds`                      | Duration to delay before retrying to execute a statement or migration operation.                                                         |
| `timeout`           | `Duration`            | `15 seconds`                     | Maximum duration for database metadata operations (locking, querying/saving versions and history), enforced by the core via `MigrationTimeoutError`. Migration file execution is exempt. |
| `lockKey`           | `String?`             | `null`                           | The key used by the `acquireLock()` and `releaseLock()`. Will be auto-generated to `migration:<schema>.<versionTable>` if not provided.  |

## Safety policies

Since 0.4.0 the defaults are **safe by default** — see the [CHANGELOG](CHANGELOG.md) for migration notes.

- **Downgrades** (`allowDowngrades`, default `false`): production pipelines rarely intend to roll a schema back;
  a downgrade attempt is refused with `MigrationPolicyError` before locking anything. Enable explicitly in
  development tooling.
- **Databases with no recorded version** (`onMissingHistory`, default `fail`): a missing/empty history table means the
  framework cannot know the database state. `fail` refuses; `fromScratch` runs every migration (fresh databases);
  `baseline` consults the optional `isDatabaseEmpty()` override — empty databases run from scratch, non-empty databases
  get a baseline row for `baselineVersion` (default: the oldest version on disk) and migrate from there.
- **Incomplete downgrade paths** (`missingDownPolicy`, default `fail`): if a version on the downgrade path has `up` but
  no `down` files, the downgrade cannot fully revert the schema. `fail` refuses, `warn` downgrades but reports the
  versions in the result's `warnings`, `ignore` restores the pre-0.4 silent behavior.
- **Pre-release targets** (`allowPrereleases`, default `true`): set to `false` to refuse migrating *to* a pre-release
  version such as `2.0.0-rc1` (crossing one on the way to a stable target remains fine).
- **Pre-migration validation** (`validateOnMigrate`, default `true`): runs `validate()` under the lock before executing;
  any error-severity issue aborts the migration.

## Planning, validation, baseline and repair

```dart
// Dry run: exactly what migrate() would execute, without touching the database
final plan = await db.plan(latest: true);
print('${plan.direction.name}: ${plan.fromVersion} ➡ ${plan.toVersion}');
print(plan.files.names());          // files in execution order
print(plan.missingDownVersions);    // incomplete downgrade path, if any
print(plan.baselineVersion);        // automatic baseline, if applicable

// Read-only integrity check of the history ledger vs the files on disk
final issues = await db.validate();
for (final issue in issues) {
  print('${issue.severity.name}: [${issue.code.name}] ${issue.message}');
}

// Adopt an existing database: record a version without executing its files
await db.baseline(version: '1.0.0');

// Realign the stored checksum of the current version after intentional file edits
final report = await db.repair();
print(report.message); // remaining issues need implementation-specific handling
```

`validate()` reports: invalid versions (`invalidVersion`), checksum drift between the ledger and the files on disk
(`checksumMismatch`), history rows whose files were deleted (`missingMigration`), an empty ledger despite a recorded
version (`emptyHistory`, warning) and disk versions older than the current one that no ledger row covers
(`outOfOrder`, warning). Errors abort `migrate()` when `validateOnMigrate` is enabled; warnings are collected in
`MigrationResult.warnings`.

`repair()` fixes checksum mismatches **in place** for any history row when the optional `updateHistoryChecksum()`
override is implemented. Without it, it falls back to appending a corrected row — which is only safe for the
**current** version — and returns mismatches of older rows in `report.remaining` for implementation-specific
handling.

## Execution scopes and callbacks

- `ExecutionScope.singleTransaction` (default): all files plus the history record run in one transaction — atomic on
  databases with transactional DDL (PostgreSQL).
- `ExecutionScope.perVersion`: each version runs in its own transaction and records itself immediately, so a crashed
  run resumes from the last fully applied version. Recommended for MySQL/MSSQL, where DDL cannot roll back. Ignored
  (with a warning) when an external `ctx` is passed to `migrate()`.

Lifecycle hooks can be overridden on the mixin: `beforeMigrate(plan)`, `afterMigrate(result)`,
`beforeEachFile(file, ctx)`, `afterEachFile(file, ctx)` — useful for notifications, custom guards, or telemetry —
plus `onMigrateFailed(error, plan)`, called whenever `migrate()` fails (`plan` is `null` for failures before
planning; errors thrown by the callback itself are suppressed).

Mutating operations (`migrate()`, `baseline()`, `repair()`) are serialized per instance: a concurrent call on the
same instance throws `MigrationBusyError`. Database metadata operations (locking, version/history queries and saves)
are additionally subject to the core-enforced `timeout` option (`MigrationTimeoutError`); migration file execution
is exempt, since long DDL is legitimate.


## Usage (for implementation packages)

### 1. Implement the `Migratable` mixin

Apply the `Migratable` mixin to your database class and implement the required members:
- `migrationOptions` – Configuration for migration behavior and safety policies
- `queryVersion` – Retrieve the current database version and checksum
- `queryHistory` – Retrieve the full migration history ledger, oldest-first (empty list when the table is missing or
  empty). `MigrationHistoryRecord` requires only `version`; `checksum`/`comment` default to empty strings and the
  audit fields (`appliedAt`, `direction`, `duration`) are optional — omit the ones your table doesn't store.
  Instances compare by value.
- `saveVersion` – Store the new version status to the database's history table
- `transaction` – Execute operations within a database transaction
- `execute` – Execute a command or statement against the database

Optionally, also override:
- `isDatabaseEmpty` – Report whether the database has no user objects (enables `MissingHistoryPolicy.baseline`
  to distinguish fresh from existing databases; treated as "unknown"/empty when not implemented)
- `updateHistoryChecksum` – Update a history row's checksum in place (enables `repair()` to fix older rows too)
- `isRetryable` – Determine if an error should trigger a retry (highly recommended for databases supporting transactions)
- `acquireLock` / `releaseLock` – Migration locks for clustered environments (highly recommended)
- `ensureVersionTable` – Create the history storage if missing. Called right after `acquireLock` by the mutating
  operations only, and gated by `autoCreateVersionTable`; never by `plan()`/`validate()`. Create only, never `ALTER`.
- `beforeMigrate` / `afterMigrate` / `beforeEachFile` / `afterEachFile` – Lifecycle callbacks
- `onMigrateFailed` – Notified with the error (and plan, when available) when `migrate()` fails

Example:

```dart
import 'dart:io';

import 'package:dbmigrator/dbmigrator.dart';

class MyDatabase with Migratable {
  MyDatabase({required this.migrationOptions});

  // Some database connection your app or package uses
  // Needs to be instantiated somewhere beforehand
  final Connection? _conn = null;

  @override
  final MigrationOptions migrationOptions;

  @override
  Future<void> acquireLock() async {
    // Acquire a migration lock
  }

  @override
  Future<void> releaseLock() async {
    // Release the lock acquired earlier
  }

  @override
  Future<void> transaction(Future<void> Function(dynamic ctx) fn) async {
    // Create transaction context, then execute the fn inside it and wait for completion
    await _conn.runTx(fn);
  }

  @override
  Future<dynamic> execute(Object stmt, {dynamic ctx}) async {
    // Execute the statement or query against the database
    return await ctx.execute(stmt);
  }

  @override
  Future<({String version, String checksum})?> queryVersion() async {
    // Query version (plus checksum, if enabled) from the database
    final sql = 'SELECT version, checksum FROM _version ORDER BY id DESC LIMIT 1';
    final result = await _conn.execute(sql);
    if (result.isEmpty) return null;

    final row = result.first.toColumnMap();

    return (version: row['version'] as String? ?? '', checksum: row['checksum'] as String? ?? '');
  }

  @override
  Future<List<MigrationHistoryRecord>> queryHistory() async {
    // Query the full history ledger, oldest-first ([] when missing or empty)
    final sql = 'SELECT version, checksum, comment, applied_at, direction, duration_ms FROM _version ORDER BY id ASC';
    final result = await _conn.execute(sql);

    return [
      for (final row in result.map((r) => r.toColumnMap()))
        MigrationHistoryRecord(
          version: row['version'] as String? ?? '',
          checksum: row['checksum'] as String? ?? '',
          comment: row['comment'] as String? ?? '',
          // Audit fields — omit the ones your table doesn't store:
          // appliedAt: ..., direction: ..., duration: ...
        ),
    ];
  }

  @override
  Future<void> saveVersion({required MigrationResult result, ctx, String? comment}) async {
    // Store the new version to the migrations history
    final sql = 'INSERT INTO _version (version, checksum, comment) VALUES (?, ?, ?)';
    await _conn.execute(sql);
  }
}
```

### 2. Running migrations
```dart
void main() async {
  final db = MyDatabase();

  // Optionally inspect what would run first (dry run)
  final plan = await db.plan(version: '2.0.0');
  print('Pending: ${plan.files.names().join(', ')}');

  // Migrate to a target version
  // - current version is queried automatically (if not explicitly provided)
  // - direction is detected automatically
  // - policies, validation and locks are applied before anything executes
  final result = await db.migrate(version: '2.0.0');
  print(result.message); // "Migrated from 1.0.0 ➡ 2.0.0 in 3 seconds."
  print(result.warnings); // non-fatal notes, if any
}
```

## Additional information

### Contributing

Please file feature requests and bugs at the [issue tracker][tracker].

[CHECKLIST.md](CHECKLIST.md) is the behavior-level test checklist: what the core suite covers
(every row traced to a test group) and which integration checks belong to the implementor packages.
Update it whenever behavior or options change.

### License

Licensed under the BSD-3-Clause License.

[tracker]: https://github.com/paschalisp/dbmigrator-dart/issues/new