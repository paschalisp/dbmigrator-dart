---
name: dbmigrator-implement-migratable
description: >-
  Use when implementing the `Migratable` mixin from `package:dbmigrator` to add
  file-based SQL migrations to a Dart database class, driver wrapper or
  database-specific package. Covers the required contract members, the optional
  overrides, transaction and `ctx` semantics, the history-ledger ordering rules
  and the invariants the core relies on. Do not use for configuring options
  (see `dbmigrator-configure-options`) or for interpreting thrown errors
  (see `dbmigrator-diagnose-errors`).
---

# Implementing the `Migratable` mixin

`package:dbmigrator` supplies all database-independent migration logic: version
resolution, file discovery and ordering, checksums, safety policies, planning,
validation, baselining, repair, locking, retries and timeouts. You supply only
the database-specific primitives.

## Stale knowledge warning

If your recalled knowledge of `dbmigrator` predates **0.4.0**, it is wrong in
ways that break compilation and safety:

- `queryHistory()` is **required**. A mixin implementation without it does not
  compile.
- The defaults flipped to safe-by-default: `allowDowngrades: false`,
  `onMissingHistory: MissingHistoryPolicy.fail`,
  `missingDownPolicy: MissingDownPolicy.fail`, `validateOnMigrate: true`.
  Code you remember as "just works" now throws `MigrationPolicyError`.
- `MigrationResult` gained a `warnings` field.
- `timeout` is enforced **by the core** for metadata operations. Do not add your
  own timeout wrapper around them.
- Mutating operations are serialized per instance; a concurrent call throws
  `MigrationBusyError`.

Always re-read the resolved package source before asserting behavior: the Dart
MCP server's `read_package_uris` tool reads
`package:dbmigrator/src/migratable.dart` directly.

## Required members

Implement all six. Exact signatures:

```dart
MigrationOptions get migrationOptions;

Future<({String version, String checksum})?> queryVersion();

Future<List<MigrationHistoryRecord>> queryHistory();

Future<void> saveVersion({required MigrationResult result, dynamic ctx, String? comment});

Future<void> transaction(Future<void> Function(dynamic ctx) fn);

Future<dynamic> execute(Object cmd, {dynamic ctx});
```

## Invariants that break silently if you get them wrong

1. **`execute` receives file *contents*, not a path.** The core reads the file,
   skips it when it is empty or whitespace-only, substitutes `${key}`
   placeholders, and then calls `execute(content, ctx: ctx)` with the whole file
   as one `String`. Splitting into statements is your job if your engine needs
   it, and the family differs: PostgreSQL and MySQL send the whole file as one
   multi-statement query, Doris splits on `;` (and must, so it can wait for
   asynchronous schema changes between statements), SQL Server splits on `GO`.
   If you split, make the splitter a **public pure function with unit tests**. A
   line-anchored regular expression is not enough — it must skip string
   literals, quoted identifiers and comments, or a separator inside data splits
   the batch. Verify the engine's real grammar against a live server instead of
   assuming another database's rules.
2. **Honor `ctx`.** When `ctx` is non-null you must run on that transaction
   context, not open a new one. Ignoring `ctx` breaks atomicity and produces
   partially applied migrations that still get recorded as successful.
3. **`transaction(fn)` owns begin/commit/rollback.** Call `fn` with your context
   object, await it, commit on success, roll back on error, and rethrow. The
   core does not catch your rollback failures. It is called once per run under
   `ExecutionScope.singleTransaction`, or once per version (plus once for an
   automatic baseline row) under `ExecutionScope.perVersion`.
4. **`queryHistory()` returns oldest-first and `[]` for an empty ledger.**
   Newest-first ordering corrupts `validate()`, `repair()` and crash-resume.
5. **`queryVersion()` returns the newest row only** — the current database
   version. Return `null` (or a record of empty strings) when nothing is
   recorded; both are treated as "no version".
6. **`saveVersion()` is called inside the transaction, just before commit.**
   Append a row; do not upsert a single-row table, because `perVersion`,
   `baseline()` and `repair()` all append additional rows. `result.direction` is
   `MigrationDirection.none` and `result.files` is empty for baseline and repair
   records — distinguish them by `comment` (`'baseline'` / `'repair'`).
7. **One connection for the whole lifecycle.** Lock acquisition, version and
   history queries, file execution and the save must all run on the same
   database session. A connection pool silently loses advisory locks and session
   state between calls. Hold a dedicated connection for the migration.
8. **Let errors propagate from `execute`.** The core wraps it in retry logic and
   rolls back on throw. Catching and swallowing an error records a migration as
   applied when it was not.
9. **Provision the history storage in `ensureVersionTable()`** — not in
   `queryVersion()`, and not as a side effect of `acquireLock()`. The core calls
   it right after the lock, on mutating operations only, gated on
   `migrationOptions.autoCreateVersionTable`, so `plan()` and `validate()` stay
   genuinely read-only. **Create only, never `ALTER`** a table you did not
   create: a breaking ledger change is an operator step, documented in your
   CHANGELOG with the exact SQL.
10. **Make `acquireLock()` a single non-blocking try-lock** that throws a
    retryable error. The core already supplies the retry cadence and the
    timeout, and a poll loop abandoned by `Future.timeout()` can acquire the
    lock after `releaseLock()` has run, leaking it for the life of the session.

## Optional overrides

| Override | Default | Implement when |
| --- | --- | --- |
| `isRetryable(Object error)` | `false` | Always, in practice. Return `true` only for transient errors: connection loss, lock wait timeout, deadlock, serialization failure. Returning `true` for a syntax error retries a doomed statement `retries` times. |
| `acquireLock()` / `releaseLock()` | no-op | Any deployment with more than one process. Use a single non-blocking try-lock keyed on `migrationOptions.lockKey`, throwing a retryable error when it is held. `releaseLock()` runs in a `finally` block and its errors are swallowed, so make it safe to call after a failed acquire. |
| `ensureVersionTable()` | no-op | The history storage should be created on first use. Called right after `acquireLock()` by the mutating operations only, and only when `autoCreateVersionTable` is `true` — the core performs that check. Create only, never `ALTER`. Also publicly callable, so an operator can provision under a privileged role. |
| `isDatabaseEmpty()` | `null` | You want `MissingHistoryPolicy.baseline` to distinguish a fresh database from an existing one. Count user objects and **exclude the version table itself**. `null` is treated as empty, with a warning. |
| `updateHistoryChecksum(String version, String checksum)` | `false` | You want `repair()` to fix older history rows in place. Without it, `repair()` can only append a corrected row for the **current** version. |
| `beforeMigrate`, `afterMigrate`, `beforeEachFile`, `afterEachFile` | no-op | You need telemetry, custom guards or notifications. |
| `onMigrateFailed(Object error, MigrationPlan? plan)` | no-op | You need alerting. `plan` is `null` for failures before planning. Errors you throw here are suppressed; the original error always propagates. |

## Backend-specific options

Subclass `MigrationOptions` only for what is genuinely engine-specific — a
required or differently-defaulted `schema`, identifier-length rules, engine-only
knobs. Forward every other parameter with `super.`, so a new core option costs
one line.

Two rules that avoid the usual traps:

- Have the migrator's constructor accept the **base** `MigrationOptions` and
  re-apply your validation there. The inherited `copyWith()` then works as-is and
  you never have to mirror twenty parameters in an override that drifts the
  moment the core adds an option.
- Validate in both places through one shared function: in the subclass
  constructor, so a mistake fails where it was made, and in the migrator
  constructor, so a widened `copyWith()` result is still checked.

**The exception:** dropping the `copyWith` override is only safe while the
subclass adds no options of its own. If it does — `dbmigrator_doris` adds
`replicationNum`, `splitStatements` and `schemaChangeTimeout` — the inherited
`copyWith()` silently drops them, so a copied options object quietly reverts to
cluster defaults. Override `copyWith()` in that case and return your own type.

Never push engine-specific rules into the core. Its `schema` defaults to `''`
because some engines have no schema concept, and identifier limits differ per
engine — PostgreSQL truncates silently at 63 bytes, MySQL and Doris at 64
characters, MSSQL at 128.

## When the engine lacks a primitive

**If your engine has no lock, leave `acquireLock()`/`releaseLock()` as the core's
no-ops and document that migrations must run from a single place.** Do not fake
one. Doris has no `GET_LOCK`, and a `UNIQUE KEY` table cannot substitute because
a duplicate insert *upserts* rather than conflicting — two migrators would both
believe they hold the lock. A documented limitation beats a lock that silently
does not lock.

The same applies to `transaction()`: if the engine ignores `START TRANSACTION`
(Doris does, while honoring a real `BEGIN` that then rejects DDL), wrap nothing
rather than report atomicity that does not exist. Verify against the live engine
— silent no-ops are exactly the kind of thing documentation gets wrong.

## Recommended version table

The core only needs `version` and (when checksums are on) `checksum`, but an
append-only ledger with audit columns supports everything `queryHistory()` can
report:

```sql
CREATE TABLE _version (
  id          SERIAL PRIMARY KEY,   -- monotonic; queryHistory() orders by this ASC
  version     VARCHAR(64)  NOT NULL,
  checksum    VARCHAR(64)  NOT NULL DEFAULT '',
  comment     VARCHAR(255) NOT NULL DEFAULT '',
  applied_at  TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
  direction   VARCHAR(8),           -- 'up' | 'down' | 'none'
  duration_ms BIGINT
);
```

`queryVersion()` is then `ORDER BY id DESC LIMIT 1`; `queryHistory()` is
`ORDER BY id ASC`. Honor `migrationOptions.schema` and
`migrationOptions.versionTable` instead of hardcoding names.

## Minimal skeleton

```dart
import 'package:dbmigrator/dbmigrator.dart';

class MyDatabase with Migratable {
  MyDatabase({required this.migrationOptions, required Connection conn}) : _conn = conn;

  final Connection _conn;

  @override
  final MigrationOptions migrationOptions;

  @override
  Future<({String version, String checksum})?> queryVersion() async {
    final rows = await _conn.query(
      'SELECT version, checksum FROM ${migrationOptions.versionTable} ORDER BY id DESC LIMIT 1',
    );
    if (rows.isEmpty) return null;
    return (version: rows.first.version, checksum: rows.first.checksum);
  }

  @override
  Future<List<MigrationHistoryRecord>> queryHistory() async {
    final rows = await _conn.query(
      'SELECT version, checksum, comment FROM ${migrationOptions.versionTable} ORDER BY id ASC',
    );
    return [
      for (final r in rows)
        MigrationHistoryRecord(version: r.version, checksum: r.checksum, comment: r.comment),
    ];
  }

  @override
  Future<void> saveVersion({required MigrationResult result, dynamic ctx, String? comment}) async {
    await execute(
      'INSERT INTO ${migrationOptions.versionTable} (version, checksum, comment) '
      "VALUES ('${result.toVersion}', '${result.checksum}', '${comment ?? ''}')",
      ctx: ctx,
    );
  }

  @override
  Future<void> transaction(Future<void> Function(dynamic ctx) fn) => _conn.runTx(fn);

  @override
  Future<dynamic> execute(Object cmd, {dynamic ctx}) => _conn.execute(cmd as String, ctx: ctx);

  @override
  bool isRetryable(Object error) => error is ConnectionException || error is DeadlockException;

  @override
  Future<void> acquireLock() => _conn.advisoryLock(migrationOptions.lockKey);

  @override
  Future<void> releaseLock() => _conn.advisoryUnlock(migrationOptions.lockKey);
}
```

Prefer bound parameters over the string interpolation shown above if your driver
supports them in DDL-adjacent statements.

## Verify your implementation

Do not consider the implementation done until you have exercised it, in order:

1. `await db.plan(latest: true)` on an empty database — asserts file discovery,
   ordering and direction without touching the database.
2. `await db.migrate(latest: true)` — then read back `queryHistory()` and assert
   the rows are oldest-first and match the plan's file list.
3. `await db.validate()` returns an empty list on the migrated database.
4. Edit a migration file, then assert `validate()` reports
   `ValidationCode.checksumMismatch` and `repair()` clears it.
5. Make one file fail, then assert the transaction rolled back and no history
   row was written.
6. Assert `queryHistory()` returns `[]` — not a throw — when the version table
   is dropped.

`CHECKLIST.md` at the core package root is the behavior-level checklist: every
row is traced to a core test group, and its *Checks for implementor packages*
section is the acceptance list for a new database backend. Each backend tracks
its own progress against that list in a `CHECKLIST.md` of its own.

## Further reading

- `references/contract.md` — full member-by-member reference, call order during a
  `migrate()` run, and what the core does between your callbacks.
