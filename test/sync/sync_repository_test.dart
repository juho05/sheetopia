/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:sheetopia/data/repositories/sync/stored_rows.dart';
import 'package:sheetopia/data/repositories/sync/sync_repository.dart';
import 'package:sheetopia/data/services/database/database.dart';
import 'package:sheetopia/data/services/sync/file_sync_provider.dart';
import 'package:sheetopia/data/services/sync/models/stored_row.dart';
import 'package:sheetopia/data/services/sync/models/sync_row.dart';
import 'package:sheetopia/data/services/sync/sync_exception.dart';
import 'package:sheetopia/data/services/sync/sync_lock.dart';
import 'package:sheetopia/data/services/sync/sync_provider.dart';

import 'memory_sync_provider.dart';
import 'sync_test_database.dart';

class _Device {
  final Database db;
  final SyncRepository repository;

  new(this.db, this.repository);

  Future<void> run(String sql) => db.customStatement(sql);

  Future<bool> sync({bool launch = false}) => repository.sync(launch: launch);

  Future<List<List<Object?>>> query(String sql) async => [
    for (final row in await db.customSelect(sql).get())
      row.data.values.toList(),
  ];

  Future<List<Object?>> titles() async => [
    for (final [title] in await query("SELECT title FROM t_scores ORDER BY id"))
      title,
  ];

  Future<SyncStateTableData> state() =>
      db.select(db.syncStateTable).getSingle();

  Future<SyncPeersTableData> peer(String device) => db.managers.syncPeersTable
      .filter((f) => f.device.equals(device))
      .getSingle();
}

SyncRow _score(String id, {String? title, int time = 1}) => SyncRow(
  table: "t_scores",
  key: id,
  state: StoredRow(live: 1, cells: {"title": (value: title, time: time)}),
);

String _head(String device) => FileSyncProvider.headPath(device);

String _file(String device, String name) =>
    FileSyncProvider.filePath(device, name);

void main() {
  setUpAll(loadTestRegistries);

  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late MemorySyncProvider provider;
  late DateTime now;
  late Directory directory;

  setUp(() async {
    provider = MemorySyncProvider();
    now = DateTime.utc(2026);
    directory = await Directory.systemTemp.createTemp("sync_repository");
    addTearDown(() => directory.delete(recursive: true));
  });

  void wait(Duration duration) => now = now.add(duration);

  /// An engine on [db]. All engines on the same database need the same [lock].
  _Device engine(Database db, String lock) => _Device(
    db,
    SyncRepository(
      provider: provider,
      db: db,
      registry: testRegistry,
      storedRows: StoredRows(db, testRegistry),
      lock: SyncLock("${directory.path}/$lock"),
      now: () => now,
    ),
  );

  /// [id] is null if signed out.
  Future<_Device> device(String? id) async {
    final db = await openSyncTestDatabase(() => now.millisecondsSinceEpoch);
    addTearDown(db.close);
    if (id != null) {
      await db
          .update(db.syncStateTable)
          .write(
            SyncStateTableCompanion(
              workspace: const Value("workspace"),
              device: Value(id),
              joiningSince: Value(now.millisecondsSinceEpoch),
            ),
          );
    }
    return engine(db, "$id.lock");
  }

  test("two devices end up with the edits of both", () async {
    final a = await device("a");
    final b = await device("b");
    await a.run("INSERT INTO t_scores(id, title) VALUES ('1', 'one')");
    await b.run("INSERT INTO t_scores(id, title) VALUES ('2', 'two')");
    await a.sync();
    await b.sync();
    await a.sync();
    expect(await a.titles(), ["one", "two"]);
    expect(await b.titles(), ["one", "two"]);

    wait(const Duration(minutes: 1));
    await a.run("UPDATE t_scores SET title = 'uno' WHERE id = '1'");
    await a.run("DELETE FROM t_scores WHERE id = '2'");
    await b.run("UPDATE t_scores SET pinned = 1 WHERE id = '1'");
    await a.sync();
    await b.sync();
    await a.sync();
    for (final d in [a, b]) {
      expect(await d.query("SELECT id, title, pinned FROM t_scores"), [
        ["1", "uno", 1],
      ]);
    }
  });

  test("merged rows are not published again and an idle pass is one "
      "request", () async {
    final a = await device("a");
    final b = await device("b");
    await a.run("INSERT INTO t_scores(id) VALUES ('1')");
    await a.sync();
    await b.sync();
    await a.sync();
    for (final d in [a, b]) {
      await d.sync();
      provider.takeRequests();
      await d.sync();
      expect(provider.takeRequests(), ["list heads/"]);
    }
  });

  test("files list parents first and unknown tables last", () async {
    await provider.putRows("x", "full copy", [
      SyncRow(table: "a_new_table", key: "n", state: const StoredRow(live: 1)),
    ]);
    provider.putDevice("x", ["full copy"]);
    final a = await device("a");

    Future<void> edit(String id) async {
      await a.run("INSERT INTO t_exercises VALUES ('$id')");
      await a.run("INSERT INTO t_scores(id, owner) VALUES ('$id', '$id')");
      await a.run("INSERT INTO t_bookmarks(score, page) VALUES ('$id', 1)");
      await a.sync();
    }

    Future<List<String>> tables(int file) async {
      final name = (await a.state()).files[file].name;
      final content = await provider.readFile("a", name);
      return [for (final row in content!.rows) row.table];
    }

    await edit("1");
    expect(await tables(0), [
      "t_exercises",
      "t_scores",
      "t_bookmarks",
      "a_new_table",
    ]);
    await edit("2");
    expect(await tables(1), ["t_exercises", "t_scores", "t_bookmarks"]);
  });

  test("a signed out device only captures", () async {
    final a = await device(null);
    await a.run("INSERT INTO t_scores(id) VALUES ('1')");
    await a.sync();
    expect((await a.state()).seq, 1);
    expect(provider.takeRequests(), isEmpty);
  });

  test("a second engine on the same database disturbs no pass", () async {
    final a = await device("a");
    final second = engine(a.db, "a.lock");
    final b = await device("b");
    await a.run("INSERT INTO t_scores(id, title) VALUES ('1', 'one')");
    await a.sync();

    var steps = 0;
    provider.onHeadPut = () async {
      steps++;
      if (steps > 2) return; // the second engine publishes, fails below
      wait(const Duration(minutes: 1));
      await second.run("UPDATE t_scores SET pinned = $steps");
      provider.takeRequests();
      expect(await second.sync(launch: true), false);
      expect(provider.takeRequests(), isEmpty);
      expect(await a.query("SELECT * FROM _sync_dirty"), isEmpty);
    };
    await a.run("UPDATE t_scores SET title = 'uno'");
    expect(await a.sync(), true);
    expect(steps, 2);
    provider.onHeadPut = () async {};

    // the first one is done, so the second may go on
    expect(await second.sync(), true);
    await b.sync();
    expect(await b.query("SELECT title, pinned FROM t_scores"), [
      ["uno", 2],
    ]);
    final state = await a.state();
    expect(state.device, "a");
    expect(await provider.listFiles("a"), {
      for (final file in state.files) file.name,
    });
  });

  test("a failed pass lets a second engine sync", () async {
    final a = await device("a");
    provider.failNextPut = true;
    await expectLater(a.sync(), throwsA(isA<TemporaryException>()));
    expect(await engine(a.db, "a.lock").sync(), true);
  });

  test("the head is refreshed after a week", () async {
    final a = await device("a");
    await a.sync();
    wait(const Duration(days: 6, hours: 23));
    provider.takeRequests();
    await a.sync();
    expect(provider.takeRequests(), ["list heads/"]);
    wait(const Duration(hours: 1));
    await a.sync();
    expect(provider.takeRequests(), contains("put heads/a.json"));
  });

  test("an own head somebody else wrote is read like another device", () async {
    final a = await device("a");
    await a.sync();
    await provider.putRows("a", "full copy", [_score("1", title: "one")]);
    provider.putDevice("a", ["full copy"]);
    await a.sync();
    expect((await a.state()).device, isNot("a"));
    expect(await a.titles(), ["one"]);
  });

  group("the own folder", () {
    late _Device a;
    late _Device b;

    setUp(() async {
      a = await device("a");
      b = await device("b");
      await a.run("INSERT INTO t_scores(id, title) VALUES ('1', 'one')");
      await a.sync();
    });

    Future<void> editTitle(String title) async {
      wait(const Duration(minutes: 1));
      await a.run("UPDATE t_scores SET title = '$title'");
    }

    test("a head whose answer was lost counts as published", () async {
      await editTitle("two");
      provider.loseNextHeadAnswer = true;
      await expectLater(a.sync(), throwsA(isA<TemporaryException>()));
      expect((await a.state()).nextHead, isNotNull);

      provider.takeRequests();
      await a.sync();
      expect(provider.takeRequests(), isNot(contains("put heads/a.json")));
      final state = await a.state();
      expect((state.device, state.published), ("a", 2));
      expect(state.nextHead, isNull);
    });

    test("a failed publish is repeated", () async {
      await editTitle("two");
      provider.failNextPut = true;
      await expectLater(a.sync(), throwsA(isA<TemporaryException>()));
      await a.sync();
      await b.sync();
      expect(await b.titles(), ["two"]);
      expect((await a.state()).device, "a");
    });

    test("a refresh of the head that did not arrive is repeated", () async {
      wait(const Duration(days: 8));
      provider.failNextPut = true;
      await expectLater(a.sync(), throwsA(isA<TemporaryException>()));
      provider.takeRequests();
      await a.sync();
      expect(provider.takeRequests(), contains("put heads/a.json"));
    });

    test("a damaged head leads to a new device ID", () async {
      provider.truncate(_head("a"));
      final folder = await provider.listFiles("a");
      await a.sync();
      expect((await a.state()).device, isNot("a"));
      expect(
        await provider.listFiles("a"),
        folder,
        reason: "may hold unread edits",
      );
      await b.sync();
      expect(await b.titles(), ["one"]);
    });

    test("a lost file is replaced by a full copy at launch", () async {
      provider.files.removeWhere((path, _) => path.startsWith("devices/a/"));
      await b.sync();
      expect(await b.titles(), isEmpty);
      await a.sync(launch: true);
      await b.sync();
      expect(await b.titles(), ["one"]);
    });

    test(
      "a lost change file does not block a device that was behind",
      () async {
        await b.sync();
        await editTitle("two");
        await a.sync();
        await editTitle("three");
        await a.sync();
        final files = (await a.state()).files;
        provider.files.remove(_file("a", files[files.length - 2].name));
        await b.sync();
        expect(await b.titles(), ["one"]);

        await a.sync(launch: true);
        expect((await a.state()).files.map((f) => f.full), [true]);
        await b.sync();
        expect(await b.titles(), ["three"]);
      },
    );

    test("files left over from a kill are deleted at launch", () async {
      await provider.putRows("a", "left over", []);
      await a.sync(launch: true);
      expect(await provider.listFiles("a"), {
        for (final file in (await a.state()).files) file.name,
      });
    });
  });

  test("a missing workspace deletes nothing", () async {
    final a = await device("a");
    await a.run("INSERT INTO t_scores(id, title) VALUES ('1', 'one')");
    await provider.putRows("x", "full copy", [_score("2", title: "two")]);
    provider.putDevice("x", ["full copy"]);
    await a.run("INSERT INTO blob_registry VALUES ('hash', 1, 'up.1.raw')");
    await a.sync();
    provider.workspace = null;
    await provider.deleteHead("a");
    await provider.deleteHead("x");
    await expectLater(a.sync(), throwsA(isA<WorkspaceMissingException>()));
    expect(await a.titles(), ["one", "two"]);
    expect((await a.state()).device, "a");

    // set up again
    provider.workspace = "other";
    await a.sync();
    final state = await a.state();
    expect(state.workspace, "other");
    expect(state.device, isNot("a"));
    expect(await a.query("SELECT * FROM _sync_peers"), isEmpty);
    // it lists what the old workspace holds
    expect(await a.query("SELECT * FROM blob_registry"), isEmpty);
    expect(
      await a.query("SELECT * FROM _sync_rows WHERE tbl = 'blob_registry'"),
      isEmpty,
    );
    final b = await device("b");
    await b.sync();
    expect(await b.titles(), ["one", "two"]);
  });

  group("reading a device", () {
    late _Device a;

    setUp(() async {
      a = await device("a");
      for (final (name, row) in [
        ("full 1", _score("1", title: "part 1")),
        ("full 2", _score("2", title: "part 2")),
        ("change 1", _score("1", title: "change 1", time: 2)),
        ("change 2", _score("1", title: "change 2", time: 3)),
      ]) {
        await provider.putRows("x", name, [row]);
      }
    });

    /// The files requested by a pass.
    Future<List<String>> filesOfPass() async {
      provider.takeRequests();
      await a.sync();
      final file = RegExp(r"^get devices/x/(.+)\.gz$");
      return [
        for (final request in provider.takeRequests())
          if (file.firstMatch(request) case final match?) match[1]!,
      ];
    }

    test("starts at the last full copy, then reads what is new", () async {
      await provider.putRows("x", "old", [_score("3")]);
      provider.putDevice("x", ["old", "full 1", "full 2", "change 1"]);
      expect(await filesOfPass(), ["full 1", "full 2", "change 1"]);
      expect(await a.titles(), ["change 1", "part 2"]);
      final peer = await a.peer("x");
      expect((peer.lastFile, peer.done), ("change 1", true));
      expect(peer.name, "name of x");
      expect((await a.state()).joiningSince, isNull);

      expect(await filesOfPass(), isEmpty);

      // a full copy is no news for a device that is up to date
      await provider.putRows("x", "full 3", [_score("3")]);
      provider.putDevice("x", ["change 1", "change 2", "full 3"]);
      expect(await filesOfPass(), ["change 2"]);
      expect(await a.titles(), ["change 2", "part 2"]);
    });

    test("starts over if the last file is no longer listed", () async {
      provider.putDevice("x", ["full 1"]);
      await a.sync();
      provider.putDevice("x", ["full 2", "change 2"]);
      expect(await filesOfPass(), ["full 2", "change 2"]);
    });

    test("stops at a missing file and goes on there", () async {
      final change = provider.files.remove(_file("x", "change 1"))!;
      provider.putDevice("x", ["full 1", "change 1", "change 2"]);
      await provider.putRows("y", "full y", [_score("9", title: "y")]);
      provider.putDevice("y", ["full y"]);

      await a.sync();
      expect(await a.titles(), ["part 1", "y"], reason: "y is not held up");
      final peer = await a.peer("x");
      expect((peer.lastFile, peer.done), ("full 1", false));
      expect((await a.state()).joiningSince, isNotNull);

      provider.files[_file("x", "change 1")] = change;
      expect(await filesOfPass(), ["change 1", "change 2"]);
      expect((await a.peer("x")).done, isTrue);
      expect((await a.state()).joiningSince, isNull);
    });

    test("stops at a truncated file and goes on there", () async {
      final path = _file("x", "change 1");
      final change = provider.files[path]!;
      provider.putDevice("x", ["full 1", "change 1", "change 2"]);
      provider.truncate(path, change.bytes.length - 9);
      await a.sync();
      expect(await a.titles(), ["part 1"]);
      expect((await a.peer("x")).lastFile, "full 1");

      provider.files[path] = change;
      expect(await filesOfPass(), ["change 1", "change 2"]);
      expect(await a.titles(), ["change 2"]);
    });

    test("a newer format in a head stops sync, but no local work", () async {
      provider.putDevice("x", ["full 1"], format: SyncProvider.format + 1);
      await a.run("INSERT INTO t_scores(id, title) VALUES ('5', 'mine')");
      await expectLater(a.sync(), throwsA(isA<UpdateRequiredException>()));
      expect(await a.titles(), ["mine"]);
      expect((await a.state()).seq, 1);
      expect(
        provider.takeRequests(),
        isNot(contains(startsWith("put "))),
        reason: "nothing is published",
      );
    });

    test("a newer format in a file stops sync before it is merged", () async {
      await provider.putRows("x", "change 1", [
        _score("1", title: "new", time: 9),
      ], format: SyncProvider.format + 1);
      provider.putDevice("x", ["full 1", "change 1"]);
      await expectLater(a.sync(), throwsA(isA<UpdateRequiredException>()));
      expect(await a.titles(), ["part 1"]);
      expect((await a.peer("x")).lastFile, "full 1");
      expect((await a.peer("x")).done, isFalse);
    });

    test("a full copy counts as read after its last part", () async {
      final part = provider.files.remove(_file("x", "full 2"))!;
      provider.putDevice("x", ["full 1", "full 2"]);
      await a.sync();
      expect((await a.peer("x")).lastFile, isNull);

      provider.files[_file("x", "full 2")] = part;
      expect(await filesOfPass(), ["full 1", "full 2"]);
      expect((await a.peer("x")).lastFile, "full 2");
    });

    test("reads a head again that was served late", () async {
      provider.putDevice("x", ["full 1"]);
      final old = provider.files[_head("x")]!;
      provider.putDevice("x", ["full 1", "change 1"]);
      final current = provider.files[_head("x")]!;
      provider.listedEtags[_head("x")] = current.etag;

      provider.files[_head("x")] = old;
      await a.sync();
      expect(await a.titles(), ["part 1"]);

      provider.files[_head("x")] = current;
      await a.sync();
      expect(await a.titles(), ["change 1"]);
    });

    test("stores when a head was first seen, also a damaged one", () async {
      provider.putDevice("x", ["full 1"]);
      await a.sync();
      wait(const Duration(days: 1));
      final damagedAt = now.millisecondsSinceEpoch;
      provider.truncate(_head("x"));
      await a.sync();
      wait(const Duration(days: 1));
      await a.sync();

      var peer = await a.peer("x");
      expect((peer.seenAt, peer.done), (damagedAt, false));
      expect((peer.name, peer.lastFile), ("name of x", "full 1"));

      provider.putDevice("x", ["full 1", "change 1"]);
      expect(await filesOfPass(), ["change 1"]);
      peer = await a.peer("x");
      expect((peer.seenAt, peer.done), (now.millisecondsSinceEpoch, true));
    });

    test(
      "a missing head or one without a full copy is not there yet",
      () async {
        provider.putDevice("x", ["change 1"]);
        provider.listedEtags[_head("y")] = "etag";
        await a.sync();
        expect(await a.titles(), isEmpty);
        expect((await a.peer("x")).done, isFalse);
        expect((await a.state()).joiningSince, isNotNull);
        expect(provider.takeRequests(), contains("put heads/a.json"));
      },
    );
  });
}
