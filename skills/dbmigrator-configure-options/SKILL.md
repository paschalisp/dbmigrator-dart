---
name: dbmigrator-configure-options
description: >-
  Use when configuring `MigrationOptions` for `package:dbmigrator`, or when
  choosing migration file layout and naming. Covers the safe-by-default policy
  set introduced in 0.4.0, per-environment option presets, file-based versus
  directory-based structures, the default and custom filename regexes,
  checksums, placeholders, execution scope, retries, timeouts and lock keys.
  Do not use for implementing the `Migratable` mixin or for interpreting thrown
  errors.
---

# Configuring `MigrationOptions`

`MigrationOptions` is the only configuration surface. `path` is the sole
required parameter; everything else has a default, and since **0.4.0** the
defaults are safe rather than permissive.

## Stale knowledge warning

Pre-0.4.0 `dbmigrator` allowed downgrades, ran every migration on an unrecorded
database, silently skipped versions with no `down` files, and did not validate
before migrating. If you reproduce options from memory you will either get
`MigrationPolicyError` at runtime or, worse, re-enable behavior that 0.4.0
deliberately removed. The defaults are now:

| Option | Default | Pre-0.4 behavior |
| --- | --- | --- |
| `allowDowngrades` | `false` | downgrades ran |
| `onMissingHistory` | `MissingHistoryPolicy.fail` | ran everything from scratch |
| `missingDownPolicy` | `MissingDownPolicy.fail` | skipped silently |
| `validateOnMigrate` | `true` | no pre-migration validation |

To deliberately restore pre-0.4 behavior:

```dart
MigrationOptions(
  path: './migrations',
  allowDowngrades: true,
  onMissingHistory: MissingHistoryPolicy.fromScratch,
  missingDownPolicy: MissingDownPolicy.ignore,
  validateOnMigrate: false,
)
```

Only do this in a migration of existing tooling that depends on the old
semantics, and say so in a comment.

## Rules

1. **Policies are enums, never strings.** `onMissingHistory` takes
   `MissingHistoryPolicy`, `missingDownPolicy` takes `MissingDownPolicy`,
   `executionScope` takes `ExecutionScope`. There is no string parsing and no
   `fromString` factory; a string literal will not compile.
2. **The target version must exist on disk.** `migrate(version: '2.0.0')`
   throws `MigrationInvalidVersionError` before locking anything unless at least
   one `up` or `down` file belongs to `2.0.0`. Use `migrate(latest: true)` for
   "newest available". Passing both, or neither, also throws.
3. **Versions are semver, parsed by `pub_semver`.** `1.0`, `v1.0.0` and
   `2024_01_15_init` are *not* versions: they are skipped and reported in
   `result.warnings`, never executed. Pre-release (`2.0.0-rc1`) and build
   metadata (`1.0.0+1`) are supported.
4. **Do not weaken a policy to make an error go away.** A
   `MigrationPolicyError` or `MigrationValidationError` is describing a real
   state mismatch. Diagnose it; see the `dbmigrator-diagnose-errors` skill.
5. **`timeout` covers metadata operations only** — locking, version and history
   queries, saves, repair updates. Migration file execution is deliberately
   exempt, because long DDL is legitimate. Do not raise `timeout` to accommodate
   a slow migration file; it will not help.
6. **`retries` must be at least 1** (constructor assert). Retries only happen for
   errors where the implementation's `isRetryable` returns `true`.
7. **Use `copyWith` for per-environment variants** rather than rebuilding the
   whole object. Note it cannot reset a nullable option: `copyWith()` with no
   argument keeps the existing `baselineVersion`, so you cannot clear it back to
   `null` this way.

## Per-environment presets

**Production / CI deploy** — the defaults are already correct. Add nothing:

```dart
MigrationOptions(path: './migrations', executionScope: ExecutionScope.perVersion)
```

Use `perVersion` when the database cannot roll back DDL (MySQL, MSSQL, Doris) so
a crashed deploy resumes instead of re-executing. Keep
`singleTransaction` for PostgreSQL and other databases with transactional DDL.
Consider `allowPrereleases: false` to refuse migrating to `2.0.0-rc1`.

**Local development** — downgrades and fresh databases are intentional:

```dart
MigrationOptions(
  path: './migrations',
  allowDowngrades: true,
  onMissingHistory: MissingHistoryPolicy.fromScratch,
  missingDownPolicy: MissingDownPolicy.warn,
)
```

**Adopting an existing, non-migrated database:**

```dart
MigrationOptions(
  path: './migrations',
  onMissingHistory: MissingHistoryPolicy.baseline,
  baselineVersion: '1.4.0', // must exist on disk and be older than the target
)
```

This requires the implementation to override `isDatabaseEmpty()`: empty
databases run from scratch, non-empty ones get a baseline row and migrate up
from there. Without the override the state is unknown, treated as empty, with a
warning. To adopt one specific database rather than change the policy, call
`baseline(version: '1.4.0')` once instead.

**Second schema / multiple version tables in one database** — set `schema` and
`versionTable`; the `lockKey` derives from them
(`migration:<schema>.<versionTable>`), so two migrators do not share a lock.

## File layout

### File-based (`directoryBased: false`, default)

Every file lives directly in `path` and its name **starts** with a semver
version. An optional suffix may follow, separated by `_` or `-`:

```
migrations/
├── 1.0.0.up.sql
├── 1.0.0.down.sql
├── 1.1.0_add_indexes.up.sql
├── 1.1.0_add_indexes.down.sql
└── 2.0.0-rc1_schema_split.up.sql
```

Default pattern: `^(?<version>[^_]+)([_\-][^.]+)?\.(?<dir>up|down)\.sql$`,
case-insensitive.

### Directory-based (`directoryBased: true`)

One subdirectory per version; any number of `.up.sql` / `.down.sql` files inside,
either bare (`up.sql`) or prefixed (`schema_changes.up.sql`, prefix must contain
no dot):

```
migrations/
├── 1.0.0/
│   ├── up.sql
│   └── down.sql
└── 1.1.0/
    ├── a_create_tables.up.sql
    └── b_add_indexes.up.sql
```

Default pattern: `^([^.]+\.)?(?<dir>up|down)\.sql$`.

### Ordering within a version

Multiple files may share a version. They run in **natural** order: digit runs
compare numerically (`2_x` before `10_x`), everything else case-insensitively
(`a_` before `b_`). In directory-based mode a downgrade runs a version's files in
reverse. Single-file versions are recommended; multiple files per version share
one combined checksum, so editing any of them invalidates the version.

An `up` file does not need a matching `down` file. Missing `down` files only
matter on a downgrade path, where `missingDownPolicy` applies. Empty or
whitespace-only files are skipped.

### Custom patterns

`filesPattern` must contain a `(?<dir>...)` group matching `up` or `down`, and in
file-based mode also a `(?<version>...)` group. Both are enforced by constructor
asserts:

```dart
MigrationOptions(
  path: './migrations',
  filesPattern: RegExp(r'^V(?<version>\d+\.\d+\.\d+)__(?<dir>up|down)\.sql$'),
)
```

Note the assert checks for the literal text `(?<version>`, so a differently
spelled group name fails even if it captures correctly.

## Placeholders

`placeholders` substitutes `${key}` tokens in file contents immediately before
execution. Unknown tokens are left untouched, which makes typos silent — verify
with `plan()` and a dry read of the file.

```dart
MigrationOptions(path: './migrations', placeholders: {'app_schema': 'crm'})
// "CREATE TABLE ${app_schema}.users (...)" runs as "CREATE TABLE crm.users (...)"
```

Checksums are always calculated on the **original** contents, so changing
placeholder values never invalidates the history ledger.

## Inspect before you run

`plan()` is read-only, applies the same policy guards as `migrate()`, and costs
nothing but a directory scan plus a version query:

```dart
final plan = await db.plan(latest: true);
print('${plan.direction.name}: ${plan.fromVersion} ➡ ${plan.toVersion}');
print(plan.files.names());        // execution order
print(plan.baselineVersion);      // non-empty when an automatic baseline applies
print(plan.missingDownVersions);  // incomplete downgrade path
print(plan.warnings);             // skipped invalid-version items, etc.
```

Always `plan()` before `migrate()` in new tooling. It surfaces a wrong target, a
refused policy and an unexpected baseline before anything touches the database.

## Further reading

- `references/options-matrix.md` — every option with type, default, exact
  semantics and the error it can cause.
