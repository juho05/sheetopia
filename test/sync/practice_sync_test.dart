/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sheetopia/data/repositories/encrypted_storage/encrypted_storage.dart';
import 'package:sheetopia/data/repositories/keyvalue/key_value_repository.dart';
import 'package:sheetopia/data/repositories/logger/log.dart';
import 'package:sheetopia/data/repositories/logger/log_repository.dart';
import 'package:sheetopia/data/repositories/practice/practice_repository.dart';
import 'package:sheetopia/data/repositories/scores/scores_repository.dart';
import 'package:sheetopia/data/repositories/setlists/setlists_repository.dart';
import 'package:sheetopia/data/repositories/sync/sync_repository.dart';
import 'package:sheetopia/data/services/database/database.dart';
import 'package:sheetopia/data/services/database/scores_table.dart';
import 'package:sheetopia/data/services/database/tags_table.dart';
import 'package:sheetopia/data/services/sync/models/exercise_categories.dart';
import 'package:sheetopia/data/services/sync/models/exercise_metadata.dart';
import 'package:sheetopia/data/services/sync/models/exercises.dart';
import 'package:sheetopia/data/services/sync/models/practice_routines.dart';
import 'package:sheetopia/data/services/sync/models/practice_records.dart';
import 'package:sheetopia/data/services/sync/models/score_metadata.dart';
import 'package:sheetopia/data/services/sync/models/scores.dart';
import 'package:sheetopia/data/services/sync/models/server_info.dart';
import 'package:sheetopia/data/services/sync/models/setlists.dart';
import 'package:sheetopia/data/services/sync/models/tags.dart';
import 'package:sheetopia/data/services/sync/models/update_score_result.dart';
import 'package:sheetopia/data/services/sync/sync_connection.dart';
import 'package:sheetopia/data/services/sync/sync_service.dart';
import 'package:sheetopia/data/services/pdf_validation_service.dart';
import 'package:sheetopia/data/services/thumbnail_service.dart';

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  final String root;

  _FakePathProvider(this.root);

  @override
  Future<String?> getApplicationSupportPath() async => root;

  @override
  Future<String?> getTemporaryPath() async => root;
}

class _InMemoryEncryptedStorage implements EncryptedStorage {
  final _values = <String, String>{};

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String value) async => _values[key] = value;

  @override
  Future<void> delete(String key) async => _values.remove(key);
}

typedef _Upload = ({String id, DateTime? writtenAt});

class _FakeSyncService extends SyncService {
  String apiVersion = "0.5.0";
  DateTime syncTime = DateTime.utc(2026, 9, 2, 16);

  List<ExerciseCategoryModel> categories = [];
  List<ExerciseModel> exercises = [];
  List<PracticeRoutineModel> routines = [];
  List<PracticeRecordModel> records = [];

  List<RemotelyDeleted> deletedTags = [];
  List<RemotelyDeleted> deletedCategories = [];
  List<RemotelyDeleted> deletedExercises = [];
  List<RemotelyDeleted> deletedRoutines = [];
  List<RemotelyDeleted> deletedRecords = [];

  final uploadedCategories = <_Upload>[];
  final uploadedExercises = <_Upload>[];
  final uploadedRoutines = <_Upload>[];
  final uploadedRecords = <_Upload>[];

  final uploadedExerciseTagIds = <String, List<String>>{};
  final uploadedExerciseScoreIds = <String, List<String>>{};
  final uploadedExerciseMetadata = <String, ExerciseMetadataModel>{};
  final uploadedExerciseCategoryIds = <String, String?>{};
  final uploadedRoutineEntries = <String, List<PracticeRoutineEntryModel>>{};
  final uploadedRecordMetadata = <String, PracticeRecordMetadataModel>{};
  final uploadedRoutineMetadata = <String, PracticeRoutineMetadataModel>{};

  final deletedOnServer = <String>[];

  final calls = <String>[];

  @override
  Future<ServerInfoModel> getServerInfo(Uri baseUri) async => ServerInfoModel(
    server: "sheetopia-sync",
    serverVersion: "0.0.0",
    apiVersion: apiVersion,
    time: syncTime,
  );

  @override
  Future<SyncConnection> login(
    Uri baseUri, {
    required String user,
    required String password,
  }) async => SyncConnection(baseUri: baseUri, authKey: "key");

  @override
  Future<String> getUser(SyncConnection con) async => "alice";

  @override
  Future<List<ScoreModel>> getScores(
    SyncConnection con, {
    DateTime? changedAfter,
  }) async {
    calls.add("getScores");
    return [];
  }

  @override
  Future<UpdateScoreResultModel?> updateScore(
    SyncConnection con,
    String scoreId, {
    required String title,
    required DateTime metadataUpdatedAt,
    required List<String> tagIds,
    required ScoreMetadataModel metadata,
    DateTime? writtenAt,
    ScoreType? type,
  }) async {
    calls.add("updateScore");
    return null;
  }

  @override
  Future<List<TagModel>> getTags(
    SyncConnection con, {
    DateTime? changedAfter,
  }) async => [];

  @override
  Future<List<SetlistModel>> getSetlists(
    SyncConnection con, {
    DateTime? changedAfter,
  }) async => [];

  @override
  Future<List<RemotelyDeleted>> getDeletedScores(
    SyncConnection con, {
    DateTime? since,
  }) async => [];

  @override
  Future<List<RemotelyDeleted>> getDeletedTags(
    SyncConnection con, {
    DateTime? since,
  }) async => deletedTags;

  @override
  Future<List<RemotelyDeleted>> getDeletedSetlists(
    SyncConnection con, {
    DateTime? since,
  }) async => [];

  @override
  Future<List<ExerciseCategoryModel>> getExerciseCategories(
    SyncConnection con, {
    DateTime? changedAfter,
  }) async => categories;

  @override
  Future<List<ExerciseModel>> getExercises(
    SyncConnection con, {
    DateTime? changedAfter,
  }) async {
    calls.add("getExercises");
    return exercises;
  }

  @override
  Future<List<PracticeRoutineModel>> getPracticeRoutines(
    SyncConnection con, {
    DateTime? changedAfter,
  }) async => routines;

  @override
  Future<List<PracticeRecordModel>> getPracticeRecords(
    SyncConnection con, {
    DateTime? changedAfter,
  }) async => records;

  @override
  Future<List<RemotelyDeleted>> getDeletedExerciseCategories(
    SyncConnection con, {
    DateTime? since,
  }) async => deletedCategories;

  @override
  Future<List<RemotelyDeleted>> getDeletedExercises(
    SyncConnection con, {
    DateTime? since,
  }) async => deletedExercises;

  @override
  Future<List<RemotelyDeleted>> getDeletedPracticeRoutines(
    SyncConnection con, {
    DateTime? since,
  }) async => deletedRoutines;

  @override
  Future<List<RemotelyDeleted>> getDeletedPracticeRecords(
    SyncConnection con, {
    DateTime? since,
  }) async => deletedRecords;

  @override
  Future<void> updateExerciseCategory(
    SyncConnection con,
    String categoryId, {
    required String name,
    required int position,
    required DateTime updatedAt,
    DateTime? writtenAt,
  }) async => uploadedCategories.add((id: categoryId, writtenAt: writtenAt));

  @override
  Future<void> updateExercise(
    SyncConnection con,
    String exerciseId, {
    required String name,
    required String? categoryId,
    required List<String> tagIds,
    required List<String> scoreIds,
    required ExerciseMetadataModel metadata,
    required DateTime updatedAt,
    DateTime? writtenAt,
  }) async {
    calls.add("updateExercise");
    uploadedExercises.add((id: exerciseId, writtenAt: writtenAt));
    uploadedExerciseTagIds[exerciseId] = tagIds;
    uploadedExerciseScoreIds[exerciseId] = scoreIds;
    uploadedExerciseMetadata[exerciseId] = metadata;
    uploadedExerciseCategoryIds[exerciseId] = categoryId;
  }

  @override
  Future<void> updatePracticeRoutine(
    SyncConnection con,
    String routineId, {
    required String name,
    required PracticeRoutineMetadataModel metadata,
    required List<PracticeRoutineEntryModel> entries,
    required DateTime updatedAt,
    DateTime? writtenAt,
  }) async {
    uploadedRoutines.add((id: routineId, writtenAt: writtenAt));
    uploadedRoutineEntries[routineId] = entries;
    uploadedRoutineMetadata[routineId] = metadata;
  }

  @override
  Future<void> updatePracticeRecord(
    SyncConnection con,
    String recordId, {
    required String exerciseId,
    required String? routineId,
    required String? routineEntryId,
    required PracticeRecordMetadataModel metadata,
    required DateTime updatedAt,
    DateTime? writtenAt,
  }) async {
    uploadedRecords.add((id: recordId, writtenAt: writtenAt));
    uploadedRecordMetadata[recordId] = metadata;
  }

  @override
  Future<void> deleteExerciseCategory(
    SyncConnection con,
    String categoryId,
  ) async => deletedOnServer.add(categoryId);

  @override
  Future<void> deleteExercise(SyncConnection con, String exerciseId) async =>
      deletedOnServer.add(exerciseId);

  @override
  Future<void> deletePracticeRoutine(
    SyncConnection con,
    String routineId,
  ) async => deletedOnServer.add(routineId);

  @override
  Future<void> deletePracticeRecord(
    SyncConnection con,
    String recordId,
  ) async => deletedOnServer.add(recordId);
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  TestWidgetsFlutterBinding.ensureInitialized();
  // the repository logs on every kept and every dropped row
  Log.init(LogRepository());
  Log.level = Level.error;

  late Directory tempDir;
  late Database db;
  late ScoresRepository scoresRepo;
  late SetlistsRepository setlistsRepo;
  late PracticeRepository practiceRepo;
  late _FakeSyncService service;
  late SyncRepository repo;

  const categoryId = "category-1";
  const exerciseId = "exercise-1";
  const routineId = "routine-1";
  const entryId = "routine-entry-1";
  const recordId = "record-1";
  const tagId = "tag-1";

  final deletedAt = DateTime.utc(2026, 9, 2, 15);
  final importedAt = deletedAt.add(const Duration(minutes: 5));
  final contentTime = DateTime.utc(2026, 1, 1);
  final remoteTime = DateTime.utc(2026, 2, 1);

  ExerciseMetadataModel metadata({
    String? description = "",
    String? instrument = "",
    int? targetBpm = 0,
    int? difficulty = 0,
  }) => ExerciseMetadataModel(
    description: description,
    source: "",
    sourceLink: "",
    instrument: instrument,
    difficulty: difficulty,
    targetBpm: targetBpm,
    progressResetAt: "",
  );

  Future<void> createCategory({DateTime? writtenAt, bool uploaded = true}) =>
      db.managers.exerciseCategoriesTable.create(
        (o) => o(
          id: categoryId,
          name: "Scales",
          position: 0,
          updatedAt: Value(contentTime),
          writtenAt: Value(writtenAt),
          uploaded: Value(uploaded),
        ),
      );

  Future<void> createExercise({
    DateTime? writtenAt,
    bool uploaded = true,
    String? category,
  }) => db.managers.exercisesTable.create(
    (o) => o(
      id: exerciseId,
      name: "C major",
      category: Value(category),
      description: const Value("Two octaves"),
      updatedAt: Value(contentTime),
      writtenAt: Value(writtenAt),
      uploaded: Value(uploaded),
    ),
  );

  Future<void> createRoutine({
    DateTime? writtenAt,
    bool uploaded = true,
    bool withEntry = false,
  }) async {
    await db.managers.practiceRoutinesTable.create(
      (o) => o(
        id: routineId,
        name: "Morning",
        updatedAt: Value(contentTime),
        writtenAt: Value(writtenAt),
        uploaded: Value(uploaded),
      ),
    );
    if (withEntry) {
      await db.managers.practiceRoutineEntriesTable.create(
        (o) => o(
          id: entryId,
          routine: routineId,
          exercise: exerciseId,
          position: 0,
          targetDuration: const Value(Duration(minutes: 5)),
        ),
      );
    }
  }

  Future<void> createRecord({
    DateTime? writtenAt,
    bool uploaded = true,
    DateTime? runningSince,
    String? notes,
  }) => db.managers.practiceRecordsTable.create(
    (o) => o(
      id: recordId,
      exercise: exerciseId,
      routine: const Value(routineId),
      routineEntry: const Value(entryId),
      startedAt: contentTime,
      duration: const Value(Duration(minutes: 3)),
      notes: Value(notes),
      runningSince: Value(runningSince),
      updatedAt: Value(contentTime),
      writtenAt: Value(writtenAt),
      uploaded: Value(uploaded),
    ),
  );

  // login kicks off a sync without awaiting it
  Future<void> syncAndWait() async {
    await repo.login(
      baseUri: Uri.parse("https://example.invalid"),
      user: "alice",
      password: "secret",
    );
    while (repo.state.value == SyncState.syncing ||
        repo.state.value == SyncState.none) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    expect(repo.state.value, SyncState.success);
  }

  Future<void> waitFor(bool Function() done) async {
    for (var i = 0; i < 2000 && !done(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    expect(done(), isTrue, reason: "timed out waiting for the sync");
  }

  Future<void> syncAgain() async {
    int exerciseFetches() =>
        service.calls.where((c) => c == "getExercises").length;
    final before = exerciseFetches();
    await repo.syncNow();
    await waitFor(() => exerciseFetches() > before);
    await waitFor(() => repo.state.value == SyncState.success);
  }

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp("sheetopia-practice-sync");
    PathProviderPlatform.instance = _FakePathProvider(tempDir.path);

    db = Database(NativeDatabase.memory());
    await db.customStatement("PRAGMA foreign_keys = ON");
    scoresRepo = ScoresRepository(
      db: db,
      thumbnailService: ThumbnailService(),
      pdfValidationService: const PdfValidationService(),
    );
    setlistsRepo = SetlistsRepository(db: db, scoresRepo: scoresRepo);
    practiceRepo = PracticeRepository(db: db, scoresRepo: scoresRepo);
    service = _FakeSyncService();
    repo = SyncRepository(
      scoresRepo: scoresRepo,
      setlistsRepo: setlistsRepo,
      practiceRepo: practiceRepo,
      keyValue: KeyValueRepository(database: db),
      db: db,
      syncService: service,
      thumbnailService: ThumbnailService(),
      encryptedStorage: _InMemoryEncryptedStorage(),
    );
  });

  tearDown(() async {
    await repo.logout();
    await db.close();
    await tempDir.delete(recursive: true);
  });

  test("local practice changes are uploaded", () async {
    await createCategory(uploaded: false);
    await createExercise(uploaded: false, category: categoryId);
    await createRoutine(uploaded: false, withEntry: true);
    await createRecord(uploaded: false, notes: "Tempo 104 BPM");

    await syncAndWait();

    expect(service.uploadedCategories, [(id: categoryId, writtenAt: null)]);
    expect(service.uploadedExercises, [(id: exerciseId, writtenAt: null)]);
    expect(service.uploadedRoutines, [(id: routineId, writtenAt: null)]);
    expect(service.uploadedRecords, [(id: recordId, writtenAt: null)]);
    expect(service.uploadedExerciseCategoryIds[exerciseId], categoryId);
    expect(
      service.uploadedExerciseMetadata[exerciseId]?.description,
      "Two octaves",
    );
    expect(service.uploadedRoutineEntries[routineId]?.single.id, entryId);
    expect(
      service.uploadedRoutineEntries[routineId]?.single.metadata.targetDuration,
      const Duration(minutes: 5).inMilliseconds,
    );
    expect(
      service.uploadedRecordMetadata[recordId]?.duration,
      const Duration(minutes: 3).inMilliseconds,
    );
    expect(service.uploadedRecordMetadata[recordId]?.startedAt, contentTime);
    expect(service.uploadedRecordMetadata[recordId]?.notes, "Tempo 104 BPM");

    expect(
      await db.managers.exercisesTable
          .filter((f) => f.id(exerciseId) & f.uploaded.isTrue())
          .count(),
      1,
      reason: "an accepted upload settles the local write",
    );
  });

  test("exercises go up before their scores and come down after", () async {
    await createExercise(uploaded: false);
    await db.managers.scoresTable.create(
      (o) => o(
        id: "score-1",
        title: "Title",
        searchText: " title ",
        fileDownloaded: true,
        fileType: FileType.pdf,
        fileUploaded: const Value(true),
        type: const Value(ScoreType.exercise),
      ),
    );
    await db.managers.exerciseScoresTable.create(
      (o) => o(exercise: exerciseId, score: "score-1", position: 0),
    );

    await syncAndWait();

    expect(service.calls, [
      "updateExercise",
      // bookmark backfill
      "getScores",
      "updateScore",
      "getScores",
      "getExercises",
    ]);
  });

  test("a server before 0.4 receives no practice data", () async {
    service.apiVersion = "0.3.0";
    await createCategory(uploaded: false);
    await createExercise(uploaded: false);

    await syncAndWait();

    expect(service.uploadedCategories, isEmpty);
    expect(service.uploadedExercises, isEmpty);
  });

  test("a 0.4 server receives exercises but no records", () async {
    service.apiVersion = "0.4.0";
    await createCategory(uploaded: false);
    await createExercise(uploaded: false, category: categoryId);
    await createRoutine(uploaded: false, withEntry: true);
    await createRecord(uploaded: false);

    await syncAndWait();

    expect(service.uploadedCategories, [(id: categoryId, writtenAt: null)]);
    expect(service.uploadedExercises, [(id: exerciseId, writtenAt: null)]);
    expect(service.uploadedRoutines, [(id: routineId, writtenAt: null)]);
    expect(service.uploadedRecords, isEmpty);
  });

  test("remote practice data is stored", () async {
    await db.managers.tagsTable.create(
      (o) => o(
        id: tagId,
        name: "Warm up",
        color: 1,
        type: const Value(TagType.exercise),
        updatedAt: Value(contentTime),
        uploaded: const Value(true),
      ),
    );
    service.categories = [
      ExerciseCategoryModel(
        id: categoryId,
        name: "Scales",
        position: 3,
        updatedAt: remoteTime,
      ),
    ];
    service.exercises = [
      ExerciseModel(
        id: exerciseId,
        name: "C major",
        categoryId: categoryId,
        tagIds: [tagId, "unknown-tag"],
        scoreIds: const ["score-2", "score-1"],
        metadata: metadata(description: "Two octaves", targetBpm: 90),
        updatedAt: remoteTime,
      ),
    ];
    service.routines = [
      PracticeRoutineModel(
        id: routineId,
        name: "Morning",
        metadata: PracticeRoutineMetadataModel(
          description: "Before breakfast",
          progressResetAt: remoteTime.toIso8601String(),
        ),
        entries: [
          PracticeRoutineEntryModel(
            id: entryId,
            exerciseId: exerciseId,
            metadata: PracticeRoutineEntryMetadataModel(
              extraNotes: "",
              defaultScoreId: "score-1",
              targetDuration: const Duration(minutes: 5).inMilliseconds,
            ),
          ),
          PracticeRoutineEntryModel(
            id: "entry-of-unknown-exercise",
            exerciseId: "unknown-exercise",
            metadata: PracticeRoutineEntryMetadataModel(
              extraNotes: "",
              defaultScoreId: "",
              targetDuration: 0,
            ),
          ),
        ],
        updatedAt: remoteTime,
      ),
    ];
    service.records = [
      PracticeRecordModel(
        id: recordId,
        exerciseId: exerciseId,
        routineId: routineId,
        routineEntryId: entryId,
        metadata: PracticeRecordMetadataModel(
          duration: const Duration(minutes: 3).inMilliseconds,
          startedAt: contentTime,
          notes: "Metronome 96 BPM",
        ),
        updatedAt: remoteTime,
      ),
    ];

    await syncAndWait();

    final category = await db.managers.exerciseCategoriesTable
        .filter((f) => f.id(categoryId))
        .getSingle();
    expect(category.position, 3);
    expect(category.uploaded, isTrue);

    final exercise = await db.managers.exercisesTable
        .filter((f) => f.id(exerciseId))
        .getSingle();
    expect(exercise.category, categoryId);
    expect(exercise.description, "Two octaves");
    expect(exercise.targetBpm, 90);
    expect(exercise.instrument, isNull, reason: "an empty field means unset");

    expect(
      await db.managers.exerciseTagsTable
          .filter((f) => f.exercise.id(exerciseId))
          .map((t) => t.tag)
          .get(),
      [tagId],
      reason: "a tag this device does not know is dropped",
    );
    final scores = await db.managers.exerciseScoresTable
        .filter((f) => f.exercise.id(exerciseId))
        .orderBy((o) => o.position.asc())
        .get();
    expect(scores.map((s) => s.score), ["score-2", "score-1"]);

    final entries = await db.managers.practiceRoutineEntriesTable
        .filter((f) => f.routine.id(routineId))
        .get();
    expect(entries.map((e) => e.id), [
      entryId,
    ], reason: "an entry of an unknown exercise is dropped");
    expect(entries.single.targetDuration, const Duration(minutes: 5));
    expect(entries.single.defaultScore, "score-1");

    final routine = await db.managers.practiceRoutinesTable
        .filter((f) => f.id(routineId))
        .getSingle();
    expect(routine.progressResetAt, remoteTime);

    final record = await db.managers.practiceRecordsTable
        .filter((f) => f.id(recordId))
        .getSingle();
    expect(record.routine, routineId);
    expect(record.routineEntry, entryId);
    expect(record.startedAt, contentTime);
    expect(record.duration, const Duration(minutes: 3));
    expect(record.notes, "Metronome 96 BPM");
    expect(record.uploaded, isTrue);
  });

  test("an older remote exercise does not overwrite the local one", () async {
    await createExercise();
    service.exercises = [
      ExerciseModel(
        id: exerciseId,
        name: "Renamed",
        categoryId: null,
        tagIds: const [],
        scoreIds: const [],
        metadata: metadata(),
        updatedAt: contentTime.subtract(const Duration(days: 1)),
      ),
    ];

    await syncAndWait();

    final exercise = await db.managers.exercisesTable
        .filter((f) => f.id(exerciseId))
        .getSingle();
    expect(exercise.name, "C major");
  });

  test("an exercise of an unknown category loses its category", () async {
    service.exercises = [
      ExerciseModel(
        id: exerciseId,
        name: "C major",
        categoryId: "unknown-category",
        tagIds: const [],
        scoreIds: const [],
        metadata: metadata(),
        updatedAt: remoteTime,
      ),
    ];

    await syncAndWait();

    final exercise = await db.managers.exercisesTable
        .filter((f) => f.id(exerciseId))
        .getSingle();
    expect(exercise.category, isNull);
  });

  test("an exercise gets its late category and tag on the next sync", () async {
    service.exercises = [
      ExerciseModel(
        id: exerciseId,
        name: "C major",
        categoryId: categoryId,
        tagIds: const [tagId],
        scoreIds: const [],
        metadata: metadata(),
        updatedAt: remoteTime,
      ),
    ];

    await syncAndWait();

    final settled = await db.managers.exercisesTable
        .filter((f) => f.id(exerciseId))
        .getSingle();
    expect(settled.category, isNull);
    expect(await db.managers.exerciseTagsTable.count(), 0);

    service.categories = [
      ExerciseCategoryModel(
        id: categoryId,
        name: "Scales",
        position: 0,
        updatedAt: remoteTime,
      ),
    ];
    await db.managers.tagsTable.create(
      (o) => o(
        id: tagId,
        name: "Warm up",
        color: 1,
        type: const Value(TagType.exercise),
        updatedAt: Value(contentTime),
        uploaded: const Value(true),
      ),
    );
    await syncAgain();

    final linked = await db.managers.exercisesTable
        .filter((f) => f.id(exerciseId))
        .getSingle();
    expect(linked.category, categoryId);
    expect(linked.updatedAt, remoteTime);
    expect(await db.managers.exerciseTagsTable.map((t) => t.tag).get(), [
      tagId,
    ]);
  });

  test("a routine gets its late exercise entry on the next sync", () async {
    service.routines = [
      PracticeRoutineModel(
        id: routineId,
        name: "Morning",
        metadata: PracticeRoutineMetadataModel(
          description: null,
          progressResetAt: null,
        ),
        entries: [
          PracticeRoutineEntryModel(
            id: entryId,
            exerciseId: exerciseId,
            metadata: PracticeRoutineEntryMetadataModel(
              extraNotes: "",
              defaultScoreId: "",
              targetDuration: 0,
            ),
          ),
        ],
        updatedAt: remoteTime,
      ),
    ];

    await syncAndWait();

    expect(await db.managers.practiceRoutineEntriesTable.count(), 0);

    service.exercises = [
      ExerciseModel(
        id: exerciseId,
        name: "C major",
        categoryId: null,
        tagIds: const [],
        scoreIds: const [],
        metadata: metadata(),
        updatedAt: remoteTime,
      ),
    ];
    await syncAgain();

    final routine = await db.managers.practiceRoutinesTable
        .filter((f) => f.id(routineId))
        .getSingle();
    expect(routine.updatedAt, remoteTime);
    expect(
      await db.managers.practiceRoutineEntriesTable.map((e) => e.id).get(),
      [entryId],
    );
  });

  test("a deleted category unlinks its exercises", () async {
    await createCategory();
    await createExercise(category: categoryId);
    service.deletedCategories = [(id: categoryId, deletedAt: deletedAt)];

    await syncAndWait();

    expect(
      await db.managers.exerciseCategoriesTable
          .filter((f) => f.id(categoryId))
          .count(),
      0,
    );
    final exercise = await db.managers.exercisesTable
        .filter((f) => f.id(exerciseId))
        .getSingle();
    expect(exercise.category, isNull);
  });

  test("a deleted exercise loses its routine entries", () async {
    await createExercise();
    await createRoutine(withEntry: true);
    service.deletedExercises = [(id: exerciseId, deletedAt: deletedAt)];

    await syncAndWait();

    expect(
      await db.managers.exercisesTable.filter((f) => f.id(exerciseId)).count(),
      0,
    );
    expect(
      await db.managers.practiceRoutineEntriesTable
          .filter((f) => f.id(entryId))
          .count(),
      0,
    );
    expect(
      await db.managers.practiceRoutinesTable
          .filter((f) => f.id(routineId))
          .count(),
      1,
      reason: "only the entry goes, the routine stays",
    );
  });

  test("a deleted tag drops it from its exercises too", () async {
    await createExercise();
    await db.managers.tagsTable.create(
      (o) => o(
        id: tagId,
        name: "Warm up",
        color: 0,
        updatedAt: Value(contentTime),
        uploaded: const Value(true),
      ),
    );
    await db.managers.exerciseTagsTable.create(
      (o) => o(exercise: exerciseId, tag: tagId),
    );
    service.deletedTags = [(id: tagId, deletedAt: deletedAt)];

    final announced = <String>{};
    practiceRepo.updatedExerciseIds.listen(announced.addAll);

    await syncAndWait();

    expect(
      await db.managers.exerciseTagsTable
          .filter((f) => f.exercise.id(exerciseId))
          .count(),
      0,
    );
    await waitFor(() => announced.contains(exerciseId));
  });

  test("a deleted exercise renumbers the remaining routine entries", () async {
    await createExercise();
    await createRoutine(withEntry: true);
    await db.managers.exercisesTable.create(
      (o) =>
          o(id: "exercise-2", name: "G major", updatedAt: Value(contentTime)),
    );
    await db.managers.practiceRoutineEntriesTable.create(
      (o) => o(
        id: "routine-entry-2",
        routine: routineId,
        exercise: "exercise-2",
        position: 1,
      ),
    );
    service.deletedExercises = [(id: exerciseId, deletedAt: deletedAt)];

    await syncAndWait();

    final entries = await db.managers.practiceRoutineEntriesTable
        .filter((f) => f.routine.id(routineId))
        .get();
    expect(entries.single.id, "routine-entry-2");
    expect(entries.single.position, 0);
  });

  test("a deleted routine and record are removed locally", () async {
    await createRoutine();
    await createExercise();
    await createRecord();
    service.deletedRoutines = [(id: routineId, deletedAt: deletedAt)];
    service.deletedRecords = [(id: recordId, deletedAt: deletedAt)];

    await syncAndWait();

    expect(
      await db.managers.practiceRoutinesTable
          .filter((f) => f.id(routineId))
          .count(),
      0,
    );
    expect(
      await db.managers.practiceRecordsTable
          .filter((f) => f.id(recordId))
          .count(),
      0,
    );
  });

  test("imported practice rows survive their tombstones", () async {
    await createCategory(writtenAt: importedAt);
    await createExercise(writtenAt: importedAt, category: categoryId);
    await createRoutine(writtenAt: importedAt, withEntry: true);
    await createRecord(writtenAt: importedAt);
    service.deletedCategories = [(id: categoryId, deletedAt: deletedAt)];
    service.deletedExercises = [(id: exerciseId, deletedAt: deletedAt)];
    service.deletedRoutines = [(id: routineId, deletedAt: deletedAt)];
    service.deletedRecords = [(id: recordId, deletedAt: deletedAt)];

    await syncAndWait();

    expect(
      await db.managers.exercisesTable.filter((f) => f.id(exerciseId)).count(),
      1,
    );
    expect(service.uploadedCategories, [
      (id: categoryId, writtenAt: importedAt),
    ]);
    expect(service.uploadedExercises, [
      (id: exerciseId, writtenAt: importedAt),
    ]);
    expect(service.uploadedRoutines, [(id: routineId, writtenAt: importedAt)]);
    expect(service.uploadedRecords, [(id: recordId, writtenAt: importedAt)]);
  });

  test("local deletions are pushed to the server", () async {
    await createCategory();
    await createExercise(category: categoryId);
    await createRoutine(withEntry: true);
    await syncAndWait();

    await practiceRepo.deleteRoutine(routineId);
    await practiceRepo.deleteExercise(exerciseId);
    await practiceRepo.deleteCategory(categoryId);

    // the delete streams reach the sync repository first and would reschedule the sync
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await repo.syncNow();
    await waitFor(() => service.deletedOnServer.length == 3);

    expect(service.deletedOnServer, [routineId, exerciseId, categoryId]);
    expect(await db.managers.deletedExercisesTable.count(), 0);
    expect(await db.managers.deletedPracticeRoutinesTable.count(), 0);
    expect(await db.managers.deletedExerciseCategoriesTable.count(), 0);
  });

  test("a running record is uploaded with its last checkpoint", () async {
    await createExercise();
    final runningSince = DateTime.now().toUtc();
    await createRecord(uploaded: false, runningSince: runningSince);

    await syncAndWait();

    expect(service.uploadedRecords, [(id: recordId, writtenAt: null)]);
    expect(
      service.uploadedRecordMetadata[recordId]?.duration,
      const Duration(minutes: 3).inMilliseconds,
    );
    final record = await db.managers.practiceRecordsTable
        .filter((f) => f.id(recordId))
        .getSingle();
    expect(record.runningSince, runningSince, reason: "it keeps running");
    expect(record.uploaded, isTrue);
  });

  test("the echo of a running record leaves it alone", () async {
    await createExercise();
    final runningSince = DateTime.now().toUtc();
    await createRecord(runningSince: runningSince);
    service.records = [
      PracticeRecordModel(
        id: recordId,
        exerciseId: exerciseId,
        routineId: routineId,
        routineEntryId: entryId,
        metadata: PracticeRecordMetadataModel(
          duration: const Duration(minutes: 1).inMilliseconds,
          startedAt: contentTime,
          notes: "",
        ),
        updatedAt: contentTime,
      ),
    ];

    await syncAndWait();

    final record = await db.managers.practiceRecordsTable
        .filter((f) => f.id(recordId))
        .getSingle();
    expect(record.duration, const Duration(minutes: 3));
    expect(record.runningSince, runningSince);
  });

  test("a newer remote record keeps the local stopwatch running", () async {
    await createExercise();
    final runningSince = DateTime.now().toUtc();
    await createRecord(runningSince: runningSince);
    service.records = [
      PracticeRecordModel(
        id: recordId,
        exerciseId: exerciseId,
        routineId: routineId,
        routineEntryId: entryId,
        metadata: PracticeRecordMetadataModel(
          duration: const Duration(minutes: 7).inMilliseconds,
          startedAt: contentTime,
          notes: "",
        ),
        updatedAt: remoteTime,
      ),
    ];

    await syncAndWait();

    final record = await db.managers.practiceRecordsTable
        .filter((f) => f.id(recordId))
        .getSingle();
    expect(record.duration, const Duration(minutes: 7));
    expect(record.runningSince, runningSince);
  });

  test("remote record without notes field preserves local notes", () async {
    await createExercise();
    await createRecord(notes: "Keep these notes");
    service.records = [
      PracticeRecordModel(
        id: recordId,
        exerciseId: exerciseId,
        routineId: routineId,
        routineEntryId: entryId,
        metadata: PracticeRecordMetadataModel(
          duration: const Duration(minutes: 6).inMilliseconds,
          startedAt: contentTime,
          notes: null,
        ),
        updatedAt: remoteTime,
      ),
    ];

    await syncAndWait();

    final record = await db.managers.practiceRecordsTable
        .filter((f) => f.id(recordId))
        .getSingle();
    expect(record.duration, const Duration(minutes: 6));
    expect(record.notes, "Keep these notes");
  });

  test("remote record with empty notes clears local notes", () async {
    await createExercise();
    await createRecord(notes: "Old notes");
    service.records = [
      PracticeRecordModel(
        id: recordId,
        exerciseId: exerciseId,
        routineId: routineId,
        routineEntryId: entryId,
        metadata: PracticeRecordMetadataModel(
          duration: const Duration(minutes: 3).inMilliseconds,
          startedAt: contentTime,
          notes: "",
        ),
        updatedAt: remoteTime,
      ),
    ];

    await syncAndWait();

    final record = await db.managers.practiceRecordsTable
        .filter((f) => f.id(recordId))
        .getSingle();
    expect(record.notes, isNull);
  });

  test("a discarded record is deleted on the server", () async {
    await createExercise();
    await createRecord();
    await syncAndWait();

    await practiceRepo.discardRecord((await practiceRepo.getRecord(recordId))!);

    await Future<void>.delayed(const Duration(milliseconds: 50));
    await repo.syncNow();
    await waitFor(() => service.deletedOnServer.isNotEmpty);

    expect(service.deletedOnServer, [recordId]);
    expect(await db.managers.deletedPracticeRecordsTable.count(), 0);
  });

  test("a progress reset travels with the routine and exercise", () async {
    await createExercise();
    await createRoutine(withEntry: true);
    await syncAndWait();

    await practiceRepo.resetRoutineProgress(routineId);
    await practiceRepo.resetExerciseProgress(exerciseId);
    final routine = await db.managers.practiceRoutinesTable
        .filter((f) => f.id(routineId))
        .getSingle();
    final exercise = await db.managers.exercisesTable
        .filter((f) => f.id(exerciseId))
        .getSingle();

    await Future<void>.delayed(const Duration(milliseconds: 50));
    await repo.syncNow();
    await waitFor(
      () =>
          service.uploadedRoutines.isNotEmpty &&
          service.uploadedExercises.isNotEmpty,
    );

    expect(
      DateTime.parse(
        service.uploadedRoutineMetadata[routineId]!.progressResetAt!,
      ),
      routine.progressResetAt,
    );
    expect(
      DateTime.parse(
        service.uploadedExerciseMetadata[exerciseId]!.progressResetAt!,
      ),
      exercise.progressResetAt,
    );
  });

  test("an unset remote progress reset clears the local one", () async {
    await db.managers.exercisesTable.create(
      (o) => o(
        id: exerciseId,
        name: "C major",
        progressResetAt: Value(contentTime),
        updatedAt: Value(contentTime),
        uploaded: const Value(true),
      ),
    );
    service.exercises = [
      ExerciseModel(
        id: exerciseId,
        name: "C major",
        categoryId: null,
        tagIds: const [],
        scoreIds: const [],
        metadata: metadata(),
        updatedAt: remoteTime,
      ),
    ];

    await syncAndWait();

    final exercise = await db.managers.exercisesTable
        .filter((f) => f.id(exerciseId))
        .getSingle();
    expect(exercise.progressResetAt, isNull);
  });

  Future<int?> syncedDifficulty({
    required int local,
    required int? remote,
  }) async {
    await db.managers.exercisesTable.create(
      (o) => o(
        id: exerciseId,
        name: "C major",
        difficulty: Value(local),
        updatedAt: Value(contentTime),
        uploaded: const Value(true),
      ),
    );
    service.exercises = [
      ExerciseModel(
        id: exerciseId,
        name: "C major",
        categoryId: null,
        tagIds: const [],
        scoreIds: const [],
        metadata: metadata(difficulty: remote),
        updatedAt: remoteTime,
      ),
    ];
    await syncAndWait();
    return (await db.managers.exercisesTable
            .filter((f) => f.id(exerciseId))
            .getSingle())
        .difficulty;
  }

  test("a remote exercise difficulty is applied", () async {
    expect(await syncedDifficulty(local: 2, remote: 5), 5);
  });

  test("a remote exercise without a difficulty keeps the local one", () async {
    expect(await syncedDifficulty(local: 2, remote: null), 2);
  });
}
