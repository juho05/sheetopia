/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:drift/drift.dart';

class ExerciseCategoriesTable extends Table {
  late final id = text()();
  late final name = text()();

  late final position = text()();

  @override
  String? get tableName => "exercise_categories";

  @override
  Set<Column<Object>>? get primaryKey => {id};
}
