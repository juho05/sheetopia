/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:flutter_test/flutter_test.dart';
import 'package:sheetopia/data/repositories/sync/sync_registry.dart';
import 'package:sheetopia/data/services/database/database.dart';

import 'sync_test_database.dart';

void main() {
  setUpAll(loadTestRegistries);

  group("loading", () {
    late Database db;

    setUp(() async => db = await openSyncTestDatabase(() => 0));
    tearDown(() => db.close());

    test("reads keys, defaults and references, parents first", () {
      final names = [for (final table in testRegistry.tables) table.name];
      expect(names, unorderedEquals([for (final t in testTables) t.name]));
      expect(
        names.indexOf("t_scores"),
        greaterThan(names.indexOf("t_categories")),
      );
      expect(
        names.indexOf("t_scores"),
        greaterThan(names.indexOf("t_exercises")),
      );
      expect(names.last, "t_bookmarks");

      final scores = testRegistry["t_scores"]!;
      expect(scores.keys, ["id"]);
      expect(scores.columns, {
        "title": null,
        "category": null,
        "owner": null,
        "file": null,
        "rating": null,
        "pinned": 0,
      });
      expect(
        {
          for (final MapEntry(:key, :value) in scores.references.entries)
            key: (value.table, value.onDelete),
        },
        {
          "category": ("t_categories", OnDelete.setNull),
          "owner": ("t_exercises", OnDelete.cascade),
        },
      );
      expect(testRegistry["t_bookmarks"]!.keys, ["score", "page"]);
      expect(testRegistry["from_newer_version"], isNull);
    });

    test("keeps the order of the primary key", () async {
      await db.customStatement(
        "CREATE TABLE a(x TEXT, y TEXT, z TEXT, PRIMARY KEY(z, x))",
      );
      final registry = await SyncRegistry.load(db, const [
        SyncTable("a", synced: {"x", "y", "z"}),
      ]);
      expect(registry["a"]!.keys, ["z", "x"]);
    });

    test("accepts local columns a row can be added without", () async {
      await db.customStatement(
        "CREATE TABLE a(id TEXT PRIMARY KEY, b TEXT DEFAULT ('x' || 'y'), "
        "l1 TEXT NOT NULL DEFAULT '', l2 TEXT, "
        "l3 TEXT NOT NULL GENERATED ALWAYS AS (coalesce(l2, '')))",
      );
      final registry = await SyncRegistry.load(db, const [
        SyncTable("a", synced: {"id", "b"}, local: {"l1", "l2", "l3"}),
      ]);
      expect(registry["a"]!.columns, {"b": "xy"});
    });

    for (final (name, sql, tables, problem) in [
      (
        "a column that is not listed",
        "CREATE TABLE a(id TEXT PRIMARY KEY, b TEXT)",
        const [
          SyncTable("a", synced: {"id"}),
        ],
        "a: b has to be listed as either synced or local",
      ),
      (
        "a key that is not listed",
        "CREATE TABLE a(id TEXT PRIMARY KEY)",
        const [SyncTable("a", synced: {})],
        "a: id has to be listed as either synced or local",
      ),
      (
        "a column that is listed twice",
        "CREATE TABLE a(id TEXT PRIMARY KEY, b TEXT)",
        const [
          SyncTable("a", synced: {"id", "b"}, local: {"b"}),
        ],
        "a: b has to be listed as either synced or local",
      ),
      (
        "a local key",
        "CREATE TABLE a(id TEXT PRIMARY KEY)",
        const [
          SyncTable("a", synced: {}, local: {"id"}),
        ],
        "a: id is part of the key and has to be synced",
      ),
      (
        "a column that does not exist",
        "CREATE TABLE a(id TEXT PRIMARY KEY)",
        const [
          SyncTable("a", synced: {"id", "b"}),
        ],
        "a: b does not exist",
      ),
      (
        "a table that does not exist",
        "SELECT 1",
        const [
          SyncTable("a", synced: {"b"}),
        ],
        "a: does not exist",
      ),
      (
        "a table that is listed twice",
        "CREATE TABLE a(id TEXT PRIMARY KEY)",
        const [
          SyncTable("a", synced: {"id"}),
          SyncTable("a", synced: {"id"}),
        ],
        "a: listed twice",
      ),
      (
        "a table without a key",
        "CREATE TABLE a(b TEXT)",
        const [
          SyncTable("a", synced: {"b"}),
        ],
        "a: has no key",
      ),
      (
        "a local column rows cannot be added without",
        "CREATE TABLE a(id TEXT PRIMARY KEY, b TEXT NOT NULL)",
        const [
          SyncTable("a", synced: {"id"}, local: {"b"}),
        ],
        "a: b is local and needs a default or has to be nullable, because "
            "rows from other devices come without it",
      ),
      (
        "a reference to a table that does not sync",
        "CREATE TABLE a(id TEXT PRIMARY KEY "
            "REFERENCES t_scores(id) ON DELETE CASCADE)",
        const [
          SyncTable("a", synced: {"id"}),
        ],
        "a: id references t_scores, which does not sync",
      ),
      (
        "a reference to a composite key",
        "CREATE TABLE a(id TEXT PRIMARY KEY "
            "REFERENCES t_bookmarks(score) ON DELETE CASCADE)",
        const [
          SyncTable("a", synced: {"id"}),
          ...testTables,
        ],
        "a: id references a table with a composite key",
      ),
      (
        "a reference without a rule for deletes",
        "CREATE TABLE a(id TEXT PRIMARY KEY REFERENCES t_scores(id))",
        const [
          SyncTable("a", synced: {"id"}),
          ...testTables,
        ],
        "a: id has to be ON DELETE CASCADE or SET NULL, not NO ACTION",
      ),
      (
        "a key that would be set to null",
        "CREATE TABLE a(id TEXT PRIMARY KEY "
            "REFERENCES t_scores(id) ON DELETE SET NULL)",
        const [
          SyncTable("a", synced: {"id"}),
          ...testTables,
        ],
        "a: id is part of the key and cannot become null",
      ),
      (
        "a local reference",
        "CREATE TABLE a(id TEXT PRIMARY KEY, b TEXT "
            "REFERENCES t_scores(id) ON DELETE CASCADE)",
        const [
          SyncTable("a", synced: {"id"}, local: {"b"}),
          ...testTables,
        ],
        "a: b is local, no reference",
      ),
      (
        "references that form a cycle",
        "CREATE TABLE a(id TEXT PRIMARY KEY, b TEXT "
            "REFERENCES a(id) ON DELETE CASCADE)",
        const [
          SyncTable("a", synced: {"id", "b"}),
          ...testTables,
        ],
        "References form a cycle: a",
      ),
    ]) {
      test("rejects $name", () async {
        await db.customStatement(sql);
        await expectLater(
          SyncRegistry.load(db, tables),
          throwsA(
            isA<StateError>().having((e) => e.message, "message", problem),
          ),
        );
      });
    }
  });

  group("triggers", () {
    late Database db;
    late int now;

    setUp(() async {
      now = 1000;
      db = await openSyncTestDatabase(() => now);
    });

    tearDown(() => db.close());

    /// What was marked since the last call.
    Future<List<(String, String, int)>> takeDirty() async {
      final rows = await db.managers.syncDirtyTable
          .orderBy((o) => o.n.asc())
          .get();
      await db.managers.syncDirtyTable.delete();
      return [for (final row in rows) (row.tbl, row.pk, row.at)];
    }

    Future<int> schemaVersion() async =>
        (await db.customSelect("PRAGMA schema_version").getSingle()).read<int>(
          "schema_version",
        );

    test("mark inserts, updates and deletes", () async {
      await db.customStatement("INSERT INTO t_scores(id) VALUES ('s')");
      expect(await takeDirty(), [("t_scores", "s", 1000)]);

      now = 2000;
      await db.customStatement("UPDATE t_scores SET title = 'a'");
      expect((await takeDirty()).toSet(), {("t_scores", "s", 2000)});

      await db.customStatement(
        "INSERT INTO t_scores(id, title) VALUES ('s', 'b') "
        "ON CONFLICT DO UPDATE SET title = excluded.title",
      );
      expect((await takeDirty()).toSet(), {("t_scores", "s", 2000)});

      await db.customStatement("DELETE FROM t_scores");
      expect(await takeDirty(), [("t_scores", "s", 2000)]);
    });

    test("mark both keys if a key changes", () async {
      await db.customStatement("INSERT INTO t_scores(id) VALUES ('s')");
      await takeDirty();
      await db.customStatement("UPDATE t_scores SET id = 'new'");
      expect(await takeDirty(), [
        ("t_scores", "s", 1000),
        ("t_scores", "new", 1000),
      ]);
    });

    test("ignore local columns", () async {
      await db.customStatement("INSERT INTO t_scores(id) VALUES ('s')");
      await takeDirty();
      await db.customStatement("UPDATE t_scores SET opened = 'today'");
      expect(await takeDirty(), isEmpty);
    });

    test("mark rows changed through a foreign key", () async {
      await db.customStatement("INSERT INTO t_categories VALUES ('c')");
      await db.customStatement(
        "INSERT INTO t_scores(id, category) VALUES ('s', 'c')",
      );
      await db.customStatement(
        "INSERT INTO t_bookmarks(score, page) VALUES ('s', 3)",
      );
      expect((await takeDirty()).last, ("t_bookmarks", '["s",3]', 1000));

      await db.customStatement("DELETE FROM t_categories");
      expect((await takeDirty()).toSet(), {
        ("t_categories", "c", 1000),
        ("t_scores", "s", 1000),
      });

      await db.customStatement("DELETE FROM t_scores");
      expect((await takeDirty()).toSet(), {
        ("t_scores", "s", 1000),
        ("t_bookmarks", '["s",3]', 1000),
      });
    });

    test("are rolled back with the edit", () async {
      await expectLater(
        db.transaction(() async {
          await db.customStatement("INSERT INTO t_scores(id) VALUES ('s')");
          throw const FormatException();
        }),
        throwsFormatException,
      );
      expect(await takeDirty(), isEmpty);
    });

    test("take the time from SQLite by default", () async {
      await testRegistry.createTriggers(db);
      final before = DateTime.now().millisecondsSinceEpoch;
      await db.customStatement("INSERT INTO t_scores(id) VALUES ('s')");
      final after = DateTime.now().millisecondsSinceEpoch;
      final (_, _, at) = (await takeDirty()).single;
      expect(at, inInclusiveRange(before - 1, after + 1));
    });

    test("are only written if they changed", () async {
      final version = await schemaVersion();
      await testRegistry.createTriggers(db, now: "now_ms()");
      expect(await schemaVersion(), version);

      // title is no longer synced, t_bookmarks is gone
      final other = await SyncRegistry.load(db, const [
        SyncTable("t_categories", synced: {"id"}),
        SyncTable("t_exercises", synced: {"id"}),
        SyncTable(
          "t_scores",
          synced: {"id", "category", "owner"},
          local: {"title", "file", "rating", "pinned", "opened"},
        ),
      ]);
      await other.createTriggers(db, now: "now_ms()");
      await db.customStatement("INSERT INTO t_scores(id) VALUES ('s')");
      await db.customStatement("INSERT INTO t_bookmarks VALUES ('s', 1, '')");
      await db.customStatement("UPDATE t_scores SET title = 'a'");
      expect(await takeDirty(), [("t_scores", "s", 1000)]);
    });

    test("can be dropped without touching others", () async {
      await db.customStatement(
        "CREATE TRIGGER other AFTER INSERT ON t_scores BEGIN SELECT 1; END",
      );
      await SyncRegistry.dropTriggers(db);
      await db.customStatement("INSERT INTO t_scores(id) VALUES ('s')");
      expect(await takeDirty(), isEmpty);
      final left = await db
          .customSelect(
            "SELECT name FROM sqlite_master WHERE type = 'trigger' "
            "AND tbl_name LIKE 't_%'",
          )
          .get();
      expect(left.map((row) => row.read<String>("name")), ["other"]);
    });
  });
}
