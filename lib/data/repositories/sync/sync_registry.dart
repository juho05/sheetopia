/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:drift/drift.dart';

enum OnDelete { cascade, setNull }

class SyncReference {
  final String table;
  final OnDelete onDelete;

  const new(this.table, this.onDelete);
}

class SyncTable {
  final String name;

  final List<String> keys;

  /// The synced columns that are not part of the key with their defaults as
  /// raw SQLite values.
  final Map<String, Object?> columns;

  /// The columns out of [keys] and [columns] that reference another table.
  final Map<String, SyncReference> references;

  /// Columns that never sync including generated ones.
  final Set<String> localColumns;

  const new(
    this.name, {
    required this.keys,
    this.columns = const {},
    this.references = const {},
    this.localColumns = const {},
  });
}

class SyncRegistry {
  static const _sqliteNow =
      "CAST(round(unixepoch('subsec') * 1000) AS INTEGER)";

  static final _triggerName = RegExp(r'_sync_(insert|update|delete)$');

  /// parents come before the tables that reference them
  final List<SyncTable> tables;

  final Map<String, SyncTable> _byName;

  /// throws an [ArgumentError] if [tables] contradict each other
  new(List<SyncTable> tables)
    : tables = List.unmodifiable(tables),
      _byName = {for (final table in tables) table.name: table} {
    final parents = <String, SyncTable>{};
    for (final table in tables) {
      _check(table, parents);
      parents[table.name] = table;
    }
  }

  /// null if this app version does not know the table
  SyncTable? operator [](String name) => _byName[name];

  static void _check(SyncTable table, Map<String, SyncTable> parents) {
    void require(bool condition, String message) {
      if (!condition) throw ArgumentError("${table.name}: $message");
    }

    require(!parents.containsKey(table.name), "listed twice");
    require(table.keys.isNotEmpty, "has no key");

    final synced = {...table.keys, ...table.columns.keys};
    final all = {...synced, ...table.localColumns};
    require(
      all.length ==
          table.keys.length + table.columns.length + table.localColumns.length,
      "has a column that is listed twice",
    );

    for (final MapEntry(key: column, value: reference)
        in table.references.entries) {
      require(synced.contains(column), "$column is not a synced column");
      final parent = parents[reference.table];
      require(parent != null, "${reference.table} has to be listed before it");
      require(
        parent!.keys.length == 1,
        "$column references a table with a composite key",
      );
      require(
        reference.onDelete != OnDelete.setNull || !table.keys.contains(column),
        "$column is part of the key and cannot become null",
      );
    }
  }

  /// Creates the triggers that note in `_sync_dirty` which row was written and when.
  /// [now] is the SQL expression for the current time in unix millis.
  Future<void> createTriggers(
    DatabaseConnectionUser db, {
    String now = _sqliteNow,
  }) => db.transaction(() async {
    final wanted = {for (final table in tables) ..._triggers(table, now)};
    final existing = await _existingTriggers(db);

    for (final MapEntry(key: name, value: sql) in existing.entries) {
      if (wanted[name] != sql) await db.customStatement('DROP TRIGGER "$name"');
    }
    for (final MapEntry(key: name, value: sql) in wanted.entries) {
      if (existing[name] != sql) await db.customStatement(sql);
    }
  });

  /// Has to run before a migration which would otherwise look like edits. Also
  /// drops the triggers of tables that are no longer in the registry.
  static Future<void> dropTriggers(DatabaseConnectionUser db) =>
      db.transaction(() async {
        for (final name in (await _existingTriggers(db)).keys) {
          await db.customStatement('DROP TRIGGER "$name"');
        }
      });

  /// name -> SQL
  static Future<Map<String, String>> _existingTriggers(
    DatabaseConnectionUser db,
  ) async {
    final triggers = await db
        .customSelect(
          "SELECT name, sql FROM sqlite_master WHERE type = 'trigger'",
        )
        .get();
    return {
      for (final trigger in triggers)
        if (_triggerName.hasMatch(trigger.read<String>("name")))
          trigger.read<String>("name"): trigger.read<String>("sql"),
    };
  }

  /// name -> SQL
  static Map<String, String> _triggers(SyncTable table, String now) {
    String markDirty(String row) {
      final keys = [for (final key in table.keys) '$row."$key"'];
      final pk = keys.length == 1
          ? keys.single
          : "json_array(${keys.join(", ")})";
      return "INSERT INTO _sync_dirty(tbl, pk, at) "
          "VALUES ('${table.name}', $pk, $now);";
    }

    final synced = [
      for (final column in [...table.keys, ...table.columns.keys]) '"$column"',
    ].join(", ");

    String trigger(String kind, String event, List<String> notes) =>
        'CREATE TRIGGER "${table.name}_sync_$kind" '
        'AFTER $event ON "${table.name}" BEGIN ${notes.join(" ")} END';

    return {
      "${table.name}_sync_insert": trigger("insert", "INSERT", [
        markDirty("NEW"),
      ]),
      // the two differ only if the key was changed
      "${table.name}_sync_update": trigger("update", "UPDATE OF $synced", [
        markDirty("OLD"),
        markDirty("NEW"),
      ]),
      "${table.name}_sync_delete": trigger("delete", "DELETE", [
        markDirty("OLD"),
      ]),
    };
  }
}
