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
import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:sheetopia/data/repositories/sync/stored_rows.dart';
import 'package:sheetopia/data/repositories/sync/sync_registry.dart';
import 'package:sheetopia/data/repositories/sync/sync_repository.dart';
import 'package:sheetopia/data/services/database/database.dart';
import 'package:sheetopia/data/services/sync/models/sync_row.dart';
import 'package:sheetopia/data/services/sync/sync_exception.dart';
import 'package:sheetopia/data/services/sync/sync_lock.dart';

import 'faulty_sync_provider.dart';
import 'sync_test_database.dart';

// Random histories on several devices with a faulty backend, then checks that
// nothing was lost. Not covered yet: files, housekeeping and signing in and out.
// A second engine on the same database shares the connection of the first.
//
//   flutter test test/sync/sync_fuzz_test.dart --dart-define=FUZZ_RUNS=500
//   flutter test test/sync/sync_fuzz_test.dart --dart-define=FUZZ_FIRST=1234 \
//     --dart-define=FUZZ_RUNS=1
const _first = int.fromEnvironment("FUZZ_FIRST");
const _runs = int.fromEnvironment("FUZZ_RUNS", defaultValue: 20);

const _steps = 230;
const _day = 24 * 60 * 60 * 1000;
const _limits = SyncLimits(
  maxFileBytes: 1500,
  maxChangeFiles: 3,
  keepChangeFiles: 2,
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

  int now = 1000 * _day;
  int _ids = 0;

  new(int seed, this.directory, this.stats) : random = Random(seed);

  bool chance(double probability) => random.nextDouble() < probability;

  T pick<T>(List<T> values) => values[random.nextInt(values.length)];

  String newId() => "${++_ids}".padLeft(5, "0");

  File newFile() => File("${directory.path}/${newId()}.sqlite");

  void count(String event) => stats[event] = (stats[event] ?? 0) + 1;
}

class _Device {
  final _World world;
  final FaultySyncProvider provider;
  final String name;
  SyncRegistry registry;

  /// How far the clock is off, and how coarse it is. With a coarse one, times
  /// are equal all the time.
  final int skew;
  final int coarse;

  final _Killer _killer;
  final String _lockPath;
  late Database db;
  late StoredRows rows;
  late SyncRepository repository;

  new(
    this.world,
    this.provider,
    this.name, {
    required this.registry,
    required this.skew,
    required this.coarse,
  }) : _killer = _Killer(world),
       _lockPath = "${world.directory.path}/${world.newId()}.lock";

  int now() => world.now ~/ coarse * coarse + skew;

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
    repository = _engine();
    await rows.start();
  }

  /// A new engine next to the ones that are already there.
  SyncRepository _engine() => SyncRepository(
    provider: provider,
    db: db,
    registry: registry,
    storedRows: rows,
    lock: SyncLock(_lockPath),
    now: () => DateTime.fromMillisecondsSinceEpoch(now(), isUtc: true),
    limits: _limits,
  );

  Future<void> run(String sql, [List<Object?> args = const []]) =>
      db.customStatement(sql, args);

  Future<List<Object?>> column(String sql) async => [
    for (final row in await db.customSelect(sql).get()) row.data.values.first,
  ];

  Future<SyncStateTableData> state() =>
      db.select(db.syncStateTable).getSingle();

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
    if (world.chance(0.05)) {
      _killer.armed = false;
      final requests = provider.requests;
      expect(await _engine().sync(launch: true), false, reason: name);
      expect(provider.requests, requests, reason: name);
      await edit();
      _killer.armed = true;
      world.count("second engines during a pass");
    }
  }

  /// The app is open for a while.
  Future<void> session() async {
    var killed = false;
    // The engine from before can still be there and goes on later.
    final engine = world.chance(0.2) ? _engine() : repository;
    provider.onStep = step;
    _killer.armed = true;
    try {
      expect(await engine.sync(launch: world.chance(0.1)), true, reason: name);
      expect(await engine.sync(), true, reason: name);
      world.count("sessions without errors");
    } on _Kill {
      world.count("kills");
      killed = true;
    } on StorageFullException {
      world.count("storage full");
    } on TemporaryException {
      world.count("failed requests");
    } finally {
      _killer.armed = false;
      provider.onStep = () async {};
    }
    killed ? await restart() : await rows.capture();
    await expectAppShowsStoredRows(db, registry, reason: name);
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
    String file() => "${world.random.nextInt(25)}.pdf";

    final score = await pick("t_scores");
    final category = await pick("t_categories");
    final exercise = await pick("t_exercises");
    final knowsNew = registry["t_bookmarks"] != null;

    switch (world.random.nextInt(18)) {
      case 0:
        await run("INSERT INTO t_categories VALUES (?)", [id]);
      case 1:
        await run("INSERT INTO t_exercises VALUES (?)", [id]);
      case 2 || 3:
        await run(
          "INSERT INTO t_scores(id, title, category, owner, file) "
          "VALUES (?, ?, ?, ?, ?)",
          [id, text(), category, world.chance(0.3) ? exercise : null, file()],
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
  final provider = FaultySyncProvider(
    world.random,
    () => world.now,
    stats,
    maxFileBytes: _limits.maxFileBytes,
  );
  final coarse = seed % 3 == 0 ? _day ~/ 2 : 1;

  _Device device(String name, {required SyncRegistry registry, int? skew}) =>
      _Device(
        world,
        provider,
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
    await d.db
        .update(d.db.syncStateTable)
        .write(
          SyncStateTableCompanion(
            workspace: Value(provider.workspace),
            device: Value(d.db.newId()),
          ),
        );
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
    provider.full = world.chance(provider.full ? 0.7 : 0.02);
    final d = world.pick(devices);
    final action = world.random.nextDouble();

    if (action < 0.52) {
      final edits = 1 + world.random.nextInt(4);
      for (var j = 0; j < edits; j++) {
        await d.edit();
      }
    } else if (action < 0.92) {
      await d.session();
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
      await copy.open(await d.snapshot());
      await copy.run("UPDATE t_scores SET opened = NULL");
      devices.add(copy);
      world.count("installations copied");
    } else if (action < 0.985) {
      if (devices.length <= 2) continue;
      devices.remove(d);
      await d.db.close();
      world.count("devices lost");
    } else if (action < 0.99) {
      provider.replaceWorkspace(world.newId());
      world.count("workspaces replaced");
    } else if (d.registry == oldTestRegistry) {
      await d.update();
      await expectAppShowsStoredRows(d.db, d.registry, reason: d.name);
      world.count("app updates");
    }
  }

  provider.faults = provider.full = false;
  await _settleAndCheck(world, provider, devices);
  final old = devices.where((d) => d.registry == oldTestRegistry).toList();
  if (old.isEmpty) return;
  for (final d in old) {
    await d.update();
    world.count("app updates");
  }
  await _settleAndCheck(world, provider, devices);
}

/// A while of regular use without faults. Afterwards every device has to have
/// everything.
Future<void> _settleAndCheck(
  _World world,
  FaultySyncProvider provider,
  List<_Device> devices,
) async {
  for (var round = 0; round < 6; round++) {
    if (round < 4) world.now += 5 * _day;
    for (final d in devices) {
      await d.repository.sync(launch: round < 4);
    }
  }

  final expected = {
    for (final MapEntry(key: (table, key), value: row)
        in provider.published.entries)
      "$table $key": jsonEncode(row),
  };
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

    final requests = provider.requests;
    await d.repository.sync();
    expect(provider.requests, requests + 1, reason: "$reason: not idle");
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
