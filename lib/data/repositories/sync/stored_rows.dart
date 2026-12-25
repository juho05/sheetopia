/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:convert';

import 'package:collection/collection.dart';
import 'package:drift/drift.dart';
import 'package:sheetopia/data/repositories/sync/sync_registry.dart';
import 'package:sheetopia/data/services/database/database.dart';
import 'package:sheetopia/data/services/sync/models/stored_row.dart';
import 'package:sheetopia/data/services/sync/models/sync_row.dart';

/// Keeps the _sync_rows and the app tables synced. Works
/// without a backend and has to run whether or not the device is signed in.
class StoredRows {
  static const _chunkSize = 500;

  final Database _db;
  final SyncRegistry _registry;

  new(this._db, this._registry);

  // app tables -> stored rows
  Future<void> capture() => _db.transaction(() async {
    final dirty = await _db
        .customSelect(
          "SELECT tbl, pk, max(at) AS at FROM _sync_dirty GROUP BY tbl, pk",
        )
        .get();
    if (dirty.isEmpty) return;

    final editedAt = <String, Map<String, int>>{};
    for (final row in dirty) {
      final keys = editedAt.putIfAbsent(row.read("tbl"), () => {});
      keys[row.read("pk")] = row.read("at");
    }

    final firstSeq = (await _db.managers.syncStateTable.getSingle()).seq;
    var seq = firstSeq;
    for (final table in _registry.tables) {
      for (final chunk in (editedAt[table.name]?.entries ?? const []).slices(
        _chunkSize,
      )) {
        seq = await _captureChunk(table, Map.fromEntries(chunk), seq);
      }
    }

    if (seq != firstSeq) {
      await _db
          .update(_db.syncStateTable)
          .write(SyncStateTableCompanion(seq: Value(seq)));
    }
    await _db.delete(_db.syncDirtyTable).go();

    await _show();
  });

  Future<void> merge(Iterable<SyncRow> rows) async {
    for (final chunk in rows.slices(_chunkSize)) {
      await _db.transaction(() async {
        await capture();
        await _show(await _mergeChunk(chunk));
      });
    }
  }

  /// Returns the changed rows (table -> keys).
  Future<Map<String, Set<String>>> _mergeChunk(List<SyncRow> rows) async {
    final incoming = <(String, String), StoredRow>{};
    for (final SyncRow(:table, :key, :state) in rows) {
      incoming.update(
        (table, key),
        (other) => StoredRow.merge(other, state),
        ifAbsent: () => state,
      );
    }

    final stored = await _readStored(incoming.keys);
    final changed = <String, Set<String>>{};
    await _db.batch((batch) {
      for (final MapEntry(key: id, value: row) in incoming.entries) {
        final old = stored[id] ?? const StoredRow();
        final merged = StoredRow.merge(old, row);
        final state = jsonEncode(merged);
        if (state == jsonEncode(old)) continue;

        final (table, key) = id;
        changed.putIfAbsent(table, () => {}).add(key);
        final files = Value(merged.fileHashes);
        batch.insert(
          _db.syncRowsTable,
          SyncRowsTableCompanion.insert(
            tbl: table,
            pk: key,
            state: state,
            seq: 0,
            incomplete: false,
            files: files,
          ),
          onConflict: DoUpdate(
            (_) => SyncRowsTableCompanion(state: Value(state), files: files),
          ),
        );
      }
    });
    return changed;
  }

  /// Includes rows of unknown tables.
  Future<Map<(String, String), StoredRow>> _readStored(
    Iterable<(String, String)> ids,
  ) async {
    final rows = await _db
        .customSelect(
          "SELECT s.tbl, s.pk, s.state FROM json_each(?) AS k "
          "CROSS JOIN _sync_rows AS s ON s.tbl = json_extract(k.value, '\$[0]') "
          "AND s.pk = json_extract(k.value, '\$[1]')",
          variables: [
            Variable.withString(
              jsonEncode([
                for (final (table, key) in ids) [table, key],
              ]),
            ),
          ],
        )
        .get();
    return {
      for (final row in rows)
        (row.read<String>("tbl"), row.read<String>("pk")): _decode(
          row.read<String>("state"),
        ),
    };
  }

  static StoredRow _decode(String state) =>
      StoredRow.fromJson(jsonDecode(state) as Map<String, Object?>);

  // stored rows -> app tables
  Future<void> _show([Map<String, Set<String>> changed = const {}]) async {
    final keys = {
      for (final MapEntry(key: table, value: keys) in changed.entries)
        table: {...keys},
    };
    final incomplete = await _db
        .customSelect("SELECT tbl, pk FROM _sync_rows WHERE incomplete = 1")
        .get();
    for (final row in incomplete) {
      keys.putIfAbsent(row.read("tbl"), () => {}).add(row.read("pk"));
    }
    if (keys.isEmpty) return;

    final gone = <String, List<String>>{};
    for (final table in _registry.tables) {
      for (final chunk in (keys[table.name] ?? const {}).slices(_chunkSize)) {
        final hidden = await _writeChunk(table, chunk);
        gone.putIfAbsent(table.name, () => []).addAll(hidden);
      }
    }
    await _db.delete(_db.syncDirtyTable).go();

    for (final table in _registry.tables.reversed) {
      await _deleteRows(table, gone[table.name] ?? const []);
    }
    await _settle();
  }

  /// Writes the rows that can be shown and marks the incomplete ones. Returns
  /// the keys that have to be deleted from the app table.
  Future<List<String>> _writeChunk(SyncTable table, List<String> keys) async {
    final rows = await _readRows(table, keys);

    final columns = [...table.keys, ...table.columns.keys];
    final updates = [
      for (final column in table.columns.keys) '"$column" = excluded."$column"',
    ];
    final upsert =
        'INSERT INTO "${table.name}"'
        '(${columns.map((c) => '"$c"').join(", ")}) '
        'VALUES (${columns.map((_) => "?").join(", ")}) ON CONFLICT '
        '${updates.isEmpty ? "DO NOTHING" : "DO UPDATE SET ${updates.join(", ")}"}';

    final gone = <String>[];
    await _db.batch((batch) {
      for (final row in rows) {
        _markIncomplete(batch, table, row);

        final shown =
            row.stored.exists &&
            !row.missing.any(
              (c) => table.references[c]!.onDelete == OnDelete.cascade,
            );
        final app = row.app;
        if (!shown) {
          if (app != null) gone.add(row.key);
          continue;
        }

        final values = _shownValues(table, row.stored, row.missing);
        if (app != null && values.keys.every((c) => app[c] == values[c])) {
          continue;
        }
        batch.customStatement(
          upsert,
          [..._keyValues(table, row.key), ...values.values],
          [TableUpdate(table.name)],
        );
      }
    });
    return gone;
  }

  Future<void> _deleteRows(SyncTable table, List<String> keys) async {
    if (keys.isEmpty) return;
    final match = table.keys.map((key) => '"$key" = ?').join(" AND ");
    await _db.batch((batch) {
      for (final key in keys) {
        batch.customStatement(
          'DELETE FROM "${table.name}" WHERE $match',
          _keyValues(table, key),
          [TableUpdate(table.name)],
        );
      }
    });
  }

  /// Marks the rows SQLite deleted or cleared through a foreign key while
  /// others were deleted. None of this was an edit.
  Future<void> _settle() async {
    final dirty = await _db
        .customSelect("SELECT DISTINCT tbl, pk FROM _sync_dirty")
        .get();
    if (dirty.isEmpty) return;

    for (final table in _registry.tables) {
      final keys = [
        for (final row in dirty)
          if (row.read<String>("tbl") == table.name) row.read<String>("pk"),
      ];
      for (final chunk in keys.slices(_chunkSize)) {
        final rows = await _readRows(table, chunk);
        await _db.batch((batch) {
          for (final row in rows) {
            _markIncomplete(batch, table, row);
          }
        });
        _db.notifyUpdates({TableUpdate(table.name)});
      }
    }
    await _db.delete(_db.syncDirtyTable).go();
  }

  void _markIncomplete(Batch batch, SyncTable table, _Row row) {
    final incomplete = row.stored.exists && row.missing.isNotEmpty;
    if (incomplete == row.incomplete) return;
    batch.update(
      _db.syncRowsTable,
      SyncRowsTableCompanion(incomplete: Value(incomplete)),
      where: (t) => t.tbl.equals(table.name) & t.pk.equals(row.key),
    );
  }

  static List<Object?> _keyValues(SyncTable table, String key) =>
      table.keys.length == 1 ? [key] : jsonDecode(key) as List;

  /// [editedAt] is key -> time of the last edit.
  /// Returns the last used seq.
  Future<int> _captureChunk(
    SyncTable table,
    Map<String, int> editedAt,
    int seq,
  ) async {
    final rows = await _readRows(table, editedAt.keys);

    await _db.batch((batch) {
      for (final row in rows) {
        final stored = row.stored;
        final captured = _captureRow(table, row, editedAt[row.key]!);
        if (captured == null) {
          _markIncomplete(batch, table, row);
          continue;
        }

        // A reference that was just edited has its target in the app table.
        final incomplete =
            captured.exists &&
            row.missing.any((c) => captured.cells[c] == stored.cells[c]);
        batch.insert(
          _db.syncRowsTable,
          SyncRowsTableCompanion.insert(
            tbl: table.name,
            pk: row.key,
            state: jsonEncode(captured),
            seq: ++seq,
            incomplete: incomplete,
            files: Value(captured.fileHashes),
          ),
          mode: InsertMode.insertOrReplace,
        );
      }
    });
    return seq;
  }

  /// null if the app table shows what the stored row says.
  static StoredRow? _captureRow(SyncTable table, _Row row, int at) {
    final stored = row.stored;
    final app = row.app;

    if (app == null) return stored.exists ? stored.delete(at) : null;
    if (!stored.exists) return stored.add(app, at);

    final shown = _shownValues(table, stored, row.missing);
    final changed = {
      for (final MapEntry(key: column, :value) in app.entries)
        if (value != shown[column]) column: value,
    };
    return changed.isEmpty ? null : stored.edit(changed, at);
  }

  /// What the app table should hold for an existing stored row. [missing] are
  /// the references whose target is not in the app tables.
  static Map<String, Object?> _shownValues(
    SyncTable table,
    StoredRow stored,
    Set<String> missing,
  ) => {
    for (final MapEntry(key: column, value: defaultValue)
        in table.columns.entries)
      column:
          missing.contains(column) &&
              table.references[column]!.onDelete == OnDelete.setNull
          ? null
          : stored.cells.containsKey(column)
          ? stored.cells[column]!.value
          : defaultValue,
  };

  /// Reads the stored and the app version of each key.
  Future<List<_Row>> _readRows(SyncTable table, Iterable<String> keys) async {
    final columns = table.columns.keys.toList();
    final keyValues = {
      for (final (i, key) in table.keys.indexed)
        key: table.keys.length == 1
            ? "k.value"
            : "json_extract(k.value, '\$[$i]')",
    };
    final references = [
      for (final MapEntry(key: column, value: reference)
          in table.references.entries)
        (
          column: column,
          parent: _registry[reference.table]!,
          value:
              keyValues[column] ??
              "json_extract(s.state, '\$.c.\"$column\"[0]')",
        ),
    ];

    final select = [
      "k.value AS pk",
      "s.state AS state",
      "s.incomplete AS incomplete",
      'a."${table.keys.first}" IS NOT NULL AS in_app',
      for (final (i, column) in columns.indexed) 'a."$column" AS c$i',
      for (final (i, (column: _, :parent, :value)) in references.indexed)
        "(SELECT v IS NOT NULL AND NOT EXISTS("
            'SELECT 1 FROM "${parent.name}" WHERE "${parent.keys.single}" = v'
            ") FROM (SELECT $value AS v)) AS m$i",
    ];
    final match = [
      for (final MapEntry(:key, :value) in keyValues.entries)
        'a."$key" = $value',
    ];

    final rows = await _db
        .customSelect(
          'SELECT ${select.join(", ")} FROM json_each(?) AS k '
          'LEFT JOIN _sync_rows AS s ON s.tbl = ? AND s.pk = k.value '
          'LEFT JOIN "${table.name}" AS a ON ${match.join(" AND ")}',
          variables: [
            Variable.withString(jsonEncode(keys.toList())),
            Variable.withString(table.name),
          ],
        )
        .get();

    return [
      for (final row in rows)
        (
          key: row.read<String>("pk"),
          stored: switch (row.readNullable<String>("state")) {
            null => const StoredRow(),
            final state => _decode(state),
          },
          incomplete: row.readNullable<bool>("incomplete") ?? false,
          app: row.read<bool>("in_app")
              ? {
                  for (final (i, column) in columns.indexed)
                    column: row.data["c$i"] as Object?,
                }
              : null,
          missing: {
            for (final (i, (:column, parent: _, value: _))
                in references.indexed)
              if (row.read<bool>("m$i")) column,
          },
        ),
    ];
  }
}

typedef _Row = ({
  String key,
  StoredRow stored,
  bool incomplete,

  /// The raw values of the synced columns, null if the row is not in the app
  /// table.
  Map<String, Object?>? app,

  /// The references whose target is not in the app tables.
  Set<String> missing,
});
