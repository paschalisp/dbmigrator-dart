# Error catalogue

Every error type in `package:dbmigrator`, its fields, its `toString()` shape and
where the core throws it. Source of truth: `lib/src/errors.dart`,
`lib/src/migratable.dart`, `lib/src/utils.dart`.

All of them extend `MigrationError`, which extends **`Error`** — so
`on Exception` does not catch them.

## `MigrationError`

```dart
class MigrationError extends Error {
  final String message;   // default ''
  final String? failedFile;
}
```

`toString()`: `MigrationError: <message>. Failed file: <failedFile>` — each part
is omitted when empty.

Thrown by `_execute` when a migration file fails, wrapping the underlying driver
error: `MigrationError(message: e.toString(), failedFile: file.name)`. The
transaction is rolled back first. `failedFile` uses the same name as
`plan.files` / `result.files`, so directory-based names are prefixed with
`<version>/`.

Also the catch-all supertype: `on MigrationError` catches every subtype.

## `MigrationInvalidVersionError`

```dart
class MigrationInvalidVersionError extends MigrationError {
  MigrationInvalidVersionError({super.message = ''});
}
```

No extra fields. Thrown from `resolveTarget` (in `lib/src/utils.dart`) and
`_buildPlan`:

| Message | Throw site |
| --- | --- |
| `Provide either a target version or latest: true, not both.` | `resolveTarget` — both `version` and `latest` given |
| `Target version "" has not a valid version format.` | `resolveTarget` — neither given |
| `Invalid target version "X": <FormatException>` | `resolveTarget` — unparseable semver |
| `Target version "X" not found. Available versions: ...` | `resolveTarget` — no file belongs to `X` |
| `No migration versions found.` | `resolveTarget` — `latest: true` with no versions on disk |
| `Invalid current version X: <error>` | `_buildPlan` — `queryVersion()` returned non-semver |
| `Invalid target version "X": <error>` | `_buildPlan` |
| `Invalid baselineVersion "X": <error>` | `_buildPlan` — `baselineVersion` unparseable |
| `baselineVersion "X" not found. Available versions: ...` | `_buildPlan` — `baselineVersion` not on disk |
| `No migration versions found to baseline at.` | `_buildPlan` — automatic baseline with an empty directory |

## `MigrationChecksumMismatchError`

```dart
class MigrationChecksumMismatchError extends MigrationError {
  final String queried;    // default ''
  final String calculated; // default ''
}
```

`toString()` is overridden and does **not** include the runtime type:
`<message>. Queried checksum: [<queried>]. Calculated checksum: [<calculated>]`.

Thrown by `_buildPlan` only when the current version equals the target,
checksums are enabled, and the stored checksum differs from the checksum
calculated from that version's `up` files on disk. Default message:
`Migration version checksum failed`.

Distinct from `ValidationCode.checksumMismatch`, which `validate()` reports for
**any** ledger row and which surfaces as `MigrationValidationError` when
`validateOnMigrate` is enabled.

## `MigrationPolicyError`

```dart
class MigrationPolicyError extends MigrationError {
  final MigrationPolicyKind policy; // required
}
```

`toString()`: `MigrationPolicyError [<policy.name>]: <message>`.

Always thrown **before** anything is locked or executed, so the database is
untouched and retrying is pointless.

| `policy` | Option involved | Default message |
| --- | --- | --- |
| `MigrationPolicyKind.downgrade` | `allowDowngrades: false` | `Downgrading from X to Y is not allowed (MigrationOptions.allowDowngrades is false).` |
| `MigrationPolicyKind.missingHistory` | `onMissingHistory: fail` | `Database has no recorded version and MigrationOptions.onMissingHistory is set to fail. Use MissingHistoryPolicy.fromScratch ... or record a starting point with baseline().` |
| `MigrationPolicyKind.missingDown` | `missingDownPolicy: fail` | `Cannot fully downgrade from X to Y: version(s) ... have up but no down migration files (MigrationOptions.missingDownPolicy is fail).` |
| `MigrationPolicyKind.prerelease` | `allowPrereleases: false` | `Target version X is a pre-release and MigrationOptions.allowPrereleases is disabled.` |
| `MigrationPolicyKind.baseline` | `baseline()` precondition, or `baselineVersion >= target` | `Database already has a recorded version (X); pass force: true to baseline anyway.` / `The baseline version X must be older than the target version Y.` |

## `MigrationValidationError`

```dart
class MigrationValidationError extends MigrationError {
  final List<MigrationValidationIssue> issues; // default const []
}
```

`toString()` lists each issue on its own line as `  - [<code.name>] <message>`.
Only `ValidationSeverity.error` issues are included; warnings go to
`result.warnings` instead.

Thrown by `_execute` when `validateOnMigrate` is enabled and `validate()` found
at least one error-severity issue. Default message:
`Migration validation failed with N error(s). Fix them or run repair() first.`

Each `MigrationValidationIssue` is a record:

```dart
({ValidationSeverity severity, ValidationCode code, String message, String version})
```

`version` is empty when the issue is not version-specific.

`ValidationSeverity`: `error` (blocks migration) | `warning` (informational).

`ValidationCode`: `invalidVersion` | `checksumMismatch` | `missingMigration` |
`outOfOrder` (warning) | `emptyHistory` (warning).

## `MigrationTimeoutError`

```dart
class MigrationTimeoutError extends MigrationError {
  final Duration timeout; // required
}
```

Uses the base `toString()`. Message shape:
`<operation> timed out after <ms> ms.`

Thrown by the core's `_withTimeout` wrapper, which is applied **only** to
database metadata operations. The operations named in messages are:

- `acquiring the migration lock` / `releasing the migration lock`
- `querying the current version`
- `querying the migration history`
- `checking whether the database is empty`
- `saving version X to the migration history`
- `saving the baseline version` / `saving the repaired version`
- `updating the stored checksum of version X`

Migration file execution is deliberately **not** wrapped, so this error never
means "the migration SQL was slow".

## `MigrationBusyError`

```dart
class MigrationBusyError extends MigrationError {
  MigrationBusyError({super.message = ''});
}
```

Thrown by the `_guard` wrapper around `migrate()`, `baseline()` and `repair()`
when one of them is already running on the same instance. Message:
`Another migration operation is already in progress on this instance.`

The flag is cleared in a `finally` block, so a failed operation does not leave
the instance stuck. This guard is in-process only; cross-process protection is
the implementation's `acquireLock()`.

## Non-error failure signals

Some conditions are reported without throwing:

- `MigrationResult.warnings` / `MigrationPlan.warnings` — skipped invalid-version
  items, unimplemented `isDatabaseEmpty()`, ignored `perVersion` scope,
  missing-down versions under `MissingDownPolicy.warn`, and validation warnings.
- `MigrationPlan.missingDownVersions` — the versions with an incomplete
  downgrade path.
- `MigrationRepairReport.remaining` — issues `repair()` could not fix:
  checksum mismatches of older rows when `updateHistoryChecksum()` is not
  implemented, plus all non-checksum issues.
- `MigrationRepairReport.repaired` — the number of issues fixed.

Errors thrown by `onMigrateFailed` are suppressed; the original migration error
always propagates. Errors thrown by `releaseLock()` inside the `finally` block
are also swallowed.
