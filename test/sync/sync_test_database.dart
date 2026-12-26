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
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sheetopia/data/repositories/sync/sync_registry.dart';
import 'package:sheetopia/data/services/database/database.dart';
import 'package:sheetopia/data/services/sync/models/stored_row.dart';

/// Children first on purpose.
const testTables = [
  SyncTable("t_bookmarks", synced: {"score", "page", "label"}),
  _uploadList,
  SyncTable(
    "t_scores",
    synced: {"id", "title", "category", "owner", "file", "rating", "pinned"},
    local: {"opened"},
  ),
  SyncTable("t_exercises", synced: {"id"}),
  SyncTable("t_categories", synced: {"id"}),
];

const _uploadList = SyncTable(
  "blob_registry",
  synced: {"hash", "size", "upload"},
);

late final SyncRegistry testRegistry;

/// An older app version that knows neither ratings nor bookmarks. The column
/// exists here, but a local one is ignored just the same.
late final SyncRegistry oldTestRegistry;

/// For setUpAll.
Future<void> loadTestRegistries() async {
  final db = Database(NativeDatabase.memory());
  await _createTables(db);
  testRegistry = await SyncRegistry.load(db, testTables);
  oldTestRegistry = await SyncRegistry.load(db, const [
    SyncTable("t_categories", synced: {"id"}),
    SyncTable("t_exercises", synced: {"id"}),
    SyncTable(
      "t_scores",
      synced: {"id", "title", "category", "owner", "file", "pinned"},
      local: {"opened", "rating"},
    ),
    _uploadList,
  ]);
  await db.close();
}

DatabaseSetup _setup(int Function() now) => (raw) {
  raw.createFunction(
    functionName: "now_ms",
    directOnly: false, // otherwise not allowed in triggers
    function: (_) => now(),
  );
  raw.execute("PRAGMA synchronous = OFF");
};

/// The app's database with the test tables and the triggers of [registry], which
/// take the time from [now]. [copy] is a file written by `VACUUM INTO`.
Future<Database> openSyncTestDatabase(
  int Function() now, {
  SyncRegistry? registry,
  QueryInterceptor? interceptor,
  File? copy,
}) async {
  QueryExecutor executor = copy == null
      ? NativeDatabase.memory(setup: _setup(now))
      : NativeDatabase(copy, setup: _setup(now));
  if (interceptor != null) executor = executor.interceptWith(interceptor);
  final db = Database(executor);
  registry ??= testRegistry;
  if (copy != null) {
    await registry.createTriggers(db, now: "now_ms()");
    return db;
  }

  await _createTables(db);
  await registry.createTriggers(db, now: "now_ms()");
  return db;
}

Future<void> _createTables(Database db) async {
  await db.customStatement("CREATE TABLE t_categories(id TEXT PRIMARY KEY)");
  await db.customStatement("CREATE TABLE t_exercises(id TEXT PRIMARY KEY)");
  await db.customStatement(
    "CREATE TABLE t_scores(id TEXT PRIMARY KEY, title TEXT, category TEXT "
    "REFERENCES t_categories(id) ON DELETE SET NULL "
    "DEFERRABLE INITIALLY DEFERRED, owner TEXT REFERENCES t_exercises(id) "
    "ON DELETE CASCADE DEFERRABLE INITIALLY DEFERRED, file TEXT, rating REAL, "
    "pinned INTEGER NOT NULL DEFAULT 0, opened TEXT)",
  );
  await db.customStatement(
    "CREATE TABLE t_bookmarks(score TEXT REFERENCES t_scores(id) "
    "ON DELETE CASCADE DEFERRABLE INITIALLY DEFERRED, "
    "page INTEGER, label TEXT, PRIMARY KEY(score, page))",
  );
}

/// Checks that the app tables show exactly what the stored rows say.
Future<void> expectAppShowsStoredRows(
  Database db,
  SyncRegistry registry, {
  String? reason,
}) async {
  final stored = <String, Map<String, SyncRowsTableData>>{};
  for (final row in await db.select(db.syncRowsTable).get()) {
    (stored[row.tbl] ??= {})[row.pk] = row;
    final state = StoredRow.fromJson(
      jsonDecode(row.state) as Map<String, Object?>,
    );
    expect(row.files, state.fileHashes, reason: reason);
  }

  final shownIds = <String, Set<Object?>>{};
  for (final table in registry.tables) {
    final columns = [...table.keys, ...table.columns.keys];
    final expected = <String, List<Object?>>{};
    for (final MapEntry(:key, value: row)
        in (stored[table.name] ?? const {}).entries) {
      final state = StoredRow.fromJson(
        jsonDecode(row.state) as Map<String, Object?>,
      );
      final keys = table.keys.length == 1 ? [key] : jsonDecode(key) as List;
      final values = {
        for (final (i, column) in table.keys.indexed) column: keys[i],
        for (final MapEntry(key: column, :value) in table.columns.entries)
          column: state.cells.containsKey(column)
              ? state.cells[column]!.value
              : value,
      };
      var complete = true;
      var shown = state.exists;
      for (final MapEntry(key: column, value: reference)
          in table.references.entries) {
        final target = values[column];
        if (target == null || shownIds[reference.table]!.contains(target)) {
          continue;
        }
        complete = false;
        if (reference.onDelete == OnDelete.cascade) {
          shown = false;
        } else {
          values[column] = null;
        }
      }
      expect(
        row.incomplete,
        state.exists && !complete,
        reason: "$reason: incomplete of ${table.name} $key",
      );
      if (shown) expected[jsonEncode(keys)] = values.values.toList();
    }

    final rows = await db
        .customSelect('SELECT ${columns.join(", ")} FROM ${table.name}')
        .get();
    final actual = {
      for (final row in rows.map((row) => row.data.values.toList()))
        jsonEncode(row.sublist(0, table.keys.length)): row,
    };
    expect(actual, expected, reason: "$reason: ${table.name}");
    shownIds[table.name] = {for (final row in rows) row.data.values.first};
  }

  expect(await db.select(db.syncDirtyTable).get(), isEmpty, reason: reason);
  expect(
    await db.customSelect("PRAGMA foreign_key_check").get(),
    isEmpty,
    reason: reason,
  );
}
