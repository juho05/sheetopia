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
  group("registry", () {
    test("finds known tables only", () {
      final registry = SyncRegistry(const [
        testCategories,
        testExercises,
        testScores,
      ]);
      expect(registry["t_scores"], same(testScores));
      expect(registry["from_newer_version"], isNull);
    });

    void rejects(String reason, List<SyncTable> tables) => test(
      "rejects $reason",
      () => expect(() => SyncRegistry(tables), throwsArgumentError),
    );

    rejects("a table listed twice", const [testCategories, testCategories]);
    rejects("a table without a key", const [SyncTable("a", keys: [])]);
    rejects("a child before its parent", const [testScores, testCategories]);
    rejects("a column that is synced and local", const [
      SyncTable("a", keys: ["id"], columns: {"b": null}, localColumns: {"b"}),
    ]);
    rejects("a reference from an unknown column", const [
      testCategories,
      SyncTable(
        "a",
        keys: ["id"],
        references: {"b": SyncReference("t_categories", OnDelete.cascade)},
      ),
    ]);
    rejects("a reference to a composite key", const [
      testCategories,
      testExercises,
      testScores,
      testBookmarks,
      SyncTable(
        "a",
        keys: ["id"],
        columns: {"b": null},
        references: {"b": SyncReference("t_bookmarks", OnDelete.cascade)},
      ),
    ]);
    rejects("a key that would be set to null", const [
      testCategories,
      SyncTable(
        "a",
        keys: ["b"],
        references: {"b": SyncReference("t_categories", OnDelete.setNull)},
      ),
    ]);
  });

  group("triggers", () {
    late Database db;
    late int now;

    setUp(() async {
      now = 1000;
      db = await openSyncTestDatabase(() => now);
    });

    tearDown(() => db.close());

    /// What was noted since the last call.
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

    test("note inserts, updates and deletes", () async {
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

    test("note both keys if a key changes", () async {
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

    test("note rows changed through a foreign key", () async {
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
      await SyncRegistry(const [
        testCategories,
        SyncTable(
          "t_scores",
          keys: ["id"],
          columns: {"category": null},
          localColumns: {"title", "opened"},
        ),
      ]).createTriggers(db, now: "now_ms()");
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
          .customSelect("SELECT name FROM sqlite_master WHERE type = 'trigger'")
          .get();
      expect(left.map((row) => row.read<String>("name")), ["other"]);
    });
  });
}
