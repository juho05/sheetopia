// dart format width=80
// ignore_for_file: unused_local_variable, unused_import
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:drift_dev/api/migrations_native.dart';
import 'package:sheetopia/data/services/database/database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart' show sqlite3;

import 'generated/schema.dart';

import 'generated/schema_v1.dart' as v1;
import 'generated/schema_v2.dart' as v2;
import 'generated/schema_v15.dart' as v15;
import 'generated/schema_v16.dart' as v16;
import 'generated/schema_v18.dart' as v18;
import 'generated/schema_v19.dart' as v19;

// TODO remove once the migration exists, see plans/syncv2/07-migration.md
const _noMigration = "v23 cannot open older databases yet";

/// Is killed right before or after the migration is committed.
class _KilledDatabase extends Database {
  final bool committed;

  _KilledDatabase(super.executor, {required this.committed});

  Future<void> _run(Future<void> Function() migrate) async {
    if (committed) return migrate();
    await transaction(() async {
      await migrate();
      throw const FormatException("killed");
    });
  }

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) => _run(() => super.migration.onCreate(m)),
    onUpgrade: (m, from, to) =>
        _run(() => super.migration.onUpgrade(m, from, to)),
    beforeOpen: (_) => throw const FormatException("killed"),
  );
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late SchemaVerifier verifier;

  setUpAll(() {
    verifier = SchemaVerifier(GeneratedHelper());
  });

  group('simple database migrations', () {
    // These simple tests verify all possible schema updates with a simple (no
    // data) migration. This is a quick way to ensure that written database
    // migrations properly alter the schema.
    const versions = GeneratedHelper.versions;
    for (final (i, fromVersion) in versions.indexed) {
      group('from $fromVersion', () {
        for (final toVersion in versions.skip(i + 1)) {
          test('to $toVersion', () async {
            final schema = await verifier.schemaAt(fromVersion);
            final db = Database(schema.newConnection());
            await verifier.migrateAndValidate(db, toVersion);
            await db.close();
          }, skip: toVersion == 23 ? _noMigration : null);
        }
      });
    }
  });

  // The following template shows how to write tests ensuring your migrations
  // preserve existing data.
  // Testing this can be useful for migrations that change existing columns
  // (e.g. by alterating their type or constraints). Migrations that only add
  // tables or columns typically don't need these advanced tests. For more
  // information, see https://drift.simonbinder.eu/migrations/tests/#verifying-data-integrity
  // TODO: This generated template shows how these tests could be written. Adopt
  // it to your own needs when testing migrations with data integrity.
  test('migration from v1 to v2 does not corrupt data', () async {
    // Add data to insert into the old database, and the expected rows after the
    // migration.
    // TODO: Fill these lists
    final oldScoresData = <v1.ScoresData>[];
    final expectedNewScoresData = <v2.ScoresData>[];

    final oldGenresData = <v1.GenresData>[];
    final expectedNewGenresData = <v2.GenresData>[];

    final oldInstrumentsData = <v1.InstrumentsData>[];
    final expectedNewInstrumentsData = <v2.InstrumentsData>[];

    final oldTagsData = <v1.TagsData>[];
    final expectedNewTagsData = <v2.TagsData>[];

    final oldScoreTagsData = <v1.ScoreTagsData>[];
    final expectedNewScoreTagsData = <v2.ScoreTagsData>[];

    final oldKeyValueData = <v1.KeyValueData>[];
    final expectedNewKeyValueData = <v2.KeyValueData>[];

    final oldDeletedTagsData = <v1.DeletedTagsData>[];
    final expectedNewDeletedTagsData = <v2.DeletedTagsData>[];

    final oldDeletedScoresData = <v1.DeletedScoresData>[];
    final expectedNewDeletedScoresData = <v2.DeletedScoresData>[];

    await verifier.testWithDataIntegrity(
      oldVersion: 1,
      newVersion: 2,
      createOld: v1.DatabaseAtV1.new,
      createNew: v2.DatabaseAtV2.new,
      openTestedDatabase: Database.new,
      createItems: (batch, oldDb) {
        batch.insertAll(oldDb.scores, oldScoresData);
        batch.insertAll(oldDb.genres, oldGenresData);
        batch.insertAll(oldDb.instruments, oldInstrumentsData);
        batch.insertAll(oldDb.tags, oldTagsData);
        batch.insertAll(oldDb.scoreTags, oldScoreTagsData);
        batch.insertAll(oldDb.keyValue, oldKeyValueData);
        batch.insertAll(oldDb.deletedTags, oldDeletedTagsData);
        batch.insertAll(oldDb.deletedScores, oldDeletedScoresData);
      },
      validateItems: (newDb) async {
        expect(expectedNewScoresData, await newDb.select(newDb.scores).get());
        expect(expectedNewGenresData, await newDb.select(newDb.genres).get());
        expect(
          expectedNewInstrumentsData,
          await newDb.select(newDb.instruments).get(),
        );
        expect(expectedNewTagsData, await newDb.select(newDb.tags).get());
        expect(
          expectedNewScoreTagsData,
          await newDb.select(newDb.scoreTags).get(),
        );
        expect(
          expectedNewKeyValueData,
          await newDb.select(newDb.keyValue).get(),
        );
        expect(
          expectedNewDeletedTagsData,
          await newDb.select(newDb.deletedTags).get(),
        );
        expect(
          expectedNewDeletedScoresData,
          await newDb.select(newDb.deletedScores).get(),
        );
      },
    );
  });

  test(
    "migration from v15 to v16 marks existing scores as just inserted",
    () async {
      const old = "2026-01-01T00:00:00.000Z";
      final before = DateTime.now().toUtc();

      await verifier.testWithDataIntegrity(
        oldVersion: 15,
        newVersion: 16,
        createOld: v15.DatabaseAtV15.new,
        createNew: v16.DatabaseAtV16.new,
        openTestedDatabase: Database.new,
        createItems: (batch, oldDb) {
          batch.customStatement(
            "INSERT INTO scores (id, title, search_text, last_opened, "
            "metadata_updated_at, file_updated_at, file_downloaded, file_type, "
            "type) VALUES ('score', 'Etude', ' etude ', '$old', '$old', "
            "'$old', 1, 'pdf', 'exercise')",
          );
        },
        validateItems: (newDb) async {
          final score = await newDb.select(newDb.scores).getSingle();
          expect(score.title, "Etude");
          expect(score.type, "exercise");
          expect(score.metadataUpdatedAt, old);
          expect(score.recentTime, old);
          expect(
            DateTime.parse(score.insertedAt).isBefore(before),
            isFalse,
            reason: "the sweep waits 3h before touching migrated scores",
          );
        },
      );
    },
  );

  test("migration from v18 to v19 keeps scores and ignores metadata edits for recency", () async {
    const opened = "2026-01-01T00:00:00.000Z";
    const edited = "2026-03-01T00:00:00.000Z";

    await verifier.testWithDataIntegrity(
      oldVersion: 18,
      newVersion: 19,
      createOld: v18.DatabaseAtV18.new,
      createNew: v19.DatabaseAtV19.new,
      openTestedDatabase: Database.new,
      createItems: (batch, oldDb) {
        batch.customStatement(
          "INSERT INTO scores (id, title, search_text, last_opened, "
          "metadata_updated_at, file_updated_at, file_downloaded, file_type, "
          "inserted_at, difficulty) VALUES ('score', 'Etude', ' etude ', "
          "'$opened', '$edited', '$opened', 1, 'pdf', '$opened', 3)",
        );
      },
      validateItems: (newDb) async {
        final score = await newDb.select(newDb.scores).getSingle();
        expect(score.title, "Etude");
        expect(score.difficulty, 3);
        expect(score.metadataUpdatedAt, edited);
        expect(score.recentTime, opened);
        expect(score.processingVersion, isNull);
        expect(score.backgroundColor, isNull);
      },
    );
  });

  for (final fromVersion in [null, 22]) {
    test(
      "${fromVersion == null ? "a new database" : "migrating from v$fromVersion"} "
      "creates the only row of the sync state",
      () async {
        final db = Database(
          fromVersion == null
              ? NativeDatabase.memory()
              : (await verifier.schemaAt(fromVersion)).newConnection(),
        );
        addTearDown(db.close);

        final state = await db.select(db.syncStateTable).getSingle();
        expect(state.workspace, isNull);
        expect(state.device, isNull);
        expect(state.seq, 0);
        expect(state.published, 0);
        expect(state.files, isEmpty);
        expect(state.nextHead, isNull);
        expect(state.archive, isEmpty);
        await expectLater(
          db.into(db.syncStateTable).insert(const SyncStateTableCompanion()),
          throwsA(anything),
        );
      },
      skip: fromVersion == null ? null : _noMigration,
    );
  }

  for (final fromVersion in [null, 1, 22]) {
    for (final committed in [false, true]) {
      test(
        'the database opens after a kill ${committed ? 'after' : 'before'} '
        'the commit of '
        '${fromVersion == null ? 'onCreate' : 'an upgrade from $fromVersion'}',
        () async {
          final dir = await Directory.systemTemp.createTemp();
          addTearDown(() => dir.delete(recursive: true));
          final file = File("${dir.path}/db.sqlite");
          if (fromVersion != null) {
            final schema = await verifier.schemaAt(fromVersion);
            schema.rawDatabase.execute("VACUUM INTO ?", [file.path]);
          }

          final killed = _KilledDatabase(
            NativeDatabase(file),
            committed: committed,
          );
          await expectLater(killed.open(), throwsFormatException);
          await killed.close();

          final db = Database(NativeDatabase(file));
          addTearDown(db.close);
          await db.open();
          expect(await db.select(db.syncStateTable).get(), hasLength(1));
          await db.validateDatabaseSchema();
        },
        skip: fromVersion == null ? null : _noMigration,
      );
    }
  }

  test("an existing library is refused and stays as it was", () async {
    final dir = await Directory.systemTemp.createTemp();
    addTearDown(() => dir.delete(recursive: true));
    final file = File("${dir.path}/db.sqlite");
    final schema = await verifier.schemaAt(22);
    schema.rawDatabase.execute(
      "INSERT INTO tags (id, name, color, updated_at) "
      "VALUES ('tag', 'Etude', 1, '2026-01-01T00:00:00.000Z')",
    );
    schema.rawDatabase.execute("VACUUM INTO ?", [file.path]);

    final db = Database(NativeDatabase(file));
    await expectLater(db.open(), throwsUnsupportedError);
    await db.close();

    final raw = sqlite3.open(file.path);
    addTearDown(raw.close);
    expect(raw.userVersion, 22);
    expect(raw.select("SELECT name FROM tags").single["name"], "Etude");
    expect(
      raw.select("SELECT * FROM sqlite_master WHERE name = '_sync_rows'"),
      isEmpty,
    );
  });

  test('opening a database from a newer app version fails', () async {
    final dir = await Directory.systemTemp.createTemp();
    addTearDown(() => dir.delete(recursive: true));
    final db = Database(
      NativeDatabase.createInBackground(
        File("${dir.path}/db.sqlite"),
        setup: (raw) => raw.execute("PRAGMA user_version = 1000"),
      ),
    );
    addTearDown(db.close);
    await expectLater(
      db.open(),
      throwsA(
        isA<DatabaseDowngradeException>()
            .having((e) => e.from, 'from', 1000)
            .having((e) => e.to, 'to', db.schemaVersion),
      ),
    );
  });
}
