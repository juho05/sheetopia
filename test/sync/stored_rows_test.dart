/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:convert';
import 'dart:math';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:sheetopia/data/repositories/sync/stored_rows.dart';
import 'package:sheetopia/data/repositories/sync/sync_registry.dart';
import 'package:sheetopia/data/services/database/database.dart';
import 'package:sheetopia/data/services/sync/models/stored_row.dart';
import 'package:sheetopia/data/services/sync/models/sync_row.dart';

import 'sync_test_database.dart';

void main() {
  setUpAll(loadTestRegistries);

  late Database db;
  late StoredRows storedRows;
  late int now;

  setUp(() async {
    now = 1000;
    db = await openSyncTestDatabase(() => now);
    storedRows = StoredRows(db, testRegistry);
  });

  tearDown(() => db.close());

  Future<void> run(String sql) => db.customStatement(sql);

  /// Writes with [sql] and captures.
  Future<void> edit(String sql) async {
    await run(sql);
    await storedRows.capture();
    expect(await db.select(db.syncDirtyTable).get(), isEmpty);
  }

  Future<SyncRowsTableData?> read(String table, String key) => db
      .managers
      .syncRowsTable
      .filter((f) => f.tbl.equals(table) & f.pk.equals(key))
      .getSingleOrNull();

  Future<Object?> state([String table = "t_scores", String key = "s"]) async =>
      jsonDecode((await read(table, key))!.state);

  Future<int> lastSeq() async =>
      (await db.select(db.syncStateTable).getSingle()).seq;

  Future<List<List<Object?>>> query(String sql) async => [
    for (final row in await db.customSelect(sql).get())
      row.data.values.toList(),
  ];

  /// Merges [rows], table -> key -> stored row.
  Future<void> merge(Map<String, Map<String, StoredRow>> rows) async {
    final seq = await lastSeq();
    await storedRows.merge([
      for (final MapEntry(key: table, value: rows) in rows.entries)
        for (final MapEntry(:key, value: row) in rows.entries)
          SyncRow(table: table, key: key, state: row),
    ]);
    expect(await db.select(db.syncDirtyTable).get(), isEmpty);
    expect(await lastSeq(), seq, reason: "merging must not create changes");
  }

  test("a new row gets its time and every synced column", () async {
    await edit(
      "INSERT INTO t_scores(id, title, file, opened) "
      "VALUES ('s', 'a', 'ff.pdf', 'today')",
    );
    expect(await state(), {
      "live": 1000,
      "c": {
        "title": ["a", 1000],
        "category": [null, 1000],
        "owner": [null, 1000],
        "file": ["ff.pdf", 1000],
        "rating": [null, 1000],
        "pinned": [0, 1000],
      },
    });
    final row = (await read("t_scores", "s"))!;
    expect(row.seq, 1);
    expect(row.files, ["ff"]);
    expect(row.incomplete, isFalse);
    expect(await lastSeq(), 1);
  });

  test("an edit only touches the changed columns", () async {
    await edit("INSERT INTO t_scores(id, title) VALUES ('s', 'a')");
    await edit("INSERT INTO t_scores(id) VALUES ('other')");
    now = 2000;
    await edit("UPDATE t_scores SET title = 'b', pinned = 0 WHERE id = 's'");
    expect(await state(), {
      "live": 1000,
      "c": {
        "title": ["b", 2000],
        "category": [null, 1000],
        "owner": [null, 1000],
        "file": [null, 1000],
        "rating": [null, 1000],
        "pinned": [0, 1000],
      },
    });
    expect((await read("t_scores", "s"))!.seq, 3);
    expect((await read("t_scores", "other"))!.seq, 2);
  });

  test("writing the same value again changes nothing", () async {
    await edit(
      "INSERT INTO t_scores(id, title, rating) VALUES ('s', 'a', 1.0)",
    );
    final before = await read("t_scores", "s");
    now = 2000;
    await edit("UPDATE t_scores SET title = 'a', rating = 1");
    expect(await read("t_scores", "s"), before);
    expect(await lastSeq(), 1);
  });

  test("a value changed and changed back is no edit", () async {
    await edit("INSERT INTO t_scores(id, title) VALUES ('s', 'a')");
    await run("UPDATE t_scores SET title = 'b'");
    await edit("UPDATE t_scores SET title = 'a'");
    expect(await lastSeq(), 1);
  });

  test("a row added and deleted between two captures is not stored", () async {
    await run("INSERT INTO t_scores(id) VALUES ('s')");
    await edit("DELETE FROM t_scores");
    expect(await read("t_scores", "s"), isNull);
    expect(await lastSeq(), 0);
  });

  test("the time is the one of the last edit, not of the capture", () async {
    await run("INSERT INTO t_scores(id) VALUES ('s')");
    now = 2000;
    await run("UPDATE t_scores SET title = 'a'");
    now = 9000;
    await storedRows.capture();
    expect(await state(), containsPair("live", 2000));
  });

  test("a slow clock still beats what the user saw", () async {
    await edit("INSERT INTO t_scores(id, title) VALUES ('s', 'a')");
    now = 10;
    await edit("UPDATE t_scores SET title = 'b'");
    expect(((await state())! as Map)["c"], containsPair("title", ["b", 1001]));
    await edit("DELETE FROM t_scores");
    expect(await state(), {"dead": 1002, "c": <String, Object?>{}});
    await edit("INSERT INTO t_scores(id, title) VALUES ('s', 'c')");
    expect(await state(), containsPair("live", 1003));
    expect(await state(), containsPair("dead", 1002));
  });

  test("a missing value shows its default and is never older than its "
      "row", () async {
    await merge({
      "t_scores": {
        "s": const StoredRow(
          live: 5000,
          cells: {"title": (value: "a", time: 5000)},
        ),
      },
    });

    await edit("UPDATE t_scores SET title = 'a'");
    expect((await read("t_scores", "s"))!.seq, 0);

    await edit("UPDATE t_scores SET pinned = 1");
    expect(await state(), {
      "live": 5000,
      "c": {
        "title": ["a", 5000],
        "pinned": [1, 5001],
      },
    });
  });

  test("unknown columns are kept", () async {
    await merge({
      "t_scores": {
        "s": const StoredRow(
          live: 1,
          cells: {"cover_file": (value: "cc.png", time: 1)},
        ),
      },
    });
    await edit("UPDATE t_scores SET title = 'a'");
    expect(
      ((await state())! as Map)["c"],
      containsPair("cover_file", ["cc.png", 1]),
    );
    expect((await read("t_scores", "s"))!.files, ["cc"]);
  });

  test("a deleted parent deletes its children", () async {
    await run("INSERT INTO t_scores(id) VALUES ('s')");
    await edit("INSERT INTO t_bookmarks VALUES ('s', 3, 'x')");
    expect(await state("t_bookmarks", '["s",3]'), {
      "live": 1000,
      "c": {
        "label": ["x", 1000],
      },
    });
    now = 2000;
    await edit("DELETE FROM t_scores");
    const deleted = {"dead": 2000, "c": <String, Object?>{}};
    expect(await state(), deleted);
    expect(await state("t_bookmarks", '["s",3]'), deleted);
    expect(await lastSeq(), 4);
  });

  test("a changed key is a delete and a new row", () async {
    await edit("INSERT INTO t_scores(id, title) VALUES ('s', 'a')");
    now = 2000;
    await edit("UPDATE t_scores SET id = 'new'");
    expect(await state(), {"dead": 2000, "c": <String, Object?>{}});
    expect(await state("t_scores", "new"), containsPair("live", 2000));
  });

  group("a reference cleared by SQLite", () {
    setUp(() async {
      await run("INSERT INTO t_categories VALUES ('c'), ('d')");
      await edit("INSERT INTO t_scores(id, category) VALUES ('s', 'c')");
      now = 2000;
      await edit("DELETE FROM t_categories WHERE id = 'c'");
    });

    Future<Object?> category() async =>
        (((await state())! as Map)["c"] as Map)["category"];

    test("is not an edit", () async {
      expect(await category(), ["c", 1000]);
      final row = (await read("t_scores", "s"))!;
      expect(row.seq, lessThan((await read("t_categories", "c"))!.seq));
      expect(row.incomplete, isTrue);
    });

    test("is kept by an edit of another column", () async {
      await edit("UPDATE t_scores SET title = 'b'");
      expect(await category(), ["c", 1000]);
      expect((await read("t_scores", "s"))!.incomplete, isTrue);
    });

    test("can be replaced", () async {
      await edit("UPDATE t_scores SET category = 'd'");
      expect(await category(), ["d", 2000]);
      expect((await read("t_scores", "s"))!.incomplete, isFalse);
    });
  });

  test("difficult values are stored exactly", () async {
    const titles = ["", "é\u2028\"'\\\n", "🎵", "1", "null", "\u0000x"];
    for (final (i, title) in titles.indexed) {
      await db.customStatement(
        "INSERT INTO t_scores(id, title, rating, pinned) VALUES (?, ?, ?, ?)",
        ["$i", title, 0.1 * i, 9007199254740993 + i],
      );
    }
    await storedRows.capture();
    expect(await lastSeq(), titles.length);
    for (final (i, title) in titles.indexed) {
      final cells = ((await state("t_scores", "$i"))! as Map)["c"] as Map;
      expect(cells["title"], [title, 1000]);
      expect(cells["rating"], [0.1 * i, 1000]);
      expect(cells["pinned"], [9007199254740993 + i, 1000]);
    }
    await edit("UPDATE t_scores SET title = title");
    expect(await lastSeq(), titles.length, reason: "no edit");
  });

  test("captures more rows than fit in one chunk", () async {
    await edit(
      "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n "
      "WHERE i < 1201) INSERT INTO t_scores(id) SELECT 's' || i FROM n",
    );
    final rows = await db.select(db.syncRowsTable).get();
    expect(rows.map((row) => row.seq).toSet(), hasLength(1201));
    expect(await lastSeq(), 1201);
  });

  test("a failed transaction keeps the edits for the next capture", () async {
    await run("INSERT INTO t_scores(id) VALUES ('s')");
    await expectLater(
      db.transaction(() async {
        await storedRows.capture();
        throw const FormatException();
      }),
      throwsFormatException,
    );
    expect(await read("t_scores", "s"), isNull);
    expect(await lastSeq(), 0);
    await storedRows.capture();
    expect(await read("t_scores", "s"), isNotNull);
  });

  test("a reference is back in the app as soon as its target", () async {
    await run("INSERT INTO t_categories VALUES ('c')");
    await edit("INSERT INTO t_scores(id, category) VALUES ('s', 'c')");
    await edit("DELETE FROM t_categories");
    expect(await query("SELECT category FROM t_scores"), [
      [null],
    ]);
    final before = (await read("t_scores", "s"))!;

    await edit("INSERT INTO t_categories VALUES ('c')");
    expect(await query("SELECT category FROM t_scores"), [
      ["c"],
    ]);
    final after = (await read("t_scores", "s"))!;
    expect(after.incomplete, isFalse);
    expect((after.state, after.seq), (before.state, before.seq));

    await edit("UPDATE t_scores SET title = 'b'");
    expect(
      ((await state())! as Map)["c"],
      containsPair("category", ["c", 1000]),
    );
  });

  group("a launch after an update", () {
    /// Rows a newer app version has sent before the update.
    Future<void> receive({int time = 2000}) => storedRows.merge([
      SyncRow(
        table: "t_scores",
        key: "s",
        state: StoredRow(
          live: 1000,
          cells: {"rating": (value: 4.5, time: time)},
        ),
      ),
      SyncRow(
        table: "t_bookmarks",
        key: '["s",3]',
        state: const StoredRow(live: 1000),
      ),
    ]);

    Future<void> launch(SyncRegistry registry, {String? migration}) async {
      await SyncRegistry.dropTriggers(db);
      if (migration != null) await run(migration);
      await registry.createTriggers(db, now: "now_ms()");
      storedRows = StoredRows(db, registry);
      await storedRows.start();
    }

    setUp(() async {
      await launch(oldTestRegistry);
      await edit("INSERT INTO t_scores(id, title) VALUES ('s', 'a')");
    });

    test("shows what newer versions have sent", () async {
      await receive();
      expect(await query("SELECT rating FROM t_scores"), [
        [null],
      ]);
      await launch(testRegistry);
      expect(await query("SELECT title, rating FROM t_scores"), [
        ["a", 4.5],
      ]);
      expect(await query("SELECT score, page FROM t_bookmarks"), [
        ["s", 3],
      ]);
      expect(await lastSeq(), 1, reason: "nothing was edited");
      await expectAppShowsStoredRows(db, testRegistry);
    });

    test("captures old edits without touching new columns", () async {
      await receive();
      now = 3000;
      await run("UPDATE t_scores SET title = 'before the kill'");
      await launch(testRegistry);
      expect(await query("SELECT title, rating FROM t_scores"), [
        ["before the kill", 4.5],
      ]);
      expect(await lastSeq(), 2);
    });

    test("captures rows that were added again the same way", () async {
      await edit("DELETE FROM t_scores");
      now = 3000;
      await receive(time: 2500);
      await run("INSERT INTO t_scores(id, title) VALUES ('s', 'again')");
      await launch(testRegistry);
      expect(await query("SELECT title, rating FROM t_scores"), [
        ["again", 4.5],
      ]);
    });

    test("is repeated if it was interrupted", () async {
      await receive();
      await SyncRegistry.dropTriggers(db);
      await testRegistry.createTriggers(db, now: "now_ms()");
      await expectLater(
        StoredRows(
          db,
          testRegistry,
          onWritten: {"t_scores": (_) => throw const FormatException()},
        ).start(),
        throwsFormatException,
      );
      await launch(testRegistry);
      expect(await query("SELECT rating FROM t_scores"), [
        [4.5],
      ]);
    });

    test("shows a column again that was gone for a while", () async {
      await launch(testRegistry);
      await launch(oldTestRegistry);
      await receive();
      await launch(testRegistry);
      expect(await query("SELECT rating FROM t_scores"), [
        [4.5],
      ]);
    });

    test("only captures if nothing is new", () async {
      await receive();
      await launch(testRegistry);
      await run("UPDATE t_scores SET rating = 1");
      await launch(testRegistry);
      expect(await query("SELECT rating FROM t_scores"), [
        [1.0],
      ]);
      expect(await lastSeq(), 2);
    });

    group("with a column filled by the migration", () {
      const migration = "UPDATE t_scores SET rating = length(title)";

      Future<Object?> rating() async =>
          (((await state())! as Map)["c"] as Map)["rating"];

      test("keeps and publishes the values", () async {
        now = 9000;
        await launch(testRegistry, migration: migration);
        expect(await query("SELECT rating FROM t_scores"), [
          [1.0],
        ]);
        expect(await rating(), [1.0, 1000], reason: "as old as the row");
        expect((await read("t_scores", "s"))!.seq, 2);
        await expectAppShowsStoredRows(db, testRegistry);

        await launch(testRegistry);
        expect(await lastSeq(), 2, reason: "only once");
      });

      test("prefers a value another device has set", () async {
        await receive();
        await launch(testRegistry, migration: migration);
        expect(await rating(), [4.5, 2000]);
        expect(await query("SELECT rating FROM t_scores"), [
          [4.5],
        ]);
        expect(await lastSeq(), 1);
      });

      test("keeps the values of rows a kill left uncaptured", () async {
        now = 3000;
        await run("UPDATE t_scores SET title = 'abc'");
        await run("INSERT INTO t_scores(id, title) VALUES ('t', 'ab')");
        await launch(testRegistry, migration: migration);
        expect(await query("SELECT id, title, rating FROM t_scores"), [
          ["s", "abc", 3.0],
          ["t", "ab", 2.0],
        ]);
        expect(await rating(), [3.0, 1000]);
      });

      test("keeps the values of rows that miss a reference", () async {
        await run("INSERT INTO t_categories VALUES ('c')");
        await edit("UPDATE t_scores SET category = 'c'");
        await edit("DELETE FROM t_categories");
        await run("INSERT INTO t_scores(id) VALUES ('uncaptured')");
        await launch(testRegistry, migration: migration);
        expect(await query("SELECT rating FROM t_scores WHERE id = 's'"), [
          [1.0],
        ]);
      });

      test("publishes no defaults", () async {
        await launch(
          testRegistry,
          migration: "UPDATE t_scores SET rating = NULL",
        );
        expect(await rating(), isNull);
        expect(await lastSeq(), 1);
      });
    });
  });

  group("the app is told about", () {
    final live = {
      "s": const StoredRow(
        live: 1,
        cells: {"title": (value: "a", time: 1), "owner": (value: "x", time: 1)},
      ),
    };

    test("written rows, to update derived columns", () async {
      final seen = <String>[];
      storedRows = StoredRows(
        db,
        testRegistry,
        onWritten: {
          "t_scores": (rows) async {
            for (final MapEntry(:key, value: row) in rows.entries) {
              seen.add(key);
              await db.customStatement(
                "UPDATE t_scores SET opened = ? WHERE id = ?",
                ["${row.cells["title"]!.value} derived", key],
              );
            }
          },
        },
      );
      await merge({
        "t_exercises": {"x": const StoredRow(live: 1)},
        "t_scores": live,
      });
      expect(await query("SELECT title, opened FROM t_scores"), [
        ["a", "a derived"],
      ]);
      await merge({"t_scores": live});
      await edit("UPDATE t_scores SET title = 'b'");
      expect(seen, ["s"], reason: "not for the app's own edits");
    });

    test("changed and deleted rows, also through foreign keys", () async {
      final changes = <ShownChanges>[];
      final subscription = storedRows.changes.listen(changes.add);
      addTearDown(subscription.cancel);

      await merge({
        "t_exercises": {"x": const StoredRow(live: 1)},
        "t_scores": live,
      });
      await edit("INSERT INTO t_categories VALUES ('c')");
      await pumpEventQueue();
      expect(changes.single.written, {
        "t_exercises": {"x"},
        "t_scores": {"s"},
      });
      expect(changes.single.deleted, isEmpty);

      changes.clear();
      await merge({
        "t_exercises": {"x": const StoredRow(dead: 5)},
      });
      await pumpEventQueue();
      expect(changes.single.written, isEmpty);
      expect(changes.single.deleted, {
        "t_exercises": {"x"},
        "t_scores": {"s"},
      });
    });

    test("the owners of changed rows", () async {
      final changes = <ShownChanges>[];
      final subscription = storedRows.changes.listen(changes.add);
      addTearDown(subscription.cancel);

      await merge({
        "t_scores": {
          "s": const StoredRow(live: 1),
          "s2": const StoredRow(live: 1),
        },
        "t_bookmarks": {
          '["s",1]': const StoredRow(live: 1),
          '["s",2]': const StoredRow(live: 1),
          '["s2",1]': const StoredRow(live: 1),
        },
      });
      await pumpEventQueue();
      expect(changes.single.owners("t_bookmarks"), {"s", "s2"});
      expect(changes.single.owners("unknown"), isEmpty);

      changes.clear();
      await merge({
        "t_bookmarks": {'["s",1]': const StoredRow(dead: 5)},
      });
      await pumpEventQueue();
      expect(changes.single.owners("t_bookmarks"), {"s"});
    });
  });

  group("merge", () {
    StoredRow title(String title, int time) =>
        StoredRow(live: 1000, cells: {"title": (value: title, time: time)});

    test("a new row is stored but not published", () async {
      await merge({
        "t_scores": {"s": title("a", 1000)},
      });
      expect(await query("SELECT title FROM t_scores"), [
        ["a"],
      ]);
      expect((await read("t_scores", "s"))!.seq, 0);

      await edit("UPDATE t_scores SET title = title, pinned = pinned");
      expect(await lastSeq(), 0, reason: "nothing was edited");
    });

    test("an unpublished edit stays one and is merged by column", () async {
      await edit("INSERT INTO t_scores(id, title) VALUES ('s', 'a')");
      await merge({
        "t_scores": {
          "s": const StoredRow(
            live: 1000,
            cells: {
              "title": (value: "older", time: 1),
              "file": (value: "ff.pdf", time: 2000),
            },
          ),
        },
      });
      expect(await query("SELECT title, file FROM t_scores"), [
        ["a", "ff.pdf"],
      ]);
      final row = (await read("t_scores", "s"))!;
      expect(row.seq, 1);
      expect(row.files, ["ff"]);
    });

    test("edits that are not captured yet survive", () async {
      await edit("INSERT INTO t_scores(id, title) VALUES ('s', 'a')");
      now = 3000;
      await run("UPDATE t_scores SET title = 'mine'");
      await storedRows.merge([
        SyncRow(
          table: "t_scores",
          key: "s",
          state: const StoredRow(
            live: 1000,
            cells: {
              "title": (value: "theirs", time: 2000),
              "pinned": (value: 1, time: 2000),
            },
          ),
        ),
      ]);
      expect(await query("SELECT title, pinned FROM t_scores"), [
        ["mine", 1],
      ]);
      expect(await lastSeq(), 2);
    });

    test("an edit does not revive a deleted row", () async {
      await edit("INSERT INTO t_scores(id, title) VALUES ('s', 'a')");
      now = 2000;
      await edit("DELETE FROM t_scores");
      await merge({
        "t_scores": {"s": title("later edit", 3000)},
      });
      expect(await query("SELECT * FROM t_scores"), isEmpty);
      expect(await state(), {
        "dead": 2000,
        "c": {
          "title": ["later edit", 3000],
        },
      });
    });

    test("old rows and repetitions change nothing", () async {
      final rows = {
        "t_scores": {"s": title("b", 2000)},
      };
      await merge(rows);
      final before = await read("t_scores", "s");
      final reported = <String>{};
      final updates = db.tableUpdates().listen(
        (updates) => reported.addAll(updates.map((update) => update.table)),
      );
      addTearDown(updates.cancel);
      await merge(rows);
      await merge({
        "t_scores": {"s": title("a", 1000)},
      });
      await pumpEventQueue();
      expect(await read("t_scores", "s"), before);
      expect(reported, isNot(contains("_sync_rows")));
    });

    test("a row can be listed twice", () async {
      await storedRows.merge([
        SyncRow(table: "t_scores", key: "s", state: title("b", 2000)),
        SyncRow(table: "t_scores", key: "s", state: title("a", 1000)),
      ]);
      expect(await query("SELECT title FROM t_scores"), [
        ["b"],
      ]);
    });

    test("rows of unknown tables are kept with their files", () async {
      StoredRow row(String column, String file, int time) =>
          StoredRow(live: 1, cells: {column: (value: file, time: time)});
      await merge({
        "from_newer_version": {"x": row("file", "bb.pdf", 1)},
      });
      await merge({
        "from_newer_version": {"x": row("cover_file", "aa.png", 2)},
      });
      final stored = (await read("from_newer_version", "x"))!;
      expect(stored.files, ["aa", "bb"]);
      expect((stored.seq, stored.incomplete), (0, false));
    });

    test("children in an earlier chunk than their parent appear", () async {
      await merge({
        "t_bookmarks": {
          for (var i = 0; i < 600; i++) '["s$i",1]': const StoredRow(live: 1),
        },
        "t_scores": {
          for (var i = 0; i < 600; i++) "s$i": const StoredRow(live: 1),
        },
      });
      expect(await query("SELECT count(*) FROM t_bookmarks"), [
        [600],
      ]);
      expect(await query("SELECT count(*) FROM _sync_rows WHERE incomplete"), [
        [0],
      ]);
    });
  });

  group("show", () {
    const live = StoredRow(live: 1);
    const deleted = StoredRow(dead: 9);
    StoredRow score({String? category, String? owner, String? title}) =>
        StoredRow(
          live: 1,
          cells: {
            "category": (value: category, time: 1),
            "owner": (value: owner, time: 1),
            "title": (value: title, time: 1),
          },
        );

    test("adds a row with defaults for missing values", () async {
      await merge({
        "t_scores": {"s": score(title: "a")},
      });
      expect(
        await query("SELECT id, title, rating, pinned, opened FROM t_scores"),
        [
          ["s", "a", null, 0, null],
        ],
      );
    });

    test("updates synced columns only", () async {
      await edit(
        "INSERT INTO t_scores(id, title, opened) VALUES ('s', 'a', 'today')",
      );
      await merge({
        "t_scores": {
          "s": const StoredRow(
            live: 1000,
            cells: {"title": (value: "b", time: 2000)},
          ),
        },
      });
      expect(await query("SELECT title, opened FROM t_scores"), [
        ["b", "today"],
      ]);
    });

    test("keeps rows of unknown tables out of the app", () async {
      await merge({
        "from_newer_version": {"x": live},
        "t_scores": {"s": live},
      });
      expect(await query("SELECT id FROM t_scores"), [
        ["s"],
      ]);
    });

    test("hides children until all parents are there", () async {
      const bookmark = '["s",3]';
      await merge({
        "t_bookmarks": {bookmark: live},
      });
      await merge({
        "t_scores": {"s": score(owner: "x")},
      });
      expect(await query("SELECT * FROM t_scores"), isEmpty);
      expect(await query("SELECT * FROM t_bookmarks"), isEmpty);
      expect((await read("t_scores", "s"))!.incomplete, isTrue);
      expect((await read("t_bookmarks", bookmark))!.incomplete, isTrue);

      await merge({
        "t_exercises": {"x": live},
      });
      expect(await query("SELECT id, owner FROM t_scores"), [
        ["s", "x"],
      ]);
      expect(await query("SELECT score, page FROM t_bookmarks"), [
        ["s", 3],
      ]);
      expect((await read("t_scores", "s"))!.incomplete, isFalse);
      expect((await read("t_bookmarks", bookmark))!.incomplete, isFalse);
    });

    test("a deleted parent hides its children without deleting them", () async {
      await merge({
        "t_exercises": {"x": live},
        "t_scores": {"s": score(owner: "x")},
        "t_bookmarks": {'["s",3]': live},
      });
      await merge({
        "t_exercises": {"x": deleted},
      });
      expect(await query("SELECT * FROM t_scores"), isEmpty);
      expect(await query("SELECT * FROM t_bookmarks"), isEmpty);
      for (final (table, key) in [
        ("t_scores", "s"),
        ("t_bookmarks", '["s",3]'),
      ]) {
        final row = (await read(table, key))!;
        expect(row.incomplete, isTrue);
        expect(await state(table, key), containsPair("live", 1));
      }

      await merge({
        "t_exercises": {"x": const StoredRow(live: 10, dead: 9)},
      });
      expect(await query("SELECT id FROM t_scores"), hasLength(1));
      expect(await query("SELECT page FROM t_bookmarks"), hasLength(1));
    });

    test("a reference is empty while its target is missing", () async {
      await merge({
        "t_scores": {"s": score(category: "c")},
      });
      expect(await query("SELECT category FROM t_scores"), [
        [null],
      ]);
      await merge({
        "t_categories": {"c": live},
      });
      expect(await query("SELECT category FROM t_scores"), [
        ["c"],
      ]);
      await merge({
        "t_categories": {"c": deleted},
      });
      expect(await query("SELECT category FROM t_scores"), [
        [null],
      ]);
      expect((await read("t_scores", "s"))!.incomplete, isTrue);
    });

    test("does not write or report rows that look right", () async {
      await merge({
        "t_scores": {"s": score(category: "c", title: "a")},
      });
      await run("CREATE TABLE writes(id)");
      await run(
        "CREATE TRIGGER count_writes AFTER UPDATE ON t_scores "
        "BEGIN INSERT INTO writes VALUES (NEW.id); END",
      );
      final reported = <String>{};
      final updates = db.tableUpdates().listen(
        (updates) => reported.addAll(updates.map((update) => update.table)),
      );
      addTearDown(updates.cancel);

      await merge({
        "t_scores": {"s": score(category: "c", title: "a")},
      });
      await pumpEventQueue();
      expect(await query("SELECT * FROM writes"), isEmpty);
      expect(reported, isNot(contains("t_scores")));

      await merge({
        "t_scores": {"s": score(category: "c", title: "b")},
      });
      await pumpEventQueue();
      expect(await query("SELECT * FROM writes"), hasLength(1));
      expect(reported, contains("t_scores"));
    });

    test("reports tables SQLite changed through a foreign key", () async {
      await merge({
        "t_categories": {"c": live},
        "t_scores": {"s": score(category: "c")},
      });
      final reported = <String>{};
      final updates = db.tableUpdates().listen(
        (updates) => reported.addAll(updates.map((update) => update.table)),
      );
      addTearDown(updates.cancel);
      await merge({
        "t_categories": {"c": deleted},
      });
      await pumpEventQueue();
      expect(reported, containsAll(["t_categories", "t_scores"]));
    });

    test("the app tables always follow from the stored rows", () async {
      final random = Random(11);
      T pick<T>(List<T> values) => values[random.nextInt(values.length)];
      const ids = ["1", "2", "3"];
      var time = 0;

      Future<String> existing(String table) async {
        final rows = await query("SELECT id FROM $table");
        return rows.isEmpty ? "NULL" : "'${pick(rows).single}'";
      }

      Future<void> editApp() async {
        final id = pick(ids);
        final category = await existing("t_categories");
        final owner = await existing("t_exercises");
        final score = await existing("t_scores");
        await run(
          pick([
            for (final table in ["t_categories", "t_exercises"]) ...[
              "INSERT INTO $table VALUES ('$id') ON CONFLICT DO NOTHING",
              "DELETE FROM $table WHERE id = '$id'",
            ],
            "INSERT INTO t_scores(id, category, owner) "
                "VALUES ('$id', $category, $owner) "
                "ON CONFLICT DO UPDATE SET category = excluded.category",
            "UPDATE t_scores SET title = '$time' WHERE id = '$id'",
            "UPDATE t_scores SET owner = $owner WHERE id = '$id'",
            "DELETE FROM t_scores WHERE id = '$id'",
            if (score != "NULL")
              "INSERT INTO t_bookmarks VALUES ($score, 1, '$time') "
                  "ON CONFLICT DO UPDATE SET label = excluded.label",
            "DELETE FROM t_bookmarks WHERE score = '$id'",
          ]),
        );
      }

      Future<void> mergeRandom() async {
        final rows = <String, Map<String, StoredRow>>{};
        for (var i = 0; i < 1 + random.nextInt(4); i++) {
          final id = pick(ids);
          final (table, key) = pick([
            ("t_categories", id),
            ("t_exercises", id),
            ("t_scores", id),
            ("t_bookmarks", '["$id",1]'),
          ]);
          final at = max(1, time - 10 * random.nextInt(5));
          final row = random.nextInt(3) == 0
              ? StoredRow(dead: at)
              : table != "t_scores"
              ? StoredRow(live: at)
              : StoredRow(
                  live: at,
                  cells: {
                    "category": (value: pick([null, ...ids]), time: at),
                    "owner": (value: pick([null, ...ids]), time: at),
                  },
                );
          (rows[table] ??= {})[key] = row;
        }
        await merge(rows);
      }

      for (var step = 0; step < 1500; step++) {
        time += 10;
        now = time;
        if (random.nextBool()) {
          for (var i = 0; i < 1 + random.nextInt(3); i++) {
            await editApp();
          }
          await storedRows.capture();
        } else {
          await mergeRandom();
        }
        await expectAppShowsStoredRows(db, testRegistry, reason: "step $step");
      }
    });
  });
}
