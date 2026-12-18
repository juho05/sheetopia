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
import 'package:sheetopia/data/services/database/database.dart';
import 'package:sheetopia/data/services/database/scores_table.dart';
import 'package:sheetopia/data/services/database/tags_table.dart';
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
  late ScoresRepository repo;

  final timestamp = DateTime.utc(2026, 1, 1);

  Future<void> insertScore(
    String id, {
    List<String> instruments = const [],
    List<String> genres = const [],
    ScoreType type = ScoreType.score,
    FileType fileType = FileType.pdf,
    bool fileDownloaded = false,
    DateTime? metadataUpdatedAt,
    DateTime? fileUpdatedAt,
    DateTime? insertedAt,
  }) async {
    await db.managers.scoresTable.create(
      (o) => o(
        id: id,
        title: "Title $id",
        searchText: " title $id ",
        fileDownloaded: fileDownloaded,
        fileType: fileType,
        lastOpened: Value(timestamp),
        metadataUpdatedAt: Value(metadataUpdatedAt ?? timestamp),
        fileUpdatedAt: Value(fileUpdatedAt ?? timestamp),
        insertedAt: Value(insertedAt ?? timestamp),
        type: Value(type),
      ),
    );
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
    repo = ScoresRepository(
      db: db,
      thumbnailService: ThumbnailService(),
      pdfValidationService: _FakePdfValidationService(),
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

  test("excluding a score from cropping marks it for upload", () async {
    await insertScore("a");
    await db.managers.scoresTable
        .filter((f) => f.id("a"))
        .update((o) => o(metadataUploaded: const Value(true)));
    final updates = repo.updatedScoreIds.first;

    await repo.setCropExcluded("a", true);

    expect(await updates, {"a"});
    expect(await repo.getCropExcluded("a"), isTrue);
    expect((await repo.getScore("a"))!.cropExcluded, isTrue);
    final row = await db.managers.scoresTable
        .filter((f) => f.id("a"))
        .getSingle();
    expect(row.metadataUploaded, isFalse);
    expect(row.metadataUpdatedAt.isAfter(timestamp), isTrue);
  });

  test("bookmark changes mark the score for upload", () async {
    await insertScore("a");
    Future<void> markUploaded() => db.managers.scoresTable
        .filter((f) => f.id("a"))
        .update((o) => o(metadataUploaded: const Value(true)));
    Future<bool> uploaded() async =>
        (await db.managers.scoresTable.filter((f) => f.id("a")).getSingle())
            .metadataUploaded;

    await markUploaded();
    var updates = repo.updatedScoreIds.first;
    await repo.setBookmark("a", 3, "  Coda ");
    expect(await updates, {"a"});
    expect(await uploaded(), isFalse);

    await repo.setBookmark("a", 1, "  ");
    expect(await repo.getBookmarks("a"), const [
      ScoreBookmark(page: 1),
      ScoreBookmark(page: 3, label: "Coda"),
    ]);

    await markUploaded();
    await repo.removeBookmark("a", 2);
    expect(await uploaded(), isTrue);

    updates = repo.updatedScoreIds.skip(1).first;
    await repo.removeBookmark("a", 3);
    expect(await updates, {"a"});
    expect(await uploaded(), isFalse);
    expect(await repo.getBookmarks("a"), const [ScoreBookmark(page: 1)]);
  });

  test("added bookmarks keep existing ones and mark for upload", () async {
    await insertScore("a");
    await repo.setBookmark("a", 2, "Solo");
    await db.managers.scoresTable
        .filter((f) => f.id("a"))
        .update((o) => o(metadataUploaded: const Value(true)));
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
    final row = await db.managers.scoresTable
        .filter((f) => f.id("a"))
        .getSingle();
    expect(row.metadataUploaded, isFalse);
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

  test("abandoned exercise scores are deleted with a tombstone", () async {
    await insertScore("plain");
    await insertScore("linked", type: ScoreType.exercise);
    await insertScore("abandoned", type: ScoreType.exercise);
    await db.managers.exercisesTable.create((o) => o(id: "ex", name: "Ex"));
    await db.managers.exerciseScoresTable.create(
      (o) => o(exercise: "ex", score: "linked", position: 0),
    );

    final deleted = <Set<String>>[];
    final sub = repo.deletedScoreIds.listen(deleted.add);
    await repo.deleteAbandonedScores();
    await Future.delayed(Duration.zero);
    await sub.cancel();

    expect(await repo.getScore("abandoned"), isNull);
    expect(await repo.getScore("linked"), isNotNull);
    expect(await repo.getScore("plain"), isNotNull);
    expect(deleted, [
      {"abandoned"},
    ]);
    expect((await db.managers.deletedScoresTable.get()).map((d) => d.scoreId), [
      "abandoned",
    ]);
  });

  test("recently modified unlinked exercise scores survive", () async {
    final recent = DateTime.now().toUtc().subtract(const Duration(minutes: 30));
    await insertScore(
      "fresh",
      type: ScoreType.exercise,
      metadataUpdatedAt: recent,
      fileUpdatedAt: recent,
    );
    await insertScore(
      "fresh metadata",
      type: ScoreType.exercise,
      metadataUpdatedAt: recent,
    );
    await insertScore(
      "fresh file",
      type: ScoreType.exercise,
      fileUpdatedAt: recent,
    );
    await insertScore("stale", type: ScoreType.exercise);

    await repo.deleteAbandonedScores();

    expect(await repo.getScore("fresh"), isNotNull);
    expect(await repo.getScore("fresh metadata"), isNotNull);
    expect(await repo.getScore("fresh file"), isNotNull);
    expect(await repo.getScore("stale"), isNull);
    expect((await db.managers.deletedScoresTable.get()).map((d) => d.scoreId), [
      "stale",
    ]);
  });

  test("old unlinked exercise scores that arrived recently survive", () async {
    await insertScore(
      "arrived",
      type: ScoreType.exercise,
      insertedAt: DateTime.now().toUtc().subtract(const Duration(minutes: 30)),
    );

    await repo.deleteAbandonedScores();

    expect(await repo.getScore("arrived"), isNotNull);
    expect(await db.managers.deletedScoresTable.get(), isEmpty);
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
    expect(row.metadataUploaded, isFalse);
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

  test("abandoned scores of an unknown type are kept", () async {
    await insertScore("future", type: ScoreType.byName("from-the-future"));

    await repo.deleteAbandonedScores();

    expect(await repo.getScore("future"), isNotNull);
    expect(await db.managers.deletedScoresTable.get(), isEmpty);
  });

  test("a score of an unknown file type round trips through the db", () async {
    await insertScore("future", fileType: FileType.byName("from-the-future"));

    final score = (await repo.getScore("future"))!;

    expect(score.fileType, FileType.byName("from-the-future"));
    expect(score.fileType.isKnown, isFalse);
    expect(
      (await repo.scoreFile("future", score.fileType)).path,
      endsWith("score.from-the-future"),
    );
  });

  test("a storage name cannot escape the score directory", () async {
    final dir = (await repo.scoreDir("escape")).path;

    for (final name in ["../../etc/passwd", r"..\..\passwd", "a/b"]) {
      final file = await repo.scoreFile("escape", FileType.byName(name));
      expect(file.parent.path, dir);
    }

    expect(fileTypeExtension(FileType.byName("../..")), ".bin");
    expect(fileTypeExtension(FileType.byName("")), ".bin");
  });

  test("a score id cannot escape the scores directory", () async {
    final victim = Directory("${tempDir.path}/victim");
    await victim.create();

    for (final id in ["..", "../victim", r"..\victim", "a/b", "", "."]) {
      expect(() => repo.scoreDir(id), throwsArgumentError);
      await repo.cleanupScoreFilesAfterDelete(id);
    }

    expect(await victim.exists(), isTrue);
    expect(await (await repo.scoresDir).exists(), isTrue);
  });

  test("changing the file keeps a colliding storage name", () async {
    await insertScore(
      "collide",
      fileType: FileType.byName("PDF"),
      fileDownloaded: true,
    );
    await repo.createScoreDir("collide");
    final existing = await repo.scoreFile("collide", FileType.byName("PDF"));
    await existing.writeAsString("%PDF-1.4 old");

    final replacement = File("${tempDir.path}/replacement.pdf");
    await replacement.writeAsString("%PDF-1.4 new");
    await repo.updateScoreFile("collide", XFile(replacement.path));

    final score = (await repo.getScore("collide"))!;
    expect(score.fileType, FileType.pdf);
    expect(await existing.exists(), isTrue);
    expect(await existing.readAsString(), "%PDF-1.4 new");
  });

  test("an invalid pdf aborts the whole import", () async {
    final valid = File("${tempDir.path}/valid.pdf");
    await valid.writeAsString("%PDF-1.4");
    final invalid = File("${tempDir.path}/fake.pdf");
    await invalid.writeAsString("not a pdf");

    await expectLater(
      repo.importAll([
        XFile(valid.path),
        XFile(invalid.path),
      ], status: ScoreStatus.needsFirstEdit),
      throwsA(isA<InvalidPdfException>()),
    );

    expect(await db.managers.scoresTable.get(), isEmpty);
    final scoresDir = Directory("${tempDir.path}/scores");
    expect(
      await scoresDir.list(recursive: true).where((e) => e is File).toList(),
      isEmpty,
    );
  });

  test("changing to an invalid pdf keeps the old file", () async {
    await insertScore("keep", fileDownloaded: true);
    await repo.createScoreDir("keep");
    final existing = await repo.scoreFile("keep", FileType.pdf);
    await existing.writeAsString("%PDF-1.4 old");

    final replacement = File("${tempDir.path}/fake.pdf");
    await replacement.writeAsString("not a pdf");
    await expectLater(
      repo.updateScoreFile("keep", XFile(replacement.path)),
      throwsA(isA<InvalidPdfException>()),
    );

    expect(await existing.readAsString(), "%PDF-1.4 old");
    expect(await existing.parent.list().map((e) => e.path).toList(), [
      existing.path,
    ]);
    final row = await db.managers.scoresTable
        .filter((f) => f.id("keep"))
        .getSingle();
    expect(row.fileUpdatedAt, timestamp);
  });

  test("nothing is deleted when every exercise score is linked", () async {
    await insertScore("linked", type: ScoreType.exercise);
    await db.managers.exercisesTable.create((o) => o(id: "ex", name: "Ex"));
    await db.managers.exerciseScoresTable.create(
      (o) => o(exercise: "ex", score: "linked", position: 0),
    );

    await repo.deleteAbandonedScores();

    expect(await repo.getScore("linked"), isNotNull);
    expect(await db.managers.deletedScoresTable.get(), isEmpty);
  });
}
