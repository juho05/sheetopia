/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:drift/drift.dart';
import 'package:sheetopia/data/services/database/scores_table.dart';

class SetlistsTable extends Table {
  late final id = text()();
  late final name = text()();

  @override
  String? get tableName => "setlists";

  @override
  Set<Column<Object>>? get primaryKey => {id};
}

@TableIndex(name: "setlist_entries_setlist_index", columns: {#setlist})
@TableIndex(name: "setlist_entries_score_index", columns: {#score})
class SetlistEntriesTable extends Table {
  late final id = text()();

  late final setlist = text().references(
    SetlistsTable,
    #id,
    onDelete: KeyAction.cascade,
    initiallyDeferred: true,
  )();
  late final score = text().references(
    ScoresTable,
    #id,
    onDelete: KeyAction.cascade,
    initiallyDeferred: true,
  )();

  late final position = text()();

  @override
  String? get tableName => "setlist_entries";

  @override
  Set<Column<Object>>? get primaryKey => {id};
}
