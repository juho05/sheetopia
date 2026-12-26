/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sheetopia/data/services/database/database.dart';

void main() {
  late Database db;

  setUp(() async {
    db = Database(NativeDatabase.memory());
    await db.open(); // loads the registry
  });

  tearDown(() => db.close());

  // the order is part of the keys that are stored and synced
  test("composite keys keep their order", () {
    expect(
      {
        for (final table in db.syncRegistry.tables)
          if (table.keys.length > 1) table.name: table.keys,
      },
      {
        "score_annotations": ["score", "page"],
        "score_bookmarks": ["score", "page"],
        "genres": ["score", "genre"],
        "instruments": ["score", "instrument"],
        "score_tags": ["score", "tag"],
        "exercise_tags": ["exercise", "tag"],
      },
    );
  });

  test("every table syncs or is known to be local", () {
    final synced = {for (final table in db.syncRegistry.tables) table.name};
    final local = {
      for (final table in db.allTables)
        if (!synced.contains(table.actualTableName)) table.actualTableName,
    };
    expect(local, {
      "key_value",
      "log_message",
      "staged_exercise_files",
      "local_blobs",
      "_sync_rows",
      "_sync_dirty",
      "_sync_peers",
      "_sync_state",
    });
  });
}
