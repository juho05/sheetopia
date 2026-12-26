/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sheetopia/data/repositories/encrypted_storage/encrypted_storage.dart';
import 'package:sheetopia/data/repositories/sync/housekeeping.dart';
import 'package:sheetopia/data/repositories/sync/local_files.dart';
import 'package:sheetopia/data/repositories/sync/stored_rows.dart';
import 'package:sheetopia/data/repositories/sync/sync_account.dart';
import 'package:sheetopia/data/repositories/sync/sync_repository.dart';
import 'package:sheetopia/data/services/database/database.dart';
import 'package:sheetopia/data/services/sync/sync_lock.dart';

import 'memory_sync_provider.dart';
import 'sync_test_database.dart';

const testPartBytes = 30;

class MemoryEncryptedStorage implements EncryptedStorage {
  final Map<String, String> values = {};

  /// Runs after a write or delete.
  Future<void> Function() onChanged = () async {};

  String? get credentials => values[SyncAccount.credentialsKey];

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
    await onChanged();
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
    await onChanged();
  }
}

/// Several devices, backends that are named by their credentials, and one clock.
class SyncTestWorld {
  final Directory directory;
  final Map<String, MemorySyncProvider> providers = {};
  DateTime now = DateTime.utc(2026);
  int _ids = 0;

  new _(this.directory);

  static Future<SyncTestWorld> create() async {
    final directory = await Directory.systemTemp.createTemp("sync_world");
    addTearDown(() => directory.delete(recursive: true));
    return SyncTestWorld._(directory);
  }

  /// Without a workspace, like a folder that was never used.
  MemorySyncProvider addProvider(String credentials) =>
      providers[credentials] = MemorySyncProvider()..workspace = null;

  void wait(Duration duration) => now = now.add(duration);

  String newPath() => "${directory.path}/${++_ids}";

  /// Starts signed out. [copy] is a file written by `VACUUM INTO`.
  Future<SyncTestDevice> device({File? copy}) async {
    final db = await openSyncTestDatabase(
      () => now.millisecondsSinceEpoch,
      copy: copy,
    );
    addTearDown(db.close);
    return SyncTestDevice.start(
      this,
      db,
      Directory(newPath()),
      newPath(),
      MemoryEncryptedStorage(),
    );
  }
}

class SyncTestDevice {
  final SyncTestWorld world;
  final Database db;
  final Directory folder;
  final String lockPath;
  final MemoryEncryptedStorage storage;
  final StoredRows rows;
  final LocalFiles files;
  late final SyncAccount account = SyncAccount(
    db: db,
    registry: testRegistry,
    storedRows: rows,
    localFiles: files,
    lock: SyncLock(lockPath),
    encryptedStorage: storage,
    openProvider: (credentials) =>
        world.providers[credentials]!..closed = false,
    now: () => world.now,
    maxPartBytes: testPartBytes,
  );

  new _(this.world, this.db, this.folder, this.lockPath, this.storage)
    : rows = StoredRows(db, testRegistry),
      files = LocalFiles(db, folder);

  static Future<SyncTestDevice> start(
    SyncTestWorld world,
    Database db,
    Directory folder,
    String lockPath,
    MemoryEncryptedStorage storage,
  ) async {
    final d = SyncTestDevice._(world, db, folder, lockPath, storage);
    await d.rows.start();
    await d.files.start();
    await d.account.start();
    return d;
  }

  /// Another engine on the same database, or the only one after a kill.
  Future<SyncTestDevice> beside() =>
      start(world, db, folder, lockPath, storage);

  SyncRepository get repository => account.session!.repository;

  Housekeeping get housekeeping => account.session!.housekeeping;

  Future<bool> sync({bool launch = false}) => repository.sync(launch: launch);

  /// Everything the app does while it is open for a while.
  Future<void> syncAll() async {
    await sync();
    await account.session!.transfers.run();
    await sync();
    await housekeeping.run();
    await sync();
  }

  Future<void> run(String sql, [List<Object?> args = const []]) =>
      db.customStatement(sql, args);

  Future<List<Object?>> column(String sql) async => [
    for (final row in await db.customSelect(sql).get()) row.data.values.first,
  ];

  Future<List<Object?>> scores() =>
      column("SELECT id FROM t_scores ORDER BY id");

  /// Everything in the app tables except local columns.
  Future<Map<String, List<Object?>>> library() async => {
    for (final table in testRegistry.tables)
      if (table.name != "blob_registry")
        table.name: await column(
          "SELECT json_array(${[...table.keys, ...table.columns.keys].join(", ")}) "
          "FROM ${table.name} ORDER BY 1",
        ),
  };

  Future<SyncStateTableData> state() =>
      db.select(db.syncStateTable).getSingle();

  /// All columns, can be compared.
  Future<Map<String, Object?>> rawState() async =>
      (await db.customSelect("SELECT * FROM _sync_state").getSingle()).data;

  /// hash -> upload
  Future<Map<String, String>> listed() async => {
    for (final row in await db.select(db.blobRegistryTable).get())
      row.hash: row.upload,
  };

  /// Also checks that the files marked as held are those in the folder.
  Future<Set<String>> held() async {
    final held = {
      for (final blob in await db.select(db.localBlobsTable).get())
        if (blob.held) blob.hash,
    };
    final inFolder = {
      await for (final entry in folder.list())
        if (entry is File) entry.uri.pathSegments.last,
    };
    expect(held, inFolder);
    return held;
  }

  Future<File> newSource(List<int> bytes) =>
      File("${world.newPath()}.pdf").writeAsBytes(bytes);

  /// Returns the hash.
  Future<String> addScore(String id, List<int> bytes) async {
    final reference = await files.import(
      await newSource(bytes),
      extension: ".pdf",
      write: (reference) =>
          run("INSERT INTO t_scores(id, file) VALUES (?, ?)", [id, reference]),
    );
    return LocalFiles.hashOf(reference);
  }

  Future<File> snapshot() async {
    final file = File(world.newPath());
    await run("VACUUM INTO ?", [file.path]);
    return file;
  }
}

String hashOfBytes(List<int> bytes) => sha256.convert(bytes).toString();
