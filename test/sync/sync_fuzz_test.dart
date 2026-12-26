/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:sheetopia/data/repositories/sync/local_files.dart';
import 'package:sheetopia/data/repositories/sync/stored_rows.dart';
import 'package:sheetopia/data/repositories/sync/sync_account.dart';
import 'package:sheetopia/data/repositories/sync/sync_registry.dart';
import 'package:sheetopia/data/repositories/sync/sync_repository.dart';
import 'package:sheetopia/data/services/database/database.dart';
import 'package:sheetopia/data/services/sync/file_sync_provider.dart';
import 'package:sheetopia/data/services/sync/models/blob_upload.dart';
import 'package:sheetopia/data/services/sync/models/sync_row.dart';
import 'package:sheetopia/data/services/sync/sync_exception.dart';
import 'package:sheetopia/data/services/sync/sync_lock.dart';

import 'faulty_sync_provider.dart';
import 'sync_test_database.dart';
import 'sync_test_device.dart' show MemoryEncryptedStorage;

// Random histories on several devices with a faulty backend, then checks that
// nothing was lost and nothing is left over. Not covered yet: backups.
// A second engine on the same database shares the connection of the first.
//
//   flutter test test/sync/sync_fuzz_test.dart --dart-define=FUZZ_RUNS=500
//   flutter test test/sync/sync_fuzz_test.dart --dart-define=FUZZ_FIRST=1234 \
//     --dart-define=FUZZ_RUNS=1
const _first = int.fromEnvironment("FUZZ_FIRST");
const _runs = int.fromEnvironment("FUZZ_RUNS", defaultValue: 20);

const _steps = 230;
const _day = 24 * 60 * 60 * 1000;
const _maxFileBytes = 1500;
const _partBytes = 30;

SyncLimits _limits({required int retireDays}) => SyncLimits(
  maxFileBytes: _maxFileBytes,
  maxChangeFiles: 3,
  keepChangeFiles: 2,
  retireAfter: Duration(days: retireDays),
);

class _Kill implements Exception {
  const new();
}

/// Kills the app before a statement or a commit. An open transaction is rolled
/// back, so what is left is what a real kill leaves.
class _Killer extends QueryInterceptor {
  final _World _world;
  bool armed = false;

  new(this._world);

  void _step() {
    if (armed && _world.chance(0.002)) throw const _Kill();
  }

  @override
  Future<void> commitTransaction(TransactionExecutor inner) async {
    _step();
    await super.commitTransaction(inner);
  }

  @override
  Future<void> runBatched(QueryExecutor executor, BatchedStatements s) async {
    _step();
    await super.runBatched(executor, s);
  }

  @override
  Future<int> runInsert(QueryExecutor e, String s, List<Object?> args) async {
    _step();
    return super.runInsert(e, s, args);
  }

  @override
  Future<int> runUpdate(QueryExecutor e, String s, List<Object?> args) async {
    _step();
    return super.runUpdate(e, s, args);
  }

  @override
  Future<int> runDelete(QueryExecutor e, String s, List<Object?> args) async {
    _step();
    return super.runDelete(e, s, args);
  }

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor e,
    String s,
    List<Object?> args,
  ) async {
    _step();
    return super.runSelect(e, s, args);
  }
}

/// Merges in small chunks with a step between them.
class _SteppingRows extends StoredRows {
  final Future<void> Function() _step;

  new(super.db, super.registry, this._step);

  @override
  Future<void> merge(Iterable<SyncRow> rows) async {
    for (final chunk in rows.slices(7)) {
      await _step();
      await super.merge(chunk);
    }
  }
}

class _World {
  final Random random;
  final Directory directory;
  final Map<String, int> stats;

  /// credentials -> backend
  final Map<String, FaultySyncProvider> providers = {};

  late SyncLimits limits = _limits(retireDays: pick([2, 20, 90]));

  int now = 1000 * _day;
  int _ids = 0;

  new(int seed, this.directory, this.stats) : random = Random(seed);

  bool chance(double probability) => random.nextDouble() < probability;

  T pick<T>(List<T> values) => values[random.nextInt(values.length)];

  String newId() => "${++_ids}".padLeft(5, "0");

  File newFile() => File("${directory.path}/${newId()}.sqlite");

  void count(String event, [int n = 1]) =>
      stats[event] = (stats[event] ?? 0) + n;

  int get requests => providers.values.fold(0, (n, p) => n + p.requests);

  set onStep(Future<void> Function() step) {
    for (final provider in providers.values) {
      provider.onStep = step;
    }
  }
}

class _Device {
  final _World world;
  final String name;
  final MemoryEncryptedStorage storage = MemoryEncryptedStorage();
  SyncRegistry registry;

  /// How far the clock is off, and how coarse it is. With a coarse one, times
  /// are equal all the time.
  final int skew;
  final int coarse;

  final _Killer _killer;
  final String _lockPath;
  final Directory _folder;
  late Database db;
  late StoredRows rows;
  late LocalFiles files;
  late SyncAccount account;

  /// Whether passes, transfers or housekeeping run and not a sign-in.
  bool _syncing = false;

  /// The one with a transfer running and no pass next to it.
  SyncSession? _transferring;

  new(
    this.world,
    this.name, {
    required this.registry,
    required this.skew,
    required this.coarse,
  }) : _killer = _Killer(world),
       _lockPath = "${world.directory.path}/${world.newId()}.lock",
       _folder = Directory("${world.directory.path}/${world.newId()}");

  int now() => world.now ~/ coarse * coarse + skew;

  /// null if signed out
  FaultySyncProvider? get provider => world.providers[storage.credentials];

  Future<void> open([File? copy]) async {
    db = await openSyncTestDatabase(
      now,
      registry: registry,
      interceptor: _killer,
      copy: copy,
    );
    await restart();
  }

  Future<void> update() async {
    registry = testRegistry;
    await SyncRegistry.dropTriggers(db);
    await run("UPDATE t_scores SET rating = length(title)");
    await registry.createTriggers(db, now: "now_ms()");
    await restart();
  }

  /// A launch with a new engine, as after a kill.
  Future<void> restart() async {
    rows = _SteppingRows(db, registry, step);
    files = LocalFiles(db, _folder);
    await rows.start();
    await files.start();
    account = await _newEngine();
  }

  Future<void> copyFilesFrom(_Device other) async {
    await _folder.create();
    await for (final file in other._folder.list()) {
      if (file is! File) continue;
      await file.copy("${_folder.path}/${file.uri.pathSegments.last}");
    }
  }

  /// A phone that was restored without its files.
  Future<void> loseFiles() async {
    await _folder.delete(recursive: true);
    await restart();
  }

  /// Without faults.
  Future<void> syncAll({bool launch = false}) async {
    final session = account.session!;
    await session.repository.sync(launch: launch);
    await session.transfers.run();
    await session.housekeeping.run();
    await session.repository.sync();
  }

  /// A new engine next to the ones that are already there.
  Future<SyncAccount> _newEngine() async {
    final account = SyncAccount(
      db: db,
      registry: registry,
      storedRows: rows,
      localFiles: files,
      lock: SyncLock(_lockPath),
      encryptedStorage: storage,
      openProvider: (credentials) => world.providers[credentials]!,
      now: () => DateTime.fromMillisecondsSinceEpoch(now(), isUtc: true),
      limits: world.limits,
      maxPartBytes: _partBytes,
    );
    await _start(account);
    return account;
  }

  /// An interrupted sign-in can fail again. The app then tries it later.
  Future<void> _start(SyncAccount account) async {
    try {
      await account.start();
    } on TemporaryException {
      world.count("interrupted sign-ins that failed again");
    }
  }

  Future<void> run(String sql, [List<Object?> args = const []]) =>
      db.customStatement(sql, args);

  Future<List<Object?>> column(String sql) async => [
    for (final row in await db.customSelect(sql).get()) row.data.values.first,
  ];

  Future<SyncStateTableData> state() =>
      db.select(db.syncStateTable).getSingle();

  Future<Set<String>> usedFiles() async => {
    for (final row in await db.select(db.syncRowsTable).get()) ...row.files,
  };

  /// Also checks that the files marked as held are those in the folder.
  Future<Set<String>> heldFiles() async {
    final marked = {
      for (final blob in await db.select(db.localBlobsTable).get())
        if (blob.held) blob.hash,
    };
    final inFolder = <String>{};
    await for (final file in _folder.list()) {
      if (file is! File) continue;
      final hash = file.uri.pathSegments.last;
      final bytes = await file.readAsBytes();
      expect(sha256.convert(bytes).toString(), hash, reason: name);
      inFolder.add(hash);
    }
    expect(marked, inFolder, reason: name);
    return marked;
  }

  Future<File> snapshot() async {
    final file = world.newFile();
    await run("VACUUM INTO ?", [file.path]);
    return file;
  }

  /// Between two steps of a pass, outside of any transaction.
  Future<void> step() async {
    if (!_killer.armed) return;
    if (world.chance(0.02)) throw const _Kill();
    if (world.chance(0.15)) {
      _killer.armed = false;
      await edit();
      _killer.armed = true;
      world.count("edits during a pass");
    }
    if (_syncing && world.chance(0.05)) {
      _killer.armed = false;
      final requests = world.requests;
      final second = (await _newEngine()).session!;
      expect(await second.repository.sync(launch: true), false, reason: name);
      expect(await second.transfers.run(), false, reason: name);
      expect(await second.housekeeping.run(), false, reason: name);
      expect(world.requests, requests, reason: name);
      await edit();
      _killer.armed = true;
      world.count("second engines during a pass");
    }
    if (_transferring case final session? when world.chance(0.3)) {
      _transferring = null;
      try {
        await session.repository.sync();
        world.count("passes during a transfer");
        if (world.chance(0.3)) await session.housekeeping.run();
      } on SyncException {
        // would not reach the transfer in the app either
      }
      _transferring = session;
    }
  }

  /// The app is open for a while.
  Future<void> session() async {
    if (account.session == null) await _start(account);
    // The engine from before can still be there and goes on later.
    final engine = world.chance(0.2) ? await _newEngine() : account;
    final session = engine.session;
    if (session == null) return; // signed out

    await _withFaults(() async {
      _syncing = true;
      final launch = world.chance(0.1);
      expect(await session.repository.sync(launch: launch), true, reason: name);
      _transferring = session;
      expect(await session.transfers.run(), true, reason: name);
      _transferring = null;
      if (world.chance(0.5)) {
        final before = await heldFiles();
        final peers = await _peerCount();
        expect(await session.housekeeping.run(), true, reason: name);
        world.count("housekeeping");
        world.count("devices retired", max(0, peers - await _peerCount()));
        final dropped = before.difference(await heldFiles());
        world.count("local files dropped", dropped.length);
        expect(
          dropped.intersection(await usedFiles()),
          isEmpty,
          reason: "$name: dropped a file in use",
        );
      }
      expect(await session.repository.sync(), true, reason: name);
      world.count("sessions without errors");
    });
  }

  Future<int> _peerCount() async =>
      (await db.select(db.syncPeersTable).get()).length;

  Future<void> signInOrOut() async {
    if (world.chance(0.2)) account = await _newEngine();
    await _withFaults(() async {
      if (world.chance(0.15)) {
        await account.deleteLocalData();
        world.count("local data deleted");
      } else if (account.session != null && world.chance(0.6)) {
        await account.signOut();
        world.count("signed out");
      } else {
        await account.signIn(world.pick(world.providers.keys.toList()));
        world.count("signed in");
      }
    });
  }

  Future<void> _withFaults(Future<void> Function() work) async {
    var killed = false;
    world.onStep = step;
    _killer.armed = true;
    try {
      await work();
    } on _Kill {
      world.count("kills");
      killed = true;
    } on StorageFullException {
      world.count("storage full");
    } on TemporaryException {
      world.count("failed requests");
    } finally {
      _killer.armed = false;
      _syncing = false;
      _transferring = null;
      world.onStep = () async {};
    }
    if (killed) {
      final device = (await state()).device;
      if (world.chance(0.1) && await provider?.damageHead(device) == true) {
        world.count("heads damaged");
      }
      await restart();
    } else {
      await rows.capture();
    }
    await expectAppShowsStoredRows(db, registry, reason: name);
    await heldFiles();
  }

  /// One ordinary app action.
  Future<void> edit() async {
    world.count("edits");
    final id = world.newId();

    Future<Object?> pick(String table) async {
      final ids = await column("SELECT id FROM $table ORDER BY id");
      return ids.isEmpty ? null : world.pick(ids);
    }

    String text() =>
        world.pick(["", 'ä "quoted" \\ ', "1", "null ", "two\nlines \u2028 "]) +
        world.newId();

    /// Writes a row that uses a new file.
    Future<void> import(String sql, List<Object?> Function(String) args) async {
      final source = File("${world.directory.path}/import.pdf");
      await source.writeAsBytes([
        ...List.filled(world.random.nextInt(3) * _partBytes, 0),
        world.random.nextInt(25),
      ]);
      await files.import(
        source,
        extension: ".pdf",
        write: (file) => run(sql, args(file)),
      );
      world.count("imports");
    }

    final score = await pick("t_scores");
    final category = await pick("t_categories");
    final exercise = await pick("t_exercises");
    final knowsNew = registry["t_bookmarks"] != null;

    switch (world.random.nextInt(19)) {
      case 0:
        await run("INSERT INTO t_categories VALUES (?)", [id]);
      case 1:
        await run("INSERT INTO t_exercises VALUES (?)", [id]);
      case 2 || 3:
        final owner = world.chance(0.3) ? exercise : null;
        await import(
          "INSERT INTO t_scores(id, title, category, owner, file) "
          "VALUES (?, ?, ?, ?, ?)",
          (file) => [id, text(), category, owner, file],
        );
      case 4 || 5 || 6:
        await run("UPDATE t_scores SET title = ? WHERE id = ?", [
          text(),
          score,
        ]);
      case 7:
        await run("UPDATE t_scores SET pinned = 1 - pinned WHERE id = ?", [
          score,
        ]);
      case 8:
        await run("UPDATE t_scores SET category = ? WHERE id = ?", [
          world.chance(0.8) ? category : null,
          score,
        ]);
      case 9:
        await run("UPDATE t_scores SET owner = ? WHERE id = ?", [
          world.chance(0.5) ? exercise : null,
          score,
        ]);
      case 10:
        await run("UPDATE t_scores SET opened = ? WHERE id = ?", [name, score]);
      case 11:
        await run("DELETE FROM t_categories WHERE id = ?", [category]);
      case 12:
        await run("DELETE FROM t_exercises WHERE id = ?", [exercise]);
      case 13:
        await run("DELETE FROM t_scores WHERE id = ?", [score]);
      case 14:
        final table = world.pick(["t_categories", "t_exercises", "t_scores"]);
        final gone = await column(
          "SELECT pk FROM _sync_rows WHERE tbl = '$table' "
          "AND json_extract(state, '\$.live') IS NULL "
          "AND pk NOT IN (SELECT id FROM $table) ORDER BY pk",
        );
        if (gone.isEmpty) return;
        await run("INSERT INTO $table(id) VALUES (?)", [world.pick(gone)]);
        world.count("rows brought back");
      case 18:
        await import(
          "UPDATE t_scores SET file = ? WHERE id = ?",
          (file) => [file, score],
        );
      case 15 when knowsNew:
        await run("UPDATE t_scores SET rating = ? WHERE id = ?", [
          world.pick([null, 0.1, 1.0, 3.25, 7]),
          score,
        ]);
      case 16 when knowsNew && score != null:
        await run(
          "INSERT INTO t_bookmarks VALUES (?, ?, ?) "
          "ON CONFLICT DO UPDATE SET label = excluded.label",
          [score, world.random.nextInt(3), text()],
        );
      case 17 when knowsNew:
        await run(
          world.chance(0.5)
              ? "DELETE FROM t_bookmarks WHERE score = ?"
              : "UPDATE OR IGNORE t_bookmarks SET page = page + 1 "
                    "WHERE score = ?",
          [score],
        );
    }
  }
}

Future<void> _runHistory(
  int seed,
  Directory parent,
  Map<String, int> stats,
) async {
  final directory = await Directory("${parent.path}/$seed").create();
  final world = _World(seed, directory, stats);
  for (final credentials in ["p1", "p2"]) {
    world.providers[credentials] = FaultySyncProvider(
      world.random,
      () => world.now,
      stats,
      maxFileBytes: _maxFileBytes,
    )..workspace = world.newId();
  }
  final coarse = seed % 3 == 0 ? _day ~/ 2 : 1;

  _Device device(String name, {required SyncRegistry registry, int? skew}) =>
      _Device(
        world,
        name,
        registry: registry,
        skew: skew ?? world.pick([0, 0, 0, -300000, _day, -2 * _day]),
        coarse: coarse,
      );

  final devices = <_Device>[];
  final count = 2 + world.random.nextInt(3);
  for (var i = 0; i < count; i++) {
    final d = device(
      "D$i",
      registry: i == 0 && seed.isOdd ? oldTestRegistry : testRegistry,
    );
    await d.open();
    d.storage.values[SyncAccount.credentialsKey] = "p1";
    await d.restart();
    devices.add(d);
  }
  addTearDown(() async {
    for (final d in devices) {
      await d.db.close();
    }
  });

  final snapshots = <(_Device, File)>[];
  for (var i = 0; i < _steps; i++) {
    world.now += world.chance(0.97)
        ? world.pick([1, 1, 5, 30, 1000, 60000, _day ~/ 2, _day])
        : 40 * _day;
    for (final provider in world.providers.values) {
      provider.full = world.chance(provider.full ? 0.7 : 0.02);
      if (world.chance(0.02) && provider.loseBlobPart()) {
        world.count("parts lost by the backend");
      }
    }
    final d = world.pick(devices);
    final action = world.random.nextDouble();

    if (action < 0.52) {
      final edits = 1 + world.random.nextInt(4);
      for (var j = 0; j < edits; j++) {
        await d.edit();
      }
    } else if (action < 0.89) {
      await d.session();
    } else if (action < 0.92) {
      await d.signInOrOut();
    } else if (action < 0.94) {
      snapshots.add((d, await d.snapshot()));
    } else if (action < 0.955) {
      // the database is replaced by an older copy of itself
      if (snapshots.isEmpty) continue;
      final (old, file) = world.pick(snapshots);
      if (!devices.contains(old)) continue;
      await old.db.close();
      await old.open(await file.copy(world.newFile().path));
      world.count("old databases restored");
    } else if (action < 0.97) {
      // a copied installation, both stay in use
      if (devices.length >= 6) continue;
      final copy = device("C$i", registry: d.registry, skew: d.skew);
      copy.storage.values.addAll(d.storage.values);
      await copy.copyFilesFrom(d);
      await copy.open(await d.snapshot());
      await copy.run("UPDATE t_scores SET opened = NULL");
      devices.add(copy);
      world.count("installations copied");
    } else if (action < 0.975) {
      await d.loseFiles();
      world.count("folders lost");
    } else if (action < 0.985) {
      if (devices.length <= 2) continue;
      devices.remove(d);
      final id = (await d.state()).device;
      if (world.chance(0.3) && await d.provider?.damageHead(id) == true) {
        world.count("heads damaged");
      }
      await d.db.close();
      world.count("devices lost");
    } else if (action < 0.99) {
      final provider = world.pick(world.providers.values.toList());
      provider.replaceWorkspace(world.newId());
      world.count("workspaces replaced");
    } else if (d.registry == oldTestRegistry) {
      await d.update();
      await expectAppShowsStoredRows(d.db, d.registry, reason: d.name);
      world.count("app updates");
    }
  }

  // calm down: no more faults, everyone in one workspace
  for (final provider in world.providers.values) {
    provider.faults = provider.full = false;
  }
  world.limits = _limits(retireDays: 90);
  final provider = world.providers["p1"]!;
  for (final d in devices) {
    await d.restart();
    if (d.provider != provider) await d.account.signIn("p1");
  }
  await _settleAndCheck(world, provider, devices);
  final old = devices.where((d) => d.registry == oldTestRegistry).toList();
  if (old.isEmpty) return;
  for (final d in old) {
    await d.update();
    world.count("app updates");
  }
  await _settleAndCheck(world, provider, devices);
}

/// A few months of regular use without faults. Afterwards every device has to
/// have everything and nothing may be left over.
Future<void> _settleAndCheck(
  _World world,
  FaultySyncProvider provider,
  List<_Device> devices,
) async {
  for (var round = 0; round < 18; round++) {
    if (round < 16) {
      // the monthly jobs are due as well after the long ones
      world.now += (const {2, 9, 13}.contains(round) ? 45 : 5) * _day;
    }
    for (final d in devices) {
      await d.syncAll(launch: round < 16);
    }
  }

  final expected = {
    for (final MapEntry(key: (table, key), value: row)
        in provider.published.entries)
      "$table $key": jsonEncode(row),
  };
  final heldAnywhere = {for (final d in devices) ...await d.heldFiles()};
  for (final d in devices) {
    final reason = "${d.name} at the end";
    await expectAppShowsStoredRows(d.db, d.registry, reason: reason);
    final stored = {
      for (final row in await d.db.select(d.db.syncRowsTable).get())
        "${row.tbl} ${row.pk}": row.state,
    };
    expect(stored, expected, reason: reason);
    expect(
      await d.column("SELECT opened FROM t_scores WHERE opened IS NOT NULL"),
      everyElement(d.name),
      reason: "$reason: a local column travelled",
    );

    final state = await d.state();
    expect(state.published, state.seq, reason: reason);
    expect(await provider.listFiles(state.device!), {
      for (final file in state.files) file.name,
      for (final copy in state.archive) ...copy.files,
    }, reason: "$reason: own folder and head differ");

    final used = await d.usedFiles();
    final held = await d.heldFiles();
    final listed = {
      for (final row in await d.db.select(d.db.blobRegistryTable).get())
        row.hash: BlobUpload.tryParse(row.upload)!,
    };
    for (final hash in used) {
      if (!heldAnywhere.contains(hash)) {
        world.count("files lost with their only holder");
        continue;
      }
      expect(held, contains(hash), reason: "$reason: not downloaded");
      expect(listed, contains(hash), reason: "$reason: not listed");
    }
    expect(
      used,
      containsAll(listed.keys),
      reason: "$reason: unused but listed",
    );
    expect(used, containsAll(held), reason: "$reason: unused but held");
    expect(provider.blobPaths, {
      for (final MapEntry(key: hash, value: upload) in listed.entries)
        for (final part in upload.partsOf(hash))
          FileSyncProvider.partPath(part),
    }, reason: "$reason: backend and upload list differ");

    final requests = provider.requests;
    await d.syncAll();
    expect(provider.requests, requests + 2, reason: "$reason: not idle");
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  final stats = <String, int>{};
  late Directory directory;

  setUpAll(loadTestRegistries);
  setUpAll(
    () async => directory = await Directory.systemTemp.createTemp("sync_fuzz"),
  );
  tearDownAll(() async {
    await directory.delete(recursive: true);
    // ignore: avoid_print
    print(stats);
  });

  for (var seed = _first; seed < _first + _runs; seed++) {
    test("history $seed", () => _runHistory(seed, directory, stats));
  }
}
