/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:drift/drift.dart';
import 'package:sheetopia/data/services/database/scores_table.dart';

/// One row per page that has strokes.
class ScoreAnnotationsTable extends Table {
  late final score = text().references(
    ScoresTable,
    #id,
    onDelete: KeyAction.cascade,
    initiallyDeferred: true,
  )();
  late final page = integer()();

  /// JSON array
  late final strokes = text()();

  @override
  String? get tableName => "score_annotations";

  @override
  Set<Column<Object>>? get primaryKey => {score, page};
}
