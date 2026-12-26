/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:sheetopia/data/repositories/practice/practice_repository.dart';
import 'package:sheetopia/data/repositories/scores/scores_repository.dart';
import 'package:sheetopia/data/repositories/setlists/setlists_repository.dart';
import 'package:sheetopia/data/repositories/sync/local_files.dart';
import 'package:sheetopia/data/repositories/sync/stored_rows.dart';
import 'package:sheetopia/data/services/database/database.dart';

/// Tells the repositories what sync has changed in the app tables and which
/// files have arrived.
class ShownChangesListener {
  final Database _db;
  final ScoresRepository _scoresRepo;
  final SetlistsRepository _setlistsRepo;
  final PracticeRepository _practiceRepo;

  late final List<StreamSubscription> _subscriptions;

  new({
    required this._db,
    required StoredRows storedRows,
    required LocalFiles localFiles,
    required this._scoresRepo,
    required this._setlistsRepo,
    required this._practiceRepo,
  }) {
    _subscriptions = [
      storedRows.changes.asyncMap(_announce).listen((_) {}),
      localFiles.added.asyncMap(_announceFile).listen((_) {}),
    ];
  }

  Future<void> dispose() async {
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
  }

  Future<void> _announceFile(String hash) async {
    _scoresRepo.remoteChangedScores(
      await _select(
        "scores",
        "id",
        "substr(file, 1, ${LocalFiles.hashLength})",
        {hash},
      ),
    );
  }

  Future<void> _announce(ShownChanges changes) async {
    Set<String> changed(String table) => {
      ...?changes.written[table],
      ...?changes.deleted[table],
    };

    final tags = changed("tags");
    final scores = {
      ...changed("scores"),
      for (final table in const [
        "score_annotations",
        "score_bookmarks",
        "genres",
        "instruments",
        "score_tags",
      ])
        ...changes.owners(table),
      ...await _select("score_tags", "score", "tag", tags),
    };
    _scoresRepo.remoteChangedTags(tags);
    _scoresRepo.remoteChangedScores(scores);
    _scoresRepo.announceDeletedScores({...?changes.deleted["scores"]});

    _setlistsRepo.remoteChangedSetlists({
      ...changed("setlists"),
      ...await _listsOf(changes, "setlist_entries", "setlist", "setlists"),
    });

    final categories = changed("exercise_categories");
    _practiceRepo.remoteChangedCategories(categories);
    _practiceRepo.remoteChangedExercises({
      ...changed("exercises"),
      ...changes.owners("exercise_tags"),
      ...await _select("exercise_tags", "exercise", "tag", tags),
      ...await _select("exercises", "id", "category", categories),
      ...await _listsOf(changes, "exercise_scores", "exercise", "exercises"),
    });
    _practiceRepo.remoteChangedRoutines({
      ...changed("practice_routines"),
      ...await _listsOf(
        changes,
        "practice_routine_entries",
        "routine",
        "practice_routines",
      ),
    });
    _practiceRepo.remoteChangedRecords(changed("practice_records"));
  }

  /// The lists whose entries have changed.
  Future<Set<String>> _listsOf(
    ShownChanges changes,
    String entries,
    String column,
    String lists,
  ) async {
    if (changes.deleted[entries]?.isNotEmpty ?? false) {
      final rows = await _db.customSelect("SELECT id FROM $lists").get();
      return {for (final row in rows) row.read("id")};
    }
    return _select(entries, column, "id", {...?changes.written[entries]});
  }

  /// The values of [column] in the rows of [table] where [key] is one of [keys].
  Future<Set<String>> _select(
    String table,
    String column,
    String key,
    Set<String> keys,
  ) async {
    if (keys.isEmpty) return const {};
    final rows = await _db
        .customSelect(
          "SELECT DISTINCT $column AS id FROM $table WHERE $key IN "
          "(SELECT value FROM json_each(?))",
          variables: [Variable.withString(jsonEncode(keys.toList()))],
        )
        .get();
    return {for (final row in rows) row.read("id")};
  }
}
