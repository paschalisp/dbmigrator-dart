# `Migratable` contract reference

Member-by-member reference for `package:dbmigrator`'s `Migratable` mixin, plus
the exact call order the core uses. Source of truth: `lib/src/migratable.dart`.

## Required members

### `MigrationOptions get migrationOptions`

A getter, not necessarily a field. Read on every operation, so returning a
freshly built instance is allowed but wasteful. See the
`dbmigrator-configure-options` skill for the full option matrix.

### `Future<({String version, String checksum})?> queryVersion()`

The **current** database version: the newest row of the version table.

- Return `null`, or a record with an empty `version`, when nothing is recorded.
  Both mean "no version" and trigger `MigrationOptions.onMissingHistory`.
- Must not create anything. It is called by the read-only `plan()` and
  `validate()` as well as by the mutating operations, so provisioning belongs in
  `ensureVersionTable()`. When the table is missing, return empty if
  `MigrationOptions.autoCreateVersionTable` is `true` (a mutating caller will
  have created it already, so this only happens on read-only paths) and let the
  error propagate when it is `false`.
- Return the stored checksum in `checksum` (empty string when checksums are
  disabled). When the current version equals the target, the core compares this
  value against the checksum calculated from disk and throws
  `MigrationChecksumMismatchError` on a difference.
- A `version` that is not valid semver throws `MigrationInvalidVersionError`.
- Called under `retry` + `timeout`.

### `Future<List<MigrationHistoryRecord>> queryHistory()`

The **full** ledger, oldest-first.

- Return `[]` when the version table has no records, and when it does not exist
  while `MigrationOptions.autoCreateVersionTable` is `true` (only reachable from
  the read-only paths, which never provision). Let a missing table propagate when
  the flag is `false`.
- `MigrationHistoryRecord` requires only `version`; `checksum` and `comment`
  default to `''`. `appliedAt`, `direction` and `duration` are optional: leave
  them `null` when your table does not store them. The core does not functionally
  depend on the audit fields.
- Instances compare by value, so plain equality works in tests.
- Consumed by `validate()` (checksum drift, deleted migrations, out-of-order
  detection), `repair()` and `ExecutionScope.perVersion` crash-resume.
- Called under `retry` + `timeout`.

### `Future<void> saveVersion({required MigrationResult result, dynamic ctx, String? comment})`

Append the new state to the ledger, using `ctx`.

Read from `result`:

| Field | Meaning here |
| --- | --- |
| `result.toVersion` | The version to record. Always a version that exists on disk. |
| `result.checksum` | Checksum of the target version's `up` files (empty when checksums are off). |
| `result.direction` | `up`, `down`, or `none` for baseline/repair records. |
| `result.files` | Files executed in this step. Empty for baseline/repair records. |
| `result.started` / `result.completed` | Timing, for a `duration` column. |

Call patterns you must support:

- **`ExecutionScope.singleTransaction`** — once per run, after all files, inside
  the single transaction.
- **`ExecutionScope.perVersion`** — once per applied version, each inside its own
  transaction, immediately after that version's files. Plus one extra call at the
  end when the target version itself contributed no files.
- **Automatic baseline** (`MissingHistoryPolicy.baseline` on a non-empty
  database) — an extra call *before* the migration rows, with
  `direction: none`, empty `files` and `comment: 'baseline'`.
- **`baseline()`** — one call, `comment` defaults to `'baseline'`.
- **`repair()`** fallback — one call, `comment` defaults to `'repair'`.

Distinguish baseline from repair by `comment`. Called under `timeout`.

### `Future<void> transaction(Future<void> Function(dynamic ctx) fn)`

Begin a transaction, call `fn` with your context object, await it, commit on
success, roll back and rethrow on error.

`ctx` is opaque to the core: it is created by you and passed back to you in
`execute`, `saveVersion`, `beforeEachFile` and `afterEachFile`. Its only contract
is identity — the same object must reach every call inside that transaction.

When the caller passes `ctx` to `migrate()`, `transaction` is **not** called at
all; the caller's context is used directly.

### `Future<dynamic> execute(Object cmd, {dynamic ctx})`

Receives the **entire contents of one migration file** as a `String`, after the
core has:

1. read it with `MigrationOptions.encoding`,
2. returned early when the trimmed content is empty (so `execute` is never
   called for an empty file),
3. replaced every `${key}` token present in `MigrationOptions.placeholders`
   (unknown tokens are left untouched).

The return value is discarded by the core. Wrapped in `retry` — not in
`timeout`, because long DDL is legitimate. Throw on failure so the transaction
rolls back; the core rethrows it as `MigrationError` with `failedFile` set.

Statement splitting, `GO` batches and multi-statement handling are your
responsibility, as is honoring `ctx`.

## Optional overrides

### `bool isRetryable(Object error)` → `false`

Synchronous. Consulted for every retried operation: `execute`, `acquireLock`,
`releaseLock`, `queryVersion`, `queryHistory`, `isDatabaseEmpty`. Up to
`MigrationOptions.retries` attempts with `retryDelay` between them. Return `true`
only for transient conditions (connection loss, lock wait timeout, deadlock,
serialization failure).

### `Future<void> acquireLock()` / `releaseLock()` → no-op

Cross-process mutual exclusion. Key on `MigrationOptions.lockKey`
(auto-generated as `migration:<schema>.<versionTable>` when not set). Both run
under `retry` + `timeout`. `releaseLock()` is called in a `finally` block and any
error it throws is swallowed, so it must be safe to call even when `acquireLock()`
failed. Throwing from `acquireLock()` when the lock is held is the correct way to
refuse a concurrent migration.

**Use a single non-blocking try-lock attempt, not a poll loop.** The core already
provides the cadence — `_retry(() => _withTimeout(acquireLock, ...))` — so a loop
with its own deadline duplicates it and produces two different outcomes for the
same contention: your own timeout error (which `isRetryable` may accept,
multiplying the wait by `retries`) or the core's `MigrationTimeoutError` (which it
does not). Worse, `Future.timeout()` **abandons** rather than cancels: a loop
parked in a delay keeps running after the core has given up, and can acquire the
lock *after* `releaseLock()` already ran in the `finally` block — leaking it for
the life of the session. Throw a retryable error from a single failed attempt and
let the core wait.

### `Future<void> ensureVersionTable()` → no-op

Creates the history storage — typically the schema, the
`MigrationOptions.versionTable` and its indexes.

The core calls it immediately after `acquireLock()` and before the first
`queryVersion()`, in `migrate()`, `baseline()` and `repair()` only, and only when
`MigrationOptions.autoCreateVersionTable` is `true`. The framework performs that
check, so the override does not need to. It runs under `timeout` and inside the
`try` whose `finally` releases the lock, so a provisioning failure cannot leak
the lock.

Because it is a public member, an operator can also call it directly — provision
once under a privileged role, then run migrations under a least-privilege one
with `autoCreateVersionTable: false`.

**Create only, never `ALTER`.** Treat an existing table as already correct, even
if its shape predates your current version. A breaking ledger change is an
operator step: document the exact SQL and the SQLSTATE they will see until it is
applied. Self-healing someone else's table is a permanent maintenance liability.

Tolerate concurrent-creation races (duplicate schema/object, unique violation on
the type catalog) even though the lock should prevent them, since another tool
may own the table.

### `Future<bool?> isDatabaseEmpty()` → `null`

Consulted only when `onMissingHistory: MissingHistoryPolicy.baseline` and no
version is recorded.

- `false` — non-empty: record a baseline row for `baselineVersion` (default: the
  oldest version on disk) and migrate from there.
- `true` — empty: run everything from scratch.
- `null` — unknown: treated as empty, with a warning added to the result.

Exclude the version table itself from the count. Runs under `retry` + `timeout`.

### `Future<bool> updateHistoryChecksum(String version, String checksum)` → `false`

In-place ledger update used by `repair()`. Return `true` on success. Without it,
`repair()` can only fix the **current** version by appending a corrected row, and
returns older mismatches in `MigrationRepairReport.remaining`. Update all rows of
`version`, or the latest one, consistent with your ledger semantics.

### Lifecycle callbacks → no-op

| Callback | When | Notes |
| --- | --- | --- |
| `beforeMigrate(MigrationPlan plan)` | After the plan is built and validated, before any file runs | Also called for no-op migrations. Not called when planning itself throws. |
| `afterMigrate(MigrationResult result)` | After the history was saved | Also called for no-op migrations. **Not** called on failure. |
| `beforeEachFile(String file, {dynamic ctx})` | Before each file | `file` is the name used in `plan.files` — directory-based names are prefixed with `<version>/`. |
| `afterEachFile(String file, {dynamic ctx})` | After each file succeeded | Not called for the file that failed. |
| `onMigrateFailed(Object error, MigrationPlan? plan)` | Whenever `migrate()` throws | `plan` is `null` for failures before planning (bad target, policy violation). Errors thrown here are suppressed; the original error propagates. |

## Call order: `migrate(version: '2.0.0')`

```
_guard                      → MigrationBusyError if one is already running
  queryMigrationFiles('')   → directory scan only, no database access
  resolveTarget             → MigrationInvalidVersionError if the target does not exist,
                              or if both/neither of version and latest were given
  acquireLock               → retry + timeout
  try {
  ensureVersionTable        → timeout; only when autoCreateVersionTable is true.
                              Inside the try, so a failure still releases the lock
  _buildPlan
    queryVersion            → retry + timeout (skipped when `current` was passed)
    allowPrereleases check  → MigrationPolicyError(prerelease)
    direction detection
    allowDowngrades check   → MigrationPolicyError(downgrade)
    onMissingHistory
      fail                  → MigrationPolicyError(missingHistory)
      baseline              → isDatabaseEmpty (retry + timeout), then resolve the
                              baseline version; MigrationPolicyError(baseline) when it
                              is not older than the target
    file selection + natural ordering
    current == target       → checksum comparison → MigrationChecksumMismatchError
    missingDownPolicy       → MigrationPolicyError(missingDown) / warning / ignore
  _execute
    validateOnMigrate       → validate(): queryVersion (if needed) + queryHistory +
                              directory scan → MigrationValidationError on any
                              error-severity issue; warnings are collected
    beforeMigrate(plan)
    transaction(ctx) {                          ← not called when ctx was passed in
      [baseline row: saveVersion(comment: 'baseline')]
      for each version, for each file:
        beforeEachFile(name, ctx)
        read file → skip if empty → apply placeholders
        execute(content, ctx)                   ← retry, no timeout
        afterEachFile(name, ctx)
      saveVersion(result, ctx, comment)
    }
    afterMigrate(result)
  }
  finally: releaseLock                          → retry + timeout, errors swallowed
on error: onMigrateFailed(error, plan?) then rethrow
```

`ExecutionScope.perVersion` replaces the single `transaction` block with one per
version, each saving its own row, so a crashed run resumes from the last fully
applied version. It is ignored — with a warning in `result.warnings` — when an
external `ctx` is passed.

## Public operations

| Operation | Mutating | Guarded by `_guard` | Locks | Purpose |
| --- | --- | --- | --- | --- |
| `plan({version, latest, current})` | no | no | no | Dry run. Applies the same policy guards as `migrate()`, so it throws the same policy and invalid-version errors. |
| `migrate({version, latest, current, ctx, comment})` | yes | yes | yes | Execute. |
| `validate({current})` | no | no | no | Read-only ledger-vs-disk integrity check. Returns `List<MigrationValidationIssue>`. |
| `baseline({version, latest, force, comment, ctx})` | yes | yes | yes | Record a version without executing files. Defaults to `latest: true`. Throws `MigrationPolicyError(baseline)` when a version is already recorded and `force` is `false`. |
| `repair({comment})` | yes | yes | yes | Realign stored checksums. Returns `MigrationRepairReport`. |
| `ensureVersionTable()` | yes (DDL) | no | no | Provision the history storage. Called automatically right after `acquireLock()` when `autoCreateVersionTable` is `true`; also callable directly by an operator. |

Read-only directory helpers, useful in tooling and tests:

- `queryMigrationFiles(String targetVersion, {current, direction, skipped})` —
  map of version → files, oldest-first (newest-first for downgrades), files in
  natural order within a version.
- `queryMigrationVersions(...)` — the same, as a flat list of
  `(name, checksum)` records.
- `resolveTarget(version, latest:)` on that map — the target-resolution rules.
- `names()` on a `List<({String name, String checksum})>` — the file names.
- `naturalCompare(a, b)` — digit runs compare numerically (`2_x` before `10_x`),
  everything else case-insensitively.

## Checksum semantics

SHA-256 over the file content decoded as UTF-8, with CRLF normalized to LF and a
leading BOM stripped. For a version with multiple files, the version checksum
combines each file's `name:checksum` joined by newlines and hashes that; a
single-file version uses the file's own checksum directly.

Checksums are always computed on the **original** file contents, before
placeholder substitution, so changing `placeholders` never invalidates the
ledger.

`repair()` only fixes `ValidationCode.checksumMismatch`. Deleted migrations,
invalid versions and out-of-order warnings need implementation-specific
handling and come back in `MigrationRepairReport.remaining`.
