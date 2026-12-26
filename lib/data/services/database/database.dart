/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:logger/logger.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sheetopia/data/services/database/blob_registry.dart';
import 'package:sheetopia/data/services/database/deleted_exercise_categories_table.dart';
import 'package:sheetopia/data/services/database/deleted_exercises_table.dart';
import 'package:sheetopia/data/services/database/deleted_practice_records_table.dart';
import 'package:sheetopia/data/services/database/deleted_practice_routines_table.dart';
import 'package:sheetopia/data/services/database/deleted_scores_table.dart';
import 'package:sheetopia/data/services/database/deleted_tags_table.dart';
import 'package:sheetopia/data/services/database/duration_converter.dart';
import 'package:sheetopia/data/services/database/exercise_categories_table.dart';
import 'package:sheetopia/data/services/database/exercises_table.dart';
import 'package:sheetopia/data/services/database/genres_table.dart';
import 'package:sheetopia/data/services/database/instruments_table.dart';
import 'package:sheetopia/data/services/database/key_value_table.dart';
import 'package:sheetopia/data/services/database/local_blobs.dart';
import 'package:sheetopia/data/services/database/log_interceptor.dart';
import 'package:sheetopia/data/services/database/log_level_converter.dart';
import 'package:sheetopia/data/services/database/log_message.dart';
import 'package:sheetopia/data/services/database/practice_records_table.dart';
import 'package:sheetopia/data/services/database/practice_routines_table.dart';
import 'package:sheetopia/data/services/database/score_bookmarks_table.dart';
import 'package:sheetopia/data/services/database/scores_table.dart';
import 'package:sheetopia/data/services/database/setlists_table.dart';
import 'package:sheetopia/data/services/database/sync_dirty.dart';
import 'package:sheetopia/data/services/database/sync_peers.dart';
import 'package:sheetopia/data/services/database/sync_rows.dart';
import 'package:sheetopia/data/services/database/sync_state.dart';
import 'package:sheetopia/data/services/database/tags_table.dart';
import 'package:sheetopia/data/services/sync/models/next_head.dart';
import 'package:sheetopia/data/services/sync/models/sync_archive.dart';
import 'package:sheetopia/data/services/sync/models/sync_file.dart';
import 'package:uuid/uuid.dart';

import 'database.steps.dart';

part 'database.g.dart';

class DatabaseDowngradeException implements Exception {
  final int from;
  final int to;

  const DatabaseDowngradeException({required this.from, required this.to});

  @override
  String toString() =>
      "DatabaseDowngradeException: database schema version $from is newer "
      "than the supported version $to";
}

@DriftDatabase(
  tables: [
    ScoresTable,
    GenresTable,
    InstrumentsTable,
    TagsTable,
    ScoreTagsTable,
    KeyValueTable,
    DeletedTagsTable,
    DeletedScoresTable,
    LogMessageTable,
    SetlistsTable,
    SetlistEntriesTable,
    DeletedSetlistsTable,
    ExerciseCategoriesTable,
    ExercisesTable,
    ExerciseScoresTable,
    ExerciseTagsTable,
    PracticeRoutinesTable,
    PracticeRoutineEntriesTable,
    PracticeRecordsTable,
    DeletedExerciseCategoriesTable,
    DeletedExercisesTable,
    DeletedPracticeRoutinesTable,
    DeletedPracticeRecordsTable,
    ScoreBookmarksTable,
    SyncRowsTable,
    SyncDirtyTable,
    SyncPeersTable,
    SyncStateTable,
    LocalBlobsTable,
    BlobRegistryTable,
  ],
)
class Database extends _$Database {
  Database([QueryExecutor? executor]) : super(executor ?? _openConnection());

  @override
  int get schemaVersion => 23;

  DatabaseDowngradeException? _downgrade;

  Future<void> open() async {
    try {
      await customSelect("SELECT 1").get();
    } catch (_, st) {
      // drift forwards migration errors from its isolate as strings
      if (_downgrade case final downgrade?) {
        Error.throwWithStackTrace(downgrade, st);
      }
      rethrow;
    }
  }

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) => transaction(() async {
      await m.createAll();
      await into(syncStateTable).insert(const SyncStateTableCompanion());
      // Drift writes the version only after beforeOpen. If the app was killed
      // before that, it would create everything again and fail.
      await customStatement("PRAGMA user_version = $schemaVersion");
    }),
    onUpgrade: (m, from, to) async {
      if (from > to) {
        throw _downgrade = DatabaseDowngradeException(from: from, to: to);
      }
      await customStatement("PRAGMA foreign_keys = OFF");
      await transaction(
        () async => m.runMigrationSteps(
          from: from,
          to: to,
          steps: migrationSteps(
            from1To2: (m, schema) async {
              await m.addColumn(schema.scores, schema.scores.notes);
            },
            from2To3: (m, schema) async {
              await m.createTable(schema.logMessage);
            },
            from3To4: (m, schema) async {
              await m.alterTable(
                TableMigration(
                  schema.scores,
                  newColumns: [
                    schema.scores.lastOpened,
                    schema.scores.recentTime,
                  ],
                  columnTransformer: {
                    schema.scores.lastOpened: const CustomExpression(
                      "MAX(metadata_updated_at,file_updated_at)",
                    ),
                  },
                ),
              );
              await m.createIndex(
                Index(
                  'recent_time_index',
                  'CREATE INDEX recent_time_index ON scores (recent_time)',
                ),
              );
            },
            from4To5: (m, schema) async {
              await m.createTable(schema.annotations);
            },
            from5To6: (m, schema) async {
              await m.addColumn(schema.scores, schema.scores.annotations);
              await m.deleteTable('annotations');
            },
            from6To7: (m, schema) async {
              await m.createTable(schema.setlists);
              await m.createTable(schema.setlistEntries);
              await m.createTable(schema.deletedSetlists);
            },
            from7To8: (m, schema) async {
              await m.addColumn(schema.scores, schema.scores.writtenAt);
              await m.addColumn(schema.tags, schema.tags.writtenAt);
              await m.addColumn(schema.setlists, schema.setlists.writtenAt);
            },
            from8To9: (m, schema) async {
              await m.addColumn(schema.scores, schema.scores.source);
              await m.addColumn(schema.scores, schema.scores.sourceLink);
            },
            from9To10: (m, schema) async {
              await m.addColumn(schema.tags, schema.tags.type);

              await m.createTable(schema.exerciseCategories);
              await m.createTable(schema.exercises);
              await m.createTable(schema.exerciseScores);
              await m.createTable(schema.exerciseTags);
              await m.createTable(schema.practiceRoutines);
              await m.createTable(schema.practiceRoutineEntries);
              await m.createTable(schema.practiceSessions);
              await m.createTable(schema.practiceSessionEntries);
              await m.createTable(schema.deletedExerciseCategories);
              await m.createTable(schema.deletedExercises);
              await m.createTable(schema.deletedPracticeRoutines);
              await m.createTable(schema.deletedPracticeSessions);

              await m.createIndex(schema.exercisesCategoryIndex);
              await m.createIndex(schema.exerciseScoresScoreIndex);
              await m.createIndex(schema.practiceRoutineEntriesRoutineIndex);
              await m.createIndex(schema.practiceRoutineEntriesExerciseIndex);
              await m.createIndex(schema.practiceSessionsStartedAtIndex);
              await m.createIndex(schema.practiceSessionsRoutineIndex);
              await m.createIndex(schema.practiceSessionEntriesExerciseIndex);
              await m.createIndex(
                schema.practiceSessionEntriesRoutineEntryIndex,
              );
            },
            from10To11: (m, schema) async {
              await m.addColumn(schema.scores, schema.scores.type);
            },
            from11To12: (m, schema) async {
              await m.dropColumn(schema.exerciseScores, "name");
              await m.dropColumn(schema.exerciseScores, "owned");
            },
            from12To13: (m, schema) async {
              await m.alterTable(
                TableMigration(
                  schema.practiceSessionEntries,
                  newColumns: [schema.practiceSessionEntries.startedAt],
                  columnTransformer: {
                    schema.practiceSessionEntries.startedAt:
                        const CustomExpression(
                          "(SELECT started_at FROM practice_sessions "
                          "WHERE practice_sessions.id = session)",
                        ),
                  },
                ),
              );
            },
            from13To14: (m, schema) async {
              await m.addColumn(schema.scores, schema.scores.status);
              await m.createIndex(schema.statusIndex);
            },
            from14To15: (m, schema) async {
              await m.createTable(schema.practiceRecords);
              await m.createTable(schema.deletedPracticeRecords);
              await m.createIndex(schema.practiceRecordsStartedAtIndex);
              await m.createIndex(schema.practiceRecordsExerciseIndex);
              await m.createIndex(schema.practiceRecordsRoutineIndex);
              await m.addColumn(
                schema.practiceRoutines,
                schema.practiceRoutines.progressResetAt,
              );
              await m.addColumn(
                schema.exercises,
                schema.exercises.progressResetAt,
              );

              await m.deleteTable("practice_session_entries");
              await m.deleteTable("practice_sessions");
              await m.deleteTable("deleted_practice_sessions");
            },
            from15To16: (m, schema) async {
              await m.alterTable(
                TableMigration(
                  schema.scores,
                  newColumns: [schema.scores.insertedAt],
                  columnTransformer: {
                    schema.scores.insertedAt: Variable(DateTime.now().toUtc()),
                  },
                ),
              );
            },
            from16To17: (m, schema) async {
              await m.createIndex(schema.exerciseTagsTagIndex);
              await m.createIndex(
                schema.practiceRecordsStartedAtJuliandayIndex,
              );
            },
            from17To18: (m, schema) async {
              await m.addColumn(schema.scores, schema.scores.arranger);
              await m.addColumn(schema.scores, schema.scores.difficulty);
              await m.addColumn(schema.scores, schema.scores.partOf);
              await m.addColumn(schema.scores, schema.scores.musicalKey);
              await m.addColumn(schema.exercises, schema.exercises.difficulty);
            },
            from18To19: (m, schema) async {
              await m.alterTable(
                TableMigration(
                  schema.scores,
                  newColumns: [
                    schema.scores.processingVersion,
                    schema.scores.backgroundColor,
                  ],
                ),
              );
            },
            from19To20: (m, schema) async {
              await m.addColumn(schema.scores, schema.scores.marginLeft);
              await m.addColumn(schema.scores, schema.scores.marginTop);
              await m.addColumn(schema.scores, schema.scores.marginRight);
              await m.addColumn(schema.scores, schema.scores.marginBottom);
            },
            from20To21: (m, schema) async {
              await m.addColumn(schema.scores, schema.scores.cropExcluded);
            },
            from21To22: (m, schema) async {
              await m.createTable(schema.scoreBookmarks);
            },
            from22To23: (m, schema) async {
              await m.createTable(schema.syncRows);
              await m.createIndex(schema.syncRowsFiles);
              await m.createIndex(schema.syncRowsSeq);
              await m.createIndex(schema.syncRowsIncomplete);
              await m.createTable(schema.syncDirty);
              await m.createTable(schema.syncPeers);
              await m.createTable(schema.syncState);
              await customStatement("INSERT INTO _sync_state DEFAULT VALUES");
              await m.createTable(schema.localBlobs);
              await m.createTable(schema.blobRegistry);
            },
          ),
        ),
      );
      if (kDebugMode) {
        // Fail if the migration broke foreign keys
        final wrongForeignKeys = await customSelect(
          'PRAGMA foreign_key_check',
        ).get();
        assert(
          wrongForeignKeys.isEmpty,
          '${wrongForeignKeys.map((e) => e.data)}',
        );
      }

      await customStatement("PRAGMA foreign_keys = ON");
    },
    beforeOpen: (details) async {
      await customStatement("PRAGMA foreign_keys = ON");
      await customStatement("PRAGMA journal_mode = WAL");
      await customStatement("PRAGMA busy_timeout = 5000");
    },
  );

  static QueryExecutor _openConnection() {
    var db = driftDatabase(
      name: 'sheetopia_database',
      native: const DriftNativeOptions(
        databaseDirectory: getApplicationSupportDirectory,
      ),
    );
    db = db.interceptWith(LogInterceptor());
    return db;
  }

  Future<void> clearProcessingResult(String scoreId) {
    return managers.scoresTable
        .filter((f) => f.id(scoreId))
        .update(
          (o) => o(
            processingVersion: const Value(null),
            backgroundColor: const Value(null),
            marginLeft: const Value(null),
            marginTop: const Value(null),
            marginRight: const Value(null),
            marginBottom: const Value(null),
          ),
        );
  }

  static const Uuid uuid = Uuid();

  String newId() {
    return uuid.v4();
  }
}
