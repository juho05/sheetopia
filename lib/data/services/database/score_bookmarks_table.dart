/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:drift/drift.dart';
import 'package:sheetopia/data/services/database/scores_table.dart';

class ScoreBookmarksTable extends Table {
  late final score = text().references(
    ScoresTable,
    #id,
    onDelete: KeyAction.cascade,
    initiallyDeferred: true,
  )();
  late final page = integer()();
  late final label = text().nullable()();

  @override
  String? get tableName => "score_bookmarks";

  @override
  Set<Column<Object>>? get primaryKey => {score, page};
}
