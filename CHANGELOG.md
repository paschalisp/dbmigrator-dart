## 0.4.0

> ⚠️ **BREAKING: safe-by-default policies and a new required contract method.**
>
> 1. Classes using the `Migratable` mixin **must now implement `queryHistory()`**, returning the full
>    migration history ledger oldest-first (an empty list when the version table is missing or empty).
> 2. `MigrationOptions` defaults now refuse unsafe operations:
>    - `allowDowngrades: false` — downgrade attempts throw `MigrationPolicyError`
>    - `onMissingHistory: MissingHistoryPolicy.fail` — databases with no recorded version are refused
>    - `missingDownPolicy: MissingDownPolicy.fail` — incomplete downgrade paths are refused
>    - `validateOnMigrate: true` — the history ledger is validated before every migration
> 3. The `MigrationResult` record gained a `warnings` field.
> 4. Database metadata operations (locking, version/history queries and saves) are now subject to the `timeout`
>    option, enforced by the core (`MigrationTimeoutError`); previously timeout handling was left to implementations.
> 5. Mutating operations (`migrate()`, `baseline()`, `repair()`) are serialized per instance: a concurrent call on
>    the same instance now throws `MigrationBusyError`.
>
> **To restore the pre-0.4 behavior**, construct your options with:
> `MigrationOptions(..., allowDowngrades: true, onMissingHistory: MissingHistoryPolicy.fromScratch,
> missingDownPolicy: MissingDownPolicy.ignore, validateOnMigrate: false)`.

**New safety policies** (`MigrationOptions`):

- `allowDowngrades` — whether downgrades may run at all.
- `onMissingHistory` (`fail` / `fromScratch` / `baseline`) — what to do when no version is recorded. `baseline`
  adopts existing non-empty databases: it records a baseline row for `baselineVersion` (default: the oldest
  version on disk) without executing its files, then migrates up. Relies on the new optional `isDatabaseEmpty()`
  override (unknown state is treated as empty, with a warning).
- `missingDownPolicy` (`fail` / `warn` / `ignore`) — versions on the downgrade path with `up` but no `down`
  files are now refused by default.
- `allowPrereleases` — optionally refuse pre-release target versions (e.g. `2.0.0-rc1`).
- `validateOnMigrate` — run the new `validate()` before executing.

**New APIs** on `Migratable`:

- `plan()` — dry run: the exact files, direction, target, automatic baseline and missing-down versions a
  `migrate()` call would produce, without locking or executing anything.
- `validate()` — read-only integrity check of the history ledger against the files on disk: checksum drift
  (`checksumMismatch`), deleted migrations (`missingMigration`), invalid versions (`invalidVersion`),
  empty ledger (`emptyHistory`, warning) and uncovered older versions (`outOfOrder`, warning).
- `baseline({version, latest, force})` — record a version without executing files (existing-database adoption).
- `repair()` — realign stored checksums with the files on disk: in place for any row via the optional
  `updateHistoryChecksum()` override, otherwise by appending a corrected row for the current version; unfixable
  issues are reported for implementation-specific handling.
- Lifecycle callbacks: `beforeMigrate`, `afterMigrate`, `beforeEachFile`, `afterEachFile`, and `onMigrateFailed`
  (notified with the error and plan when `migrate()` fails; callback errors are suppressed) — all no-op by default.
- `ensureVersionTable()` — optional override that creates the history storage.
- `ExecutionScope.perVersion` — one transaction and history row per version, so crashed runs on databases
  without transactional DDL (MySQL, MSSQL) resume from the last fully applied version.
- `placeholders` option — `${key}` tokens in migration file contents are substituted just before execution;
  unknown placeholders are left untouched and checksums are always calculated on the original files.

**New error types:** `MigrationPolicyError` (carries the violated `MigrationPolicyKind`),
`MigrationValidationError` (carries the blocking issues), `MigrationTimeoutError` (metadata operation exceeded
`MigrationOptions.timeout`) and `MigrationBusyError` (concurrent mutating call on the same instance).

**Other changes:**

- New `MigrationOptions.autoCreateVersionTable` (default `true`): whether `ensureVersionTable()` is called before a
  mutating operation reads the history. When `false`, a missing version table surfaces as an error instead of reading
  as "no version recorded".
- `saveVersion()` may now be called with a baseline record (`comment: 'baseline'`), a repair record
  (`comment: 'repair'`) or, under `ExecutionScope.perVersion`, one record per applied version.
- Expanded test suite (170 tests) covering all policies, validation, baseline/repair, planning, callbacks,
  timeouts, the concurrency guard, retries, locking lifecycle, placeholders, checksum normalization,
  encoding and per-version execution. `CHECKLIST.md` (repository root) tracks every promised behavior,
  its coverage, and the integration checks that belong to the derived packages.

## 0.3.0

Skipped — development moved directly to 0.4.0 to reflect the scope of breaking changes above.

## 0.2.0

> ⚠️ **BREAKING:** The checksum algorithm changed: a version's checksum is now calculated from the names and contents of **all** of
> the version's files (previously, multi-file versions hashed only the file names), ignoring BOM and CRLF/LF
> differences. So **checksums already stored in your version table won't match the ones this
> version calculates**. If the database is already at the target version, `migrate()` throws
> `MigrationChecksumMismatchError`. If it is behind, the migration runs properly and the new checksum replaces the old.
>
> Choose one of:
>
> - **Update the stored checksum** of your current version to the new value (from `queryMigrationVersions()`)
>   before running `migrate()` with the new package version.
> - **Upgrade to this package version together with your next new migration version.** That migration runs and stores the
> checksum calculated the new way.
>
> Databases with no stored checksum are not affected.

**Breaking changes**

- `migrate()` now requires the target version to exist (at least one `up` or `down` file for it); otherwise it throws
  `MigrationInvalidVersionError` before locking. Previously any version was accepted as an upper bound.
- `migrate()`'s `version` is now optional; use the new `latest: true` flag to migrate to the newest existing version.
- The recorded `toVersion` is now always the target version (it was the last executed file's version).
- **Checksums changed, stored checksums will mismatch (see the warning above).** Multi-file
  version checksums now include file contents, and checksums ignore BOM and CRLF/LF differences. The stored result
  checksum is now the checksum of the target version's `up` files.
- Default file regexes are anchored (`^...$`); empty target versions are rejected explicitly.

- `queryMigrationFiles()` / `queryMigrationVersions()` changes:
  - `MigrationDirection.none` with a version is now auto-mode: it resolves to `up` or `down` by comparing the current
    and target versions, and returns an empty map when they are equal (it used to return the target version's files).
  - An empty target version no longer throws: with `up` it returns everything newer than current, with `down`
    everything down to the oldest version, and with `none` all versions' files (both `up` and `down`, no checksums).
  - Files within a version are sorted in natural order.

**Fixes**

- `migrate()` passes `comment` through and uses the caller's `ctx` instead of always opening a transaction.
- Fixed the target-version error message, `copyWith` dropping `lockKey`, and `filesPattern` validation (now checks named groups).
- Directory scan no longer swallows I/O errors; invalid semver names are reported in the result message.
- Natural file ordering (`2_x` before `10_x`), empty SQL files skipped, `retries >= 1` asserted.
- Platform-independent paths: migration directory and file names are now read with `package:path` instead of splitting on `/`, so Windows paths work.
- Add more tests against common and edge cases.

## 0.1.2

- Downgrade migration fixes.

## 0.1.1

- Added `MigrationDirection` enum for specifying the migration direction more precisely.

## 0.1.0

- Initial version.
