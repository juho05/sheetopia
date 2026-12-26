/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:drift/drift.dart';

/// has to name every column of the table
class SyncTable {
  final String name;

  final Set<String> synced;
  final Set<String> local;

  const new(this.name, {required this.synced, this.local = const {}});
}

enum OnDelete { cascade, setNull }

class SyncReference {
  final String table;
  final OnDelete onDelete;

  const new(this.table, this.onDelete);
}

class SyncTableSchema {
  final String name;

  final List<String> keys;

  /// The synced columns that are not part of the key with their defaults as
  /// raw SQLite values.
  final Map<String, Object?> columns;

  /// The columns out of [keys] and [columns] that reference another table.
  final Map<String, SyncReference> references;

  const new({
    required this.name,
    required this.keys,
    required this.columns,
    required this.references,
  });
}

class SyncRegistry {
  static const _sqliteNow =
      "CAST(round(unixepoch('subsec') * 1000) AS INTEGER)";

  static final _triggerName = RegExp(r'_sync_(insert|update|delete)$');

  /// parents come before the tables that reference them
  final List<SyncTableSchema> tables;

  final Map<String, SyncTableSchema> _byName;

  new _(List<SyncTableSchema> tables)
    : tables = List.unmodifiable(tables),
      _byName = {for (final table in tables) table.name: table};

  /// Throws a [StateError] if a column is not listed or if sync cannot work with
  /// the schema in [db].
  static Future<SyncRegistry> load(
    DatabaseConnectionUser db,
    List<SyncTable> tables,
  ) async {
    final problems = <String>[];
    final schemas = <String, SyncTableSchema>{};
    for (final table in tables) {
      if (schemas.containsKey(table.name)) {
        problems.add("${table.name}: listed twice");
      }
      schemas[table.name] = await _read(db, table, problems);
    }
    for (final schema in schemas.values) {
      for (final MapEntry(key: column, value: reference)
          in schema.references.entries) {
        final parent = schemas[reference.table];
        if (parent == null) {
          problems.add(
            "${schema.name}: $column references ${reference.table}, "
            "which does not sync",
          );
        } else if (parent.keys.length != 1) {
          problems.add(
            "${schema.name}: $column references a table with a composite key",
          );
        }
      }
    }
    if (problems.isNotEmpty) throw StateError(problems.join("\n"));

    return SyncRegistry._(_parentsFirst(schemas));
  }

  static Future<SyncTableSchema> _read(
    DatabaseConnectionUser db,
    SyncTable table,
    List<String> problems,
  ) async {
    void require(bool condition, String message) {
      if (!condition) problems.add("${table.name}: $message");
    }

    final variables = [Variable.withString(table.name)];
    final columns = await db
        .customSelect(
          'SELECT name, "notnull", dflt_value, pk, hidden '
          "FROM pragma_table_xinfo(?) ORDER BY pk, cid",
          variables: variables,
        )
        .get();
    final foreignKeys = await db
        .customSelect(
          'SELECT "from", "table", on_delete FROM pragma_foreign_key_list(?)',
          variables: variables,
        )
        .get();
    require(columns.isNotEmpty, "does not exist");

    final keys = <String>[];
    final defaults = <String, Object?>{};
    for (final column in columns) {
      final name = column.read<String>("name");
      final isLocal = table.local.contains(name);
      require(
        isLocal != table.synced.contains(name),
        "$name has to be listed as either synced or local",
      );
      if (column.read<int>("pk") > 0) {
        keys.add(name);
        require(!isLocal, "$name is part of the key and has to be synced");
        continue;
      }

      final defaultSql = column.readNullable<String>("dflt_value");
      if (isLocal) {
        final generated = column.read<int>("hidden") > 1;
        require(
          generated || !column.read<bool>("notnull") || defaultSql != null,
          "$name is local and needs a default or has to be nullable, because "
          "rows from other devices come without it",
        );
        continue;
      }
      defaults[name] = defaultSql == null
          ? null
          : (await db.customSelect("SELECT ($defaultSql) AS v").getSingle())
                .data["v"];
    }
    require(columns.isEmpty || keys.isNotEmpty, "has no key");

    final existing = {
      for (final column in columns) column.read<String>("name"),
    };
    for (final column in {...table.synced, ...table.local}) {
      require(
        columns.isEmpty || existing.contains(column),
        "$column does not exist",
      );
    }

    final references = <String, SyncReference>{};
    for (final foreignKey in foreignKeys) {
      final column = foreignKey.read<String>("from");
      final rule = foreignKey.read<String>("on_delete");
      require(!table.local.contains(column), "$column is local, no reference");
      require(
        rule == "CASCADE" || rule == "SET NULL",
        "$column has to be ON DELETE CASCADE or SET NULL, not $rule",
      );
      require(
        rule != "SET NULL" || !keys.contains(column),
        "$column is part of the key and cannot become null",
      );
      references[column] = SyncReference(
        foreignKey.read("table"),
        rule == "SET NULL" ? OnDelete.setNull : OnDelete.cascade,
      );
    }

    return SyncTableSchema(
      name: table.name,
      keys: keys,
      columns: defaults,
      references: references,
    );
  }

  static List<SyncTableSchema> _parentsFirst(
    Map<String, SyncTableSchema> tables,
  ) {
    final ordered = <SyncTableSchema>[];
    final added = <String>{};
    while (ordered.length < tables.length) {
      final next = tables.values
          .where(
            (table) =>
                !added.contains(table.name) &&
                table.references.values.every((r) => added.contains(r.table)),
          )
          .firstOrNull;
      if (next == null) {
        final cycle = tables.keys.where((name) => !added.contains(name));
        throw StateError("References form a cycle: ${cycle.join(", ")}");
      }
      ordered.add(next);
      added.add(next.name);
    }
    return ordered;
  }

  SyncTableSchema? operator [](String name) => _byName[name];

  /// Creates the triggers that store in `_sync_dirty` which row was written and when.
  /// [now]: SQL expression for the current time in unix millis.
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
  static Map<String, String> _triggers(SyncTableSchema table, String now) {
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

    String trigger(String kind, String event, List<String> statements) =>
        'CREATE TRIGGER "${table.name}_sync_$kind" '
        'AFTER $event ON "${table.name}" BEGIN ${statements.join(" ")} END';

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
