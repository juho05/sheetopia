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
import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sheetopia/data/repositories/logger/log.dart';
import 'package:sheetopia/data/repositories/logger/log_repository.dart';
import 'package:sheetopia/data/repositories/scores/difficulty.dart';
import 'package:sheetopia/data/repositories/scores/musical_key.dart';
import 'package:sheetopia/data/repositories/scores/score_bookmark.dart';
import 'package:sheetopia/data/repositories/scores/scores_repository.dart';
import 'package:sheetopia/data/repositories/scores/stroke.dart';
import 'package:sheetopia/data/repositories/sync/local_files.dart';
import 'package:sheetopia/data/services/database/database.dart';
import 'package:sheetopia/data/services/database/scores_table.dart';
import 'package:sheetopia/data/services/database/tags_table.dart';
import 'package:sheetopia/data/services/pdf_validation_service.dart';
import 'package:sheetopia/data/services/thumbnail_service.dart';

import '../test_files.dart';

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  final String root;

  _FakePathProvider(this.root);

  @override
  Future<String?> getApplicationSupportPath() async => root;

  @override
  Future<String?> getTemporaryPath() async => root;
}

class _FakePdfValidationService extends PdfValidationService {
  @override
  Future<PdfValidity> validate(String path) async =>
      (await File(path).readAsString()).startsWith("%PDF")
      ? PdfValidity.valid
      : PdfValidity.invalid;
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  TestWidgetsFlutterBinding.ensureInitialized();
  Log.init(LogRepository());
  Log.level = Level.off;

  late Directory tempDir;
  late Database db;
  late LocalFiles localFiles;
  late ScoresRepository repo;

  final timestamp = DateTime.utc(2026, 1, 1);

  Future<void> insertScore(
    String id, {
    List<String> instruments = const [],
    List<String> genres = const [],
    ScoreType type = ScoreType.score,
    FileType fileType = FileType.pdf,
    bool fileDownloaded = false,
  }) async {
    await db.managers.scoresTable.create(
      (o) => o(
        id: id,
        title: "Title $id",
        searchText: Value(" title $id "),
        file: testReference(id, fileType),
        lastOpened: Value(timestamp),
        fileChangedAt: Value(timestamp),
        type: Value(type),
      ),
    );
    if (fileDownloaded) await holdTestFile(db, testReference(id, fileType));
    for (final instrument in instruments) {
      await db.managers.instrumentsTable.create(
        (o) => o(score: id, instrument: instrument),
      );
    }
    for (final genre in genres) {
      await db.managers.genresTable.create((o) => o(score: id, genre: genre));
    }
  }

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp("scores_test");
    PathProviderPlatform.instance = _FakePathProvider(tempDir.path);
    db = Database(NativeDatabase.memory());
    await db.customStatement("PRAGMA foreign_keys = ON");
    localFiles = testLocalFiles(db, Directory("${tempDir.path}/files"));
    await localFiles.start();
    repo = ScoresRepository(
      db: db,
      thumbnailService: ThumbnailService(),
      pdfValidationService: _FakePdfValidationService(),
      localFiles: localFiles,
    );
  });

  tearDown(() async {
    await db.close();
    await tempDir.delete(recursive: true);
  });

  test(
    "pages hold a full page of scores regardless of their relations",
    () async {
      for (final id in ["a", "b", "c", "d", "e"]) {
        await insertScore(
          id,
          instruments: ["piano", "violin", "cello"],
          genres: ["classical", "baroque"],
        );
      }

      final first = await repo.getScores(size: 2);
      final second = await repo.getScores(size: 2, offset: 2);
      final third = await repo.getScores(size: 2, offset: 4);

      expect(first.map((s) => s.id), ["a", "b"]);
      expect(second.map((s) => s.id), ["c", "d"]);
      expect(third.map((s) => s.id), ["e"]);
    },
  );

  test("excluding a score from cropping stores the edit", () async {
    await insertScore("a");
    await forgetEdits(db);
    final updates = repo.updatedScoreIds.first;

    await repo.setCropExcluded("a", true);

    expect(await updates, {"a"});
    expect(await repo.getCropExcluded("a"), isTrue);
    expect((await repo.getScore("a"))!.cropExcluded, isTrue);
    expect(await editedRows(db), {"scores a"});
  });

  test("bookmark changes are announced and store the edit", () async {
    await insertScore("a");
    await forgetEdits(db);
    var updates = repo.updatedScoreIds.first;
    await repo.setBookmark("a", 3, "  Coda ");
    expect(await updates, {"a"});
    expect(await editedRows(db), {'score_bookmarks ["a",3]'});

    await repo.setBookmark("a", 1, "  ");
    expect(await repo.getBookmarks("a"), const [
      ScoreBookmark(page: 1),
      ScoreBookmark(page: 3, label: "Coda"),
    ]);

    await forgetEdits(db);
    await repo.removeBookmark("a", 2);
    expect(await editedRows(db), isEmpty);

    updates = repo.updatedScoreIds.skip(1).first;
    await repo.removeBookmark("a", 3);
    expect(await updates, {"a"});
    expect(await editedRows(db), {'score_bookmarks ["a",3]'});
    expect(await repo.getBookmarks("a"), const [ScoreBookmark(page: 1)]);
  });

  test("added bookmarks keep existing ones", () async {
    await insertScore("a");
    await repo.setBookmark("a", 2, "Solo");
    await forgetEdits(db);
    final updates = repo.updatedScoreIds.first;

    await repo.addBookmarks("a", const [
      ScoreBookmark(page: 0, label: " Prelude "),
      ScoreBookmark(page: 2, label: "Gigue"),
      ScoreBookmark(page: 3, label: " "),
    ]);

    expect(await updates, {"a"});
    expect(await repo.getBookmarks("a"), const [
      ScoreBookmark(page: 0, label: "Prelude"),
      ScoreBookmark(page: 2, label: "Solo"),
      ScoreBookmark(page: 3),
    ]);
    expect(await editedRows(db), {
      'score_bookmarks ["a",0]',
      'score_bookmarks ["a",3]',
    });
  });

  test("bookmarks of a deleted score are skipped", () async {
    var updated = false;
    final sub = repo.updatedScoreIds.listen((_) => updated = true);
    addTearDown(sub.cancel);

    await repo.setBookmark("gone", 1, "Coda");
    await repo.addBookmarks("gone", const [ScoreBookmark(page: 0)]);
    await pumpEventQueue();

    expect(await repo.getBookmarks("gone"), isEmpty);
    expect(updated, isFalse);
  });

  test("score ids cover every match without join duplicates", () async {
    for (final id in ["a", "b", "c"]) {
      await insertScore(
        id,
        instruments: ["piano", "violin"],
        genres: ["classical", "baroque"],
      );
    }
    await insertScore("d");

    final all = await repo.getScoreIds();
    final filtered = await repo.getScoreIds(instruments: ["piano", "violin"]);

    expect(all, ["a", "b", "c", "d"]);
    expect(filtered, ["a", "b", "c"]);
  });

  test("scores carry their sorted genres and instruments", () async {
    await insertScore(
      "a",
      instruments: ["violin", "cello", "piano"],
      genres: ["classical", "baroque"],
    );
    await insertScore("b");

    final scores = (await repo.getScores(size: 10)).toList();

    expect(scores[0].instruments, ["cello", "piano", "violin"]);
    expect(scores[0].genres, ["baroque", "classical"]);
    expect(scores[1].instruments, isEmpty);
    expect(scores[1].genres, isEmpty);
  });

  test("scores by id keep the requested order and skip missing ones", () async {
    await insertScore("a", instruments: ["piano"], genres: ["baroque"]);
    await insertScore("b");

    final scores = await repo.getScoresById(["b", "gone", "a"]);

    expect(scores.map((s) => s.id), ["b", "a"]);
    expect(scores.last.instruments, ["piano"]);
    expect(scores.last.genres, ["baroque"]);
    expect(await repo.getScoresById(const []), isEmpty);
  });

  test("bulk editing the composer keeps the search text in sync", () async {
    await insertScore("a");
    await insertScore("b");

    await repo.bulkEditScoreComposer(["a", "b"], "Georg Friedrich Händel");

    expect((await repo.getScore("a"))!.composer, "Georg Friedrich Händel");
    final query = db.selectOnly(db.scoresTable)
      ..addColumns([db.scoresTable.searchText])
      ..where(db.scoresTable.id.equals("a"));
    final searchText = (await query.getSingle()).read(
      db.scoresTable.searchText,
    );
    expect(searchText, " title a georg friedrich handel ");

    await repo.bulkEditScoreComposer(["a"], "");

    expect((await repo.getScore("a"))!.composer, null);
    expect((await repo.getScore("b"))!.composer, "Georg Friedrich Händel");
  });

  test("bulk editing the arranger keeps the composer searchable", () async {
    await insertScore("a");
    await insertScore("b");
    await repo.bulkEditScoreComposer(["a", "b"], "Bach");

    await repo.bulkEditScoreArranger(["a"], "Busoni");

    final a = (await repo.getScore("a"))!;
    expect(a.composer, "Bach");
    expect(a.arranger, "Busoni");
    expect((await repo.getScore("b"))!.arranger, null);
    expect(await repo.getScoreIds(filter: "busoni"), ["a"]);
    expect(await repo.getScoreIds(filter: "bach"), unorderedEquals(["a", "b"]));
    expect(await repo.getScoreIds(arranger: "Busoni"), ["a"]);
    expect(await repo.getArrangers(), ["Busoni"]);

    await repo.bulkEditScoreArranger(["a"], "");

    expect((await repo.getScore("a"))!.arranger, null);
    expect(await repo.getScoreIds(filter: "busoni"), isEmpty);
  });

  test("bulk editing part of makes it searchable and filterable", () async {
    await insertScore("a");
    await insertScore("b");

    await repo.bulkEditScorePartOf(["a"], "Kinderszenen");

    expect((await repo.getScore("a"))!.partOf, "Kinderszenen");
    expect((await repo.getScore("b"))!.partOf, null);
    expect(await repo.getScoreIds(filter: "kinderszenen"), ["a"]);
    expect(await repo.getScoreIds(partOf: "Kinderszenen"), ["a"]);
    expect(await repo.getPartOfs(), ["Kinderszenen"]);

    await repo.bulkEditScorePartOf(["a"], "");

    expect((await repo.getScore("a"))!.partOf, null);
    expect(await repo.getScoreIds(filter: "kinderszenen"), isEmpty);
  });

  test("scores are filtered by any of the selected difficulties", () async {
    await insertScore("a");
    await insertScore("b");
    await insertScore("c");
    await repo.updateScoreDifficulty("a", Difficulty.easy);
    await repo.bulkEditScoreDifficulty(["b", "c"], Difficulty.veryHard);
    await repo.updateScoreDifficulty("c", null);

    expect((await repo.getScore("a"))!.difficulty, Difficulty.easy);
    expect((await repo.getScore("c"))!.difficulty, null);
    expect(
      await repo.getScoreIds(
        difficulties: [Difficulty.easy, Difficulty.veryHard],
      ),
      unorderedEquals(["a", "b"]),
    );
    expect(await repo.countScores(difficulties: [Difficulty.veryHard]), 1);
    expect(await repo.getScoreIds(difficulties: [null]), ["c"]);
    expect(
      await repo.getScoreIds(difficulties: [null, Difficulty.easy]),
      unorderedEquals(["a", "c"]),
    );
  });

  test("bulk editing the source only touches the selected scores", () async {
    await insertScore("a");
    await insertScore("b");
    await insertScore("c");

    await repo.bulkEditScoreSource(["a", "b"], "IMSLP", "https://imslp.org");

    expect((await repo.getScore("a"))!.source, "IMSLP");
    expect((await repo.getScore("a"))!.sourceLink, "https://imslp.org");
    expect((await repo.getScore("b"))!.source, "IMSLP");
    expect((await repo.getScore("c"))!.source, null);
    expect((await repo.getScore("c"))!.sourceLink, null);

    await repo.bulkEditScoreSource(["a"], "", "");

    expect((await repo.getScore("a"))!.source, null);
    expect((await repo.getScore("a"))!.sourceLink, null);
    expect((await repo.getScore("b"))!.source, "IMSLP");
    expect((await repo.getScore("b"))!.sourceLink, "https://imslp.org");
  });

  test("an empty source name drops the link", () async {
    await insertScore("a");

    await repo.updateScoreSource(
      "a",
      source: "IMSLP",
      sourceLink: "https://imslp.org",
    );
    expect((await repo.getScore("a"))!.sourceLink, "https://imslp.org");

    await repo.updateScoreSource(
      "a",
      source: "",
      sourceLink: "https://imslp.org",
    );

    expect((await repo.getScore("a"))!.source, null);
    expect((await repo.getScore("a"))!.sourceLink, null);
  });

  test("bulk editing instruments only touches the selected scores", () async {
    await insertScore("a", instruments: ["piano", "violin"]);
    await insertScore("b", instruments: ["piano"]);
    await insertScore("c", instruments: ["violin"]);

    await repo.bulkEditScoreInstruments(["a", "b"], ["cello"], ["piano"]);

    expect((await repo.getScore("a"))!.instruments, ["cello", "violin"]);
    expect((await repo.getScore("b"))!.instruments, ["cello"]);
    expect((await repo.getScore("c"))!.instruments, ["violin"]);
  });

  test("tags are created with their type and listed by it", () async {
    final score = await repo.createTag(
      name: "Recital",
      color: Colors.red,
      type: TagType.score,
    );
    final exercise = await repo.createTag(
      name: "Warmup",
      color: Colors.blue,
      type: TagType.exercise,
    );

    expect((await repo.getTags(type: TagType.score)).map((t) => t.id), [
      score.id,
    ]);
    expect((await repo.getTags(type: TagType.exercise)).map((t) => t.id), [
      exercise.id,
    ]);
    expect((await repo.getTags()).length, 2);
  });

  test("tags of an unknown type are stored and listed separately", () async {
    final future = await repo.createTag(
      name: "Future",
      color: Colors.red,
      type: TagType.byName("from-the-future"),
    );

    expect((await repo.getTagsById([future.id])).single.type.isKnown, isFalse);
    expect(await repo.getTags(type: TagType.score), isEmpty);
    expect(await repo.getTags(type: TagType.exercise), isEmpty);
    expect(
      (await repo.getTags(type: TagType.byName("from-the-future"))).single.id,
      future.id,
    );
  });

  test("the type narrows a filtered tag search", () async {
    await repo.createTag(
      name: "Warmup",
      color: Colors.red,
      type: TagType.score,
    );
    await repo.createTag(
      name: "Warmup",
      color: Colors.blue,
      type: TagType.exercise,
    );

    final tags = await repo.getTags(filter: "warm", type: TagType.exercise);
    expect(tags.map((t) => t.name), ["Warmup"]);
    expect(tags.single.color.toARGB32(), Colors.blue.toARGB32());
  });

  test("bulk editing genres only touches the selected scores", () async {
    await insertScore("a", genres: ["classical", "baroque"]);
    await insertScore("b", genres: ["classical"]);
    await insertScore("c", genres: ["baroque"]);

    await repo.bulkEditScoreGenres(["a", "b"], ["jazz"], ["classical"]);

    expect((await repo.getScore("a"))!.genres, ["baroque", "jazz"]);
    expect((await repo.getScore("b"))!.genres, ["jazz"]);
    expect((await repo.getScore("c"))!.genres, ["baroque"]);
  });

  test("a key is stored, filterable and cleared", () async {
    await insertScore("a");
    await insertScore("b");
    await insertScore("c");

    await repo.bulkEditScoreMusicalKey([
      "a",
    ], const MusicalKey("F#", minor: true));
    await repo.updateScoreMusicalKey("b", const MusicalKey("A#"));

    expect(
      (await repo.getScore("a"))!.musicalKey,
      const MusicalKey("F#", minor: true),
    );
    expect(
      (await repo.getScoreIds(
        musicalKeys: [const MusicalKey("F#", minor: true)],
      )),
      ["a"],
    );
    expect(
      (await repo.getScoreIds(
        musicalKeys: [const MusicalKey("F#"), const MusicalKey("A#")],
      )),
      ["b"],
    );

    await repo.bulkEditScoreMusicalKey(["a", "b"], null);

    expect((await repo.getScore("a"))!.musicalKey, null);
    expect(
      await repo.getScoreIds(musicalKeys: [const MusicalKey("A#")]),
      isEmpty,
    );
  });

  test("a flat spelling reads as its sharp pair and matches it", () async {
    await insertScore("a");
    await db.managers.scoresTable
        .filter((f) => f.id("a"))
        .update((o) => o(musicalKey: const Value("Dbm")));

    expect(
      (await repo.getScore("a"))!.musicalKey,
      const MusicalKey("C#", minor: true),
    );
    expect(
      await repo.getScoreIds(
        musicalKeys: [const MusicalKey("C#", minor: true)],
      ),
      ["a"],
    );
  });

  test("renaming a score keeps its composer, arranger and part of in the search text", () async {
    await insertScore("a", type: ScoreType.exercise);
    await repo.updateScore(
      "a",
      title: "Title a",
      composer: "Bach",
      arranger: "Busoni",
      partOf: "Partita",
      notes: "",
    );

    await repo.updateScoreTitle("a", "Etude");

    final row = await db.managers.scoresTable
        .filter((f) => f.id("a"))
        .getSingle();
    expect(row.title, "Etude");
    expect(row.composer, "Bach");
    expect(row.arranger, "Busoni");
    expect(row.partOf, "Partita");
    expect(row.searchText, " etude bach busoni partita ");
    expect(await repo.getScoreIds(filter: "etude"), ["a"]);
  });

  test("an unknown score type is stored and read back unchanged", () async {
    await insertScore("future", type: ScoreType.byName("from-the-future"));

    final score = (await repo.getScore("future"))!;

    expect(score.type, ScoreType.byName("from-the-future"));
    expect(score.type.isKnown, isFalse);
  });

  test("scores of an unknown type are hidden from the library", () async {
    await insertScore("plain");
    await insertScore("future", type: ScoreType.byName("from-the-future"));

    final scores = await repo.getScores(size: 10, type: ScoreType.score);

    expect(scores.map((s) => s.id), ["plain"]);
    expect(await repo.getScoreIds(type: ScoreType.score), ["plain"]);
    expect(await repo.countScores(type: ScoreType.score), 1);
  });

  test("a score of an unknown file type round trips through the db", () async {
    await insertScore("future", fileType: FileType.byName("from-the-future"));

    final score = (await repo.getScore("future"))!;

    expect(score.fileType, FileType.byName("from-the-future"));
    expect(score.fileType.isKnown, isFalse);
  });

  test("a file type cannot add a path to a reference", () {
    expect(fileTypeExtension(FileType.byName("../..")), ".bin");
    expect(fileTypeExtension(FileType.byName("")), ".bin");
  });

  Future<XFile> writeFile(String name, String content) async {
    final file = File("${tempDir.path}/$name");
    await file.writeAsString(content);
    return XFile(file.path);
  }

  Future<List<String>> storedFiles() async => [
    await for (final entry in Directory(
      "${tempDir.path}/files",
    ).list(recursive: true))
      if (entry is File) await entry.readAsString(),
  ];

  test("an imported file is stored by its content", () async {
    final scores = await repo.importAll([
      await writeFile("Suite.pdf", "%PDF-1.4"),
      await writeFile("Copy.pdf", "%PDF-1.4"),
    ], status: ScoreStatus.created);

    expect(scores.map((s) => s.title).toSet(), {"Suite", "Copy"});
    expect(scores.map((s) => s.fileReference).toSet(), hasLength(1));
    expect(await scores.first.file!.readAsString(), "%PDF-1.4");
    expect(await storedFiles(), ["%PDF-1.4"]);
    expect(await repo.getScoreIds(filter: "suite"), hasLength(1));
  });

  test("imported scores wait for their first edit in order", () async {
    final scores = await repo.importAll([
      await writeFile("first.pdf", "%PDF-1.4 1"),
      await writeFile("second.pdf", "%PDF-1.4 2"),
    ], status: ScoreStatus.needsFirstEdit);
    final ids = {for (final score in scores) score.title: score.id};

    expect(repo.getNextScoreIdThatNeedsEdit(), ids["first"]);
    expect(
      repo.getNextScoreIdThatNeedsEdit(skipId: ids["first"]),
      ids["second"],
    );

    repo.markEdited(ids["first"]!);
    expect(repo.getNextScoreIdThatNeedsEdit(), ids["second"]);

    await repo.deleteScore(ids["second"]!);
    expect(repo.getNextScoreIdThatNeedsEdit(), isNull);
  });

  test("scores of an exercise that is never saved are deleted", () async {
    await insertScore("other", type: ScoreType.exercise);
    final kept = await repo.importAll(
      [await writeFile("kept.pdf", "%PDF-1.4 1")],
      status: ScoreStatus.uncreatedParent,
      type: ScoreType.exercise,
    );
    final canceled = await repo.importAll(
      [await writeFile("canceled.pdf", "%PDF-1.4 2")],
      status: ScoreStatus.uncreatedParent,
      type: ScoreType.exercise,
    );
    repo.markParentCreated([kept.single.id]);
    expect((await repo.getScoresWithUncreatedParent()).map((s) => s.id), [
      canceled.single.id,
    ]);

    await repo.deleteScoresWithUncreatedParent();

    expect((await repo.getScoreIds()).toSet(), {"other", kept.single.id});
    expect(await repo.getScoresWithUncreatedParent(), isEmpty);
  });

  test(
    "changing the file changes the reference and keeps the old file",
    () async {
      final score = (await repo.importAll([
        await writeFile("score.pdf", "%PDF-1.4 old"),
      ], status: ScoreStatus.created)).single;
      await forgetEdits(db);

      await repo.updateScoreFile(
        score.id,
        await writeFile("replacement.pdf", "%PDF-1.4 new"),
      );

      final changed = (await repo.getScore(score.id))!;
      expect(changed.fileReference, isNot(score.fileReference));
      expect(await changed.file!.readAsString(), "%PDF-1.4 new");
      // it is deleted once nothing has used it for a while
      expect((await storedFiles()).toSet(), {"%PDF-1.4 old", "%PDF-1.4 new"});
      expect(await editedRows(db), {"scores ${score.id}"});
    },
  );

  test("an invalid pdf aborts the whole import", () async {
    await expectLater(
      repo.importAll([
        await writeFile("valid.pdf", "%PDF-1.4"),
        await writeFile("fake.pdf", "not a pdf"),
      ], status: ScoreStatus.needsFirstEdit),
      throwsA(isA<InvalidPdfException>()),
    );

    expect(await db.managers.scoresTable.get(), isEmpty);
    expect(await storedFiles(), isEmpty);
    expect(repo.getNextScoreIdThatNeedsEdit(), isNull);
  });

  test("changing to an invalid pdf keeps the old file", () async {
    final score = (await repo.importAll([
      await writeFile("score.pdf", "%PDF-1.4 old"),
    ], status: ScoreStatus.created)).single;
    await forgetEdits(db);

    await expectLater(
      repo.updateScoreFile(score.id, await writeFile("fake.pdf", "not a pdf")),
      throwsA(isA<InvalidPdfException>()),
    );

    final kept = (await repo.getScore(score.id))!;
    expect(kept.fileReference, score.fileReference);
    expect(await kept.file!.readAsString(), "%PDF-1.4 old");
    expect(await storedFiles(), ["%PDF-1.4 old"]);
    expect(await editedRows(db), isEmpty);
  });

  test("a file that is not on this device is null", () async {
    await insertScore("remote");
    await insertScore("local", fileDownloaded: true);

    expect((await repo.getScore("remote"))!.file, isNull);
    expect((await repo.getScore("local"))!.file, isNotNull);
  });

  test("annotations are stored per page", () async {
    await insertScore("a");
    Stroke stroke(int color) => Stroke(
      colorValue: color,
      width: 0.004,
      points: const [StrokePoint(x: 0.1, y: 0.2, pressure: 0.5)],
      outline: const [0.1, 0.2, 0.3, 0.4],
    );
    await repo.saveAnnotations("a", {
      0: [stroke(1)],
      2: [stroke(2), stroke(3)],
    });
    expect(await db.managers.scoreAnnotationsTable.count(), 2);

    await repo.saveAnnotations("a", {
      0: [],
      2: [stroke(3)],
      3: [stroke(4)],
    });

    final pages = await repo.getAnnotations("a");
    expect(
      pages.map(
        (page, strokes) => MapEntry(page, strokes.map((s) => s.colorValue)),
      ),
      {
        2: [3],
        3: [4],
      },
    );

    await repo.saveAnnotations("gone", {
      0: [stroke(1)],
    });
    await repo.deleteScore("a");
    expect(await db.managers.scoreAnnotationsTable.count(), 0);
  });
}
