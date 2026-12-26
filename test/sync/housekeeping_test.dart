/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:sheetopia/data/services/database/database.dart';
import 'package:sheetopia/data/services/sync/file_sync_provider.dart';
import 'package:sheetopia/data/services/sync/models/stored_row.dart';
import 'package:sheetopia/data/services/sync/models/sync_row.dart';
import 'package:sheetopia/data/services/sync/sync_exception.dart';
import 'package:sheetopia/data/services/sync/sync_provider.dart';
import 'package:uuid/data.dart';

import 'memory_sync_provider.dart';
import 'sync_test_database.dart';
import 'sync_test_device.dart';

void main() {
  setUpAll(loadTestRegistries);

  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late SyncTestWorld world;
  late MemorySyncProvider provider;

  setUp(() async {
    world = await SyncTestWorld.create();
    provider = world.addProvider("p");
  });

  Future<SyncTestDevice> join() async {
    final d = await world.device();
    await d.account.signIn("p");
    return d;
  }

  Future<void> settle(
    List<SyncTestDevice> devices, {
    int rounds = 3,
    Duration step = const Duration(seconds: 1),
  }) async {
    for (var round = 0; round < rounds; round++) {
      world.wait(step);
      for (final d in devices) {
        await d.syncAll();
      }
    }
  }

  Future<String> deviceOf(SyncTestDevice d) async => (await d.state()).device!;

  test("runs only when something is due and retries after an hour", () async {
    final a = await join();
    await a.syncAll();
    provider.takeRequests();
    expect(await a.housekeeping.run(), true);
    expect(provider.takeRequests(), isEmpty);

    world.wait(const Duration(days: 1));
    provider.putDevice("x", ["full"]); // its file is missing
    await a.housekeeping.run();
    expect(provider.takeRequests(), isNotEmpty);
    await a.housekeeping.run();
    expect(provider.takeRequests(), isEmpty);
    world.wait(const Duration(hours: 1));
    await a.housekeeping.run();
    expect(provider.takeRequests(), isNotEmpty);
  });

  test("does nothing while another engine syncs", () async {
    final a = await join();
    final second = await a.beside();
    var steps = 0;
    provider.onHeadPut = () async {
      steps++;
      provider.takeRequests();
      expect(await second.housekeeping.run(), false);
      expect(provider.takeRequests(), isEmpty);
    };
    await a.sync();
    expect(steps, 2);
  });

  test("never runs next to a pass of the same engine", () async {
    final a = await join();
    var running = 0;
    Future<void> work() async {
      expect(++running, 1);
      await a.repository.pass(launch: true);
      running--;
    }

    final results = await Future.wait([
      a.repository.runAlone(work),
      a.sync(),
      a.repository.runAlone(work),
      a.housekeeping.run(),
      a.repository.runAlone(work),
    ]);
    expect(results, everyElement(true));
  });

  group("unused files", () {
    test("are removed everywhere after three days", () async {
      final a = await join();
      final b = await join();
      await a.addScore("1", [1]);
      final kept = await a.addScore("2", [2]);
      await settle([a, b]);
      expect(provider.blobPaths, hasLength(2));

      await a.run("DELETE FROM t_scores WHERE id = '1'");
      await settle([a, b], rounds: 3, step: const Duration(days: 1));
      expect(await a.held(), hasLength(2));
      expect(provider.blobPaths, hasLength(2));

      await settle([a, b], step: const Duration(days: 1));
      for (final d in [a, b]) {
        expect(await d.held(), {kept});
        expect((await d.listed()).keys, [kept]);
      }
      expect(provider.blobPaths, hasLength(1));
    });

    test("are kept if they are used again", () async {
      final a = await join();
      final hash = await a.addScore("1", [1]);
      await a.syncAll();
      await a.run("DELETE FROM t_scores");
      await settle([a], rounds: 2, step: const Duration(days: 1));
      await a.run("INSERT INTO t_scores(id, file) VALUES ('2', '$hash.pdf')");
      await settle([a], step: const Duration(days: 2));
      expect(await a.held(), {hash});
      expect(provider.blobPaths, hasLength(1));

      // the days from before do not count
      await a.run("DELETE FROM t_scores");
      await settle([a], rounds: 1, step: const Duration(days: 2));
      expect(await a.held(), {hash});
    });

    test("are removed at launch without sync", () async {
      var a = await world.device();
      await a.addScore("1", [1]);
      final kept = await a.addScore("2", [2]);
      await a.run("DELETE FROM t_scores WHERE id = '1'");
      a = await a.beside();
      world.wait(const Duration(days: 2));
      a = await a.beside();
      expect(await a.held(), hasLength(2));
      world.wait(const Duration(days: 2));
      a = await a.beside();
      expect(await a.held(), {kept});
      expect(await a.column("SELECT hash FROM local_blobs"), [kept]);
    });

    test("listed under a path delete nothing else", () async {
      final a = await join();
      final b = await join();
      final outside = [
        File("${a.folder.parent.path}/outside"),
        File("${a.folder.parent.path}/absolute"),
      ];
      for (final file in outside) {
        await file.writeAsString("content");
      }
      for (final hash in ["../outside", outside[1].absolute.path, "x"]) {
        await b.run(
          "INSERT INTO blob_registry VALUES ('$hash', 1, 'up.1.raw')",
        );
      }

      await settle([b, a], rounds: 6, step: const Duration(days: 1));

      for (final file in outside) {
        expect(await file.exists(), isTrue, reason: file.path);
      }
      expect(await a.listed(), isEmpty);
      expect(await a.column("SELECT hash FROM local_blobs"), isEmpty);
    });

    test("marked with a wrong clock are not kept until then", () async {
      var a = await world.device();
      await a.addScore("1", [1]);
      await a.run("DELETE FROM t_scores");
      final now = world.now;
      world.wait(const Duration(days: 1000));
      a = await a.beside();
      world.now = now;
      a = await a.beside();
      world.wait(const Duration(days: 4));
      a = await a.beside();
      expect(await a.held(), isEmpty);
    });

    test("are never taken from an import", () async {
      for (final importFirst in [true, false]) {
        final a = await world.device();
        await a.files.import(await a.newSource([1]), extension: ".pdf");
        final second = await a.beside();
        world.wait(const Duration(days: 4));
        await Future.wait([
          if (importFirst) a.addScore("1", [1]),
          second.account.start(),
          if (!importFirst) a.addScore("1", [1]),
        ]);
        await second.account.start();
        expect(await a.held(), {
          hashOfBytes([1]),
        }, reason: "import first: $importFirst");
      }
    });

    test("wait while a pass is incomplete", () async {
      final a = await join();
      await a.addScore("1", [1]);
      await a.syncAll();
      await a.run("DELETE FROM t_scores");
      provider.putDevice("x", ["full"]); // its file is missing
      await settle([a], rounds: 6, step: const Duration(days: 1));
      expect(await a.held(), hasLength(1));
      expect(provider.blobPaths, hasLength(1));
    });

    test("make room on a full backend", () async {
      final a = await join();
      final b = await join();
      await a.addScore("big", List.filled(50000, 1));
      await a.addScore("small", [2]);
      await settle([a, b]);
      provider.quota = provider.usedBytes + 50;
      await a.run("UPDATE t_scores SET title = 'waits' WHERE id = 'small'");
      await a.run("DELETE FROM t_scores WHERE id = 'big'");
      var refused = 0;
      for (var day = 0; day < 6; day++) {
        world.wait(const Duration(days: 1));
        for (final d in [a, b]) {
          for (final step in [d.sync, d.housekeeping.run, d.sync]) {
            try {
              await step();
            } on StorageFullException {
              refused++;
            }
          }
        }
      }
      expect(refused, greaterThan(0));
      for (final d in [a, b]) {
        expect(await d.column("SELECT title FROM t_scores"), ["waits"]);
      }
      expect(provider.blobPaths, hasLength(1));
      expect((await a.account.countNotUploaded()).rows, 0);
    });
  });

  group("hidden rows", () {
    StoredRow row(int day, [Map<String, Object?> values = const {}]) {
      final time = DateTime.utc(2026, 1, day).millisecondsSinceEpoch;
      return StoredRow(
        live: time,
        cells: {
          for (final MapEntry(:key, :value) in values.entries)
            key: (value: value, time: time),
        },
      );
    }

    StoredRow deleted(int day) =>
        StoredRow(dead: DateTime.utc(2026, 1, day).millisecondsSinceEpoch);

    Future<SyncTestDevice> withRows(List<SyncRow> rows) async {
      await provider.putRows("x", "full", rows);
      provider.putDevice("x", ["full"]);
      final a = await join();
      await a.sync();
      return a;
    }

    Future<List<Object?>> hidden(SyncTestDevice d) =>
        d.column("SELECT pk FROM _sync_rows WHERE incomplete = 1 ORDER BY pk");

    test("go a month after their parent with everything below", () async {
      final a = await withRows([
        SyncRow(table: "t_exercises", key: "e", state: deleted(2)),
        SyncRow(
          table: "t_scores",
          key: "s",
          state: row(3, {"owner": "e", "file": "${"a" * 64}.pdf"}),
        ),
        SyncRow(table: "t_bookmarks", key: '["s",1]', state: row(3)),
      ]);
      final b = await join();
      world.now = DateTime.utc(2026, 2, 1, 23);
      await settle([a]);
      expect(await hidden(a), ['["s",1]', "s"]);

      world.now = DateTime.utc(2026, 2, 3);
      await settle([a], rounds: 1);
      expect(await hidden(a), isEmpty);
      expect(
        await a.column("SELECT 1 FROM _sync_rows WHERE files IS NOT NULL"),
        isEmpty,
      );
      await expectAppShowsStoredRows(a.db, testRegistry);

      // Dated right after the last change, so that bringing it back wins.
      final [state] = await a.column(
        "SELECT state FROM _sync_rows WHERE pk = 's'",
      );
      expect((jsonDecode(state as String) as Map)["dead"], row(3).live! + 1);
      await b.sync();
      expect(await hidden(b), isEmpty, reason: "the delete is published");
    });

    test("stay if they or their parent changed lately or the parent is only "
        "missing", () async {
      final a = await withRows([
        SyncRow(table: "t_exercises", key: "old", state: deleted(1)),
        SyncRow(table: "t_exercises", key: "new", state: deleted(20)),
        SyncRow(table: "t_scores", key: "1", state: row(20, {"owner": "old"})),
        SyncRow(table: "t_scores", key: "2", state: row(1, {"owner": "new"})),
        SyncRow(table: "t_scores", key: "3", state: row(1, {"owner": "?"})),
        SyncRow(table: "t_scores", key: "4", state: row(1, {"owner": "old"})),
      ]);
      world.now = DateTime.utc(2026, 2, 5);
      await settle([a], rounds: 1);
      expect(await hidden(a), ["1", "2", "3"]);
      world.now = DateTime.utc(2027);
      await settle([a], rounds: 1);
      expect(await hidden(a), ["3"]);
    });

    test("that only miss an optional reference stay", () async {
      final a = await withRows([
        SyncRow(table: "t_categories", key: "c", state: deleted(1)),
        SyncRow(table: "t_scores", key: "1", state: row(1, {"category": "c"})),
      ]);
      world.now = DateTime.utc(2027);
      await settle([a], rounds: 1);
      expect(await a.scores(), ["1"]);
    });
  });

  group("the monthly check", () {
    late SyncTestDevice a;

    setUp(() async => a = await join());

    BlobPart part(String hash, DateTime start, [int index = 0]) => (
      hash: hash,
      uploadId: Database.uuid.v7(
        config: V7Options(start.millisecondsSinceEpoch, null),
      ),
      index: index,
    );

    void store(BlobPart part) =>
        provider.store(FileSyncProvider.partPath(part), Uint8List(1));

    test("uploads again what the backend has lost", () async {
      final hash = await a.addScore("1", List.filled(2 * testPartBytes, 1));
      await a.syncAll();
      final before = (await a.listed())[hash];
      provider.files.remove(provider.blobPaths.last);
      world.wait(const Duration(days: 31));
      await a.syncAll();
      await a.syncAll();
      expect((await a.listed())[hash], isNot(before));
      expect(
        provider.blobPaths.where(
          (path) => !path.contains(before!.split(".")[0]),
        ),
        hasLength(2),
      );
    });

    test("deletes old uploads that are not listed", () async {
      final hash = await a.addScore("1", [1]);
      await a.syncAll();
      final listed = provider.blobPaths.single;
      world.wait(const Duration(days: 31));
      final old = part(hash, world.now.subtract(const Duration(days: 31)));
      final young = part(hash, world.now.subtract(const Duration(days: 29)));
      final other = (hash: hash, uploadId: "from-somebody-else", index: 0);
      [old, young, other].forEach(store);
      await a.syncAll();
      expect(provider.blobPaths, {
        listed,
        FileSyncProvider.partPath(young),
        FileSyncProvider.partPath(other),
      });
    });

    test("keeps an upload with an unknown encoding", () async {
      final hash = hashOfBytes([1]);
      final upload = part(hash, world.now);
      store(upload);
      await a.addScore("1", [1]);
      await a.run("INSERT INTO blob_registry VALUES (?, 1, ?)", [
        hash,
        "${upload.uploadId}.1.zstd",
      ]);
      world.wait(const Duration(days: 40));
      await a.syncAll();
      expect(provider.blobPaths, {FileSyncProvider.partPath(upload)});
      expect(await a.listed(), hasLength(1));
    });

    test("spares an upload that finishes meanwhile", () async {
      await a.addScore("1", [1]);
      await a.syncAll();
      world.wait(const Duration(days: 31));
      var calls = 0;
      provider.onBlobsListed = () async {
        calls++;
        await a.addScore("2", [2]);
        await a.account.session!.transfers.run();
      };
      await a.housekeeping.run();
      expect(calls, 1);
      expect(await a.listed(), hasLength(2));
      expect(provider.blobPaths, hasLength(2));
    });
  });

  group("a silent device", () {
    late SyncTestDevice a;
    late SyncTestDevice b;
    late SyncTestDevice lost;
    late String lostId;

    setUp(() async {
      a = await join();
      b = await join();
      lost = await join();
      lostId = await deviceOf(lost);
      await lost.run("INSERT INTO t_scores(id) VALUES ('1')");
      await settle([a, b, lost]);
    });

    Future<void> add(String id) async {
      world.wait(const Duration(minutes: 1));
      await lost.run("INSERT INTO t_scores(id) VALUES ('$id')");
      await lost.sync();
    }

    Future<bool> isComplete(SyncTestDevice d) async {
      late bool complete;
      await d.repository.runAlone(
        () async => complete = await d.repository.pass(),
      );
      return complete;
    }

    Iterable<String> remains() =>
        provider.files.keys.where((path) => path.contains(lostId));

    test("is retired after 90 days", () async {
      await add("2");
      await a.sync();
      world.wait(const Duration(days: 85));
      await a.syncAll();
      expect(remains(), isNotEmpty);
      world.wait(const Duration(days: 31));
      await a.syncAll();
      expect(remains(), isEmpty);
      final files = (await a.state()).files;
      expect(files.map((f) => f.full), [true], reason: "everybody reads it");
      await b.sync();
      expect(await b.scores(), ["1", "2"]);
      expect(await isComplete(b), true);
    });

    test("with a lost file stops blocking", () async {
      await add("2");
      await add("3");
      final names = [for (final f in (await lost.state()).files) f.name];
      provider.files.remove(
        FileSyncProvider.filePath(lostId, names[names.length - 2]),
      );
      expect(await isComplete(a), false);
      world.wait(const Duration(days: 91));
      await a.syncAll();
      expect(remains(), isEmpty);
      for (final d in [a, b]) {
        expect(await isComplete(d), true);
        expect(await d.scores(), ["1", "3"]);
      }
    });

    test("with a damaged head stops blocking", () async {
      await add("2"); // nobody has read this one
      provider.truncate(FileSyncProvider.headPath(lostId));
      expect(await isComplete(a), false);
      expect(await isComplete(b), false);
      world.wait(const Duration(days: 91));
      await a.syncAll();
      expect(remains(), isEmpty);
      for (final d in [a, b]) {
        expect(await isComplete(d), true);
        expect(await d.scores(), ["1", "2"]);
      }
    });

    test("that comes back publishes everything again", () async {
      world.wait(const Duration(days: 91));
      await a.syncAll();
      expect(remains(), isEmpty);
      await a.run("DELETE FROM t_scores WHERE id = '1'");
      await settle([a, b]);
      await lost.run("INSERT INTO t_scores(id) VALUES ('offline')");
      await settle([lost, a, b]);
      expect(await deviceOf(lost), lostId);
      for (final d in [a, b, lost]) {
        expect(await d.scores(), ["offline"]);
      }
    });

    test("that writes its head meanwhile is left alone", () async {
      final idA = await deviceOf(a);
      world.wait(const Duration(days: 91));
      await a.sync();
      var written = false;
      provider.onHeadPut = () async {
        if (written) return;
        written = true;
        await add("2");
      };
      await a.housekeeping.run();
      expect(written, true);
      expect(remains(), isNotEmpty);
      expect(await deviceOf(a), idA);
      await a.sync();
      expect(await a.scores(), ["1", "2"]);
    });

    test("with a newer format is left to newer versions", () async {
      await a.sync();
      world.wait(const Duration(days: 91));
      final names = [for (final f in (await lost.state()).files) f.name];
      final head = FileSyncProvider.headPath(lostId);
      final etag = provider.files[head]!.etag;
      provider.putDevice(lostId, names, format: SyncProvider.format + 1);
      provider.files[head] = (bytes: provider.files[head]!.bytes, etag: etag);
      await a.housekeeping.run();
      expect(remains(), isNotEmpty);
    });

    test("is not deleted if publishing fails, and clean-up goes on", () async {
      final idA = await deviceOf(a);
      await add("2");
      provider.truncate(FileSyncProvider.headPath(lostId));
      await a.sync();
      world.wait(const Duration(days: 91));
      await a.sync();
      provider.quota = provider.usedBytes;
      await a.housekeeping.run();
      expect(remains(), isNotEmpty);
      expect(await isComplete(a), true);
      expect(await deviceOf(a), idA);
      provider.quota = null;
      world.wait(const Duration(hours: 1));
      await a.housekeeping.run();
      expect(remains(), isEmpty);
    });

    test("may be this one, restored from a backup after its head was "
        "damaged", () async {
      final backup = await lost.snapshot();
      await add("2"); // only in the folder
      provider.truncate(FileSyncProvider.headPath(lostId));
      final restored = await world.device(copy: backup);
      restored.storage.values.addAll(lost.storage.values);
      await restored.account.start();
      await restored.sync();
      expect(await deviceOf(restored), isNot(lostId));
      await settle([a, b, restored], rounds: 5, step: const Duration(days: 31));
      expect(remains(), isEmpty);
      for (final d in [a, b, restored]) {
        expect(await d.scores(), ["1", "2"]);
      }
    });
  });
}
