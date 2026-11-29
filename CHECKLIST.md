# Test Coverage Checklist

A behavior-level checklist for the `dbmigrator` core orchestrator: every case the framework
promises (README, dartdoc, CHANGELOG), grouped by area, with its current coverage status.

**Legend:** ✅ covered by `test/dbmigrator_test.dart` · ⬜ open item

Maintenance rules:
- Add/adjust rows whenever behavior or options change — the checklist is a spec, not a report.
- An ⬜ is a decision, not an accident: either schedule it, or move it to the implementor-package
  section with a reason.
- Rows reference test *groups* (names drift less than line numbers).

Status: **170 tests passing (0.4.0) — every core-testable behavior below is covered.**
Items are behaviors, not 1:1 test counts (e.g. the pre-release matrix is 9 rows × 2 modes = 18 tests).
Integration behaviors that the database-agnostic core cannot exercise are listed at the bottom as
**checks for implementor packages**.

## 1. Options & configuration

- ✅ Default `lockKey` without schema (`migration:<versionTable>`) — *Migration options model checks*
- ✅ Default `lockKey` with schema and custom version table — *Migration options model checks*
- ✅ Custom `filesPattern`: `<version>`/`<dir>` groups anywhere in the pattern — *Migration file pattern checks*
- ✅ Custom `filesPattern`: groups as the whole pattern — *Migration file pattern checks*
- ✅ Invalid `filesPattern` (missing named groups) raises `AssertionError` — *Migration file pattern checks*
- ✅ Safe-by-default policy values (`allowDowngrades: false`, `onMissingHistory: fail`, `missingDownPolicy: fail`,
  `validateOnMigrate: true`, `allowPrereleases: true`, `executionScope: singleTransaction`) — *Safety policy defaults*
- ✅ `copyWith` copies all policy fields — *Safety policy defaults*
- ✅ `copyWith` preserves `lockKey` (auto-generated and explicit) — *Options assertions and copyWith*
- ✅ `retries >= 1` assertion — *Options assertions and copyWith*

## 2. File-based discovery & ordering

- ✅ Empty current version → all upgrades found — *File-based migration version checks*
- ✅ Empty current version → no downgrades — *File-based migration version checks*
- ✅ Current newer than target → no upgrades — *File-based migration version checks*
- ✅ Current older than target → no downgrades — *File-based migration version checks*
- ✅ Correct upgrade version range (`current < v <= target`) — *File-based migration version checks*
- ✅ Correct downgrade version range (`target < v <= current`) — *File-based migration version checks*
- ✅ Invalid current version → `MigrationInvalidVersionError` — *File-based migration version checks*
- ✅ Invalid target version → `MigrationInvalidVersionError` — *File-based migration version checks*
- ✅ Files and checksums per version, incl. multi-file versions and pre-release suffixes — *File-based migration file checks*
- ✅ Downgrade files per version — *File-based migration file checks*
- ✅ Version-looking but invalid names (`1.0.up.sql`, `v2.0.0.up.sql`) skipped and reported in
  `message`/`warnings`; non-matching names (`notes.txt`) silently ignored — *Invalid and ignored file names*
- ✅ Missing/empty migrations directory → target resolution fails with `MigrationInvalidVersionError` —
  *baseline() API*, *Invalid and ignored file names*

## 3. `queryMigrationFiles` modes

- ✅ `none` + newer target behaves as up — *queryMigrationFiles modes*
- ✅ `none` + older target behaves as down — *queryMigrationFiles modes*
- ✅ `none` + same version returns empty — *queryMigrationFiles modes*
- ✅ `up` without target → everything newer than current — *queryMigrationFiles modes*
- ✅ `down` without target → everything down to oldest — *queryMigrationFiles modes*
- ✅ `none` without target → listAll (both directions, no checksums) — *queryMigrationFiles modes*

## 4. Directory-based discovery & execution

- ✅ Version checks mirror file-based (8 cases) — *Directory-based migration version checks*
- ✅ Files per version and combined checksums — *Directory-based migration file checks*
- ✅ Downgrade runs a version's files in reverse natural order (`c`, `b`, `a`) — *Directory-based migration file checks*
- ✅ Executed file names normalized with version prefix (`1.2.0/up.sql`) — *Directory-based migrations execution*, *plan()*
- ✅ Invalid version directories skipped and reported; non-version directories ignored — *Invalid and ignored file names*

## 5. Execution & results

- ✅ Upgrade executes the correct files in order — *File-based migrations execution*
- ✅ Downgrade executes the correct files in order — *File-based migrations execution*
- ✅ `saveVersion()` called before the transaction commits — *File-based migrations execution*
- ✅ No `saveVersion()` when targeting the current version — *File-based migrations execution*
- ✅ Result fields (`fromVersion`, `toVersion`, `path`, `checksum`) — *File-based migrations execution*
- ✅ External `ctx` is used instead of opening a transaction — *ExecutionScope.perVersion*, *baseline() with external ctx*
- ✅ Execution failure raises `MigrationError` with `failedFile` naming the failing file — *Retry logic*
- ✅ End-to-end migration with a custom `filesPattern` — *Custom filesPattern*

## 6. Same-version no-op

- ✅ Direction is `none` — *Same current/target version checks*
- ✅ Checksums disabled → success with empty files — *Same current/target version checks*
- ✅ Matching checksum → success with empty files — *Same current/target version checks*
- ✅ Mismatching checksum → `MigrationChecksumMismatchError` — *Same current/target version checks*

## 7. Target resolution

- ✅ Non-existent target fails early, before locking — *Strict target version*
- ✅ Neither `version` nor `latest` → error — *Strict target version*
- ✅ Both `version` and `latest` → error — *Strict target version*
- ✅ `latest: true` migrates to the newest version — *Strict target version*
- ✅ Downgrade records the target version — *Strict target version*

## 8. Pre-release & semver precedence (×2 modes)

- ✅ `1.2.0 → 2.0.0` runs rc1 then release — *Pre-release paths*
- ✅ `1.2.0 → 2.0.0-rc1` stops at the candidate — *Pre-release paths*
- ✅ `2.0.0-rc1 → 2.0.0` runs only release files — *Pre-release paths*
- ✅ `2.0.0-rc1 → latest` runs only release files — *Pre-release paths*
- ✅ `2.0.0 → 2.0.0-rc1` reverts only the release — *Pre-release paths*
- ✅ `2.0.0 → 1.2.0` reverts release then rc1 — *Pre-release paths*
- ✅ `2.0.0-rc1 → 1.2.0` reverts only rc1 — *Pre-release paths*
- ✅ Migrating to the current pre-release is a no-op — *Pre-release paths*
- ✅ Ordering follows semver precedence — *Pre-release paths*

## 9. Natural file ordering (`naturalCompare`)

- ✅ Identical strings, empty strings — *natural version sorting checks*
- ✅ Numeric digit runs, long runs (no overflow), leading zeros — *natural version sorting checks*
- ✅ Alphabetical, case-insensitive-first, deterministic case-only ordering — *natural version sorting checks*
- ✅ Prefix vs longer string, digits vs non-digits, multiple digit runs — *natural version sorting checks*
- ✅ Antisymmetry over sample matrix; mixed and letter-prefixed lists sort — *natural version sorting checks*

## 10. Safety policies

- ✅ Downgrade denied by default (`MigrationPolicyError`, kind `downgrade`) — *Safety policy defaults*
- ✅ Downgrade runs when `allowDowngrades: true` — *File-based migrations execution*
- ✅ Pre-release target denied when `allowPrereleases: false` (kind `prerelease`) — *Safety policy defaults*
- ✅ Stable target allowed even when the path crosses a pre-release — *Safety policy defaults*

## 11. Missing-history policy

- ✅ `fail` (default) refuses unrecorded databases (kind `missingHistory`) — *Missing-history policy*
- ✅ `fromScratch` runs everything from the oldest version — *Missing-history policy*
- ✅ `baseline` + non-empty DB → records oldest version, migrates from there — *Missing-history policy*
- ✅ `baseline` honors configured `baselineVersion` — *Missing-history policy*
- ✅ `baseline` + empty DB → behaves as `fromScratch` — *Missing-history policy*
- ✅ `baseline` + unknown state (`isDatabaseEmpty()` not implemented) → warns, `fromScratch` — *Missing-history policy*
- ✅ `baselineVersion` not older than target → refused (kind `baseline`) — *Missing-history policy*
- ✅ Unknown `baselineVersion` → `MigrationInvalidVersionError` — *Missing-history policy*
- ✅ Automatic baseline row stores the correct checksum; a later `validate()` on the resulting state passes —
  *Automatic baseline with checksums enabled*

## 12. Missing-down policy

- ✅ `fail` (default) refuses before executing anything (kind `missingDown`) — *Missing down migrations policy*
- ✅ `warn` downgrades and reports versions in `warnings` — *Missing down migrations policy*
- ✅ `ignore` downgrades silently — *Missing down migrations policy*
- ✅ `plan()` reports `missingDownVersions` — *Missing down migrations policy*
- ✅ Detection in directory-based mode — *Directory-based policies and placeholders*

## 13. `baseline()` API

- ✅ Defaults to newest version, records without executing, stores up-files checksum — *baseline() API*
- ✅ Explicit version with its checksum — *baseline() API*
- ✅ Refuses when a version is recorded (kind `baseline`); `force: true` overrides — *baseline() API*
- ✅ After baselining, `migrate()` only runs newer versions — *baseline() API*
- ✅ No versions on disk → `MigrationInvalidVersionError` — *baseline() API*
- ✅ External `ctx` path — *baseline() with external ctx*

## 14. `validate()`

- ✅ Clean state → no issues — *validate()*
- ✅ `checksumMismatch` on applied versions (error) — *validate()*
- ✅ `missingMigration` for ledger rows with no files on disk (error) — *validate()*
- ✅ `invalidVersion` for current version and ledger rows (error) — *validate()*
- ✅ `emptyHistory` when ledger empty but current exists (warning) — *validate()*
- ✅ `outOfOrder` for older disk versions covered by no ledger row (warning) — *validate() out-of-order detection*
- ✅ `validateOnMigrate` blocks migration on errors (`MigrationValidationError`) — *validate()*
- ✅ `validateOnMigrate: false` skips validation — *validate()*

## 15. `repair()`

- ✅ Repairs current-version mismatch by appending a corrected row — *repair()*
- ✅ Older-row mismatch without `updateHistoryChecksum` → reported in `remaining` — *repair()*
- ✅ In-place repair of older rows via `updateHistoryChecksum` — *repair() with updateHistoryChecksum*
- ✅ In-place update takes precedence (no corrective row appended) — *repair() with updateHistoryChecksum*
- ✅ Non-checksum issues (e.g. `missingMigration`) pass through to `remaining` — *repair() issue passthrough*

## 16. `plan()`

- ✅ Returns files/direction/target/checksum without executing or saving — *plan()*
- ✅ Throws the same policy errors as `migrate()` — *plan()*
- ✅ Exposes automatic baseline (`baselineVersion`) — *plan()*
- ✅ Normalizes directory-based names — *plan()*

## 17. Lifecycle callbacks

- ✅ `beforeMigrate` → `beforeEachFile`/`afterEachFile` per file → `afterMigrate`, in order — *Lifecycle callbacks*
- ✅ Fire for no-op migrations too — *Lifecycle callbacks*
- ✅ `afterMigrate` not called when the migration fails — *Callback failure paths*
- ✅ `onMigrateFailed(error, plan)` on execution failure — *onMigrateFailed callback*
- ✅ `onMigrateFailed(error, null)` for pre-planning failures — *onMigrateFailed callback*
- ✅ `onMigrateFailed` not called on success — *onMigrateFailed callback*
- ✅ Errors thrown by `onMigrateFailed` are suppressed (original error propagates) — *Callback failure paths*

## 18. `ExecutionScope.perVersion`

- ✅ One history row per version, chained `fromVersion`/`toVersion` — *ExecutionScope.perVersion*
- ✅ Automatic baseline row recorded before per-version rows — *ExecutionScope.perVersion*
- ✅ Ignored with a warning when external `ctx` is provided — *ExecutionScope.perVersion*
- ✅ Per-version rows carry per-version checksums (incl. combined multi-file) — *ExecutionScope.perVersion*

## 19. Timeout enforcement

- ✅ Slow `queryVersion` → `MigrationTimeoutError` — *Timeout enforcement*
- ✅ Operations within the timeout succeed — *Timeout enforcement*
- ✅ Slow `acquireLock` → `MigrationTimeoutError` — *Timeout enforcement (extended)*
- ✅ Slow `saveVersion` → `MigrationTimeoutError` — *Timeout enforcement (extended)*

## 20. In-process concurrency guard

- ✅ Second `migrate()` on a busy instance → `MigrationBusyError`; instance reusable after — *In-process concurrency guard*
- ✅ `baseline()` is guarded too — *In-process concurrency guard*
- ✅ `repair()` is guarded too — *In-process concurrency guard (extended)*
- ✅ Separate instances do not block each other — *In-process concurrency guard (extended)*

## 21. Placeholder substitution

- ✅ Configured `${key}` replaced, unknown placeholders untouched — *Placeholder substitution*
- ✅ Without `placeholders`, content executed verbatim — *Placeholder substitution*
- ✅ Checksums computed on original file (substitution-independent) — *Placeholder substitution*
- ✅ Directory-based mode — *Directory-based policies and placeholders*

## 22. History record (`MigrationHistoryRecord`)

- ✅ Optional audit fields (`appliedAt`, `direction`, `duration`) accepted; validation unaffected — *Extended history records*
- ✅ Value equality, `hashCode`, defaults and `toString` — *MigrationHistoryRecord*

## 23. Checksum algorithm

- ✅ Single-file version checksum — *File-based migration file checks*
- ✅ Multi-file combined checksum (names + contents) — *ExecutionScope.perVersion*
- ✅ BOM ignored and CRLF/LF differences normalized (identical checksums) — *Checksum normalization*

## 24. Retry logic

- ✅ Retryable transient failures retried up to `retries` times, then succeed — *Retry logic*
- ✅ Retries exhausted → `MigrationError` with `failedFile` — *Retry logic*
- ✅ Non-retryable error → immediate rethrow, no `retryDelay` incurred — *Retry logic*

## 25. Locking lifecycle

- ✅ `acquireLock()` runs before any version query/execution, and `ensureVersionTable()` runs between them
      (`strictLockOrder` harness) — *Locking lifecycle*
- ✅ `releaseLock()` runs on success **and** on failure — *Locking lifecycle*
- ✅ `releaseLock()` errors are swallowed; original result/error propagates — *Locking lifecycle*

## 26. Version table provisioning (`ensureVersionTable`)

- ✅ Called under the lock, before any history read, by `migrate()`, `baseline()` and `repair()` —
      *Version table provisioning*
- ✅ **Not** called by the read-only `plan()` and `validate()` — *Version table provisioning*
- ✅ Not called when `autoCreateVersionTable: false` — *Version table provisioning*
- ✅ A provisioning failure still releases the lock (it runs inside the `try`, not beside `acquireLock()`) —
      *Version table provisioning*
- ✅ A provisioning failure reaches `onMigrateFailed` with a `null` plan — *Version table provisioning*
- ✅ Bounded by `timeout`, raising `MigrationTimeoutError` — *Version table provisioning*

## 27. Encoding

- ✅ Non-UTF-8 (`latin1`) migration files read with the configured `encoding` — *Encoding option*

## Checks for implementor packages

The core is database-agnostic: the following can only be verified against real databases, in each
derived package's own integration test suite. Each package should check every box:

**Contract methods**
- ⬜ `queryVersion()` returns the newest history row (and empty when the table is missing/empty)
- ⬜ `queryHistory()` returns every row oldest-first, mapped to `MigrationHistoryRecord`
      (incl. audit columns where the schema stores them), `[]` when the table is missing/empty
- ⬜ `saveVersion()` inserts within the provided transaction `ctx` (a rolled-back transaction drops the row)
- ⬜ `updateHistoryChecksum()` updates rows in place (define and test: all rows vs latest row per version)
- ⬜ `isDatabaseEmpty()` detects user objects via catalogs (`information_schema`/`sys`), excluding the
      version table itself and system schemas
- ⬜ `execute()` runs multi-statement migration file contents per dialect (statement splitting,
      dollar-quoting/`GO` batches as applicable)
- ⬜ Locking, version queries and migration execution all run on the **same connection/session**
      (no pool-hopping between `acquireLock()` and `releaseLock()`)

**Transactional & locking behavior**
- ⬜ Failed migration rolls back completely on transactional-DDL databases (PostgreSQL)
- ⬜ Non-transactional DDL (MySQL/MSSQL/...): crashed/partially-failed run + `ExecutionScope.perVersion`
      resumes from the last recorded version instead of re-executing
- ⬜ `acquireLock()`/`releaseLock()` provide real cross-process mutual exclusion (advisory/app locks),
      release on session death, and honor `lockKey`
- ⬜ Concurrent `migrate()` from two processes: one waits/fails per the lock, no double-apply

**Operational**
- ⬜ `timeout` enforced at driver level for metadata statements; `isRetryable` classifies deadlocks,
      connection drops and lock timeouts as transient
- ⬜ `baseline()` / `repair()` against a real ledger table (checksum column lengths, comments)
- ⬜ Version table auto-creation/DDL matches the documented schema (incl. audit columns)
- ⬜ All 0.4.0 options surfaced through the package's public API/CLI (`allowDowngrades`,
      `onMissingHistory`, `baselineVersion`, `missingDownPolicy`, `validateOnMigrate`,
      `allowPrereleases`, `executionScope`, `placeholders`)
- ⬜ File contents pass through the driver with the configured `encoding` (non-UTF-8 columns/clients)

