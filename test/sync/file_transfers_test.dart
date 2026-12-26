/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:sheetopia/data/repositories/sync/file_transfers.dart';
import 'package:sheetopia/data/repositories/sync/local_files.dart';
import 'package:sheetopia/data/repositories/sync/stored_rows.dart';
import 'package:sheetopia/data/repositories/sync/sync_repository.dart';
import 'package:sheetopia/data/services/database/database.dart';
import 'package:sheetopia/data/services/sync/file_sync_provider.dart';
import 'package:sheetopia/data/services/sync/models/blob_upload.dart';
import 'package:sheetopia/data/services/sync/models/stored_row.dart';
import 'package:sheetopia/data/services/sync/models/sync_row.dart';
import 'package:sheetopia/data/services/sync/sync_exception.dart';
import 'package:sheetopia/data/services/sync/sync_lock.dart';
import 'package:sheetopia/data/services/sync/sync_provider.dart';

import 'memory_sync_provider.dart';
import 'sync_test_database.dart';

const _partBytes = 30;

class _Kill implements Exception {
  const new();
}

class _Device {
  final Database db;
  final Directory folder;
  final String lockPath;
  final LocalFiles files;
  final SyncRepository repository;
  final FileTransfers transfers;

  new(
    this.db,
    this.folder,
    this.lockPath, {
    required this.files,
    required this.repository,
    required this.transfers,
  });

  Future<void> run(String sql, [List<Object?> args = const []]) =>
      db.customStatement(sql, args);

  Future<bool> sync() => repository.sync();

  /// A pass, everything that is due and a pass that tells the others.
  Future<void> syncAll() async {
    await sync();
    await transfers.run();
    await sync();
  }

  /// hash -> upload
  Future<Map<String, String>> listed() async => {
    for (final row in await db.select(db.blobRegistryTable).get())
      row.hash: row.upload,
  };

  Future<Set<String>> held() async => {
    for (final blob in await db.select(db.localBlobsTable).get())
      if (blob.held) blob.hash,
  };

  Future<LocalBlobsTableData?> blob(String hash) => db.managers.localBlobsTable
      .filter((f) => f.hash.equals(hash))
      .getSingleOrNull();
}

String _hash(List<int> bytes) => sha256.convert(bytes).toString();

List<int> _bytes(int length, [int value = 1]) => List.filled(length, value);

void main() {
  setUpAll(loadTestRegistries);

  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late MemorySyncProvider provider;
  late DateTime now;
  late Directory directory;
  late List<BlobPart> puts;
  int? freeBytes;
  var ids = 0;

  setUp(() async {
    provider = MemorySyncProvider();
    now = DateTime.utc(2026);
    freeBytes = null;
    puts = [];
    provider.onBlobPut = (part) async => puts.add(part);
    directory = await Directory.systemTemp.createTemp("file_transfers");
    addTearDown(() => directory.delete(recursive: true));
  });

  void wait(Duration duration) => now = now.add(duration);

  String newPath() => "${directory.path}/${++ids}";

  Future<_Device> engine(Database db, Directory folder, String lockPath) async {
    final rows = StoredRows(db, testRegistry);
    final files = LocalFiles(db, folder);
    final lock = SyncLock(lockPath);
    await rows.start();
    await files.start();
    return _Device(
      db,
      folder,
      lockPath,
      files: files,
      repository: SyncRepository(
        provider: provider,
        db: db,
        registry: testRegistry,
        storedRows: rows,
        lock: lock,
        now: () => now,
      ),
      transfers: FileTransfers(
        provider: provider,
        db: db,
        storedRows: rows,
        localFiles: files,
        lock: lock,
        now: () => now,
        maxPartBytes: _partBytes,
        freeBytes: () async => freeBytes,
      ),
    );
  }

  /// Another engine on the same database, or the only one after a kill.
  Future<_Device> beside(_Device d) => engine(d.db, d.folder, d.lockPath);

  /// Signed out if [id] is null.
  Future<_Device> device(String? id, {bool joining = false}) async {
    final db = await openSyncTestDatabase(() => now.millisecondsSinceEpoch);
    addTearDown(db.close);
    if (id != null) {
      await db
          .update(db.syncStateTable)
          .write(
            SyncStateTableCompanion(
              workspace: const Value("workspace"),
              device: Value(id),
              joiningSince: Value(joining ? now.millisecondsSinceEpoch : null),
            ),
          );
    }
    return engine(db, Directory(newPath()), newPath());
  }

  /// Returns the hash.
  Future<String> addScore(_Device d, String id, List<int> bytes) async {
    final source = await File("${newPath()}.pdf").writeAsBytes(bytes);
    final reference = await d.files.import(
      source,
      extension: ".pdf",
      write: (reference) => d.run(
        "INSERT INTO t_scores(id, file) VALUES (?, ?)",
        [id, reference],
      ),
    );
    return LocalFiles.hashOf(reference);
  }

  /// Publishes a row that uses [hash], listed as [upload], for a device that
  /// has no database.
  Future<void> publishFile(
    String hash,
    String upload, {
    String table = "t_scores",
    String column = "file",
  }) async {
    await provider.putRows("x", "full", [
      SyncRow(
        table: table,
        key: "from x",
        state: StoredRow(
          live: 1,
          cells: {column: (value: "$hash.pdf", time: 1)},
        ),
      ),
      SyncRow(
        table: "blob_registry",
        key: hash,
        state: StoredRow(
          live: 1,
          cells: {
            "size": (value: 3, time: 1),
            "upload": (value: upload, time: 1),
          },
        ),
      ),
    ]);
    provider.putDevice("x", ["full"]);
  }

  void storePart(String hash, String upload, int index, List<int> bytes) =>
      provider.store(
        FileSyncProvider.partPath((hash: hash, uploadId: upload, index: index)),
        Uint8List.fromList(bytes),
      );

  test("an upload is written as id, parts and encoding", () {
    final upload = BlobUpload.tryParse("id.2.raw")!;
    expect(upload.partsOf("h"), [
      (hash: "h", uploadId: "id", index: 0),
      (hash: "h", uploadId: "id", index: 1),
    ]);
    expect("$upload", "id.2.raw");
    for (final other in ["id.2.zstd", "id.x.raw", "id.0.raw", "id.2", ""]) {
      expect(BlobUpload.tryParse(other), isNull, reason: other);
    }
  });

  test("files of every size reach the other device", () async {
    final a = await device("a");
    final b = await device("b");
    final contents = [
      for (final (i, length) in [0, 1, 30, 31, 90, 100].indexed)
        _bytes(length, i),
    ];
    for (final (i, bytes) in contents.indexed) {
      await addScore(a, "$i", bytes);
    }
    await a.syncAll();
    expect(puts.length, 1 + 1 + 1 + 2 + 3 + 4);
    await b.syncAll();
    for (final bytes in contents) {
      expect(await b.files.file(_hash(bytes)).readAsBytes(), bytes);
    }
    expect(await b.held(), await a.held());
    expect(await b.files.newTempFile().parent.list().toList(), isEmpty);

    provider.takeRequests();
    await a.transfers.run();
    await b.transfers.run();
    expect(provider.takeRequests(), isEmpty, reason: "nothing is due");
  });

  test("the same file in two scores is uploaded once", () async {
    final a = await device("a");
    final hash = await addScore(a, "1", [1]);
    expect(await addScore(a, "2", [1]), hash);
    await a.syncAll();
    expect(puts.length, 1);
  });

  test("a signed out device transfers nothing", () async {
    final a = await device(null);
    await addScore(a, "1", [1]);
    expect(await a.transfers.run(), true);
    expect(provider.takeRequests(), isEmpty);
  });

  test("a file nothing uses is not uploaded", () async {
    final a = await device("a");
    await a.files.import(
      await File(newPath()).writeAsBytes([1]),
      extension: ".pdf",
    );
    await a.syncAll();
    expect(puts, isEmpty);
  });

  test("a phone restored without its files downloads them", () async {
    final a = await device("a");
    var b = await device("b");
    final hash = await addScore(a, "1", [1, 2, 3]);
    await a.syncAll();
    await b.syncAll();
    await b.files.file(hash).delete();
    b = await beside(b);
    expect(await b.held(), isEmpty);
    await b.syncAll();
    expect(await b.files.file(hash).readAsBytes(), [1, 2, 3]);
  });

  test("a file that vanished while the app runs is downloaded or "
      "waited for", () async {
    final a = await device("a");
    final hash = await addScore(a, "1", [1]);
    await a.files.file(hash).delete();
    await a.syncAll();
    expect(puts, isEmpty);
    expect(await a.held(), isEmpty);
    expect(
      await a.files.watchState("$hash.pdf").first,
      LocalFileState.notUploaded,
    );
  });

  test("a file used only by an unknown column is downloaded", () async {
    final a = await device("a");
    final hash = _hash([1, 2, 3]);
    storePart(hash, "up", 0, [1, 2, 3]);
    await publishFile(hash, "up.1.raw", table: "new", column: "cover_file");
    await a.syncAll();
    expect(await a.held(), {hash});
  });

  test("an unknown encoding is left alone, also if the file is here", () async {
    final a = await device("a");
    final hash = _hash([1, 2, 3]);
    await publishFile(hash, "up.1.zstd");
    await a.sync();
    provider.takeRequests();
    await a.transfers.run();
    expect(provider.takeRequests(), isEmpty);
    expect(
      await a.files.watchState("$hash.pdf").first,
      LocalFileState.updateRequired,
    );
    await addScore(a, "1", [1, 2, 3]);
    await a.syncAll();
    expect(await a.listed(), {hash: "up.1.zstd"});
    expect(puts, isEmpty);
  });

  group("devices with the same library", () {
    late _Device a;
    late _Device b;

    setUp(() async {
      a = await device("a");
      b = await device("b");
      for (final d in [a, b]) {
        for (var i = 0; i < 12; i++) {
          await addScore(d, "$i", [i]);
        }
        await d.sync();
      }
    });

    test("upload in different orders", () async {
      final orders = <List<String>>[];
      for (final d in [a, b]) {
        puts.clear();
        await d.transfers.run();
        orders.add([for (final part in puts) part.hash]);
      }
      expect(orders.first, unorderedEquals(orders.last));
      expect(orders.first, isNot(orders.last));
    });

    test("do not upload what the other one has listed meanwhile", () async {
      provider.onBlobPut = (part) async {
        puts.add(part);
        if (puts.length != 3) return;
        await b.syncAll();
        await a.sync();
      };
      await a.syncAll();
      expect(puts.length, 3 + 12);
      expect(provider.blobPaths.length, 12 + 2, reason: "a's third is gone");
      expect((await a.listed()).length, 12);

      await b.sync();
      await a.sync();
      expect(await a.listed(), await b.listed());
    });
  });

  group("after signing in", () {
    late _Device a;

    setUp(() async {
      a = await device("a", joining: true);
      await addScore(a, "1", [1]);
      // never there, so no pass is complete
      provider.listedEtags[FileSyncProvider.headPath("x")] = "etag";
    });

    test("uploads wait for the first complete pass", () async {
      final hash = _hash([1, 2, 3]);
      storePart(hash, "up", 0, [1, 2, 3]);
      await a.syncAll();
      expect(puts, isEmpty);

      await publishFile(hash, "up.1.raw");
      provider.listedEtags.clear();
      await a.syncAll();
      expect(puts.length, 1);
      expect(await a.held(), contains(hash));
    });

    test("uploads wait for at most a day", () async {
      wait(const Duration(hours: 23));
      await a.syncAll();
      expect(puts, isEmpty);
      wait(const Duration(hours: 1));
      await a.syncAll();
      expect(puts.length, 1);
    });

    test("a corrected clock does not hold uploads back", () async {
      wait(const Duration(days: -365));
      await a.syncAll();
      expect(puts.length, 1);
    });
  });

  group("an interrupted upload", () {
    late _Device a;
    late String hash;

    setUp(() async {
      a = await device("a");
      hash = await addScore(a, "1", _bytes(100));
      await a.sync();
      provider.onBlobPut = (part) async {
        if (puts.length == 2) throw const _Kill();
        puts.add(part);
      };
      await expectLater(a.transfers.run(), throwsA(isA<_Kill>()));
      provider.onBlobPut = (part) async => puts.add(part);
      a = await beside(a);
    });

    test("continues after the last finished part", () async {
      wait(const Duration(days: 6));
      await a.syncAll();
      expect([for (final part in puts) part.index], [0, 1, 2, 3]);
      expect({for (final part in puts) part.uploadId}.length, 1);
      final b = await device("b");
      await b.syncAll();
      expect(await b.held(), {hash});
    });

    // Others delete the parts after a month.
    test("starts over after a week", () async {
      wait(const Duration(days: 7));
      await a.syncAll();
      expect([for (final part in puts) part.index], [0, 1, 0, 1, 2, 3]);
      final id = (await a.listed())[hash]!.split(".").first;
      expect({for (final part in puts.skip(2)) part.uploadId}, {id});
      expect(puts.first.uploadId, isNot(id));
    });

    test("is not deleted by a copy of the database that finishes it", () async {
      final path = "${newPath()}.sqlite";
      await a.run("VACUUM INTO ?", [path]);
      final db = await openSyncTestDatabase(
        () => now.millisecondsSinceEpoch,
        copy: File(path),
      );
      addTearDown(db.close);
      final folder = await Directory(newPath()).create();
      await a.files.file(hash).copy("${folder.path}/$hash");
      final copy = await engine(db, folder, newPath());

      var met = false;
      provider.onBlobPut = (_) async {
        if (met) return;
        met = true;
        await a.syncAll();
        await copy.sync();
      };
      await copy.transfers.run();
      expect(met, true);
      final (:key, :value) = (await copy.listed()).entries
          .map((e) => (key: e.key, value: e.value))
          .single;
      expect(provider.blobPaths, {
        for (final part in BlobUpload.tryParse(value)!.partsOf(key))
          FileSyncProvider.partPath(part),
      });
    });
  });

  test("two engines or two calls do not upload a file twice", () async {
    final a = await device("a");
    final second = await beside(a);
    await addScore(a, "1", _bytes(100));
    provider.onBlobPut = (part) async {
      puts.add(part);
      if (puts.length == 1) expect(await second.transfers.run(), false);
    };
    expect(await Future.wait([a.transfers.run(), a.transfers.run()]), [
      true,
      true,
    ]);
    expect(puts.length, 4);
  });

  test("what is added during a run is transferred as well", () async {
    final a = await device("a");
    await addScore(a, "1", [1]);
    provider.onBlobPut = (part) async {
      puts.add(part);
      if (puts.length > 1) return;
      await addScore(a, "2", [2]);
      a.transfers.run().ignore();
    };
    await a.transfers.run();
    expect((await a.listed()).length, 2);
  });

  test("an upload stops if the file is no longer used and can go on", () async {
    final a = await device("a");
    final hash = await addScore(a, "1", _bytes(100));
    provider.onBlobPut = (part) async {
      puts.add(part);
      if (puts.length > 1) return;
      await a.run("DELETE FROM t_scores");
      await a.sync();
    };
    await a.syncAll();
    expect(puts.length, 1);
    expect(await a.listed(), isEmpty);

    await a.run("INSERT INTO t_scores(id, file) VALUES ('2', '$hash.pdf')");
    await a.syncAll();
    expect(puts.length, 4);
    expect(await a.listed(), hasLength(1));
  });

  for (final last in [2, 4]) {
    test("an upload is not listed if the workspace is replaced during part "
        "$last of 4", () async {
      final a = await device("a");
      final hash = await addScore(a, "1", _bytes(100));
      await a.sync();
      provider.onBlobPut = (part) async {
        puts.add(part);
        if (puts.length != last) return;
        provider.files.clear();
        provider.workspace = "other";
        await a.sync();
      };
      await a.transfers.run();
      expect(puts.length, last);
      expect(await a.listed(), isEmpty);

      await a.syncAll();
      final b = await device("b");
      await b.run("UPDATE _sync_state SET workspace = 'other'");
      await b.syncAll();
      expect(await b.held(), {hash});
    });
  }

  group("a full backend", () {
    test("gets the parts of a refused upload back", () async {
      final a = await device("a");
      final hash = await addScore(a, "1", _bytes(100));
      await a.sync();
      final before = provider.usedBytes;
      provider.quota = before + 70;
      for (var i = 0; i < 2; i++) {
        await expectLater(
          a.transfers.run(),
          throwsA(isA<StorageFullException>()),
        );
        expect(provider.usedBytes, before);
      }
      expect((await a.blob(hash))!.partsDone, 0);

      provider.quota = null;
      puts.clear();
      await a.transfers.run();
      expect(puts.length, 4);
    });

    test("does not stop downloads", () async {
      final a = await device("a");
      for (var i = 0; i < 3; i++) {
        await addScore(a, "$i", [i]);
      }
      final hash = _hash([1, 2, 3]);
      storePart(hash, "up", 0, [1, 2, 3]);
      await publishFile(hash, "up.1.raw");
      await a.sync();
      provider.quota = provider.usedBytes;
      provider.takeRequests();
      await expectLater(
        a.transfers.run(),
        throwsA(isA<StorageFullException>()),
      );
      expect(await a.held(), contains(hash));
      final refused = provider.takeRequests().where((r) => r.startsWith("put"));
      expect(refused.length, 1, reason: "the other uploads wait");
    });
  });

  group("a download", () {
    const good = [1, 2, 3];
    final hash = _hash(good);
    late _Device a;

    setUp(() async {
      a = await device("a");
      await publishFile(hash, "up.2.raw");
      storePart(hash, "up", 0, [1, 2]);
      await a.sync();
    });

    Future<int> attempts() async {
      provider.takeRequests();
      await a.transfers.run();
      return provider
          .takeRequests()
          .where((r) => r.startsWith("get blobs/") && r.endsWith(".0"))
          .length;
    }

    test("is retried with a growing delay", () async {
      expect(await attempts(), 1);
      expect(await attempts(), 0);
      wait(const Duration(minutes: 1));
      expect(await attempts(), 1);
      wait(const Duration(minutes: 9));
      expect(await attempts(), 1);
      wait(const Duration(minutes: 9));
      expect(await attempts(), 0);
      wait(const Duration(minutes: 1));
      expect(await attempts(), 1);

      storePart(hash, "up", 1, [3]);
      wait(const Duration(hours: 1));
      await a.transfers.run();
      expect(await a.files.file(hash).readAsBytes(), good);
      expect((await a.blob(hash))!.failedSince, isNull);
    });

    test("with the wrong content is never used", () async {
      storePart(hash, "up", 1, [4]);
      await a.transfers.run();
      expect(await a.held(), isEmpty);
      expect(await a.files.file(hash).exists(), false);
      expect((await a.blob(hash))!.failedSince, isNotNull);
    });

    test("that failed for a day makes a holder upload it again", () async {
      final b = await device("b");
      await addScore(b, "1", good);
      await b.syncAll();
      expect(puts, isEmpty, reason: "it is listed");

      await a.transfers.run();
      wait(const Duration(days: 1));
      await a.syncAll();
      expect(await a.listed(), hasLength(1));
      wait(const Duration(hours: 1));
      await a.syncAll();
      expect(await a.listed(), isEmpty);
      await b.syncAll();
      await a.syncAll();
      expect(puts.length, 1);
      expect(await a.held(), {hash});
    });

    test("that cannot be requested does not count as failed", () async {
      provider.onBlobGet = () => throw const TemporaryException();
      await expectLater(a.transfers.run(), throwsA(isA<TemporaryException>()));
      expect(await a.blob(hash), isNull);
      wait(const Duration(days: 2));
      await expectLater(a.transfers.run(), throwsA(isA<TemporaryException>()));
      expect(await a.listed(), hasLength(1));
    });

    test("waits for space, but uploads go on", () async {
      storePart(hash, "up", 1, [3]);
      await addScore(a, "1", [9]);
      freeBytes = 1000;
      await expectLater(
        a.transfers.run(),
        throwsA(
          isA<DeviceFullException>().having((e) => e.neededBytes, "bytes", 3),
        ),
      );
      expect(puts.length, 1);
      expect(await a.held(), isNot(contains(hash)));

      freeBytes = 1000 * 1000 * 1000;
      await a.transfers.run();
      expect(await a.held(), contains(hash));
    });
  });
}
