# `MigrationOptions` matrix

Every option, its exact default and semantics. Source of truth:
`lib/src/options.dart`.

## Constructor

```dart
MigrationOptions({
  required String path,
  RegExp? filesPattern,
  bool directoryBased = false,
  String schema = '',
  String versionTable = '_version',
  int retries = 3,
  Duration retryDelay = const Duration(seconds: 5),
  Duration timeout = const Duration(seconds: 15),
  bool checksums = true,
  Encoding encoding = utf8,
  bool allowDowngrades = false,
  MissingHistoryPolicy onMissingHistory = MissingHistoryPolicy.fail,
  String? baselineVersion,
  MissingDownPolicy missingDownPolicy = MissingDownPolicy.fail,
  bool validateOnMigrate = true,
  bool allowPrereleases = true,
  ExecutionScope executionScope = ExecutionScope.singleTransaction,
  Map<String, String> placeholders = const {},
  bool autoCreateVersionTable = true,
  String? lockKey,
})
```

Constructor asserts:

- `retries >= 1`
- when `filesPattern != null` and `directoryBased == false`, the pattern must
  contain the literal `(?<version>`
- when `filesPattern != null`, the pattern must contain the literal `(?<dir>`

`lockKey` defaults to `migration:<schema>.<versionTable>` when `schema` is
non-empty, otherwise `migration:<versionTable>`.

## Layout and discovery

| Option | Type | Default | Semantics |
| --- | --- | --- | --- |
| `path` | `String` | **required** | Directory holding migration files, or version-named subdirectories when `directoryBased` is `true`. A non-existent directory yields no versions rather than an error, so `migrate()` then fails target resolution with `MigrationInvalidVersionError`. |
| `directoryBased` | `bool` | `false` | `false`: version-prefixed files directly in `path`. `true`: one subdirectory per version, files inside named `*.up.sql` / `*.down.sql`. |
| `filesPattern` | `RegExp?` | `null` | Custom filename pattern. Must expose `(?<dir>...)` matching `up` or `down`, plus `(?<version>...)` in file-based mode. |
| `encoding` | `Encoding` | `utf8` | Encoding used to read migration files. |

Default patterns (via the `regex` getter):

- file-based: `^(?<version>[^_]+)([_\-][^.]+)?\.(?<dir>up|down)\.sql$`
- directory-based: `^([^.]+\.)?(?<dir>up|down)\.sql$`

both case-insensitive.

Items whose name matches the pattern but whose version part is not valid semver
are skipped and reported in `result.warnings` /
`plan.warnings`, never executed.

## Safety policies

| Option | Type | Default | Semantics |
| --- | --- | --- | --- |
| `allowDowngrades` | `bool` | `false` | When `false`, a target older than the current version throws `MigrationPolicyError(policy: downgrade)` before anything is locked or executed. |
| `onMissingHistory` | `MissingHistoryPolicy` | `fail` | Applies when no version is recorded and the direction is up. `fail` → `MigrationPolicyError(missingHistory)`. `fromScratch` → run every version up to the target. `baseline` → consult `isDatabaseEmpty()`: empty or unknown runs from scratch (unknown adds a warning), non-empty records a baseline row for `baselineVersion` then migrates from it. |
| `baselineVersion` | `String?` | `null` → oldest version on disk | The version recorded by an automatic baseline. Must exist on disk and be strictly older than the target, otherwise `MigrationInvalidVersionError` or `MigrationPolicyError(baseline)`. |
| `missingDownPolicy` | `MissingDownPolicy` | `fail` | Applies to versions on the downgrade path that have `up` but no `down` files. `fail` → `MigrationPolicyError(missingDown)`. `warn` → downgrade proceeds and the versions are listed in `result.warnings` and `plan.missingDownVersions`. `ignore` → silent (pre-0.4 behavior). |
| `validateOnMigrate` | `bool` | `true` | Run `validate()` under the lock before executing. Any `ValidationSeverity.error` issue throws `MigrationValidationError` carrying the issues; `warning` issues are collected into `result.warnings`. |
| `allowPrereleases` | `bool` | `true` | When `false`, a pre-release **target** (e.g. `2.0.0-rc1`) throws `MigrationPolicyError(prerelease)`. Crossing a pre-release on the way to a stable target remains allowed. |

Enum values:

```dart
enum MissingHistoryPolicy { fromScratch, fail, baseline }
enum MissingDownPolicy { ignore, warn, fail }
enum ExecutionScope { singleTransaction, perVersion }
```

## Integrity

| Option | Type | Default | Semantics |
| --- | --- | --- | --- |
| `checksums` | `bool` | `true` | Compute SHA-256 per file (BOM stripped, CRLF normalized to LF) and combine per version. When the current version equals the target, the stored checksum is compared against the calculated one and a difference throws `MigrationChecksumMismatchError`. `validate()` reports drift as `ValidationCode.checksumMismatch`. Always computed on the original contents, before placeholder substitution. |
| `placeholders` | `Map<String, String>` | `{}` | `${key}` tokens replaced in file contents immediately before execution. Unknown tokens are left untouched. Never affects checksums. |

## Execution

| Option | Type | Default | Semantics |
| --- | --- | --- | --- |
| `executionScope` | `ExecutionScope` | `singleTransaction` | `singleTransaction`: all files of all versions plus the history record run in one transaction — atomic on databases with transactional DDL. `perVersion`: one transaction and one history row per version, recorded as soon as that version completes, so a crashed run resumes from the last fully applied version. Use `perVersion` for MySQL, MSSQL and Doris. Ignored, with a warning in `result.warnings`, when an external `ctx` is passed to `migrate()`. |
| `retries` | `int` | `3` | Attempts per retried operation. Only errors for which the implementation's `isRetryable` returns `true` are retried. Must be `>= 1`. |
| `retryDelay` | `Duration` | `5 seconds` | Delay between retry attempts. |
| `timeout` | `Duration` | `15 seconds` | Enforced **by the core** on database metadata operations only: `acquireLock`, `releaseLock`, `queryVersion`, `queryHistory`, `isDatabaseEmpty`, `saveVersion`, `updateHistoryChecksum`. Exceeding it throws `MigrationTimeoutError`. Migration file execution is exempt. |
| `lockKey` | `String?` | derived from `schema` and `versionTable` | The key `acquireLock()` / `releaseLock()` should use, so that two migrators on different schemas or version tables do not share a lock. |

## No effect in the core

The core never acts on these; the backend reads them.

| Option | Type | Default | Semantics |
| --- | --- | --- | --- |
| `schema` | `String` | `''` | Database schema name. Also feeds the default `lockKey`. |
| `versionTable` | `String` | `'_version'` | Name of the history/version table. Also feeds the default `lockKey`. |
| `autoCreateVersionTable` | `bool` | `true` | Whether to provision the version table when it is missing. Provisioning belongs in `acquireLock()` — which only the mutating operations call — so read-only `plan()` and `validate()` stay free of side effects and work with a role that has no CREATE privilege. When `false`, a missing version table must surface as an error rather than being read as "no version recorded". |

## `copyWith`

```dart
final dev = prod.copyWith(allowDowngrades: true, retries: 5);
```

Accepts every option. It uses `??` internally, so it can only **set** values:
passing `null` keeps the current one, which means `baselineVersion` cannot be
cleared back to `null` through `copyWith`. Build a fresh `MigrationOptions`
when you need that.

## Validation issue codes

Produced by `validate()`, surfaced in `MigrationValidationError.issues` and in
`result.warnings`:

| `ValidationCode` | Severity | Meaning |
| --- | --- | --- |
| `invalidVersion` | error | A version string in the ledger or on disk is not valid semver. |
| `checksumMismatch` | error | A history row's stored checksum differs from the checksum calculated from that version's `up` files. Repairable by `repair()`. |
| `missingMigration` | error | The ledger references a version with no files on disk (deleted or renamed migrations). |
| `emptyHistory` | warning | A current version is recorded but the ledger has no rows. |
| `outOfOrder` | warning | A version on disk is older than the current version and is not covered by any ledger row; if added after the fact it will never be executed. |
