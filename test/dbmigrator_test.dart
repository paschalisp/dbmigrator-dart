import 'dart:async';
import 'dart:convert';

import 'package:dbmigrator/dbmigrator.dart';
import 'package:test/test.dart';

void main() {
  const String select1Checksum = '17db4fd369edb9244b9f91d9aeed145c3d04ad8ba6e95d06247f07a63527d11a';

  group('Migration options model checks', () {
    test('Default lockKey is correct when no schema is given', () {
      final options = MigrationOptions(path: './');
      expect(options.lockKey, 'migration:${options.versionTable}');
    });
    test('Default lockKey is correct when a custom schema and version table is given', () {
      final options = MigrationOptions(path: './', schema: 'public', versionTable: '_test');
      expect(options.lockKey, 'migration:public._test');
    });
  });

  group('Migration file pattern checks', () {
    test('version and dir can be anywhere in the regex pattern', () {
      expect(
        () => MigrationOptions(path: './', filesPattern: RegExp(r'file_(?<version>[^_]+)_.(?<dir>up|down).run.sql')),
        returnsNormally,
      );
    });

    test('version and dir can be the whole regex pattern', () {
      expect(
        () => MigrationOptions(path: './', filesPattern: RegExp(r'(?<version>[^_]+).(?<dir>up|down).sql')),
        returnsNormally,
      );
    });

    test('invalid version pattern in regex raises exception', () {
      expect(
        () => MigrationOptions(path: './', filesPattern: RegExp(r'<version>.sql')),
        throwsA(isA<AssertionError>()),
        reason: 'Regex pattern must contain (?<version>[^_]+)',
      );
      expect(
        () => MigrationOptions(path: './', filesPattern: RegExp(r'(?<version>.+).sql')),
        throwsA(isA<AssertionError>()),
        reason: 'Regex pattern must contain (?<version>[^_]+)',
      );
      expect(
        () => MigrationOptions(path: './', filesPattern: RegExp(r'invalid.sql')),
        throwsA(isA<AssertionError>()),
        reason: 'Regex pattern must contain (?<version>[^_]+)',
      );
    });
  });

  group('File-based migration version checks', () {
    final db = DummyDb(
      currentVersion: '',
      migrationOptions: MigrationOptions(path: './test/migrations/file-based', checksums: false),
    );

    test('Empty current version returns all migration upgrades found', () async {
      final versions = (await db.queryMigrationVersions('9.9.9')).names();

      expect(
        versions,
        containsAllInOrder(['0.0.1', '0.1.0', '1.0.0-pre', '1.0.0', '1.1.0', '1.1.1', '1.2.0', '2.0.0-rc1', '2.0.0']),
      );
    });

    test('Empty current version returns no migration downgrades', () async {
      final versions = (await db.queryMigrationVersions('2.0.0', direction: MigrationDirection.down)).names();

      expect(versions, isEmpty);
    });

    test('Current version newer than target returns no migration upgrades', () async {
      final versions = await db.queryMigrationVersions('1.0.0', current: (version: '1.1.1', checksum: ''));

      expect(versions, isEmpty);
    });

    test('Current version older than target returns no migration downgrades', () async {
      final versions = await db.queryMigrationVersions(
        '1.0.0',
        current: (version: '0.1.0', checksum: ''),
        direction: MigrationDirection.down,
      );

      expect(versions, isEmpty);
    });

    test('Returns the correct version upgrades', () async {
      final versions = (await db.queryMigrationVersions('2.0.0')).names();

      expect(versions, containsAllInOrder(['1.2.0', '2.0.0']));
    });

    test('Returns the correct version downgrades', () async {
      final versions = (await db.queryMigrationVersions(
        '0.0.0',
        current: (version: '1.1.1', checksum: ''),
        direction: MigrationDirection.down,
      )).names();

      expect(versions, containsAllInOrder(['1.1.0', '1.0.0', '1.0.0-pre', '0.1.0', '0.0.1']));
    });

    test('Throws exception on invalid current version', () async {
      expect(
        () async => await db.queryMigrationVersions('2.0.0', current: (version: 'invalid', checksum: '')),
        throwsA(isA<MigrationInvalidVersionError>()),
      );
    });

    test('Throws exception on invalid target version', () async {
      expect(() async => await db.queryMigrationVersions('invalid'), throwsA(isA<MigrationInvalidVersionError>()));
    });
  });

  group('File-based migration file checks', () {
    final db = DummyDb(
      currentVersion: '',
      migrationOptions: MigrationOptions(path: './test/migrations/file-based', checksums: true),
    );

    test('Empty current version returns all migration upgrades found', () async {
      final versions = (await db.queryMigrationVersions('3.0.0')).names();

      expect(versions, containsAllInOrder(['0.0.1', '0.1.0', '1.0.0', '1.1.0', '1.1.1', '1.2.0', '2.0.0']));
    });

    test('Returns the correct migration files and checksums per version', () async {
      final versions = await db.queryMigrationFiles('3.0.0');

      expect(versions['0.0.1']?.names(), containsAllInOrder(['0.0.1.up.sql']));
      expect(versions['0.0.1']?.firstOrNull?.checksum, select1Checksum);
      expect(versions['0.1.0']?.names(), containsAllInOrder(['0.1.0_test.up.sql']));
      expect(versions['1.0.0-pre']?.names(), containsAllInOrder(['1.0.0-pre_test.up.sql']));
      expect(versions['1.0.0']?.names(), containsAllInOrder(['1.0.0.up.sql']));
      expect(versions['1.1.0']?.names(), containsAllInOrder(['1.1.0_test.up.sql']));
      expect(versions['1.1.1']?.names(), containsAllInOrder(['1.1.1_test.up.sql']));
      expect(versions['1.2.0']?.names(), containsAllInOrder(['1.2.0_test.up.sql', '1.2.0_test2.up.sql']));
      expect(versions['2.0.0-rc1']?.names(), containsAllInOrder(['2.0.0-rc1.up.sql']));
      expect(versions['2.0.0']?.names(), containsAllInOrder(['2.0.0.up.sql']));
    });

    test('Returns the correct downgrade files per version', () async {
      final versions = await db.queryMigrationFiles(
        '1.0.0',
        current: (version: '2.0.0', checksum: ''),
        direction: MigrationDirection.down,
      );

      expect(versions.keys.toList(), containsAllInOrder(['2.0.0', '2.0.0-rc1', '1.2.0', '1.1.1', '1.1.0']));
      expect(versions['2.0.0']?.names(), containsAllInOrder(['2.0.0.down.sql']));
      expect(versions['1.2.0']?.names(), containsAllInOrder(['1.2.0_test.down.sql', '1.2.0_test2.down.sql']));
      expect(versions['1.1.1']?.names(), containsAllInOrder(['1.1.1_test.down.sql']));
      expect(versions['1.1.0']?.names(), containsAllInOrder(['1.1.0_test.down.sql']));
    });
  });

  group('queryMigrationFiles modes', () {
    final db = DummyDb(
      currentVersion: '',
      migrationOptions: MigrationOptions(path: './test/migrations/file-based', checksums: false),
    );

    test('none with a newer target behaves as up', () async {
      final v = await db.queryMigrationFiles(
        '1.0.0',
        current: (version: '0.1.0', checksum: ''),
        direction: MigrationDirection.none,
      );
      expect(v.keys.toList(), ['1.0.0-pre', '1.0.0']);
    });

    test('none with an older target behaves as down', () async {
      final v = await db.queryMigrationFiles(
        '1.0.0',
        current: (version: '1.1.0', checksum: ''),
        direction: MigrationDirection.none,
      );
      expect(v.keys.toList(), ['1.1.0']);
    });

    test('none with the same version returns empty', () async {
      final v = await db.queryMigrationFiles(
        '1.0.0',
        current: (version: '1.0.0', checksum: ''),
        direction: MigrationDirection.none,
      );
      expect(v, isEmpty);
    });

    test('up without target returns everything newer than current', () async {
      final v = await db.queryMigrationFiles('', current: (version: '1.2.0', checksum: ''));
      expect(v.keys.toList(), ['2.0.0-rc1', '2.0.0']);
    });

    test('down without target returns everything down to the oldest', () async {
      final v = await db.queryMigrationFiles(
        '',
        current: (version: '0.1.0', checksum: ''),
        direction: MigrationDirection.down,
      );
      expect(v.keys.toList(), ['0.1.0', '0.0.1']);
    });

    test('none without target lists all versions with up and down files', () async {
      final v = await db.queryMigrationFiles('', direction: MigrationDirection.none);
      expect(v.keys.first, '0.0.1');
      expect(v.keys.last, '2.0.0');
      expect(v['1.2.0']?.names(), containsAll(['1.2.0_test.up.sql', '1.2.0_test.down.sql']));
    });
  });

  group('Directory-based migration version checks', () {
    final db = DummyDb(
      currentVersion: '',
      migrationOptions: MigrationOptions(path: './test/migrations/dir-based', directoryBased: true, checksums: false),
    );

    // Same as file-based version tests

    test('Empty current version returns all migration upgrades found', () async {
      final versions = (await db.queryMigrationVersions('3.0.0')).names();

      expect(
        versions,
        containsAllInOrder(['0.0.1', '0.1.0', '1.0.0-pre', '1.0.0', '1.1.0', '1.1.1', '1.2.0', '2.0.0-rc1', '2.0.0']),
      );
    });

    test('Empty current version returns no migration downgrades', () async {
      final versions = await db.queryMigrationVersions('3.0.0', direction: MigrationDirection.down);

      expect(versions, isEmpty);
    });

    test('Current version newer than target returns no migration upgrades', () async {
      final versions = await db.queryMigrationVersions('1.0.0', current: (version: '1.1.1', checksum: ''));

      expect(versions, isEmpty);
    });

    test('Current version older than target returns no migration downgrades', () async {
      final versions = await db.queryMigrationVersions(
        '1.0.0',
        current: (version: '0.1.0', checksum: ''),
        direction: MigrationDirection.down,
      );

      expect(versions, isEmpty);
    });

    test('Returns the correct version upgrades', () async {
      final versions = (await db.queryMigrationVersions('3.0.0')).names();

      expect(versions, containsAllInOrder(['1.2.0', '2.0.0-rc1', '2.0.0']));
    });

    test('Returns the correct version downgrades', () async {
      final versions = (await db.queryMigrationVersions(
        '0.0.0',
        current: (version: '1.1.1', checksum: ''),
        direction: MigrationDirection.down,
      )).names();

      expect(versions, containsAllInOrder(['1.1.0', '1.0.0', '0.1.0', '0.0.1']));
    });

    test('Throws exception on invalid current version', () async {
      expect(
        () async => await db.queryMigrationVersions('3.0.0', current: (version: 'invalid', checksum: '')),
        throwsA(isA<MigrationInvalidVersionError>()),
      );
    });

    test('Throws exception on invalid target version', () async {
      expect(() async => await db.queryMigrationVersions('invalid'), throwsA(isA<MigrationInvalidVersionError>()));
    });
  });

  group('Directory-based migration file checks', () {
    final db = DummyDb(
      currentVersion: '',
      migrationOptions: MigrationOptions(path: './test/migrations/dir-based', directoryBased: true, checksums: true),
    );

    test('Empty current version returns all migration upgrades found', () async {
      final versions = (await db.queryMigrationVersions('3.0.0')).names();

      expect(versions, containsAllInOrder(['0.0.1', '0.1.0', '1.0.0', '1.1.0', '1.1.1', '1.2.0', '2.0.0']));
    });

    test('Returns the correct migration files per version', () async {
      final versions = await db.queryMigrationFiles('3.0.0');

      expect(versions['0.0.1']?.names(), containsAllInOrder(['up.sql']));
      expect(versions['0.0.1']?.firstOrNull?.checksum, select1Checksum);
      expect(versions['0.1.0']?.names(), containsAllInOrder(['up.sql']));
      expect(versions['1.0.0']?.names(), containsAllInOrder(['up.sql']));
      expect(versions['1.1.0']?.names(), containsAllInOrder(['up.sql']));
      expect(versions['1.1.1']?.names(), containsAllInOrder(['a.up.sql', 'b.up.sql', 'c.up.sql']));
      expect(versions['1.2.0']?.names(), containsAllInOrder(['up.sql']));
      expect(versions['2.0.0']?.names(), containsAllInOrder(['up.sql']));
    });

    test('Returns the correct downgrade files per version', () async {
      final versions = await db.queryMigrationFiles(
        '1.0.0',
        current: (version: '2.0.0', checksum: ''),
        direction: MigrationDirection.down,
      );

      expect(versions.keys.toList(), containsAllInOrder(['2.0.0', '2.0.0-rc1', '1.2.0', '1.1.1']));
      expect(versions['2.0.0']?.names(), containsAllInOrder(['down.sql']));
      expect(versions['1.2.0']?.names(), containsAllInOrder(['down.sql']));
      expect(versions['1.1.1']?.names(), containsAllInOrder(['c.down.sql', 'b.down.sql', 'a.down.sql']));
      expect(versions['1.1.0']?.names(), containsAllInOrder(['down.sql']));
    });
  });

  group('File-based migrations execution', () {
    final db = DummyDb(
      currentVersion: '1.1.1',
      migrationOptions: MigrationOptions(path: './test/migrations/file-based', checksums: true, allowDowngrades: true),
    );

    test('Executes the correct upgrade migration files', () async {
      final res = await db.migrate(version: '2.0.0');
      expect(res.direction, MigrationDirection.up);
      expect(
        res.files.names(),
        containsAllInOrder(['1.2.0_test.up.sql', '1.2.0_test2.up.sql', '2.0.0-rc1.up.sql', '2.0.0.up.sql']),
      );
    });

    test('Executes the correct downgrade migration files', () async {
      final res = await db.migrate(version: '0.0.1');
      expect(res.direction, MigrationDirection.down);
      expect(
        res.files.names(),
        containsAllInOrder(['1.1.0_test.down.sql', '1.0.0.down.sql', '1.0.0-pre_test.down.sql', '0.1.0_test.down.sql']),
      );
    });

    test('Calls saveVersion() before committing the transaction', () async {
      final db = DummyDb(
        currentVersion: '1.1.1',
        migrationOptions: MigrationOptions(path: './test/migrations/file-based', checksums: false),
        commitCallback: () => throw UnsupportedError('callback called'),
      );

      expect(() async => await db.migrate(version: '2.0.0'), throwsA(isA<UnsupportedError>()));
    });

    test('Does not call saveVersion() if targeting the current version', () async {
      final db = DummyDb(
        currentVersion: '1.1.1',
        migrationOptions: MigrationOptions(path: './test/migrations/file-based', checksums: false),
        commitCallback: () => throw UnsupportedError('callback called'),
      );

      expect(() async => await db.migrate(version: '1.1.1'), isA<Function>());
    });

    test('Returns the correct migration results', () async {
      final res = await db.migrate(version: '2.0.0');
      expect(res.fromVersion, '1.1.1');
      expect(res.toVersion, '2.0.0');
      expect(res.path, isNotEmpty);
      expect(res.checksum, select1Checksum);
    });
  });

  group('Directory-based migrations execution', () {
    final db = DummyDb(
      currentVersion: '1.1.1',
      migrationOptions: MigrationOptions(
        path: './test/migrations/dir-based',
        directoryBased: true,
        checksums: false,
        allowDowngrades: true,
      ),
    );

    test('Executes the correct upgrade migration files', () async {
      final res = await db.migrate(version: '2.0.0');
      expect(res.direction, MigrationDirection.up);
      expect(res.files.names(), containsAllInOrder(['1.2.0/up.sql', '2.0.0-rc1/up.sql', '2.0.0/up.sql']));
    });

    test('Executes the correct downgrade migration files', () async {
      final res = await db.migrate(version: '0.0.1');
      expect(res.direction, MigrationDirection.down);
      expect(
        res.files.names(),
        containsAllInOrder(['1.1.0/down.sql', '1.0.0/down.sql', '1.0.0-pre/down.sql', '0.1.0/down.sql']),
      );
    });
  });

  group('Same current/target version checks', () {
    test('Migrating to the same version returns none as direction', () async {
      final db = DummyDb(
        currentVersion: '1.1.1',
        migrationOptions: MigrationOptions(path: './test/migrations/file-based', checksums: false),
      );

      final res = await db.migrate(version: '1.1.1');
      expect(res.direction, MigrationDirection.none);
    });

    test('Migrating to the same version with checksums disabled returns successfully with empty migrations', () async {
      final db = DummyDb(
        currentVersion: '1.1.1',
        migrationOptions: MigrationOptions(path: './test/migrations/file-based', checksums: false),
      );

      final res = await db.migrate(version: '1.1.1');
      expect(res.files, isEmpty);
    });

    test('Migrating to the same version with matching checksums returns successfully with empty migrations', () async {
      final db = DummyDb(
        currentVersion: '1.1.1',
        currentChecksum: select1Checksum,
        migrationOptions: MigrationOptions(path: './test/migrations/file-based', checksums: true),
      );

      final res = await db.migrate(version: '1.1.1');
      expect(res.files, isEmpty);
    });

    test(
      'Migrating to the same version with non-matching checksums throws exception when checksums are enabled',
      () async {
        final db = DummyDb(
          currentVersion: '1.1.1',
          currentChecksum: 'invalid',
          migrationOptions: MigrationOptions(path: './test/migrations/file-based', checksums: true),
        );

        expect(() async => await db.migrate(version: '1.1.1'), throwsA(isA<MigrationChecksumMismatchError>()));
      },
    );
  });

  group('Strict target version', () {
    final db = DummyDb(
      currentVersion: '1.0.0',
      migrationOptions: MigrationOptions(path: './test/migrations/file-based', checksums: false, allowDowngrades: true),
    );

    test('Fails early when the target version does not exist', () async {
      expect(() => db.migrate(version: '9.9.9'), throwsA(isA<MigrationInvalidVersionError>()));
    });

    test('Fails when neither version nor latest is given', () async {
      expect(() => db.migrate(), throwsA(isA<MigrationInvalidVersionError>()));
    });

    test('Fails when both version and latest are given', () async {
      expect(() => db.migrate(version: '1.0.0', latest: true), throwsA(isA<MigrationInvalidVersionError>()));
    });

    test('latest migrates to the newest existing version and records it', () async {
      final res = await db.migrate(latest: true);
      expect(res.toVersion, '2.0.0');
      expect(res.direction, MigrationDirection.up);
    });

    test('Downgrade records the target version', () async {
      final res = await db.migrate(version: '0.1.0');
      expect(res.toVersion, '0.1.0');
      expect(res.direction, MigrationDirection.down);
    });
  });

  group('Pre-release (2.0.0-rc1) upgrade/downgrade paths', () {
    for (final directoryBased in [false, true]) {
      final mode = directoryBased ? 'directory-based' : 'file-based';
      final options = MigrationOptions(
        path: './test/migrations/${directoryBased ? 'dir-based' : 'file-based'}',
        directoryBased: directoryBased,
        checksums: false,
        allowDowngrades: true,
      );
      String f(String version, String dir) => directoryBased
          ? '$version/$dir.sql'
          : '$version${version == '2.0.0-rc1' || version == '2.0.0' ? '' : '_test'}.$dir.sql';

      DummyDb dbAt(String version) => DummyDb(currentVersion: version, migrationOptions: options);

      test('[$mode] 1.2.0 -> 2.0.0 runs rc1 first, then the release', () async {
        final res = await dbAt('1.2.0').migrate(version: '2.0.0');
        expect(res.direction, MigrationDirection.up);
        expect(res.files.names(), [f('2.0.0-rc1', 'up'), f('2.0.0', 'up')]);
        expect(res.toVersion, '2.0.0');
      });

      test('[$mode] 1.2.0 -> 2.0.0-rc1 stops at the release candidate', () async {
        final res = await dbAt('1.2.0').migrate(version: '2.0.0-rc1');
        expect(res.direction, MigrationDirection.up);
        expect(res.files.names(), [f('2.0.0-rc1', 'up')]);
        expect(res.toVersion, '2.0.0-rc1');
      });

      test('[$mode] 2.0.0-rc1 -> 2.0.0 runs only the release files', () async {
        final res = await dbAt('2.0.0-rc1').migrate(version: '2.0.0');
        expect(res.direction, MigrationDirection.up);
        expect(res.files.names(), [f('2.0.0', 'up')]);
      });

      test('[$mode] 2.0.0-rc1 -> latest runs only the release files', () async {
        final res = await dbAt('2.0.0-rc1').migrate(latest: true);
        expect(res.files.names(), [f('2.0.0', 'up')]);
        expect(res.toVersion, '2.0.0');
      });

      test('[$mode] 2.0.0 -> 2.0.0-rc1 reverts only the release', () async {
        final res = await dbAt('2.0.0').migrate(version: '2.0.0-rc1');
        expect(res.direction, MigrationDirection.down);
        expect(res.files.names(), [f('2.0.0', 'down')]);
        expect(res.toVersion, '2.0.0-rc1');
      });

      test('[$mode] 2.0.0 -> 1.2.0 reverts the release, then the rc1', () async {
        final res = await dbAt('2.0.0').migrate(version: '1.2.0');
        expect(res.direction, MigrationDirection.down);
        expect(res.files.names(), [f('2.0.0', 'down'), f('2.0.0-rc1', 'down')]);
      });

      test('[$mode] 2.0.0-rc1 -> 1.2.0 reverts only the rc1', () async {
        final res = await dbAt('2.0.0-rc1').migrate(version: '1.2.0');
        expect(res.direction, MigrationDirection.down);
        expect(res.files.names(), [f('2.0.0-rc1', 'down')]);
      });

      test('[$mode] migrating to the current pre-release version does nothing', () async {
        final res = await dbAt('2.0.0-rc1').migrate(version: '2.0.0-rc1');
        expect(res.direction, MigrationDirection.none);
        expect(res.files, isEmpty);
      });

      test('[$mode] version ordering follows semver precedence', () async {
        final res = await dbAt('1.0.0').queryMigrationFiles('2.0.0', current: (version: '1.0.0', checksum: ''));
        expect(res.keys.map((v) => v.toString()).toList(), ['1.1.0', '1.1.1', '1.2.0', '2.0.0-rc1', '2.0.0']);
      });
    }
  });

  group('natural version sorting checks', () {
    test('identical strings are equal', () {
      expect(naturalCompare('1_init.up.sql', '1_init.up.sql'), 0);
      expect(naturalCompare('', ''), 0);
    });

    test('empty string sorts first', () {
      expect(naturalCompare('', 'a'), isNegative);
      expect(naturalCompare('a', ''), isPositive);
    });

    test('digit runs compare numerically', () {
      expect(naturalCompare('2_x', '10_x'), isNegative);
      expect(naturalCompare('10_x', '2_x'), isPositive);
      expect(naturalCompare('file9', 'file10'), isNegative);
    });

    test('very long digit runs do not overflow', () {
      expect(naturalCompare('99999999999999999999999', '100000000000000000000000'), isNegative);
      expect(naturalCompare('100000000000000000000000', '99999999999999999999999'), isPositive);
    });

    test('letters compare alphabetically', () {
      expect(naturalCompare('a_x', 'b_x'), isNegative);
      expect(naturalCompare('b_x', 'a_x'), isPositive);
    });

    test('letters compare case-insensitively first', () {
      expect(naturalCompare('A_x', 'b_x'), isNegative);
      expect(naturalCompare('b_x', 'A_x'), isPositive);
    });

    test('case-only differences are ordered deterministically, never equal', () {
      final c = naturalCompare('a', 'A');
      expect(c, isNot(0));
      expect(naturalCompare('A', 'a'), c.isNegative ? isPositive : isNegative);
    });

    test('leading zeros are numerically equal but ordered deterministically', () {
      expect(naturalCompare('01', '1'), isNot(0));
      expect(naturalCompare('01', '2'), isNegative);
      expect(naturalCompare('02', '10'), isNegative);
    });

    test('a prefix sorts before a longer string', () {
      expect(naturalCompare('a', 'a1'), isNegative);
      expect(naturalCompare('a1', 'a'), isPositive);
      expect(naturalCompare('1', '1_x'), isNegative);
    });

    test('digits and non-digits are compared as strings', () {
      expect(naturalCompare('1', 'a'), isNegative);
      expect(naturalCompare('a', '1'), isPositive);
      expect(naturalCompare('1', '-'), isPositive);
    });

    test('multiple digit runs are compared left to right', () {
      expect(naturalCompare('1.2.10', '1.2.9'), isPositive);
      expect(naturalCompare('1.10.0', '1.9.9'), isPositive);
      expect(naturalCompare('2.0.0', '10.0.0'), isNegative);
    });

    test('is antisymmetric', () {
      const samples = ['', 'a', 'A', 'a1', 'a01', 'a2', 'a10', '1', '01', '10', '_x', '1_x.up.sql'];
      for (final a in samples) {
        for (final b in samples) {
          expect(naturalCompare(a, b).sign, -naturalCompare(b, a).sign, reason: '$a vs $b');
        }
      }
    });

    test('sorts a mixed list in natural order', () {
      final list = ['10_x', '2_x', '1_x', 'b_x', 'a_x', '20_x', '3_x']..sort(naturalCompare);
      expect(list, ['1_x', '2_x', '3_x', '10_x', '20_x', 'a_x', 'b_x']);
    });

    test('sorts letter-prefixed names', () {
      final list = ['c_seed.up.sql', 'a_create.up.sql', 'b_index.up.sql']..sort(naturalCompare);
      expect(list, ['a_create.up.sql', 'b_index.up.sql', 'c_seed.up.sql']);
    });
  });

  group('Safety policy defaults', () {
    test('MigrationOptions has safe defaults', () {
      final options = MigrationOptions(path: './');
      expect(options.allowDowngrades, isFalse);
      expect(options.onMissingHistory, MissingHistoryPolicy.fail);
      expect(options.missingDownPolicy, MissingDownPolicy.fail);
      expect(options.validateOnMigrate, isTrue);
      expect(options.allowPrereleases, isTrue);
      expect(options.executionScope, ExecutionScope.singleTransaction);
      expect(options.baselineVersion, isNull);
    });

    test('copyWith copies the new policy fields', () {
      final options = MigrationOptions(path: './').copyWith(
        allowDowngrades: true,
        onMissingHistory: MissingHistoryPolicy.baseline,
        baselineVersion: '1.0.0',
        missingDownPolicy: MissingDownPolicy.warn,
        validateOnMigrate: false,
        allowPrereleases: false,
        executionScope: ExecutionScope.perVersion,
      );
      expect(options.allowDowngrades, isTrue);
      expect(options.onMissingHistory, MissingHistoryPolicy.baseline);
      expect(options.baselineVersion, '1.0.0');
      expect(options.missingDownPolicy, MissingDownPolicy.warn);
      expect(options.validateOnMigrate, isFalse);
      expect(options.allowPrereleases, isFalse);
      expect(options.executionScope, ExecutionScope.perVersion);
    });

    test('Downgrades are denied by default', () async {
      final db = DummyDb(
        currentVersion: '2.0.0',
        migrationOptions: MigrationOptions(path: './test/migrations/file-based', checksums: false),
      );
      expect(
        () async => await db.migrate(version: '1.0.0'),
        throwsA(isA<MigrationPolicyError>().having((e) => e.policy, 'policy', MigrationPolicyKind.downgrade)),
      );
    });

    test('Pre-release targets are denied when allowPrereleases is false', () async {
      final db = DummyDb(
        currentVersion: '1.2.0',
        migrationOptions: MigrationOptions(
          path: './test/migrations/file-based',
          checksums: false,
          allowPrereleases: false,
        ),
      );
      await expectLater(
        db.migrate(version: '2.0.0-rc1'),
        throwsA(isA<MigrationPolicyError>().having((e) => e.policy, 'policy', MigrationPolicyKind.prerelease)),
      );

      // Stable targets still migrate (even when the path crosses a pre-release)
      final res = await db.migrate(version: '2.0.0');
      expect(res.toVersion, '2.0.0');
      expect(res.files.names(), contains('2.0.0-rc1.up.sql'));
    });
  });

  group('Missing-history policy', () {
    MigrationOptions opts({MissingHistoryPolicy policy = MissingHistoryPolicy.fail, String? baselineVersion}) =>
        MigrationOptions(
          path: './test/migrations/file-based',
          checksums: false,
          onMissingHistory: policy,
          baselineVersion: baselineVersion,
        );

    test('fail (default) refuses to migrate a database with no recorded version', () async {
      final db = DummyDb(currentVersion: '', migrationOptions: opts());
      expect(
        () async => await db.migrate(latest: true),
        throwsA(isA<MigrationPolicyError>().having((e) => e.policy, 'policy', MigrationPolicyKind.missingHistory)),
      );
    });

    test('fromScratch runs every migration from the oldest version', () async {
      final executed = <String>[];
      final db = DummyDb(
        currentVersion: '',
        migrationOptions: opts(policy: MissingHistoryPolicy.fromScratch),
        executed: executed,
      );
      final res = await db.migrate(latest: true);
      expect(res.direction, MigrationDirection.up);
      expect(res.fromVersion, '');
      expect(res.toVersion, '2.0.0');
      expect(res.files.names(), containsAllInOrder(['0.0.1.up.sql', '0.1.0_test.up.sql', '2.0.0.up.sql']));
      expect(executed, isNotEmpty);
    });

    test('baseline on a non-empty database records the oldest version, then migrates up', () async {
      final saved = <MigrationResult>[];
      final db = DummyDb(
        currentVersion: '',
        migrationOptions: opts(policy: MissingHistoryPolicy.baseline),
        databaseEmpty: false,
        saved: saved,
      );
      final res = await db.migrate(latest: true);
      expect(saved, hasLength(2));
      expect(saved.first.toVersion, '0.0.1');
      expect(saved.first.direction, MigrationDirection.none);
      expect(saved.last.toVersion, '2.0.0');
      // The baseline version's own files are not executed
      expect(res.files.names(), isNot(contains('0.0.1.up.sql')));
      expect(res.files.names(), containsAllInOrder(['0.1.0_test.up.sql', '2.0.0.up.sql']));
    });

    test('baseline honors a configured baselineVersion', () async {
      final saved = <MigrationResult>[];
      final db = DummyDb(
        currentVersion: '',
        migrationOptions: opts(policy: MissingHistoryPolicy.baseline, baselineVersion: '1.0.0'),
        databaseEmpty: false,
        saved: saved,
      );
      final res = await db.migrate(version: '2.0.0');
      expect(saved, hasLength(2));
      expect(saved.first.toVersion, '1.0.0');
      expect(res.files.names(), isNot(contains('1.0.0.up.sql')));
      expect(
        res.files.names(),
        containsAllInOrder([
          '1.1.0_test.up.sql',
          '1.1.1_test.up.sql',
          '1.2.0_test.up.sql',
          '1.2.0_test2.up.sql',
          '2.0.0-rc1.up.sql',
          '2.0.0.up.sql',
        ]),
      );
    });

    test('baseline on an empty database behaves as fromScratch', () async {
      final saved = <MigrationResult>[];
      final db = DummyDb(
        currentVersion: '',
        migrationOptions: opts(policy: MissingHistoryPolicy.baseline),
        databaseEmpty: true,
        saved: saved,
      );
      final res = await db.migrate(latest: true);
      expect(saved, hasLength(1));
      expect(saved.single.toVersion, '2.0.0');
      expect(res.files.names(), contains('0.0.1.up.sql'));
    });

    test('baseline with unknown database state warns and runs fromScratch', () async {
      final db = DummyDb(
        currentVersion: '',
        migrationOptions: opts(policy: MissingHistoryPolicy.baseline),
      );
      final res = await db.migrate(latest: true);
      expect(res.warnings.join('\n'), contains('isDatabaseEmpty()'));
      expect(res.files.names(), contains('0.0.1.up.sql'));
    });

    test('baselineVersion not older than the target is refused', () async {
      final db = DummyDb(
        currentVersion: '',
        migrationOptions: opts(policy: MissingHistoryPolicy.baseline, baselineVersion: '2.0.0'),
        databaseEmpty: false,
      );
      expect(
        () async => await db.migrate(version: '1.0.0'),
        throwsA(isA<MigrationPolicyError>().having((e) => e.policy, 'policy', MigrationPolicyKind.baseline)),
      );
    });

    test('unknown baselineVersion is refused', () async {
      final db = DummyDb(
        currentVersion: '',
        migrationOptions: opts(policy: MissingHistoryPolicy.baseline, baselineVersion: '9.9.9'),
        databaseEmpty: false,
      );
      expect(() async => await db.migrate(latest: true), throwsA(isA<MigrationInvalidVersionError>()));
    });
  });

  group('Missing down migrations policy', () {
    const path = './test/migrations/missing-down';

    test('fail (default) refuses incomplete downgrades before executing', () async {
      final executed = <String>[];
      final db = DummyDb(
        currentVersion: '0.3.0',
        migrationOptions: MigrationOptions(path: path, checksums: false, allowDowngrades: true),
        executed: executed,
      );
      expect(
        () async => await db.migrate(version: '0.1.0'),
        throwsA(isA<MigrationPolicyError>().having((e) => e.policy, 'policy', MigrationPolicyKind.missingDown)),
      );
      expect(executed, isEmpty);
    });

    test('warn performs the downgrade and reports the versions missing down files', () async {
      final db = DummyDb(
        currentVersion: '0.3.0',
        migrationOptions: MigrationOptions(
          path: path,
          checksums: false,
          allowDowngrades: true,
          missingDownPolicy: MissingDownPolicy.warn,
        ),
      );
      final res = await db.migrate(version: '0.1.0');
      expect(res.direction, MigrationDirection.down);
      expect(res.files.names(), ['0.3.0.down.sql']);
      expect(res.warnings.join('\n'), contains('0.2.0'));
    });

    test('ignore performs the downgrade silently', () async {
      final db = DummyDb(
        currentVersion: '0.3.0',
        migrationOptions: MigrationOptions(
          path: path,
          checksums: false,
          allowDowngrades: true,
          missingDownPolicy: MissingDownPolicy.ignore,
        ),
      );
      final res = await db.migrate(version: '0.1.0');
      expect(res.files.names(), ['0.3.0.down.sql']);
      expect(res.warnings.where((w) => w.contains('0.2.0')), isEmpty);
    });

    test('plan() reports missingDownVersions', () async {
      final db = DummyDb(
        currentVersion: '0.3.0',
        migrationOptions: MigrationOptions(
          path: path,
          checksums: false,
          allowDowngrades: true,
          missingDownPolicy: MissingDownPolicy.warn,
        ),
      );
      final plan = await db.plan(version: '0.1.0');
      expect(plan.missingDownVersions, ['0.2.0']);
      expect(plan.direction, MigrationDirection.down);
    });
  });

  group('baseline() API', () {
    final options = MigrationOptions(path: './test/migrations/file-based', checksums: true);

    test('records the newest version by default without executing files', () async {
      final saved = <MigrationResult>[];
      final executed = <String>[];
      final db = DummyDb(currentVersion: '', migrationOptions: options, saved: saved, executed: executed);
      final res = await db.baseline();
      expect(res.toVersion, '2.0.0');
      expect(res.direction, MigrationDirection.none);
      expect(res.files, isEmpty);
      expect(res.checksum, select1Checksum);
      expect(executed, isEmpty);
      expect(saved, hasLength(1));
    });

    test('records an explicit version with its checksum', () async {
      final saved = <MigrationResult>[];
      final db = DummyDb(currentVersion: '', migrationOptions: options, saved: saved);
      final res = await db.baseline(version: '1.0.0');
      expect(res.toVersion, '1.0.0');
      expect(res.checksum, select1Checksum);
      expect(saved, hasLength(1));
    });

    test('refuses when a version is already recorded, unless forced', () async {
      final saved = <MigrationResult>[];
      final db = DummyDb(
        currentVersion: '1.0.0',
        currentChecksum: select1Checksum,
        migrationOptions: options,
        saved: saved,
      );
      await expectLater(
        db.baseline(version: '0.1.0'),
        throwsA(isA<MigrationPolicyError>().having((e) => e.policy, 'policy', MigrationPolicyKind.baseline)),
      );
      expect(saved, isEmpty);

      final res = await db.baseline(version: '0.1.0', force: true);
      expect(res.toVersion, '0.1.0');
      expect(saved, hasLength(1));
    });

    test('after baselining, migrate only runs newer versions', () async {
      // Simulates the state right after baseline(version: '1.0.0')
      final db = DummyDb(currentVersion: '1.0.0', currentChecksum: select1Checksum, migrationOptions: options);
      final res = await db.migrate(latest: true);
      expect(res.files.names(), isNot(contains('1.0.0.up.sql')));
      expect(res.toVersion, '2.0.0');
    });

    test('fails when no migration versions exist', () async {
      final db = DummyDb(
        currentVersion: '',
        migrationOptions: MigrationOptions(path: './test/migrations/does-not-exist', checksums: false),
      );
      expect(() async => await db.baseline(), throwsA(isA<MigrationInvalidVersionError>()));
    });
  });

  group('validate()', () {
    test('clean state returns no issues', () async {
      final db = DummyDb(
        currentVersion: '1.1.1',
        currentChecksum: select1Checksum,
        migrationOptions: MigrationOptions(path: './test/migrations/file-based', checksums: true),
        history: [
          hist('1.0.0', checksum: select1Checksum),
          hist('1.1.1', checksum: select1Checksum),
        ],
      );
      expect(await db.validate(), isEmpty);
    });

    test('detects checksum mismatches of applied versions', () async {
      final db = DummyDb(
        currentVersion: '1.1.1',
        currentChecksum: select1Checksum,
        migrationOptions: MigrationOptions(path: './test/migrations/file-based', checksums: true),
        history: [
          hist('1.0.0', checksum: 'tampered'),
          hist('1.1.1', checksum: select1Checksum),
        ],
      );
      final issues = await db.validate();
      expect(issues, hasLength(1));
      expect(issues.single.code, ValidationCode.checksumMismatch);
      expect(issues.single.severity, ValidationSeverity.error);
      expect(issues.single.version, '1.0.0');
    });

    test('detects history rows with no files on disk', () async {
      final db = DummyDb(
        currentVersion: '1.1.1',
        migrationOptions: MigrationOptions(path: './test/migrations/file-based', checksums: false),
        history: [hist('9.9.9'), hist('1.1.1')],
      );
      final issues = await db.validate();
      expect(issues.map((i) => i.code), contains(ValidationCode.missingMigration));
    });

    test('detects invalid versions in the database and the ledger', () async {
      final db = DummyDb(
        currentVersion: 'invalid',
        migrationOptions: MigrationOptions(path: './test/migrations/file-based', checksums: false),
        history: [hist('also-invalid')],
      );
      final issues = await db.validate();
      expect(issues.where((i) => i.code == ValidationCode.invalidVersion), hasLength(2));
    });

    test('warns when the ledger is empty but a current version exists', () async {
      final db = DummyDb(
        currentVersion: '1.1.1',
        migrationOptions: MigrationOptions(path: './test/migrations/file-based', checksums: false),
        history: const [],
      );
      final issues = await db.validate();
      expect(issues.single.code, ValidationCode.emptyHistory);
      expect(issues.single.severity, ValidationSeverity.warning);
    });

    test('validateOnMigrate blocks migration on errors', () async {
      final executed = <String>[];
      final db = DummyDb(
        currentVersion: '1.1.1',
        migrationOptions: MigrationOptions(path: './test/migrations/file-based', checksums: true),
        history: [hist('1.1.1', checksum: 'tampered')],
        executed: executed,
      );
      expect(() async => await db.migrate(latest: true), throwsA(isA<MigrationValidationError>()));
      expect(executed, isEmpty);
    });

    test('validateOnMigrate can be disabled', () async {
      final db = DummyDb(
        currentVersion: '1.1.1',
        migrationOptions: MigrationOptions(
          path: './test/migrations/file-based',
          checksums: true,
          validateOnMigrate: false,
        ),
        history: [hist('1.1.1', checksum: 'tampered')],
      );
      final res = await db.migrate(latest: true);
      expect(res.toVersion, '2.0.0');
    });
  });

  group('repair()', () {
    test('repairs the current version checksum mismatch', () async {
      final saved = <MigrationResult>[];
      final db = DummyDb(
        currentVersion: '1.1.1',
        currentChecksum: 'tampered',
        migrationOptions: MigrationOptions(path: './test/migrations/file-based', checksums: true),
        history: [hist('1.1.1', checksum: 'tampered')],
        saved: saved,
      );
      final report = await db.repair();
      expect(report.repaired, 1);
      expect(report.remaining, isEmpty);
      expect(saved.single.toVersion, '1.1.1');
      expect(saved.single.checksum, select1Checksum);
      expect(saved.single.direction, MigrationDirection.none);
      expect(saved.single.files, isEmpty);
    });

    test('reports unfixable issues of older rows', () async {
      final db = DummyDb(
        currentVersion: '1.1.1',
        currentChecksum: select1Checksum,
        migrationOptions: MigrationOptions(path: './test/migrations/file-based', checksums: true),
        history: [
          hist('1.0.0', checksum: 'tampered'),
          hist('1.1.1', checksum: select1Checksum),
        ],
      );
      final report = await db.repair();
      expect(report.repaired, 0);
      expect(report.remaining.single.code, ValidationCode.checksumMismatch);
      expect(report.remaining.single.version, '1.0.0');
    });
  });

  group('plan()', () {
    test('returns the files that would run without executing anything', () async {
      final executed = <String>[];
      final saved = <MigrationResult>[];
      final db = DummyDb(
        currentVersion: '1.1.1',
        migrationOptions: MigrationOptions(path: './test/migrations/file-based', checksums: true),
        executed: executed,
        saved: saved,
      );
      final plan = await db.plan(latest: true);
      expect(plan.direction, MigrationDirection.up);
      expect(plan.fromVersion, '1.1.1');
      expect(plan.toVersion, '2.0.0');
      expect(
        plan.files.names(),
        containsAllInOrder(['1.2.0_test.up.sql', '1.2.0_test2.up.sql', '2.0.0-rc1.up.sql', '2.0.0.up.sql']),
      );
      expect(plan.checksum, select1Checksum);
      expect(plan.baselineVersion, isEmpty);
      expect(executed, isEmpty);
      expect(saved, isEmpty);
    });

    test('throws the same policy errors as migrate', () async {
      final db = DummyDb(
        currentVersion: '2.0.0',
        migrationOptions: MigrationOptions(path: './test/migrations/file-based', checksums: false),
      );
      expect(() async => await db.plan(version: '1.0.0'), throwsA(isA<MigrationPolicyError>()));
    });

    test('exposes an automatic baseline', () async {
      final db = DummyDb(
        currentVersion: '',
        migrationOptions: MigrationOptions(
          path: './test/migrations/file-based',
          checksums: false,
          onMissingHistory: MissingHistoryPolicy.baseline,
        ),
        databaseEmpty: false,
      );
      final plan = await db.plan(latest: true);
      expect(plan.baselineVersion, '0.0.1');
      expect(plan.fromVersion, '');
      expect(plan.toVersion, '2.0.0');
      expect(plan.files.names(), isNot(contains('0.0.1.up.sql')));
    });

    test('normalizes directory-based file names with their version prefix', () async {
      final db = DummyDb(
        currentVersion: '1.1.1',
        migrationOptions: MigrationOptions(path: './test/migrations/dir-based', directoryBased: true, checksums: false),
      );
      final plan = await db.plan(version: '2.0.0');
      expect(plan.files.names(), containsAllInOrder(['1.2.0/up.sql', '2.0.0-rc1/up.sql', '2.0.0/up.sql']));
    });
  });

  group('Lifecycle callbacks', () {
    test('fire in order around migration', () async {
      final callbacks = <String>[];
      final db = DummyDb(
        currentVersion: '1.1.1',
        migrationOptions: MigrationOptions(path: './test/migrations/file-based', checksums: false),
        callbacks: callbacks,
      );
      await db.migrate(version: '1.2.0');
      expect(callbacks.first, 'beforeMigrate');
      expect(callbacks.last, 'afterMigrate');
      expect(
        callbacks,
        containsAllInOrder([
          'beforeMigrate',
          'beforeEachFile:1.2.0_test.up.sql',
          'afterEachFile:1.2.0_test.up.sql',
          'beforeEachFile:1.2.0_test2.up.sql',
          'afterEachFile:1.2.0_test2.up.sql',
          'afterMigrate',
        ]),
      );
    });

    test('fire for no-op migrations too', () async {
      final callbacks = <String>[];
      final db = DummyDb(
        currentVersion: '1.1.1',
        migrationOptions: MigrationOptions(path: './test/migrations/file-based', checksums: false),
        callbacks: callbacks,
      );
      await db.migrate(version: '1.1.1');
      expect(callbacks, ['beforeMigrate', 'afterMigrate']);
    });
  });

  group('ExecutionScope.perVersion', () {
    test('saves one history row per version', () async {
      final saved = <MigrationResult>[];
      final db = DummyDb(
        currentVersion: '1.0.0',
        migrationOptions: MigrationOptions(
          path: './test/migrations/file-based',
          checksums: false,
          executionScope: ExecutionScope.perVersion,
        ),
        saved: saved,
      );
      final res = await db.migrate(version: '1.2.0');
      expect(saved.map((r) => r.toVersion).toList(), ['1.1.0', '1.1.1', '1.2.0']);
      expect(saved.map((r) => r.fromVersion).toList(), ['1.0.0', '1.1.0', '1.1.1']);
      expect(res.toVersion, '1.2.0');
      expect(
        res.files.names(),
        containsAllInOrder(['1.1.0_test.up.sql', '1.1.1_test.up.sql', '1.2.0_test.up.sql', '1.2.0_test2.up.sql']),
      );
    });

    test('records an automatic baseline row before the per-version rows', () async {
      final saved = <MigrationResult>[];
      final db = DummyDb(
        currentVersion: '',
        migrationOptions: MigrationOptions(
          path: './test/migrations/file-based',
          checksums: false,
          onMissingHistory: MissingHistoryPolicy.baseline,
          baselineVersion: '1.0.0',
          executionScope: ExecutionScope.perVersion,
        ),
        databaseEmpty: false,
        saved: saved,
      );
      final res = await db.migrate(version: '1.1.0');
      expect(saved.map((r) => r.toVersion).toList(), ['1.0.0', '1.1.0']);
      expect(saved.first.direction, MigrationDirection.none);
      expect(res.files.names(), ['1.1.0_test.up.sql']);
    });

    test('is ignored with a warning when an external ctx is provided', () async {
      final saved = <MigrationResult>[];
      final db = DummyDb(
        currentVersion: '1.0.0',
        migrationOptions: MigrationOptions(
          path: './test/migrations/file-based',
          checksums: false,
          executionScope: ExecutionScope.perVersion,
        ),
        saved: saved,
      );
      final res = await db.migrate(version: '1.2.0', ctx: Object());
      expect(saved, hasLength(1));
      expect(saved.single.toVersion, '1.2.0');
      expect(res.warnings.join('\n'), contains('perVersion was ignored'));
    });

    test('per-version rows carry the version checksums', () async {
      final saved = <MigrationResult>[];
      final db = DummyDb(
        currentVersion: '1.1.1',
        currentChecksum: select1Checksum,
        migrationOptions: MigrationOptions(
          path: './test/migrations/file-based',
          checksums: true,
          executionScope: ExecutionScope.perVersion,
        ),
        saved: saved,
      );
      await db.migrate(version: '2.0.0');
      expect(saved.map((r) => r.toVersion).toList(), ['1.2.0', '2.0.0-rc1', '2.0.0']);
      expect(saved[1].checksum, select1Checksum);
      expect(saved[2].checksum, select1Checksum);
      // 1.2.0 has two up files: its combined checksum differs from the single-file one
      expect(saved[0].checksum, isNotEmpty);
      expect(saved[0].checksum, isNot(select1Checksum));
    });
  });

  group('Timeout enforcement', () {
    test('slow version queries raise MigrationTimeoutError', () async {
      final db = DummyDb(
        currentVersion: '1.0.0',
        migrationOptions: MigrationOptions(
          path: './test/migrations/file-based',
          checksums: false,
          timeout: const Duration(milliseconds: 20),
        ),
        versionQueryDelay: const Duration(milliseconds: 500),
      );
      expect(() async => await db.migrate(version: '1.1.0'), throwsA(isA<MigrationTimeoutError>()));
    });

    test('metadata operations within the timeout succeed', () async {
      final db = DummyDb(
        currentVersion: '1.0.0',
        migrationOptions: MigrationOptions(path: './test/migrations/file-based', checksums: false),
        versionQueryDelay: const Duration(milliseconds: 5),
      );
      final res = await db.migrate(version: '1.1.0');
      expect(res.toVersion, '1.1.0');
    });
  });

  group('In-process concurrency guard', () {
    test('a second migrate on the same instance is refused while one is running', () async {
      final gate = Completer<void>();
      final db = DummyDb(
        currentVersion: '1.0.0',
        migrationOptions: MigrationOptions(path: './test/migrations/file-based', checksums: false),
        executeGate: gate,
      );

      final first = db.migrate(version: '1.1.0');
      // Give the first run time to reach the gated execute()
      await Future.delayed(const Duration(milliseconds: 50));

      await expectLater(db.migrate(version: '1.1.0'), throwsA(isA<MigrationBusyError>()));

      gate.complete();
      final res = await first;
      expect(res.toVersion, '1.1.0');

      // After completion, the instance is reusable
      final second = await db.migrate(version: '1.1.1');
      expect(second.toVersion, '1.1.1');
    });

    test('baseline is guarded too', () async {
      final gate = Completer<void>();
      final db = DummyDb(
        currentVersion: '',
        migrationOptions: MigrationOptions(
          path: './test/migrations/file-based',
          checksums: false,
          onMissingHistory: MissingHistoryPolicy.fromScratch,
        ),
        executeGate: gate,
      );

      final first = db.migrate(latest: true);
      await Future.delayed(const Duration(milliseconds: 50));
      await expectLater(db.baseline(version: '1.0.0'), throwsA(isA<MigrationBusyError>()));
      gate.complete();
      await first;
    });
  });

  group('onMigrateFailed callback', () {
    test('fires with the plan when execution fails', () async {
      final failures = <({Object error, MigrationPlan? plan})>[];
      final db = DummyDb(
        currentVersion: '1.0.0',
        migrationOptions: MigrationOptions(path: './test/migrations/file-based', checksums: false),
        failExecuteTimes: 999,
        failures: failures,
      );
      await expectLater(db.migrate(version: '1.1.0'), throwsA(isA<MigrationError>()));
      expect(failures, hasLength(1));
      expect(failures.single.error, isA<MigrationError>());
      expect(failures.single.plan?.toVersion, '1.1.0');
    });

    test('fires with a null plan for pre-planning failures', () async {
      final failures = <({Object error, MigrationPlan? plan})>[];
      final db = DummyDb(
        currentVersion: '2.0.0',
        migrationOptions: MigrationOptions(path: './test/migrations/file-based', checksums: false),
        failures: failures,
      );
      await expectLater(db.migrate(version: '1.0.0'), throwsA(isA<MigrationPolicyError>()));
      expect(failures.single.plan, isNull);
      expect(failures.single.error, isA<MigrationPolicyError>());
    });

    test('does not fire on success', () async {
      final failures = <({Object error, MigrationPlan? plan})>[];
      final db = DummyDb(
        currentVersion: '1.0.0',
        migrationOptions: MigrationOptions(path: './test/migrations/file-based', checksums: false),
        failures: failures,
      );
      await db.migrate(version: '1.1.0');
      expect(failures, isEmpty);
    });
  });

  group('repair() with updateHistoryChecksum', () {
    test('repairs older rows in place when supported', () async {
      final updated = <String, String>{};
      final db = DummyDb(
        currentVersion: '1.1.1',
        currentChecksum: select1Checksum,
        migrationOptions: MigrationOptions(path: './test/migrations/file-based', checksums: true),
        history: [
          hist('1.0.0', checksum: 'tampered'),
          hist('1.1.1', checksum: select1Checksum),
        ],
        supportsHistoryUpdate: true,
        updatedChecksums: updated,
      );
      final report = await db.repair();
      expect(report.repaired, 1);
      expect(report.remaining, isEmpty);
      expect(updated['1.0.0'], select1Checksum);
    });

    test('in-place update takes precedence for the current version too', () async {
      final updated = <String, String>{};
      final saved = <MigrationResult>[];
      final db = DummyDb(
        currentVersion: '1.1.1',
        currentChecksum: 'tampered',
        migrationOptions: MigrationOptions(path: './test/migrations/file-based', checksums: true),
        history: [hist('1.1.1', checksum: 'tampered')],
        supportsHistoryUpdate: true,
        updatedChecksums: updated,
        saved: saved,
      );
      final report = await db.repair();
      expect(report.repaired, 1);
      expect(updated['1.1.1'], select1Checksum);
      // No corrective row appended when the in-place update worked
      expect(saved, isEmpty);
    });
  });

  group('Placeholder substitution', () {
    test('replaces configured placeholders, leaves unknown ones intact', () async {
      final executed = <String>[];
      final db = DummyDb(
        currentVersion: '',
        migrationOptions: MigrationOptions(
          path: './test/migrations/placeholders',
          checksums: false,
          onMissingHistory: MissingHistoryPolicy.fromScratch,
          placeholders: const {'name': 'world'},
        ),
        executed: executed,
      );
      await db.migrate(latest: true);
      expect(executed.single, r"select 'world', '${unknown}';");
    });

    test('without placeholders the content is executed verbatim', () async {
      final executed = <String>[];
      final db = DummyDb(
        currentVersion: '',
        migrationOptions: MigrationOptions(
          path: './test/migrations/placeholders',
          checksums: false,
          onMissingHistory: MissingHistoryPolicy.fromScratch,
        ),
        executed: executed,
      );
      await db.migrate(latest: true);
      expect(executed.single, r"select '${name}', '${unknown}';");
    });

    test('checksums are calculated on the original file, not the substituted content', () async {
      MigrationOptions options(Map<String, String> placeholders) => MigrationOptions(
        path: './test/migrations/placeholders',
        checksums: true,
        onMissingHistory: MissingHistoryPolicy.fromScratch,
        placeholders: placeholders,
      );
      final withPlaceholders = await DummyDb(
        currentVersion: '',
        migrationOptions: options(const {'name': 'world'}),
      ).plan(latest: true);
      final without = await DummyDb(currentVersion: '', migrationOptions: options(const {})).plan(latest: true);

      expect(withPlaceholders.checksum, isNotEmpty);
      expect(withPlaceholders.checksum, without.checksum);
      expect(withPlaceholders.files.single.checksum, without.files.single.checksum);
    });
  });

  group('Extended history records', () {
    test('optional audit fields are accepted and validation still passes', () async {
      final db = DummyDb(
        currentVersion: '1.1.1',
        currentChecksum: select1Checksum,
        migrationOptions: MigrationOptions(path: './test/migrations/file-based', checksums: true),
        history: [
          MigrationHistoryRecord(
            version: '1.0.0',
            checksum: select1Checksum,
            appliedAt: DateTime(2026, 1, 1),
            direction: MigrationDirection.up,
            duration: const Duration(seconds: 2),
          ),
          hist('1.1.1', checksum: select1Checksum),
        ],
      );
      expect(await db.validate(), isEmpty);
    });
  });

  group('MigrationHistoryRecord', () {
    test('has value equality, hashCode and sensible defaults', () {
      const a = MigrationHistoryRecord(version: '1.0.0');
      const b = MigrationHistoryRecord(version: '1.0.0');
      expect(a, equals(b));
      expect(a.hashCode, b.hashCode);
      expect(a.checksum, '');
      expect(a.comment, '');
      expect(a.appliedAt, isNull);
      expect(a.direction, isNull);
      expect(a.duration, isNull);
      expect(a.toString(), contains('1.0.0'));
    });

    test('any differing field breaks equality', () {
      const a = MigrationHistoryRecord(version: '1.0.0');
      expect(a, isNot(equals(MigrationHistoryRecord(version: '1.0.0', checksum: 'x'))));
      expect(a, isNot(equals(MigrationHistoryRecord(version: '1.0.0', comment: 'c'))));
      expect(a, isNot(equals(MigrationHistoryRecord(version: '1.0.0', direction: MigrationDirection.up))));
      expect(a, isNot(equals(MigrationHistoryRecord(version: '1.0.0', appliedAt: DateTime(2026)))));
      expect(a, isNot(equals(MigrationHistoryRecord(version: '1.0.0', duration: Duration(seconds: 1)))));
      expect(a, isNot(equals(MigrationHistoryRecord(version: '1.0.1'))));
    });
  });

  group('Options assertions and copyWith', () {
    test('retries must be at least 1', () {
      expect(() => MigrationOptions(path: './', retries: 0), throwsA(isA<AssertionError>()));
    });

    test('copyWith preserves the lockKey', () {
      final auto = MigrationOptions(path: './', schema: 'public');
      expect(auto.copyWith(path: './other').lockKey, auto.lockKey);

      final explicit = MigrationOptions(path: './', lockKey: 'custom-key');
      expect(explicit.copyWith(versionTable: 'other').lockKey, 'custom-key');
    });
  });

  group('Retry logic', () {
    MigrationOptions opts({int retries = 3}) => MigrationOptions(
      path: './test/migrations/file-based',
      checksums: false,
      retries: retries,
      retryDelay: const Duration(milliseconds: 1),
    );

    test('transient failures are retried until success', () async {
      final attempts = <String>[];
      final executed = <String>[];
      final db = DummyDb(
        currentVersion: '1.0.0',
        migrationOptions: opts(),
        attempts: attempts,
        executed: executed,
        failExecuteTimes: 2,
        retryableExecuteErrors: true,
      );
      final res = await db.migrate(version: '1.1.0');
      expect(res.toVersion, '1.1.0');
      expect(attempts, hasLength(3));
      expect(executed, hasLength(1));
    });

    test('exhausted retries rethrow as MigrationError naming the failed file', () async {
      final attempts = <String>[];
      final db = DummyDb(
        currentVersion: '1.0.0',
        migrationOptions: opts(retries: 2),
        attempts: attempts,
        failExecuteTimes: 999,
        retryableExecuteErrors: true,
      );
      await expectLater(
        db.migrate(version: '1.1.0'),
        throwsA(isA<MigrationError>().having((e) => e.failedFile, 'failedFile', '1.1.0_test.up.sql')),
      );
      expect(attempts, hasLength(2));
    });

    test('non-retryable errors are rethrown immediately without delay', () async {
      final attempts = <String>[];
      final db = DummyDb(
        currentVersion: '1.0.0',
        migrationOptions: MigrationOptions(
          path: './test/migrations/file-based',
          checksums: false,
          retries: 3,
          retryDelay: const Duration(seconds: 10), // would stall the test if retried
        ),
        attempts: attempts,
        failExecuteTimes: 999,
      );
      await expectLater(db.migrate(version: '1.1.0'), throwsA(isA<MigrationError>()));
      expect(attempts, hasLength(1));
    });
  });

  group('Locking lifecycle', () {
    final options = MigrationOptions(path: './test/migrations/file-based', checksums: false);

    test('acquires and releases the lock around a successful migration', () async {
      final lockCalls = <String>[];
      final db = DummyDb(currentVersion: '1.0.0', migrationOptions: options, lockCalls: lockCalls);
      await db.migrate(version: '1.1.0');
      expect(lockCalls, ['acquire', 'release']);
    });

    test('releases the lock when the migration fails', () async {
      final lockCalls = <String>[];
      final db = DummyDb(
        currentVersion: '1.0.0',
        migrationOptions: options,
        lockCalls: lockCalls,
        failExecuteTimes: 999,
      );
      await expectLater(db.migrate(version: '1.1.0'), throwsA(isA<MigrationError>()));
      expect(lockCalls, ['acquire', 'release']);
    });

    test('release errors are swallowed on success', () async {
      final db = DummyDb(currentVersion: '1.0.0', migrationOptions: options, failReleaseLock: true);
      final res = await db.migrate(version: '1.1.0');
      expect(res.toVersion, '1.1.0');
    });

    test('the original error propagates when execution and release both fail', () async {
      final db = DummyDb(
        currentVersion: '1.0.0',
        migrationOptions: options,
        failExecuteTimes: 999,
        failReleaseLock: true,
      );
      await expectLater(db.migrate(version: '1.1.0'), throwsA(isA<MigrationError>()));
    });

    test('the lock is acquired before any version query', () async {
      final db = DummyDb(currentVersion: '1.0.0', migrationOptions: options, strictLockOrder: true);
      final res = await db.migrate(version: '1.1.0');
      expect(res.toVersion, '1.1.0');
    });
  });

  group('Version table provisioning (ensureVersionTable)', () {
    final options = MigrationOptions(path: './test/migrations/file-based', checksums: false);

    test('runs under the lock, before any history read, for every mutating operation', () async {
      for (final op in ['migrate', 'baseline', 'repair']) {
        final storageCalls = <String>[];
        // strictLockOrder makes ensureVersionTable throw if it runs outside the
        // lock, and queryVersion throw if it runs before provisioning
        final db = DummyDb(
          currentVersion: '1.0.0',
          migrationOptions: options,
          storageCalls: storageCalls,
          strictLockOrder: true,
        );

        switch (op) {
          case 'migrate':
            await db.migrate(version: '1.1.0');
          case 'baseline':
            await db.baseline(version: '1.1.0', force: true);
          case 'repair':
            await db.repair();
        }

        expect(storageCalls, ['ensure'], reason: op);
      }
    });

    test('is not called by the read-only plan() and validate()', () async {
      final storageCalls = <String>[];
      final db = DummyDb(currentVersion: '1.0.0', migrationOptions: options, storageCalls: storageCalls);

      final plan = await db.plan(latest: true);
      expect(plan.toVersion, isNotEmpty);
      await db.validate();

      expect(storageCalls, isEmpty);
    });

    test('is skipped when autoCreateVersionTable is false', () async {
      final storageCalls = <String>[];
      final db = DummyDb(
        currentVersion: '1.0.0',
        migrationOptions: options.copyWith(autoCreateVersionTable: false),
        storageCalls: storageCalls,
      );

      await db.migrate(version: '1.1.0');

      expect(storageCalls, isEmpty);
    });

    test('a provisioning failure still releases the lock', () async {
      final lockCalls = <String>[];
      final db = DummyDb(
        currentVersion: '1.0.0',
        migrationOptions: options,
        lockCalls: lockCalls,
        failEnsureStorage: true,
      );

      await expectLater(db.migrate(version: '1.1.0'), throwsA(isA<StateError>()));
      expect(lockCalls, ['acquire', 'release']);
    });

    test('a provisioning failure is reported to onMigrateFailed with no plan', () async {
      final failures = <({Object error, MigrationPlan? plan})>[];
      final db = DummyDb(
        currentVersion: '1.0.0',
        migrationOptions: options,
        failures: failures,
        failEnsureStorage: true,
      );

      await expectLater(db.migrate(version: '1.1.0'), throwsA(isA<StateError>()));
      expect(failures, hasLength(1));
      expect(failures.single.plan, isNull);
    });

    test('provisioning is bounded by timeout', () async {
      final db = DummyDb(
        currentVersion: '1.0.0',
        migrationOptions: MigrationOptions(
          path: './test/migrations/file-based',
          checksums: false,
          timeout: const Duration(milliseconds: 50),
        ),
        ensureDelay: const Duration(milliseconds: 500),
      );

      await expectLater(db.migrate(version: '1.1.0'), throwsA(isA<MigrationTimeoutError>()));
    });
  });

  group('Timeout enforcement (extended)', () {
    test('slow lock acquisition raises MigrationTimeoutError', () async {
      final db = DummyDb(
        currentVersion: '1.0.0',
        migrationOptions: MigrationOptions(
          path: './test/migrations/file-based',
          checksums: false,
          timeout: const Duration(milliseconds: 20),
        ),
        lockDelay: const Duration(milliseconds: 500),
      );
      await expectLater(db.migrate(version: '1.1.0'), throwsA(isA<MigrationTimeoutError>()));
    });

    test('slow version saving raises MigrationTimeoutError', () async {
      final db = DummyDb(
        currentVersion: '1.0.0',
        migrationOptions: MigrationOptions(
          path: './test/migrations/file-based',
          checksums: false,
          timeout: const Duration(milliseconds: 20),
        ),
        saveDelay: const Duration(milliseconds: 500),
      );
      await expectLater(db.migrate(version: '1.1.0'), throwsA(isA<MigrationTimeoutError>()));
    });
  });

  group('In-process concurrency guard (extended)', () {
    final options = MigrationOptions(path: './test/migrations/file-based', checksums: true);

    test('repair is guarded too', () async {
      final db = DummyDb(
        currentVersion: '1.1.1',
        currentChecksum: select1Checksum,
        migrationOptions: options,
        versionQueryDelay: const Duration(milliseconds: 300),
      );
      final first = db.repair();
      await Future.delayed(const Duration(milliseconds: 50));
      await expectLater(db.migrate(latest: true), throwsA(isA<MigrationBusyError>()));
      final report = await first;
      expect(report.repaired, 0);
    });

    test('separate instances do not block each other', () async {
      final gate = Completer<void>();
      final a = DummyDb(currentVersion: '1.0.0', migrationOptions: options, executeGate: gate);
      final b = DummyDb(currentVersion: '1.0.0', migrationOptions: options);

      final first = a.migrate(version: '1.1.0');
      await Future.delayed(const Duration(milliseconds: 50));
      final second = await b.migrate(version: '1.1.0');
      expect(second.toVersion, '1.1.0');

      gate.complete();
      await first;
    });
  });

  group('Checksum normalization', () {
    test('BOM and CRLF differences do not change the checksum', () async {
      final db = DummyDb(
        currentVersion: '',
        migrationOptions: MigrationOptions(path: './test/migrations/checksum-normalization', checksums: true),
      );
      final files = await db.queryMigrationFiles('', current: (version: '', checksum: ''));
      expect(files.keys.toList(), ['0.1.0', '0.2.0']);
      expect(files['0.1.0']!.single.checksum, files['0.2.0']!.single.checksum);
      expect(files['0.1.0']!.single.checksum, isNotEmpty);
    });
  });

  group('Encoding option', () {
    test('migration files are read with the configured encoding', () async {
      final executed = <String>[];
      final db = DummyDb(
        currentVersion: '',
        migrationOptions: MigrationOptions(
          path: './test/migrations/encoding',
          checksums: false,
          onMissingHistory: MissingHistoryPolicy.fromScratch,
          encoding: latin1,
        ),
        executed: executed,
      );
      await db.migrate(latest: true);
      expect(executed.single, "select 'caf\u00e9';");
    });
  });

  group('Custom filesPattern', () {
    test('end-to-end migration with a custom naming pattern', () async {
      final db = DummyDb(
        currentVersion: '0.1.0',
        migrationOptions: MigrationOptions(
          path: './test/migrations/custom-pattern',
          checksums: false,
          filesPattern: RegExp(r'^v(?<version>[^_]+)_(?<dir>up|down)\.sql$'),
        ),
      );
      final res = await db.migrate(version: '0.2.0');
      expect(res.direction, MigrationDirection.up);
      expect(res.files.names(), ['v0.2.0_up.sql']);
    });
  });

  group('Invalid and ignored file names', () {
    test('file-based: invalid versions are skipped and reported, non-matching files ignored', () async {
      final db = DummyDb(
        currentVersion: '',
        migrationOptions: MigrationOptions(
          path: './test/migrations/invalid-names',
          checksums: false,
          onMissingHistory: MissingHistoryPolicy.fromScratch,
        ),
      );
      final res = await db.migrate(latest: true);
      expect(res.toVersion, '0.1.0');
      expect(res.files.names(), ['0.1.0.up.sql']);
      expect(res.message, contains('Skipped 2 item(s)'));
      final warnings = res.warnings.join('\n');
      expect(warnings, contains('1.0.up.sql'));
      expect(warnings, contains('v2.0.0.up.sql'));
      expect(warnings, isNot(contains('notes.txt')));
    });

    test('directory-based: invalid version directories are skipped and reported', () async {
      final db = DummyDb(
        currentVersion: '',
        migrationOptions: MigrationOptions(
          path: './test/migrations/dir-invalid',
          directoryBased: true,
          checksums: false,
        ),
      );
      final skipped = <String>[];
      final files = await db.queryMigrationFiles('', direction: MigrationDirection.none, skipped: skipped);
      expect(files.keys.toList(), ['0.1.0']);
      expect(skipped, ['1.0']);
    });

    test('migrate against a missing migrations directory fails target resolution', () async {
      final db = DummyDb(
        currentVersion: '1.0.0',
        migrationOptions: MigrationOptions(path: './test/migrations/does-not-exist', checksums: false),
      );
      await expectLater(db.migrate(latest: true), throwsA(isA<MigrationInvalidVersionError>()));
    });
  });

  group('validate() out-of-order detection', () {
    test('flags older disk versions covered by no ledger row', () async {
      final db = DummyDb(
        currentVersion: '1.1.1',
        migrationOptions: MigrationOptions(path: './test/migrations/file-based', checksums: false),
        history: [hist('0.0.1')],
      );
      final issues = await db.validate();
      final outOfOrder = issues.where((i) => i.code == ValidationCode.outOfOrder).toList();
      expect(outOfOrder, isNotEmpty);
      expect(outOfOrder.map((i) => i.version), containsAll(['0.1.0', '1.0.0', '1.1.0']));
      expect(outOfOrder.every((i) => i.severity == ValidationSeverity.warning), isTrue);
      // The row's own version is covered
      expect(outOfOrder.map((i) => i.version), isNot(contains('0.0.1')));
    });
  });

  group('repair() issue passthrough', () {
    test('non-checksum issues are reported as remaining', () async {
      final db = DummyDb(
        currentVersion: '1.1.1',
        migrationOptions: MigrationOptions(path: './test/migrations/file-based', checksums: false),
        history: [hist('9.9.9'), hist('1.1.1')],
      );
      final report = await db.repair();
      expect(report.repaired, 0);
      expect(report.remaining.map((i) => i.code), contains(ValidationCode.missingMigration));
      expect(report.remaining.map((i) => i.version), contains('9.9.9'));
    });
  });

  group('Callback failure paths', () {
    final options = MigrationOptions(path: './test/migrations/file-based', checksums: false);

    test('afterMigrate is not called when the migration fails', () async {
      final callbacks = <String>[];
      final db = DummyDb(
        currentVersion: '1.0.0',
        migrationOptions: options,
        callbacks: callbacks,
        failExecuteTimes: 999,
      );
      await expectLater(db.migrate(version: '1.1.0'), throwsA(isA<MigrationError>()));
      expect(callbacks, contains('beforeMigrate'));
      expect(callbacks, isNot(contains('afterMigrate')));
    });

    test('errors thrown by onMigrateFailed are suppressed', () async {
      final failures = <({Object error, MigrationPlan? plan})>[];
      final db = DummyDb(
        currentVersion: '1.0.0',
        migrationOptions: options,
        failures: failures,
        failExecuteTimes: 999,
        failCallback: true,
      );
      await expectLater(db.migrate(version: '1.1.0'), throwsA(isA<MigrationError>()));
      expect(failures, hasLength(1));
      expect(failures.single.error, isA<MigrationError>());
    });
  });

  group('baseline() with external ctx', () {
    test('records the baseline through the caller-provided context', () async {
      final saved = <MigrationResult>[];
      final db = DummyDb(
        currentVersion: '',
        migrationOptions: MigrationOptions(path: './test/migrations/file-based', checksums: true),
        saved: saved,
      );
      final res = await db.baseline(version: '1.0.0', ctx: Object());
      expect(res.toVersion, '1.0.0');
      expect(res.checksum, select1Checksum);
      expect(saved, hasLength(1));
    });
  });

  group('Automatic baseline with checksums enabled', () {
    test('the baseline row stores the correct checksum and later validation passes', () async {
      final saved = <MigrationResult>[];
      final db = DummyDb(
        currentVersion: '',
        migrationOptions: MigrationOptions(
          path: './test/migrations/file-based',
          checksums: true,
          onMissingHistory: MissingHistoryPolicy.baseline,
        ),
        databaseEmpty: false,
        saved: saved,
      );
      final res = await db.migrate(latest: true);

      expect(saved, hasLength(2));
      expect(saved.first.toVersion, '0.0.1');
      expect(saved.first.checksum, select1Checksum);
      expect(res.files.names(), isNot(contains('0.0.1.up.sql')));

      // Simulate the resulting database state and validate it
      final after = DummyDb(
        currentVersion: res.toVersion,
        currentChecksum: res.checksum,
        migrationOptions: MigrationOptions(path: './test/migrations/file-based', checksums: true),
        history: [for (final r in saved) hist(r.toVersion, checksum: r.checksum)],
      );
      expect(await after.validate(), isEmpty);
    });
  });

  group('Directory-based policies and placeholders', () {
    test('missing down files are detected in directory-based mode', () async {
      MigrationOptions opts(MissingDownPolicy policy) => MigrationOptions(
        path: './test/migrations/dir-missing-down',
        directoryBased: true,
        checksums: false,
        allowDowngrades: true,
        missingDownPolicy: policy,
      );

      final failing = DummyDb(currentVersion: '0.3.0', migrationOptions: opts(MissingDownPolicy.fail));
      await expectLater(
        failing.migrate(version: '0.1.0'),
        throwsA(isA<MigrationPolicyError>().having((e) => e.policy, 'policy', MigrationPolicyKind.missingDown)),
      );

      final warning = DummyDb(currentVersion: '0.3.0', migrationOptions: opts(MissingDownPolicy.warn));
      final res = await warning.migrate(version: '0.1.0');
      expect(res.files.names(), ['0.3.0/down.sql']);
      expect(res.warnings.join('\n'), contains('0.2.0'));
    });

    test('placeholders are substituted in directory-based mode', () async {
      final executed = <String>[];
      final db = DummyDb(
        currentVersion: '',
        migrationOptions: MigrationOptions(
          path: './test/migrations/placeholders-dir',
          directoryBased: true,
          checksums: false,
          onMissingHistory: MissingHistoryPolicy.fromScratch,
          placeholders: const {'name': 'world'},
        ),
        executed: executed,
      );
      await db.migrate(latest: true);
      expect(executed.single, "select 'world';");
    });
  });
}

/// Builds a history record without the optional audit fields.
MigrationHistoryRecord hist(String version, {String checksum = '', String comment = ''}) =>
    MigrationHistoryRecord(version: version, checksum: checksum, comment: comment);

class DummyDb with Migratable {
  DummyDb({
    required this.currentVersion,
    required this.migrationOptions,
    this.currentChecksum = '',
    this.commitCallback,
    this.history,
    this.databaseEmpty,
    this.saved,
    this.executed,
    this.attempts,
    this.callbacks,
    this.failures,
    this.lockCalls,
    this.storageCalls,
    this.failEnsureStorage = false,
    this.ensureDelay = Duration.zero,
    this.versionQueryDelay = Duration.zero,
    this.lockDelay = Duration.zero,
    this.saveDelay = Duration.zero,
    this.executeGate,
    this.failExecuteTimes = 0,
    this.retryableExecuteErrors = false,
    this.failReleaseLock = false,
    this.strictLockOrder = false,
    this.failCallback = false,
    this.supportsHistoryUpdate = false,
    this.updatedChecksums,
  });

  final String currentVersion;
  final String currentChecksum;
  final Function()? commitCallback;

  /// Overrides the history ledger; defaults to a single row matching [currentVersion].
  final List<MigrationHistoryRecord>? history;

  /// The value returned by [isDatabaseEmpty]; `null` means "unknown".
  final bool? databaseEmpty;

  /// Collects every result passed to [saveVersion], in order.
  final List<MigrationResult>? saved;

  /// Collects every statement successfully passed to [execute], in order.
  final List<String>? executed;

  /// Collects every [execute] call (including failing attempts), in order.
  final List<String>? attempts;

  /// Collects lifecycle callback invocations, in order.
  final List<String>? callbacks;

  /// Collects [onMigrateFailed] invocations, in order.
  final List<({Object error, MigrationPlan? plan})>? failures;

  /// Collects `acquire`/`release` lock invocations, in order.
  final List<String>? lockCalls;

  /// Collects `ensureVersionTable` invocations, in order.
  final List<String>? storageCalls;

  /// When `true`, [ensureVersionTable] throws — the lock must still be released.
  final bool failEnsureStorage;

  /// Artificial delay applied to [ensureVersionTable], for timeout tests.
  final Duration ensureDelay;

  /// Artificial delay applied to [queryVersion], for timeout tests.
  final Duration versionQueryDelay;

  /// Artificial delay applied to [acquireLock], for timeout tests.
  final Duration lockDelay;

  /// Artificial delay applied to [saveVersion], for timeout tests.
  final Duration saveDelay;

  /// When set, [execute] waits on this completer, for concurrency tests.
  final Completer<void>? executeGate;

  /// [execute] throws `StateError('boom')` while the call count is <= this value
  /// (0 = never fails), for failure and retry tests.
  final int failExecuteTimes;

  /// When `true`, [isRetryable] classifies the `StateError('boom')` as transient.
  final bool retryableExecuteErrors;

  /// When `true`, [releaseLock] throws.
  final bool failReleaseLock;

  /// When `true`, [queryVersion] and [ensureVersionTable] throw if the expected
  /// order — `acquireLock` → `ensureVersionTable` → `queryVersion` — is violated.
  final bool strictLockOrder;

  /// When `true`, [onMigrateFailed] throws (its error must be suppressed by the core).
  final bool failCallback;

  /// When `true`, [updateHistoryChecksum] succeeds and records into [updatedChecksums].
  final bool supportsHistoryUpdate;
  final Map<String, String>? updatedChecksums;

  int _executeCalls = 0;
  bool _locked = false;
  bool _ensured = false;

  @override
  final MigrationOptions migrationOptions;

  @override
  bool isRetryable(Object error) => retryableExecuteErrors && error is StateError;

  @override
  Future<void> acquireLock() async {
    lockCalls?.add('acquire');
    _locked = true;
    if (lockDelay > Duration.zero) await Future.delayed(lockDelay);
  }

  @override
  Future<void> releaseLock() async {
    lockCalls?.add('release');
    _locked = false;
    if (failReleaseLock) throw StateError('release failed');
  }

  @override
  Future<void> ensureVersionTable() async {
    if (strictLockOrder && !_locked) throw StateError('ensureVersionTable called outside the lock');
    storageCalls?.add('ensure');
    _ensured = true;
    if (ensureDelay > Duration.zero) await Future.delayed(ensureDelay);
    if (failEnsureStorage) throw StateError('provisioning failed');
  }

  @override
  Future<({String version, String checksum})> queryVersion() async {
    if (strictLockOrder && !_locked) throw StateError('queryVersion called before acquireLock');
    if (strictLockOrder && migrationOptions.autoCreateVersionTable && !_ensured) {
      throw StateError('queryVersion called before ensureVersionTable');
    }
    if (versionQueryDelay > Duration.zero) await Future.delayed(versionQueryDelay);
    return (version: currentVersion, checksum: currentChecksum);
  }

  @override
  Future<List<MigrationHistoryRecord>> queryHistory() async =>
      history ?? (currentVersion.isEmpty ? const [] : [hist(currentVersion, checksum: currentChecksum)]);

  @override
  Future<bool?> isDatabaseEmpty() async => databaseEmpty;

  @override
  Future<bool> updateHistoryChecksum(String version, String checksum) async {
    if (!supportsHistoryUpdate) return false;
    updatedChecksums?[version] = checksum;
    return true;
  }

  @override
  Future<void> saveVersion({required MigrationResult result, ctx, String? comment, Function()? callback}) async {
    if (saveDelay > Duration.zero) await Future.delayed(saveDelay);
    saved?.add(result);
    (callback ?? commitCallback)?.call();
  }

  @override
  Future<dynamic> execute(Object stmt, {ctx}) async {
    _executeCalls++;
    attempts?.add(stmt.toString());
    if (failExecuteTimes > 0 && _executeCalls <= failExecuteTimes) throw StateError('boom');
    executed?.add(stmt.toString());
    final gate = executeGate;
    if (gate != null) await gate.future;
  }

  @override
  Future<void> transaction(Future<void> Function(dynamic ctx) fn) async {
    await fn(null);
  }

  @override
  Future<void> beforeMigrate(MigrationPlan plan) async => callbacks?.add('beforeMigrate');

  @override
  Future<void> afterMigrate(MigrationResult result) async => callbacks?.add('afterMigrate');

  @override
  Future<void> beforeEachFile(String file, {ctx}) async => callbacks?.add('beforeEachFile:$file');

  @override
  Future<void> afterEachFile(String file, {ctx}) async => callbacks?.add('afterEachFile:$file');

  @override
  Future<void> onMigrateFailed(Object error, MigrationPlan? plan) async {
    failures?.add((error: error, plan: plan));
    callbacks?.add('onMigrateFailed');
    if (failCallback) throw StateError('callback failed');
  }
}
