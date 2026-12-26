/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:drift/drift.dart';
import 'package:sheetopia/data/services/database/exercise_categories_table.dart';
import 'package:sheetopia/data/services/database/scores_table.dart';

@TableIndex(name: "exercises_category_index", columns: {#category})
class ExercisesTable extends Table {
  late final id = text()();
  late final name = text()();

  late final category = text().nullable().references(
    ExerciseCategoriesTable,
    #id,
    onDelete: KeyAction.setNull,
    initiallyDeferred: true,
  )();

  late final description = text().nullable()();
  late final source = text().nullable()();
  late final sourceLink = text().nullable()();
  late final instrument = text().nullable()();
  late final difficulty = integer().nullable()();
  late final targetBpm = integer().nullable()();

  late final progressResetAt = dateTime().nullable()();

  @override
  String? get tableName => "exercises";

  @override
  Set<Column<Object>>? get primaryKey => {id};
}

@TableIndex(name: "exercise_scores_exercise_index", columns: {#exercise})
@TableIndex(name: "exercise_scores_score_index", columns: {#score})
class ExerciseScoresTable extends Table {
  late final id = text()();

  late final exercise = text().references(
    ExercisesTable,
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
  String? get tableName => "exercise_scores";

  @override
  Set<Column<Object>>? get primaryKey => {id};
}
