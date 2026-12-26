/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';
import 'dart:convert';

import 'package:collection/collection.dart';
import 'package:drift/drift.dart';
import 'package:sheetopia/data/repositories/sync/sync_registry.dart';
import 'package:sheetopia/data/services/database/database.dart';
import 'package:sheetopia/data/services/sync/models/stored_row.dart';
import 'package:sheetopia/data/services/sync/models/sync_row.dart';

/// Rows in the app tables that were changed by [StoredRows] and not by the app.
class ShownChanges {
  /// table -> keys
  final Map<String, Set<String>> written = {};

  /// table -> keys
  final Map<String, Set<String>> deleted = {};

  /// The first key part of all changed rows of [table], e.g. the scores whose
  /// tags changed. Only for tables with a composite key.
  Set<String> owners(String table) => {
    for (final key in [...?written[table], ...?deleted[table]])
      (jsonDecode(key) as List).first as String,
  };

  void _add(String table, String key, {required bool exists}) {
    final (to, from) = exists ? (written, deleted) : (deleted, written);
    to.putIfAbsent(table, () => {}).add(key);
    from[table]?.remove(key);
  }
}

/// Keeps the _sync_rows and the app tables synced. Works
/// without a backend and has to run whether or not the device is signed in.
class StoredRows {
  static const _chunkSize = 500;

  /// The columns that were shown before (table -> columns).
  static const _shownColumnsKey = "sync.shown_columns";

  final Database _db;
  final SyncRegistry _registry;

  /// Sets the local columns that are derived from synced ones, e.g. the search
  /// text of a score (table -> callback). Called with the rows (key -> stored
  /// row) that sync just wrote to the table in chunks and in the same
  /// transaction. Not called when a deleted parent sets a reference to null, so
  /// nothing should be derived from references. Must not write synced columns,
  /// the change would never sync.
  final Map<String, Future<void> Function(Map<String, StoredRow> rows)>
  _onWritten;

  final StreamController<ShownChanges> _changes = StreamController.broadcast();

  new(this._db, this._registry, {this._onWritten = const {}});

  Stream<ShownChanges> get changes => _changes.stream;

  Future<T> _transaction<T>(
    Future<T> Function(ShownChanges changes) work,
  ) async {
    final changes = ShownChanges();
    final result = await _db.transaction(() => work(changes));
    if (changes.written.isNotEmpty || changes.deleted.isNotEmpty) {
      _changes.add(changes);
    }
    return result;
  }

  /// Has to run at every launch before the app writes anything. Captures what a
  /// kill left behind. After an update it shows the values newer app versions
  /// have sent for tables and columns that are now known.
  Future<void> start() => _transaction((changes) async {
    final entry = await _db.managers.keyValueTable
        .filter((f) => f.key.equals(_shownColumnsKey))
        .getSingleOrNull();
    final before = entry == null
        ? null
        : {
            for (final MapEntry(key: table, value: columns)
                in (jsonDecode(entry.value) as Map<String, Object?>).entries)
              table: (columns as List).cast<String>().toSet(),
          };

    final edited = await _compare(before);

    final added =
        {
          for (final table in _registry.tables)
            table: table.columns.keys.toSet().difference(
              before?[table.name] ?? const {},
            ),
        }..removeWhere(
          (table, columns) =>
              columns.isEmpty && (before?.containsKey(table.name) ?? false),
        );
    for (final MapEntry(key: table, value: columns) in added.entries) {
      await _storeMigrated(table, columns);
    }
    if (edited || added.isNotEmpty) {
      await _show(changes, {
        for (final table in added.keys) table.name: await _storedKeys(table),
      });
    }

    final shown = jsonEncode({
      for (final table in _registry.tables)
        table.name: table.columns.keys.toList(),
    });
    if (shown != entry?.value) {
      await _db
          .into(_db.keyValueTable)
          .insertOnConflictUpdate(
            KeyValueTableCompanion.insert(key: _shownColumnsKey, value: shown),
          );
    }
  });

  Future<Set<String>> _storedKeys(SyncTableSchema table) async {
    final rows = await _db
        .customSelect(
          "SELECT pk FROM _sync_rows WHERE tbl = ?",
          variables: [Variable.withString(table.name)],
        )
        .get();
    return {for (final row in rows) row.read("pk")};
  }

  /// Stores and publishes what a migration has written to the new [columns],
  /// where no device has set a value yet.
  Future<void> _storeMigrated(
    SyncTableSchema table,
    Set<String> columns,
  ) async {
    if (columns.isEmpty) return;

    final firstSeq = await _readSeq();
    var seq = firstSeq;
    for (final keys in (await _storedKeys(table)).slices(_chunkSize)) {
      final rows = await _readRows(table, keys);
      await _db.batch((batch) {
        for (final row in rows) {
          final stored = row.stored;
          final app = row.app;
          if (!stored.exists || app == null) continue;

          final migrated = {
            for (final column in columns)
              if (!stored.cells.containsKey(column) &&
                  app[column] != table.columns[column])
                // As old as the row, so that a real edit on any device wins.
                column: (value: app[column], time: stored.live!),
          };
          if (migrated.isEmpty) continue;

          final state = StoredRow(
            live: stored.live,
            dead: stored.dead,
            cells: {...stored.cells, ...migrated},
          );
          _save(batch, table, row.key, state, ++seq, row.incomplete);
        }
      });
    }
    if (seq != firstSeq) await _writeSeq(seq);
  }

  Future<int> _readSeq() async =>
      (await _db.managers.syncStateTable.getSingle()).seq;

  Future<void> _writeSeq(int seq) => _db
      .update(_db.syncStateTable)
      .write(SyncStateTableCompanion(seq: Value(seq)));

  void _save(
    Batch batch,
    SyncTableSchema table,
    String key,
    StoredRow row,
    int seq,
    bool incomplete,
  ) => batch.insert(
    _db.syncRowsTable,
    SyncRowsTableCompanion.insert(
      tbl: table.name,
      pk: key,
      state: jsonEncode(row),
      seq: seq,
      incomplete: incomplete,
      files: Value(row.fileHashes),
    ),
    mode: InsertMode.insertOrReplace,
  );

  // app tables -> stored rows
  Future<void> capture() => _transaction(_capture);

  Future<void> _capture(ShownChanges changes) async {
    if (await _compare()) await _show(changes);
  }

  /// Stores what the app has written. Returns false if there was nothing.
  ///
  /// [columns] limits what is compared (table -> columns), for edits made
  /// before the other columns were known.
  Future<bool> _compare([Map<String, Set<String>>? columns]) async {
    final dirty = await _db
        .customSelect(
          "SELECT tbl, pk, max(at) AS at FROM _sync_dirty GROUP BY tbl, pk",
        )
        .get();
    if (dirty.isEmpty) return false;

    final editedAt = <String, Map<String, int>>{};
    for (final row in dirty) {
      final keys = editedAt.putIfAbsent(row.read("tbl"), () => {});
      keys[row.read("pk")] = row.read("at");
    }

    final firstSeq = await _readSeq();
    var seq = firstSeq;
    for (final table in _registry.tables) {
      for (final chunk in (editedAt[table.name]?.entries ?? const []).slices(
        _chunkSize,
      )) {
        seq = await _captureChunk(
          table,
          Map.fromEntries(chunk),
          seq,
          columns?[table.name],
        );
      }
    }

    if (seq != firstSeq) await _writeSeq(seq);
    await _db.delete(_db.syncDirtyTable).go();
    return true;
  }

  Future<void> merge(Iterable<SyncRow> rows) async {
    for (final chunk in rows.slices(_chunkSize)) {
      await _transaction((changes) async {
        await _capture(changes);
        await _show(changes, await _mergeChunk(chunk));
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
  Future<void> _show(
    ShownChanges changes, [
    Map<String, Set<String>> changed = const {},
  ]) async {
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
        final hidden = await _writeChunk(table, chunk, changes);
        gone.putIfAbsent(table.name, () => []).addAll(hidden);
      }
    }
    await _db.delete(_db.syncDirtyTable).go();

    for (final table in _registry.tables.reversed) {
      await _deleteRows(table, gone[table.name] ?? const []);
    }
    await _settle(changes);
  }

  /// Writes the rows that can be shown and marks the incomplete ones. Returns
  /// the keys that have to be deleted from the app table.
  Future<List<String>> _writeChunk(
    SyncTableSchema table,
    List<String> keys,
    ShownChanges changes,
  ) async {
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
    final written = <String, StoredRow>{};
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
        written[row.key] = row.stored;
        changes._add(table.name, row.key, exists: true);
      }
    });
    if (written.isNotEmpty) await _onWritten[table.name]?.call(written);
    return gone;
  }

  Future<void> _deleteRows(SyncTableSchema table, List<String> keys) async {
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
  Future<void> _settle(ShownChanges changes) async {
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
            changes._add(table.name, row.key, exists: row.app != null);
          }
        });
        _db.notifyUpdates({TableUpdate(table.name)});
      }
    }
    await _db.delete(_db.syncDirtyTable).go();
  }

  void _markIncomplete(Batch batch, SyncTableSchema table, _Row row) {
    final incomplete = row.stored.exists && row.missing.isNotEmpty;
    if (incomplete == row.incomplete) return;
    batch.update(
      _db.syncRowsTable,
      SyncRowsTableCompanion(incomplete: Value(incomplete)),
      where: (t) => t.tbl.equals(table.name) & t.pk.equals(row.key),
    );
  }

  /// Deletes the rows that whose last change was before [before]
  /// that stay hidden because their parent was deleted. The
  /// delete is dated right after the last change of the row so that adding it
  /// again on any device wins.
  Future<void> deleteHiddenRows({required DateTime before}) => _transaction((
    changes,
  ) async {
    await _capture(changes);
    final limit = before.millisecondsSinceEpoch;
    final firstSeq = await _readSeq();
    var seq = firstSeq;
    for (final table in _registry.tables) {
      final keys = await _db
          .customSelect(
            "SELECT pk FROM _sync_rows WHERE incomplete = 1 AND tbl = ?",
            variables: [Variable.withString(table.name)],
          )
          .map((row) => row.read<String>("pk"))
          .get();
      for (final chunk in keys.slices(_chunkSize)) {
        final rows = [
          for (final row in await _readRows(table, chunk))
            if (row.stored.newest <= limit) row,
        ];
        final parents = await _readStored({
          for (final row in rows) ..._missingParents(table, row),
        });
        await _db.batch((batch) {
          for (final row in rows) {
            final orphaned = _missingParents(table, row).any((id) {
              final parent = parents[id];
              final deletedAt = parent?.dead;
              return deletedAt != null && !parent!.exists && deletedAt <= limit;
            });
            if (!orphaned) continue;
            _save(batch, table, row.key, row.stored.delete(0), ++seq, false);
          }
        });
      }
    }
    if (seq != firstSeq) await _writeSeq(seq);
  });

  /// The parents without which [row] is hidden.
  static Iterable<(String, String)> _missingParents(
    SyncTableSchema table,
    _Row row,
  ) sync* {
    final keyValues = _keyValues(table, row.key);
    for (final column in row.missing) {
      final reference = table.references[column]!;
      if (reference.onDelete != OnDelete.cascade) continue;
      final index = table.keys.indexOf(column);
      final value = index == -1
          ? row.stored.cells[column]!.value
          : keyValues[index];
      yield (reference.table, "$value");
    }
  }

  static List<Object?> _keyValues(SyncTableSchema table, String key) =>
      table.keys.length == 1 ? [key] : jsonDecode(key) as List;

  /// [editedAt] is key -> time of the last edit.
  /// Returns the last used seq.
  Future<int> _captureChunk(
    SyncTableSchema table,
    Map<String, int> editedAt,
    int seq,
    Set<String>? columns,
  ) async {
    final rows = await _readRows(table, editedAt.keys);

    await _db.batch((batch) {
      for (final row in rows) {
        final stored = row.stored;
        final captured = _captureRow(table, row, editedAt[row.key]!, columns);
        if (captured == null) {
          _markIncomplete(batch, table, row);
          continue;
        }

        // A reference that was just edited has its target in the app table.
        final incomplete =
            captured.exists &&
            row.missing.any((c) => captured.cells[c] == stored.cells[c]);
        _save(batch, table, row.key, captured, ++seq, incomplete);
      }
    });
    return seq;
  }

  /// null if the app table shows what the stored row says.
  static StoredRow? _captureRow(
    SyncTableSchema table,
    _Row row,
    int at,
    Set<String>? columns,
  ) {
    final stored = row.stored;
    var app = row.app;

    if (app == null) return stored.exists ? stored.delete(at) : null;
    if (columns != null) {
      app = {...app}..removeWhere((column, _) => !columns.contains(column));
    }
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
    SyncTableSchema table,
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
  Future<List<_Row>> _readRows(
    SyncTableSchema table,
    Iterable<String> keys,
  ) async {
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

  /// The raw values of the synced columns.
  Map<String, Object?>? app,

  /// The references whose target is not in the app tables.
  Set<String> missing,
});
