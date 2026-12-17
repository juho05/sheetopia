/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sheetopia/data/repositories/encrypted_storage/encrypted_storage.dart';
import 'package:logger/logger.dart';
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
import 'package:sheetopia/data/services/sync/exceptions.dart';
import 'package:sheetopia/data/services/sync/models/exercise_categories.dart';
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

typedef _ScoreUpload = ({String id, DateTime? writtenAt});

class _FakeSyncService extends SyncService {
  String apiVersion = "0.3.0";
  DateTime syncTime = DateTime.utc(2026, 7, 28, 16);

  List<TagModel> tags = [];
  List<ScoreModel> scores = [];

  List<RemotelyDeleted> deletedScores = [];
  List<RemotelyDeleted> deletedTags = [];
  List<RemotelyDeleted> deletedSetlists = [];

  final uploadedScores = <_ScoreUpload>[];
  final uploadedTags = <_ScoreUpload>[];

  final uploadedScoreTypes = <String, ScoreType?>{};
  final uploadedScoreMetadata = <String, ScoreMetadataModel>{};
  final uploadedScoreFiles = <String>[];
  final uploadedTagTypes = <String, TagType?>{};
  final uploadedSetlists = <_ScoreUpload>[];

  final deletedOnServer = <String>[];

  bool userEndpointMissing = false;

  Completer<void>? scoresGate;
  int scoresRequests = 0;
  final scoresChangedAfter = <DateTime?>[];
  int _runningScoresRequests = 0;
  int maxParallelScoresRequests = 0;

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
  Future<String> getUser(SyncConnection con) async {
    if (userEndpointMissing) throw const NotFoundException();
    return "alice";
  }

  @override
  Future<List<RemotelyDeleted>> getDeletedScores(
    SyncConnection con, {
    DateTime? since,
  }) async => deletedScores;

  @override
  Future<List<RemotelyDeleted>> getDeletedTags(
    SyncConnection con, {
    DateTime? since,
  }) async => deletedTags;

  @override
  Future<List<RemotelyDeleted>> getDeletedSetlists(
    SyncConnection con, {
    DateTime? since,
  }) async => deletedSetlists;

  @override
  Future<List<ScoreModel>> getScores(
    SyncConnection con, {
    DateTime? changedAfter,
  }) async {
    scoresRequests++;
    scoresChangedAfter.add(changedAfter);
    _runningScoresRequests++;
    if (_runningScoresRequests > maxParallelScoresRequests) {
      maxParallelScoresRequests = _runningScoresRequests;
    }
    try {
      await scoresGate?.future;
      return scores;
    } finally {
      _runningScoresRequests--;
    }
  }

  @override
  Future<List<TagModel>> getTags(
    SyncConnection con, {
    DateTime? changedAfter,
  }) async => tags;

  @override
  Future<List<SetlistModel>> getSetlists(
    SyncConnection con, {
    DateTime? changedAfter,
  }) async => [];

  @override
  Future<List<ExerciseCategoryModel>> getExerciseCategories(
    SyncConnection con, {
    DateTime? changedAfter,
  }) async => [];

  @override
  Future<List<ExerciseModel>> getExercises(
    SyncConnection con, {
    DateTime? changedAfter,
  }) async => [];

  @override
  Future<List<PracticeRoutineModel>> getPracticeRoutines(
    SyncConnection con, {
    DateTime? changedAfter,
  }) async => [];

  @override
  Future<List<PracticeRecordModel>> getPracticeRecords(
    SyncConnection con, {
    DateTime? changedAfter,
  }) async => [];

  @override
  Future<List<RemotelyDeleted>> getDeletedExerciseCategories(
    SyncConnection con, {
    DateTime? since,
  }) async => [];

  @override
  Future<List<RemotelyDeleted>> getDeletedExercises(
    SyncConnection con, {
    DateTime? since,
  }) async => [];

  @override
  Future<List<RemotelyDeleted>> getDeletedPracticeRoutines(
    SyncConnection con, {
    DateTime? since,
  }) async => [];

  @override
  Future<List<RemotelyDeleted>> getDeletedPracticeRecords(
    SyncConnection con, {
    DateTime? since,
  }) async => [];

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
    uploadedScores.add((id: scoreId, writtenAt: writtenAt));
    uploadedScoreTypes[scoreId] = type;
    uploadedScoreMetadata[scoreId] = metadata;
    if (writtenAt == null) return null;
    return UpdateScoreResultModel(hasFile: false);
  }

  @override
  Future<void> updateTag(
    SyncConnection con,
    String tagId, {
    required String name,
    required int color,
    required DateTime updatedAt,
    DateTime? writtenAt,
    TagType? type,
  }) async {
    uploadedTags.add((id: tagId, writtenAt: writtenAt));
    uploadedTagTypes[tagId] = type;
  }

  @override
  Future<void> updateSetlist(
    SyncConnection con,
    String setlistId, {
    required String name,
    required List<String> scoreIds,
    required DateTime updatedAt,
    DateTime? writtenAt,
  }) async => uploadedSetlists.add((id: setlistId, writtenAt: writtenAt));

  @override
  Future<void> deleteScore(SyncConnection con, String scoreId) async =>
      deletedOnServer.add(scoreId);

  @override
  Future<void> deleteTag(SyncConnection con, String tagId) async =>
      deletedOnServer.add(tagId);

  @override
  Future<void> deleteSetlist(SyncConnection con, String setlistId) async =>
      deletedOnServer.add(setlistId);

  @override
  Future<void> uploadScoreFile(
    SyncConnection con,
    String scoreId, {
    required File file,
    required DateTime updatedAt,
    required FileType fileType,
  }) async => uploadedScoreFiles.add(scoreId);

  @override
  Future<void> downloadScoreFile(
    SyncConnection con,
    String scoreId, {
    required File target,
    required FileType fileType,
  }) async => await target.writeAsString("pdf");
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  TestWidgetsFlutterBinding.ensureInitialized();
  // the repository logs on every kept and every discarded row
  Log.init(LogRepository());
  Log.level = Level.error;

  late Directory tempDir;
  late Database db;
  late ScoresRepository scoresRepo;
  late SetlistsRepository setlistsRepo;
  late PracticeRepository practiceRepo;
  late _FakeSyncService service;
  late SyncRepository repo;
  late _InMemoryEncryptedStorage encryptedStorage;

  const scoreId = "score-1";
  const tagId = "tag-1";
  const setlistId = "setlist-1";
  const exerciseId = "exercise-1";

  final deletedAt = DateTime.utc(2026, 7, 28, 15);
  final importedAt = deletedAt.add(const Duration(minutes: 5));
  final contentTime = DateTime.utc(2026, 1, 1);

  Future<void> createScore({
    DateTime? writtenAt,
    bool uploaded = true,
    ScoreType type = ScoreType.score,
    // an exercise owned score is abandoned garbage while no exercise links to it
    bool ownedByExercise = false,
  }) async {
    await db.transaction(() async {
      await db.managers.scoresTable.create(
        (o) => o(
          id: scoreId,
          title: "Title",
          searchText: " title ",
          fileDownloaded: false,
          fileType: FileType.pdf,
          lastOpened: Value(contentTime),
          metadataUpdatedAt: Value(contentTime),
          fileUpdatedAt: Value(contentTime),
          writtenAt: Value(writtenAt),
          metadataUploaded: Value(uploaded),
          fileUploaded: Value(uploaded),
          type: Value(type),
        ),
      );
      if (!ownedByExercise) return;
      await db.managers.exercisesTable.create(
        (o) => o(
          id: exerciseId,
          name: "Exercise",
          updatedAt: Value(contentTime),
          uploaded: const Value(true),
        ),
      );
      await db.managers.exerciseScoresTable.create(
        (o) => o(exercise: exerciseId, score: scoreId, position: 0),
      );
    });
  }

  Future<void> createTag({
    DateTime? writtenAt,
    TagType type = TagType.score,
  }) async {
    await db.managers.tagsTable.create(
      (o) => o(
        id: tagId,
        name: "Tag",
        color: 1,
        type: Value(type),
        updatedAt: Value(contentTime),
        writtenAt: Value(writtenAt),
        uploaded: const Value(true),
      ),
    );
  }

  Future<void> createSetlist({DateTime? writtenAt}) async {
    await db.managers.setlistsTable.create(
      (o) => o(
        id: setlistId,
        name: "Setlist",
        updatedAt: Value(contentTime),
        writtenAt: Value(writtenAt),
        uploaded: const Value(true),
      ),
    );
  }

  SyncRepository createRepo() => SyncRepository(
    scoresRepo: scoresRepo,
    setlistsRepo: setlistsRepo,
    practiceRepo: practiceRepo,
    keyValue: KeyValueRepository(database: db),
    db: db,
    syncService: service,
    thumbnailService: ThumbnailService(),
    encryptedStorage: encryptedStorage,
  );

  Future<void> syncNowAndWait() async {
    var started = false;
    final done = Completer<void>();
    void listener() {
      if (repo.state.value == SyncState.syncing) {
        started = true;
      } else if (started && !done.isCompleted) {
        done.complete();
      }
    }

    repo.state.addListener(listener);
    await repo.syncNow();
    await done.future;
    repo.state.removeListener(listener);
  }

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

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp("sheetopia-sync-test");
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
    encryptedStorage = _InMemoryEncryptedStorage();
    repo = createRepo();
  });

  tearDown(() async {
    await repo.logout();
    repo.dispose();
    await db.close();
    await tempDir.delete(recursive: true);
  });

  test("an imported score survives its tombstone and is resurrected", () async {
    await createScore(writtenAt: importedAt);
    service.deletedScores = [(id: scoreId, deletedAt: deletedAt)];

    await syncAndWait();

    final score = await db.managers.scoresTable
        .filter((f) => f.id(scoreId))
        .getSingleOrNull();
    expect(score, isNotNull);
    expect(service.uploadedScores, [
      (id: scoreId, writtenAt: importedAt),
    ], reason: "the kept score must be resurrected in the same sync");
  });

  test("a score with no import restore is deleted", () async {
    await createScore();
    service.deletedScores = [(id: scoreId, deletedAt: deletedAt)];

    await syncAndWait();

    final score = await db.managers.scoresTable
        .filter((f) => f.id(scoreId))
        .getSingleOrNull();
    expect(score, isNull);
    expect(service.uploadedScores, isEmpty);
  });

  test("an offline edit racing a remote deletion is discarded", () async {
    await createScore(uploaded: false);
    service.deletedScores = [(id: scoreId, deletedAt: deletedAt)];

    await syncAndWait();

    expect(
      await db.managers.scoresTable.filter((f) => f.id(scoreId)).count(),
      0,
    );
    expect(service.uploadedScores, isEmpty);
  });

  test("a server before 0.3 keeps the unconditional delete", () async {
    service.apiVersion = "0.2.0";
    await createScore(writtenAt: importedAt);
    service.deletedScores = [(id: scoreId, deletedAt: null)];

    await syncAndWait();

    expect(
      await db.managers.scoresTable.filter((f) => f.id(scoreId)).count(),
      0,
    );
  });

  test("an import restore of a score sends its writtenAt", () async {
    await createScore(writtenAt: importedAt, uploaded: false);

    await syncAndWait();

    expect(service.uploadedScores, [(id: scoreId, writtenAt: importedAt)]);
  });

  test("an ordinary local edit sends no writtenAt at all", () async {
    await createScore(uploaded: false);
    await createTag();
    await db.managers.tagsTable
        .filter((f) => f.id(tagId))
        .update((o) => o(uploaded: const Value(false)));
    await createSetlist();
    await db.managers.setlistsTable
        .filter((f) => f.id(setlistId))
        .update((o) => o(uploaded: const Value(false)));

    await syncAndWait();

    expect(service.uploadedScores, [(id: scoreId, writtenAt: null)]);
    expect(service.uploadedTags, [(id: tagId, writtenAt: null)]);
    expect(service.uploadedSetlists, [(id: setlistId, writtenAt: null)]);
  });

  test("an imported tag survives its tombstone and keeps its scores", () async {
    await createScore();
    await createTag(writtenAt: importedAt);
    await db.managers.scoreTagsTable.create(
      (o) => o(score: scoreId, tag: tagId),
    );
    service.deletedTags = [(id: tagId, deletedAt: deletedAt)];

    await syncAndWait();

    expect(await db.managers.tagsTable.filter((f) => f.id(tagId)).count(), 1);
    expect(
      await db.managers.scoreTagsTable.filter((f) => f.tag.id(tagId)).count(),
      1,
    );
    expect(service.uploadedTags, [(id: tagId, writtenAt: importedAt)]);
  });

  test("a tag with no import restore loses its assignments too", () async {
    await createScore();
    await createTag();
    await db.managers.scoreTagsTable.create(
      (o) => o(score: scoreId, tag: tagId),
    );
    service.deletedTags = [(id: tagId, deletedAt: deletedAt)];

    await syncAndWait();

    expect(await db.managers.tagsTable.filter((f) => f.id(tagId)).count(), 0);
    expect(
      await db.managers.scoreTagsTable.filter((f) => f.tag.id(tagId)).count(),
      0,
    );
  });

  test("a downloaded tag without a type keeps the local one", () async {
    await createTag(type: TagType.exercise);
    service.tags = [
      TagModel(
        id: tagId,
        name: "Renamed",
        color: 1,
        updatedAt: contentTime.add(const Duration(days: 1)),
      ),
    ];

    await syncAndWait();

    final tag = await db.managers.tagsTable
        .filter((f) => f.id(tagId))
        .getSingle();
    expect(tag.name, "Renamed");
    expect(tag.type, TagType.exercise);
  });

  test("a downloaded tag with a type applies it", () async {
    await createTag();
    service.tags = [
      TagModel(
        id: tagId,
        name: "Tag",
        color: 1,
        type: TagType.exercise,
        updatedAt: contentTime.add(const Duration(days: 1)),
      ),
    ];

    await syncAndWait();

    final tag = await db.managers.tagsTable
        .filter((f) => f.id(tagId))
        .getSingle();
    expect(tag.type, TagType.exercise);
  });

  test("a new tag from a server without types is a score tag", () async {
    service.tags = [
      TagModel(id: "tag-2", name: "New", color: 1, updatedAt: contentTime),
    ];

    await syncAndWait();

    final tag = await db.managers.tagsTable
        .filter((f) => f.id("tag-2"))
        .getSingle();
    expect(tag.type, TagType.score);
  });

  ScoreModel remoteScore({
    ScoreType? type,
    String id = scoreId,
    String? arranger = "",
    String? partOf = "",
    String? musicalKey = "",
    int? difficulty = 0,
    bool? cropExcluded = false,
    List<ScoreBookmarkModel>? bookmarks = const [],
    DateTime? metadataUpdatedAt,
  }) {
    return ScoreModel(
      id: id,
      title: "Title",
      metadataUpdatedAt:
          metadataUpdatedAt ?? contentTime.add(const Duration(days: 1)),
      fileUpdatedAt: contentTime,
      fileType: FileType.pdf,
      tagIds: const [],
      type: type,
      metadata: ScoreMetadataModel(
        composer: "",
        arranger: arranger,
        partOf: partOf,
        musicalKey: musicalKey,
        source: "",
        sourceLink: "",
        notes: "",
        difficulty: difficulty,
        instruments: const [],
        genres: const [],
        annotations: const {},
        cropExcluded: cropExcluded,
        bookmarks: bookmarks,
      ),
    );
  }

  Future<bool> localCropExcluded() async =>
      (await db.managers.scoresTable.filter((f) => f.id(scoreId)).getSingle())
          .cropExcluded;

  test("a downloaded score applies the crop exclusion", () async {
    await createScore();
    service.scores = [remoteScore(cropExcluded: true)];

    await syncAndWait();

    expect(await localCropExcluded(), isTrue);
  });

  test("a score from a client without crop exclusion keeps it", () async {
    await createScore();
    await db.managers.scoresTable
        .filter((f) => f.id(scoreId))
        .update((o) => o(cropExcluded: const Value(true)));
    service.scores = [remoteScore(cropExcluded: null)];

    await syncAndWait();

    expect(await localCropExcluded(), isTrue);
  });

  test("an uploaded score sends the crop exclusion", () async {
    await createScore(uploaded: false);
    await db.managers.scoresTable
        .filter((f) => f.id(scoreId))
        .update((o) => o(cropExcluded: const Value(true)));

    await syncAndWait();

    expect(service.uploadedScoreMetadata[scoreId]?.cropExcluded, isTrue);
  });

  Future<List<(int, String?)>> localBookmarks() async =>
      (await db.managers.scoreBookmarksTable
              .filter((f) => f.score.id(scoreId))
              .orderBy((o) => o.page.asc())
              .get())
          .map((b) => (b.page, b.label))
          .toList();

  test("a downloaded score replaces the bookmarks", () async {
    await createScore();
    await db.managers.scoreBookmarksTable.create(
      (o) => o(score: scoreId, page: 0, label: const Value("Old")),
    );
    service.scores = [
      remoteScore(
        bookmarks: [
          ScoreBookmarkModel(index: 2, label: "Coda"),
          ScoreBookmarkModel(index: 4, label: ""),
          ScoreBookmarkModel.fromJson({"index": 5}),
          ScoreBookmarkModel.fromJson({"index": 6, "label": null}),
        ],
      ),
    ];

    await syncAndWait();

    expect(await localBookmarks(), [
      (2, "Coda"),
      (4, null),
      (5, null),
      (6, null),
    ]);
  });

  test("a score from a client without bookmarks keeps them", () async {
    await createScore();
    await db.managers.scoreBookmarksTable.create(
      (o) => o(score: scoreId, page: 1, label: const Value("Solo")),
    );
    service.scores = [remoteScore(bookmarks: null)];

    await syncAndWait();

    expect(await localBookmarks(), [(1, "Solo")]);
  });

  test("bookmarks skipped by an older app version are backfilled", () async {
    await createScore();
    await syncAndWait();
    await KeyValueRepository(database: db).remove("sync.bookmarks_backfilled");
    service.scoresChangedAfter.clear();
    service.scores = [
      remoteScore(
        metadataUpdatedAt: contentTime,
        bookmarks: [ScoreBookmarkModel(index: 2, label: "Coda")],
      ),
    ];

    await syncNowAndWait();
    await syncNowAndWait();

    expect(await localBookmarks(), [(2, "Coda")]);
    expect(service.scoresChangedAfter, [null, isNotNull, isNotNull]);
    expect(service.uploadedScoreMetadata, isEmpty);
  });

  test("an edit before the backfill keeps the remote bookmarks", () async {
    await createScore(uploaded: false);
    service.scores = [
      remoteScore(
        metadataUpdatedAt: contentTime.subtract(const Duration(days: 1)),
        bookmarks: [ScoreBookmarkModel(index: 2, label: "Coda")],
      ),
    ];

    await syncAndWait();

    expect(await localBookmarks(), [(2, "Coda")]);
    final sent = service.uploadedScoreMetadata[scoreId]?.bookmarks;
    expect(sent?.map((b) => (b.index, b.label)), [(2, "Coda")]);
  });

  test("the backfill keeps local bookmarks", () async {
    await createScore();
    await db.managers.scoreBookmarksTable.create(
      (o) => o(score: scoreId, page: 1, label: const Value("Solo")),
    );
    service.scores = [
      remoteScore(
        metadataUpdatedAt: contentTime,
        bookmarks: [ScoreBookmarkModel(index: 2, label: "Coda")],
      ),
    ];

    await syncAndWait();

    expect(await localBookmarks(), [(1, "Solo")]);
  });

  test("bookmarks removed after the backfill stay removed", () async {
    await createScore();
    service.scores = [
      remoteScore(
        metadataUpdatedAt: contentTime,
        bookmarks: [ScoreBookmarkModel(index: 2, label: "Coda")],
      ),
    ];
    await syncAndWait();
    await db.managers.scoreBookmarksTable.delete();
    await db.managers.scoresTable.update(
      (o) => o(
        metadataUpdatedAt: Value(contentTime.add(const Duration(days: 1))),
        metadataUploaded: const Value(false),
      ),
    );

    await syncNowAndWait();

    expect(service.uploadedScoreMetadata[scoreId]?.bookmarks, isEmpty);
    expect(await localBookmarks(), isEmpty);
  });

  test("an uploaded score sends the bookmarks", () async {
    await createScore(uploaded: false);
    await db.managers.scoreBookmarksTable.create(
      (o) => o(score: scoreId, page: 3, label: const Value("Coda")),
    );
    await db.managers.scoreBookmarksTable.create(
      (o) => o(score: scoreId, page: 1),
    );

    await syncAndWait();

    final sent = service.uploadedScoreMetadata[scoreId]?.bookmarks;
    expect(sent?.map((b) => (b.index, b.label)), [(1, ""), (3, "Coda")]);
  });

  test(
    "a downloaded score applies arranger, part of, key and difficulty",
    () async {
      await createScore();
      service.scores = [
        remoteScore(
          arranger: "Busoni",
          partOf: "Partita",
          musicalKey: "Dm",
          difficulty: 5,
        ),
      ];

      await syncAndWait();

      final score = await db.managers.scoresTable
          .filter((f) => f.id(scoreId))
          .getSingle();
      expect(score.arranger, "Busoni");
      expect(score.partOf, "Partita");
      expect(score.musicalKey, "Dm");
      expect(score.difficulty, 5);
      expect(score.searchText, " title busoni partita ");
    },
  );

  test("a score from a client without arranger, part of, key and difficulty keeps them", () async {
    await createScore();
    await db.managers.scoresTable
        .filter((f) => f.id(scoreId))
        .update(
          (o) => o(
            arranger: const Value("Busoni"),
            partOf: const Value("Partita"),
            musicalKey: const Value("Dm"),
            difficulty: const Value(2),
          ),
        );
    service.scores = [
      remoteScore(
        arranger: null,
        partOf: null,
        musicalKey: null,
        difficulty: null,
      ),
    ];

    await syncAndWait();

    final score = await db.managers.scoresTable
        .filter((f) => f.id(scoreId))
        .getSingle();
    expect(score.arranger, "Busoni");
    expect(score.partOf, "Partita");
    expect(score.musicalKey, "Dm");
    expect(score.difficulty, 2);
    expect(score.searchText, " title busoni partita ");
  });

  test("a downloaded file change resets the processing result", () async {
    await createScore();
    await db.managers.scoresTable
        .filter((f) => f.id(scoreId))
        .update(
          (o) => o(
            processingVersion: const Value(1),
            backgroundColor: const Value(0xFFFFFFFF),
            marginLeft: const Value(0.1),
            marginTop: const Value(0.1),
            marginRight: const Value(0.1),
            marginBottom: const Value(0.1),
            metadataUpdatedAt: Value(contentTime.add(const Duration(days: 2))),
          ),
        );
    final remote = remoteScore();
    service.scores = [
      ScoreModel(
        id: scoreId,
        title: remote.title,
        metadataUpdatedAt: remote.metadataUpdatedAt,
        fileUpdatedAt: contentTime.add(const Duration(days: 1)),
        fileType: FileType.pdf,
        tagIds: const [],
        type: null,
        metadata: remote.metadata,
      ),
    ];

    await syncAndWait();

    final score = await db.managers.scoresTable
        .filter((f) => f.id(scoreId))
        .getSingle();
    expect(score.processingVersion, isNull);
    expect(score.backgroundColor, isNull);
    expect(score.marginLeft, isNull);
    expect(score.marginTop, isNull);
    expect(score.marginRight, isNull);
    expect(score.marginBottom, isNull);
  });

  test("downloaded metadata keeps the local processing result", () async {
    await createScore();
    await db.managers.scoresTable
        .filter((f) => f.id(scoreId))
        .update(
          (o) => o(
            processingVersion: const Value(1),
            backgroundColor: const Value(0xFFFFFFFF),
            marginLeft: const Value(0.1),
          ),
        );
    service.scores = [remoteScore(arranger: "Arranger")];

    await syncAndWait();

    final score = await db.managers.scoresTable
        .filter((f) => f.id(scoreId))
        .getSingle();
    expect(score.arranger, "Arranger");
    expect(score.processingVersion, 1);
    expect(score.backgroundColor, 0xFFFFFFFF);
    expect(score.marginLeft, 0.1);
  });

  test("a downloaded score without a type keeps the local one", () async {
    await createScore(type: ScoreType.exercise, ownedByExercise: true);
    service.scores = [remoteScore()];

    await syncAndWait();

    final score = await db.managers.scoresTable
        .filter((f) => f.id(scoreId))
        .getSingle();
    expect(score.type, ScoreType.exercise);
  });

  test("a downloaded score with a type applies it", () async {
    await createScore(ownedByExercise: true);
    service.scores = [remoteScore(type: ScoreType.exercise)];

    await syncAndWait();

    final score = await db.managers.scoresTable
        .filter((f) => f.id(scoreId))
        .getSingle();
    expect(score.type, ScoreType.exercise);
  });

  test("a new score from a server without types is a regular score", () async {
    service.scores = [remoteScore(id: "score-2")];

    await syncAndWait();

    final score = await db.managers.scoresTable
        .filter((f) => f.id("score-2"))
        .getSingle();
    expect(score.type, ScoreType.score);
  });

  Future<void> createUnuploadedTypedRows({
    TagType tagType = TagType.exercise,
  }) async {
    await createScore(uploaded: false);
    await createTag(type: tagType);
    await db.managers.tagsTable
        .filter((f) => f.id(tagId))
        .update((o) => o(uploaded: const Value(false)));
  }

  test("a 0.4 server receives the score and tag types", () async {
    service.apiVersion = "0.4.0";
    await createUnuploadedTypedRows();

    await syncAndWait();

    expect(service.uploadedScoreTypes, {scoreId: ScoreType.score});
    expect(service.uploadedTagTypes, {tagId: TagType.exercise});
  });

  test("a server before 0.4 receives no exercise scores", () async {
    await createScore(
      uploaded: false,
      type: ScoreType.exercise,
      ownedByExercise: true,
    );
    await db.managers.scoresTable
        .filter((f) => f.id(scoreId))
        .update((o) => o(fileDownloaded: const Value(true)));

    await syncAndWait();

    expect(service.uploadedScoreTypes, isEmpty);
    expect(service.uploadedScoreFiles, isEmpty);
    final score = await db.managers.scoresTable
        .filter((f) => f.id(scoreId))
        .getSingle();
    expect(score.metadataUploaded, isFalse);
    expect(score.fileUploaded, isFalse);
  });

  test("a server before 0.4 receives no types", () async {
    await createUnuploadedTypedRows(tagType: TagType.score);

    await syncAndWait();

    expect(service.uploadedScoreTypes, {scoreId: null});
    expect(service.uploadedTagTypes, {tagId: null});
  });

  test("a server before 0.4 receives no exercise tags", () async {
    await createUnuploadedTypedRows();

    await syncAndWait();

    expect(service.uploadedTagTypes, isEmpty);
    final tag = await db.managers.tagsTable
        .filter((f) => f.id(tagId))
        .getSingle();
    expect(tag.uploaded, isFalse);
  });

  test("an imported setlist survives its tombstone", () async {
    await createSetlist(writtenAt: importedAt);
    service.deletedSetlists = [(id: setlistId, deletedAt: deletedAt)];

    await syncAndWait();

    expect(
      await db.managers.setlistsTable.filter((f) => f.id(setlistId)).count(),
      1,
    );
    expect(service.uploadedSetlists, [(id: setlistId, writtenAt: importedAt)]);
  });

  test("a setlist with no import restore is deleted", () async {
    await createSetlist();
    service.deletedSetlists = [(id: setlistId, deletedAt: deletedAt)];

    await syncAndWait();

    expect(
      await db.managers.setlistsTable.filter((f) => f.id(setlistId)).count(),
      0,
    );
    expect(service.uploadedSetlists, isEmpty);
  });

  test("a server with a different major API version is rejected", () async {
    service.apiVersion = "1.0.0";

    await expectLater(
      repo.isSheetopiaUri(Uri.parse("https://example.invalid")),
      throwsA(
        isA<ApiVersionMismatchException>().having(
          (e) => e.serverNewer,
          "serverNewer",
          true,
        ),
      ),
    );
    expect(repo.signedIn, false);
  });

  test("sync errors when the server major API version changes", () async {
    await syncAndWait();

    service.apiVersion = "1.0.0";
    await repo.syncNow();
    while (repo.state.value != SyncState.error) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }

    expect(repo.error.value, contains("Update the app"));
    expect(repo.startupVersionMismatch.value, isNull);
    expect(repo.signedIn, true);
  });

  test("a major API version mismatch on startup is reported", () async {
    await syncAndWait();
    repo.dispose();

    service.apiVersion = "1.0.0";
    service.userEndpointMissing = true;
    repo = createRepo();
    while (repo.startupVersionMismatch.value == null) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }

    expect(repo.state.value, SyncState.error);
    expect(repo.startupVersionMismatch.value!.serverApiVersion, "1.0.0");
    expect(repo.signedIn, true);
  });

  test("a major API version mismatch after a resume is reported", () async {
    await syncAndWait();

    service.apiVersion = "1.0.0";
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(state);
    }
    while (repo.startupVersionMismatch.value == null) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }

    expect(repo.state.value, SyncState.error);
  });

  test("the sync error is kept until a sync succeeds", () async {
    await syncAndWait();

    service.apiVersion = "1.0.0";
    await syncNowAndWait();
    expect(repo.error.value, isNotNull);

    final errors = <String?>[];
    void record() => errors.add(repo.error.value);
    repo.error.addListener(record);
    await syncNowAndWait();
    expect(errors, isEmpty);

    service.apiVersion = "0.3.0";
    await syncNowAndWait();
    repo.error.removeListener(record);
    expect(errors, [null]);
    expect(repo.state.value, SyncState.success);
  });

  Future<void> waitForScoresRequests(int count) async {
    while (service.scoresRequests < count) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
  }

  test("a pause and resume during a sync queues a follow-up sync instead of a parallel one", () async {
    service.scoresGate = Completer();
    await repo.login(
      baseUri: Uri.parse("https://example.invalid"),
      user: "alice",
      password: "secret",
    );
    await waitForScoresRequests(1);

    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(state);
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(repo.state.value, SyncState.syncing);

    service.scoresGate!.complete();
    await waitForScoresRequests(2);
    while (repo.state.value != SyncState.success) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }

    expect(service.maxParallelScoresRequests, 1);
    expect(service.scoresRequests, 2);
  });

  test(
    "a sync started before a logout does not continue after a re-login",
    () async {
      service.scoresGate = Completer();
      await repo.login(
        baseUri: Uri.parse("https://example.invalid"),
        user: "alice",
        password: "secret",
      );
      await waitForScoresRequests(1);

      final loggedOut = repo.logout();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await repo.login(
        baseUri: Uri.parse("https://example.invalid"),
        user: "alice",
        password: "secret",
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));

      service.scoresGate!.complete();
      await loggedOut;
      await waitForScoresRequests(2);
      while (repo.state.value != SyncState.success) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }

      expect(service.maxParallelScoresRequests, 1);
      expect(repo.error.value, isNull);
    },
  );
}
