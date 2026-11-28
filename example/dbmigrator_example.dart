import 'package:dbmigrator/dbmigrator.dart';

/// A minimal example showing how to implement the [Migratable] mixin.
///
/// Replace [Connection] with your actual database connection/pool type and the
/// pseudo-SQL below with real queries for your database.
class MyDatabase with Migratable {
  MyDatabase({required this.migrationOptions, required Connection conn}) : _conn = conn;

  // Some database connection your app or package uses
  final Connection _conn;

  @override
  final MigrationOptions migrationOptions;

  @override
  Future<void> acquireLock() async {
    // Acquire a migration lock (e.g. an advisory lock), so that no other
    // instance can migrate at the same time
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
    // Query the latest version (plus checksum, if enabled) from the database
    final sql = 'SELECT version, checksum FROM _version ORDER BY id DESC LIMIT 1';
    final result = await _conn.execute(sql);
    if (result.isEmpty) return null;

    final row = result.first.toColumnMap();

    return (version: row['version'] as String? ?? '', checksum: row['checksum'] as String? ?? '');
  }

  @override
  Future<List<MigrationHistoryRecord>> queryHistory() async {
    // Query the full migration history ledger, oldest-first.
    // Return an empty list when the table doesn't exist or has no records.
    final sql = 'SELECT version, checksum, comment, applied_at, direction, duration_ms FROM _version ORDER BY id ASC';
    final result = await _conn.execute(sql);

    return [
      for (final row in result.map((r) => r.toColumnMap()))
        MigrationHistoryRecord(
          version: row['version'] as String? ?? '',
          checksum: row['checksum'] as String? ?? '',
          comment: row['comment'] as String? ?? '',
          // Audit fields — omit the ones your table doesn't store
          appliedAt: row['applied_at'] as DateTime?,
          direction: switch (row['direction'] as String?) {
            'up' => MigrationDirection.up,
            'down' => MigrationDirection.down,
            'none' => MigrationDirection.none,
            _ => null,
          },
          duration: row['duration_ms'] == null ? null : Duration(milliseconds: row['duration_ms'] as int),
        ),
    ];
  }

  @override
  Future<bool?> isDatabaseEmpty() async {
    // Optional, but required for MissingHistoryPolicy.baseline to distinguish
    // fresh from existing databases: check for user tables, excluding the
    // version table itself (e.g. via information_schema).
    final sql = "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = 'public'";
    final result = await _conn.execute(sql);
    final count = result.first.first as int;
    return count == 0;
  }

  @override
  Future<void> saveVersion({required MigrationResult result, ctx, String? comment}) async {
    // Store the new version to the migrations history
    final sql = 'INSERT INTO _version (version, checksum, comment) VALUES (?, ?, ?)';
    await _conn.execute(sql);
  }
}

void main() async {
  // Production-safe defaults (since 0.4.0): downgrades denied, databases with
  // no recorded version refused, incomplete downgrade paths refused, and the
  // migration state validated before executing.
  final db = MyDatabase(
    migrationOptions: MigrationOptions(path: './migrations'),
    conn: Connection(),
  );

  // Inspect what would run, without executing anything (dry run)
  final plan = await db.plan(latest: true);
  print('Would migrate ${plan.fromVersion} ➡ ${plan.toVersion}: ${plan.files.names().join(', ')}');

  // Adopt an existing, non-migrated database at its current schema version
  // (records the version without executing its files)
  // await db.baseline(version: '1.0.0');

  // Migrate to the newest existing version
  final result = await db.migrate(latest: true);
  print(result.message); // "Migrated from 1.0.0 ➡ 2.0.0 in 3 seconds."
  if (result.warnings.isNotEmpty) {
    print('Warnings: ${result.warnings.join('; ')}');
  }

  // Read-only integrity check (also runs automatically before migrate)
  final issues = await db.validate();
  for (final issue in issues) {
    print('${issue.severity.name}: [${issue.code.name}] ${issue.message}');
  }
}

/// Placeholder for your database connection type.
class Connection {
  Future<List<dynamic>> execute(String sql) async => throw UnimplementedError();
  Future<void> runTx(Future<void> Function(dynamic ctx) fn) async => throw UnimplementedError();
}
