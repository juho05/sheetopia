/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:drift/drift.dart';

/// The files of an exercise that was not saved yet.
class StagedExerciseFilesTable extends Table {
  late final id = text()();

  /// `<sha256>.<extension>`
  late final file = text()();
  late final title = text()();

  /// The files that were imported together.
  late final batch = text()();
  late final createdAt = dateTime()();

  @override
  String? get tableName => "staged_exercise_files";

  @override
  Set<Column<Object>>? get primaryKey => {id};
}
