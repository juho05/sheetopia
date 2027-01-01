/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:drift/drift.dart';
import 'package:sheetopia/data/services/database/database.dart';
import 'package:sheetopia/utils/list_positions.dart';

extension OrderedLists on Database {
  /// Puts the row [id] of [table] after the row [after] or first if it's null.
  /// [list] is the condition to select which rows belong to the edited list,
  /// e.g. setlistEntriesTable.setlist.equals()
  /// Returns the ids of the written rows.
  Future<Set<String>> moveListEntry<T extends Table, D>(
    TableInfo<T, D> table, {
    required String id,
    required String? after,
    Expression<bool>? list,
  }) => transaction(() async {
    final idColumn = table.columnsByName["id"]! as GeneratedColumn<String>;
    final position =
        table.columnsByName["position"]! as GeneratedColumn<String>;
    final query = selectOnly(table)
      ..addColumns([idColumn, position])
      ..orderBy([OrderingTerm.asc(position), OrderingTerm.asc(idColumn)]);
    if (list != null) query.where(list);
    final entries = [
      for (final row in await query.get())
        (id: row.read(idColumn)!, position: row.read(position)!),
    ];
    if (!entries.any((entry) => entry.id == id)) return const {};

    final positions = positionsToMove(entries, id: id, after: after);
    for (final MapEntry(:key, :value) in positions.entries) {
      await (update(table)..where((_) => idColumn.equals(key))).write(
        RawValuesInsertable<D>({position.name: Variable(value)}),
      );
    }
    return positions.keys.toSet();
  });
}
