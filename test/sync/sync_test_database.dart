/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:drift/native.dart';
import 'package:sheetopia/data/repositories/sync/sync_registry.dart';
import 'package:sheetopia/data/services/database/database.dart';

const testCategories = SyncTable("t_categories", keys: ["id"]);
const testExercises = SyncTable("t_exercises", keys: ["id"]);
const testScores = SyncTable(
  "t_scores",
  keys: ["id"],
  columns: {
    "title": null,
    "category": null,
    "owner": null,
    "file": null,
    "rating": null,
    "pinned": 0,
  },
  references: {
    "category": SyncReference("t_categories", OnDelete.setNull),
    "owner": SyncReference("t_exercises", OnDelete.cascade),
  },
  localColumns: {"opened"},
);
const testBookmarks = SyncTable(
  "t_bookmarks",
  keys: ["score", "page"],
  columns: {"label": null},
  references: {"score": SyncReference("t_scores", OnDelete.cascade)},
);

final testRegistry = SyncRegistry(const [
  testCategories,
  testExercises,
  testScores,
  testBookmarks,
]);

/// The app's database with the tables of [testRegistry] and their triggers,
/// which take the time from [now].
Future<Database> openSyncTestDatabase(int Function() now) async {
  final db = Database(
    NativeDatabase.memory(
      setup: (raw) => raw.createFunction(
        functionName: "now_ms",
        directOnly: false, // otherwise not allowed in triggers
        function: (_) => now(),
      ),
    ),
  );
  await db.customStatement("CREATE TABLE t_categories(id TEXT PRIMARY KEY)");
  await db.customStatement("CREATE TABLE t_exercises(id TEXT PRIMARY KEY)");
  await db.customStatement(
    "CREATE TABLE t_scores(id TEXT PRIMARY KEY, title TEXT, category TEXT "
    "REFERENCES t_categories(id) ON DELETE SET NULL "
    "DEFERRABLE INITIALLY DEFERRED, owner TEXT REFERENCES t_exercises(id) "
    "ON DELETE CASCADE DEFERRABLE INITIALLY DEFERRED, file TEXT, rating REAL, "
    "pinned INTEGER NOT NULL DEFAULT 0, opened TEXT)",
  );
  await db.customStatement(
    "CREATE TABLE t_bookmarks(score TEXT REFERENCES t_scores(id) "
    "ON DELETE CASCADE DEFERRABLE INITIALLY DEFERRED, "
    "page INTEGER, label TEXT, PRIMARY KEY(score, page))",
  );
  await testRegistry.createTriggers(db, now: "now_ms()");
  return db;
}
