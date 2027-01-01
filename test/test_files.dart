/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:sheetopia/data/repositories/practice/practice_repository.dart';
import 'package:sheetopia/data/repositories/sync/local_files.dart';
import 'package:sheetopia/data/services/database/database.dart';
import 'package:sheetopia/data/services/database/scores_table.dart';
import 'package:sheetopia/utils/fractional_index.dart';

/// Without [directory] files can be looked up but not stored.
LocalFiles testLocalFiles(Database db, [Directory? directory]) => LocalFiles(
  db,
  directory ?? Directory("${Directory.systemTemp.path}/no_such_directory"),
);

/// A file reference, always the same for the same [name].
String testReference(String name, [FileType type = FileType.pdf]) =>
    "${sha256.convert(utf8.encode(name))}${fileTypeExtension(type)}";

/// Makes the database believe that the file is on this device.
Future<void> holdTestFile(Database db, String reference) => db
    .into(db.localBlobsTable)
    .insertOnConflictUpdate(
      LocalBlobsTableCompanion.insert(
        hash: LocalFiles.hashOf(reference),
        held: const Value(true),
      ),
    );

/// The position of the entry at [index] of a list.
String testPosition(int index) => keysAfter(null, index + 1).last;

Future<void> forgetEdits(Database db) =>
    db.customStatement("DELETE FROM _sync_dirty");

/// The synced rows that were written since [forgetEdits], as "table key".
Future<Set<String>> editedRows(Database db) async {
  final rows = await db.customSelect("SELECT tbl, pk FROM _sync_dirty").get();
  return {
    for (final row in rows)
      "${row.read<String>("tbl")} ${row.read<String>("pk")}",
  };
}

extension ExerciseScoreIds on PracticeRepository {
  Future<List<String>> getExerciseScoreIds(String exerciseId) async => [
    for (final score in await getExerciseScores(exerciseId)) score.id,
  ];
}
