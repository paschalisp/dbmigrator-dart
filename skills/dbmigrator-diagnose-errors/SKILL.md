---
name: dbmigrator-diagnose-errors
description: >-
  Use when a `package:dbmigrator` migration throws or returns warnings and you
  need to find the cause and the correct fix. Maps `MigrationError`,
  `MigrationPolicyError`, `MigrationValidationError`,
  `MigrationChecksumMismatchError`, `MigrationInvalidVersionError`,
  `MigrationTimeoutError`, `MigrationBusyError`, the `MigrationPolicyKind` and
  `ValidationCode` values, and the standard `result.warnings` strings to causes,
  diagnostics and repairs. Do not use for implementing the mixin or for choosing
  options.
---

# Diagnosing `dbmigrator` failures

## First response protocol

Do these before changing any option:

1. **Read the error's fields, not just its message.** Every error carries
   structured state: `MigrationPolicyError.policy`,
   `MigrationValidationError.issues`, `MigrationChecksumMismatchError.queried`
   and `.calculated`, `MigrationTimeoutError.timeout`,
   `MigrationError.failedFile`.
2. **Get machine-readable state** with the two read-only operations:

   ```dart
   final issues = await db.validate();     // ledger vs disk, no locking
   for (final i in issues) {
     print('${i.severity.name} [${i.code.name}] v${i.version}: ${i.message}');
   }

   final plan = await db.plan(latest: true); // what migrate() would do
   print('${plan.direction.name} ${plan.fromVersion} ➡ ${plan.toVersion}');
   print(plan.files.names());
   print(plan.missingDownVersions);
   print(plan.warnings);
   ```

   `plan()` applies the same policy guards as `migrate()`, so it reproduces a
   policy refusal without touching the database.
3. **Read the failing file** named in `MigrationError.failedFile`. The core
   reports the underlying driver error verbatim in `message`.

## Catching these errors

`MigrationError` extends **`Error`**, not `Exception`. This is the single most
common mistake:

```dart
try {
  await db.migrate(latest: true);
} on Exception catch (e) {
  // MigrationError and all its subtypes are NOT caught here.
}
```

Use `on MigrationError catch (e)`, a bare `catch (e)`, or `on Error`. Subtype
checks work normally (`on MigrationPolicyError`).

## Error → cause → fix

### `MigrationPolicyError`

Raised **before** anything is locked or executed, so the database is untouched
and the error is deterministic — retrying cannot help. Inspect `.policy`:

| `MigrationPolicyKind` | Cause | Correct fix |
| --- | --- | --- |
| `downgrade` | Target is older than the current version and `allowDowngrades` is `false`. | If a rollback is genuinely intended, enable `allowDowngrades` in the development configuration only. In production, migrate forward with a new compensating version instead. |
| `missingHistory` | No version is recorded and `onMissingHistory` is `fail`. | Fresh database → `MissingHistoryPolicy.fromScratch`. Existing database with a schema → `MissingHistoryPolicy.baseline` (requires the implementation's `isDatabaseEmpty()`), or a one-off `await db.baseline(version: 'X')`. |
| `missingDown` | A version on the downgrade path has `up` but no `down` files, so the schema cannot be fully reverted. | Write the missing `down` files. Use `MissingDownPolicy.warn` in development when a partial rollback is acceptable; the versions are then listed in `result.warnings`. |
| `prerelease` | Target is a pre-release (e.g. `2.0.0-rc1`) and `allowPrereleases` is `false`. | Target the stable version, or enable `allowPrereleases` where pre-releases are intended. |
| `baseline` | `baseline()` was called on a database that already has a recorded version, or the automatic baseline version is not older than the target. | For the first case, `migrate()` is usually what you meant; pass `force: true` only when you deliberately want an extra ledger row. For the second, set `baselineVersion` to a version strictly older than the target. |

### `MigrationValidationError`

`validateOnMigrate` is on and `validate()` found error-severity issues. The
`.issues` list carries them; each has `severity`, `code`, `message` and
`version`. **The migration did not run.**

| `ValidationCode` | Severity | Cause | Correct fix |
| --- | --- | --- | --- |
| `checksumMismatch` | error | A ledger row's stored checksum differs from the checksum of that version's `up` files on disk. | If the edit was intentional, run `await db.repair()`. If `report.remaining` is non-empty, the implementation lacks `updateHistoryChecksum()`, so older rows cannot be fixed in place — implement that override. If the edit was **not** intentional, restore the file: the ledger is telling you the applied migration no longer matches what is on disk. |
| `missingMigration` | error | The ledger references a version with no files on disk. | Restore the deleted or renamed migration files. Never delete the ledger row to silence this without understanding which schema state it represents. |
| `invalidVersion` | error | A version string in the ledger or on disk is not valid semver. | Fix the filename (`1.0`, `v1.0.0` and date prefixes are not semver) or correct the ledger value. |
| `emptyHistory` | warning | A current version is recorded but the ledger has no rows. | Usually an implementation whose `queryHistory()` returns `[]` for a populated table — check its ordering and table name. Non-blocking. |
| `outOfOrder` | warning | A version on disk is older than the current version and is covered by no ledger row. | That migration will **never** execute. Re-author the change as a new version above the current one. Non-blocking. |

Do not set `validateOnMigrate: false` to get past this. It suppresses the report
without changing the underlying mismatch, and the next `migrate()` will still
fail on the checksum comparison when current equals target.

### `MigrationChecksumMismatchError`

Distinct from the validation code above: raised during planning when the current
version **equals** the target and the stored checksum differs from the
calculated one. `.queried` is what the database holds, `.calculated` what the
files on disk produce. Same fix as `checksumMismatch`: `repair()` for an
intentional edit, restore the file otherwise.

### `MigrationInvalidVersionError`

Target or current version resolution failed, before locking. The message states
which, and lists available versions when the target was not found.

| Message pattern | Cause | Fix |
| --- | --- | --- |
| `Provide either a target version or latest: true, not both.` | Both `version` and `latest: true` were passed. | Pass exactly one. |
| `Target version "" has not a valid version format.` | Neither `version` nor `latest` was given to `migrate()`. | Pass one. (`baseline()` defaults to `latest: true`; `migrate()` does not.) |
| `Target version "X" not found. Available versions: ...` | No `up` or `down` file belongs to `X`. | Use one of the listed versions, or `latest: true`. The target must exist on disk. |
| `No migration versions found.` | `latest: true` with an empty or wrong `path`. | Check `MigrationOptions.path` and the filenames against the pattern. A non-existent directory yields no versions rather than an error. |
| `Invalid current version X: ...` | The value returned by `queryVersion()` is not semver. | Fix the implementation's query or the stored value. |
| `Invalid target version "X": ...` | The version string is not parseable semver. | Correct it. |
| `baselineVersion "X" not found.` / `No migration versions found to baseline at.` | Automatic or explicit baseline could not resolve a version. | Set `baselineVersion` to a version that exists on disk. |

Also check `result.warnings` / `plan.warnings` for
`Skipped N item(s) with invalid semantic version: ...` — those files matched the
filename pattern but are not semver, so they were silently excluded from
execution.

### `MigrationTimeoutError`

A **metadata** operation exceeded `MigrationOptions.timeout`; `.timeout` carries
the limit and the message names the operation (`acquiring the migration lock`,
`querying the current version`, `querying the migration history`,
`saving version X to the migration history`, ...).

Migration file execution is exempt by design, so this is never "my migration is
slow". Likely causes: a contended or leaked advisory lock, an unreachable
database, a lock wait, or an unindexed/large history table. Fix the cause;
raising `timeout` is only correct when the metadata operation is genuinely slow
(for example a legitimate lock wait).

### `MigrationBusyError`

A mutating operation (`migrate()`, `baseline()`, `repair()`) started on an
instance that already has one in progress. This is an in-process guard, so it
means a missing `await` or an unintended concurrent call in your code — not a
database problem. Serialize the calls. Cross-process concurrency is the job of
`acquireLock()`, which is a no-op unless the implementation overrides it.

### `MigrationError`

A migration file failed. `.failedFile` names it (directory-based names are
prefixed with `<version>/`) and `.message` contains the underlying driver error
verbatim. The transaction was rolled back, so under
`ExecutionScope.singleTransaction` nothing was recorded.

Under `ExecutionScope.perVersion` on a database without transactional DDL,
earlier versions were already committed and recorded — that is the resumable
design. Re-running after fixing the file continues from the last fully applied
version; verify with `plan()` first.

Retries already happened if the implementation's `isRetryable` returned `true`.
If a non-transient error was retried `retries` times, `isRetryable` is too
permissive.

## `result.warnings` strings

Non-fatal, always worth reading:

| Warning | Meaning |
| --- | --- |
| `isDatabaseEmpty() is not implemented (state unknown); assuming an empty database and running all migrations from scratch.` | `MissingHistoryPolicy.baseline` could not distinguish fresh from existing. Implement `isDatabaseEmpty()` if this matters. |
| `ExecutionScope.perVersion was ignored because an external transaction context (ctx) was provided.` | The caller's transaction won. Expected when embedding a migration in a larger transaction. |
| `Skipped N item(s) with invalid semantic version: ...` | Those files will never execute. Rename them. |
| `Version(s) X on the downgrade path have no down files; their changes will not be reverted.` | `MissingDownPolicy.warn` in effect; the downgrade was partial. |
| Validation warnings (`emptyHistory`, `outOfOrder` messages) | See the table above. |

## Anti-patterns

- **Never** disable `validateOnMigrate` or `checksums` to make an error
  disappear. Both hide the report without fixing the state, and the mismatch
  resurfaces later with less context.
- **Never** delete or hand-edit ledger rows to resolve `checksumMismatch` or
  `missingMigration` without first understanding which schema state the row
  represents. Use `repair()`.
- **Never** retry a `MigrationPolicyError`. It is deterministic and raised before
  any database access.
- **Never** raise `timeout` to accommodate a slow migration file. File execution
  is exempt from it.
- **Do not** catch `MigrationError` with `on Exception`.
- **Do not** treat an empty `validate()` result as "the migration succeeded" —
  it is a read-only integrity check. Read `MigrationResult` for what ran.

## Further reading

- `references/error-catalogue.md` — every error type with its fields, `toString`
  shape and the exact throw sites in the core.
