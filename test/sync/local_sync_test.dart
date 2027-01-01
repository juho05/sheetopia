/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show Colors;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sheetopia/data/repositories/practice/practice_repository.dart';
import 'package:sheetopia/data/repositories/scores/score_bookmark.dart';
import 'package:sheetopia/data/repositories/scores/scores_repository.dart';
import 'package:sheetopia/data/repositories/scores/stroke.dart';
import 'package:sheetopia/data/repositories/setlists/setlists_repository.dart';
import 'package:sheetopia/data/repositories/sync/local_files.dart';
import 'package:sheetopia/data/repositories/sync/local_sync.dart';
import 'package:sheetopia/data/repositories/sync/shown_changes_listener.dart';
import 'package:sheetopia/data/services/database/database.dart';
import 'package:sheetopia/data/services/database/scores_table.dart';
import 'package:sheetopia/data/services/database/tags_table.dart';
import 'package:sheetopia/data/services/pdf_validation_service.dart';
import 'package:sheetopia/data/services/sync/models/stored_row.dart';
import 'package:sheetopia/data/services/sync/models/sync_row.dart';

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
  Future<PdfValidity> validate(String path) async => PdfValidity.valid;
}

/// The app's repositories on a database of their own.
class _App {
  final Database db;
  final LocalSync sync;
  late final scores = ScoresRepository(
    db: db,
    pdfValidationService: _FakePdfValidationService(),
    localFiles: sync.files,
  );
  late final setlists = SetlistsRepository(db: db, scoresRepo: scores);
  late final practice = PracticeRepository(db: db, scoresRepo: scores);

  _App._(this.db, this.sync);

  static Future<_App> start(
    Directory directory, {
    Duration captureDelay = const Duration(milliseconds: 20),
  }) async {
    final db = Database(NativeDatabase.memory());
    addTearDown(db.close);
    await db.open();
    final app = _App._(
      db,
      LocalSync(db, directory, captureDelay: captureDelay),
    );
    await app.sync.start();
    addTearDown(app.sync.dispose);
    return app;
  }

  /// Merges everything that [other] has stored.
  Future<void> mergeFrom(_App other) async {
    final rows = await other.db.select(other.db.syncRowsTable).get();
    await sync.storedRows.merge([
      for (final row in rows)
        SyncRow(
          table: row.tbl,
          key: row.pk,
          state: StoredRow.fromJson(jsonDecode(row.state)),
        ),
    ]);
  }

  /// The synced columns of every row in the app tables, as text.
  Future<Map<String, Set<String>>> content() async => {
    for (final table in db.syncRegistry.tables)
      table.name: {
        for (final row
            in await db
                .customSelect(
                  "SELECT ${[...table.keys, ...table.columns.keys].map((c) => '"$c"').join(", ")} "
                  "FROM ${table.name}",
                )
                .get())
          jsonEncode(row.data.values.toList()),
      },
  };
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late _App app;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp("local_sync_test");
    PathProviderPlatform.instance = _FakePathProvider(tempDir.path);
    app = await _App.start(Directory("${tempDir.path}/a"));
  });

  tearDown(() => tempDir.delete(recursive: true));

  Future<XFile> writeFile(String name, String content) async {
    final file = File("${tempDir.path}/$name");
    await file.writeAsString(content);
    return XFile(file.path);
  }

  Future<String> importScore(
    String name, {
    ScoreType type = ScoreType.score,
  }) async => (await app.scores.importAll(
    [await writeFile("$name.pdf", "%PDF-1.4 $name")],
    status: ScoreStatus.created,
    type: type,
  )).single.id;

  Future<String> createExercise(String name) => app.practice.createExercise(
    name: name,
    description: "",
    instrument: "",
    source: "",
    sourceLink: "",
    tagIds: const [],
  );

  Stroke stroke(int color) => Stroke(
    colorValue: color,
    width: 0.004,
    points: const [StrokePoint(x: 0.1, y: 0.2, pressure: 0.5)],
    outline: const [0.1, 0.2, 0.3, 0.4],
  );

  Future<List<String>> entryIds(_App app, String setlistId) async => [
    for (final entry in (await app.setlists.getSetlist(setlistId))!.entries)
      entry.id,
  ];

  Future<void> waitFor(Future<bool> Function() done) async {
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (!await done()) {
      if (DateTime.now().isAfter(deadline)) fail("timed out");
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  Future<bool> stored(String table, String key) => app.db.managers.syncRowsTable
      .filter((f) => f.tbl.equals(table) & f.pk.equals(key))
      .exists();

  test("an edit is captured shortly after", () async {
    final first = await app.setlists.createSetlist(name: "First");
    await waitFor(() => stored("setlists", first.id));
    expect(await editedRows(app.db), isEmpty);

    // the timer starts again
    final second = await app.setlists.createSetlist(name: "Second");
    await waitFor(() => stored("setlists", second.id));
  });

  test("edits left by a kill are captured at the next launch", () async {
    await app.sync.dispose();
    final setlist = await app.setlists.createSetlist(name: "Set");
    expect(await editedRows(app.db), {"setlists ${setlist.id}"});

    final next = LocalSync(app.db, Directory("${tempDir.path}/a"));
    addTearDown(next.dispose);
    await next.start();

    expect(await stored("setlists", setlist.id), isTrue);
    expect(await editedRows(app.db), isEmpty);
  });

  test("everything the app writes reaches another device", () async {
    final other = await _App.start(Directory("${tempDir.path}/b"));
    Future<void> expectSame() async {
      await app.sync.storedRows.capture();
      await other.mergeFrom(app);
      expect(await other.content(), await app.content());
      expect(await editedRows(other.db), isEmpty);
      final violations = await other.db
          .customSelect("PRAGMA foreign_key_check")
          .get();
      expect(violations, isEmpty);
    }

    final suite = await importScore("Suite");
    final etude = await importScore("Etude");
    final owned = await importScore("Owned", type: ScoreType.exercise);
    final tag = await app.scores.createTag(
      name: "Recital",
      color: Colors.blue,
      type: TagType.score,
    );
    final warmup = await app.scores.createTag(
      name: "Daily",
      color: Colors.red,
      type: TagType.exercise,
    );
    await app.scores.addScoreTags(suite, [tag.id]);
    await app.scores.addScoreGenre(suite, ["Baroque"]);
    await app.scores.addScoreInstruments(suite, ["Cello", "Bass"]);
    await app.scores.setBookmark(suite, 3, "Gigue");
    await app.scores.saveAnnotations(suite, {
      0: [stroke(1)],
      4: [stroke(2)],
    });
    final setlist = await app.setlists.createSetlist(name: "Set");
    await app.setlists.addScores(setlist.id, [suite, etude, suite]);
    final category = await app.practice.createCategory("Warmup");
    final exercise = await createExercise("Scales");
    final spare = await createExercise("Spare");
    await app.practice.updateExerciseCategory(exercise, category.id);
    await app.practice.addExerciseTags(exercise, [warmup.id]);
    await app.practice.addExerciseScores(exercise, [owned, etude]);
    final routine = await app.practice.createRoutine(
      name: "Morning",
      description: "",
    );
    await app.practice.addRoutineEntries(routine, [exercise, spare]);
    final record = await app.practice.createRecord(
      exerciseId: exercise,
      startedAt: DateTime(2026, 3, 4, 10, 30),
      duration: const Duration(minutes: 12),
    );
    await expectSame();
    final before = await app.content();
    expect(
      {
        for (final MapEntry(key: table, value: rows) in before.entries)
          if (rows.isEmpty) table,
      },
      {"blob_registry"}, // only written by sync itself
    );

    await app.scores.updateScoreTitle(suite, "Partita");
    await app.scores.updateScoreFile(
      etude,
      await writeFile("new.pdf", "%PDF-1.4 new"),
    );
    await app.scores.setCropExcluded(suite, true);
    await app.scores.removeScoreInstruments(suite, ["Bass"]);
    await app.scores.removeBookmark(suite, 3);
    await app.scores.addBookmarks(suite, const [ScoreBookmark(page: 1)]);
    await app.scores.saveAnnotations(suite, {
      4: [stroke(3)],
    });
    final entries = await entryIds(app, setlist.id);
    await app.setlists.moveEntry(setlist.id, entries[2], after: null);
    await app.setlists.removeEntry(setlist.id, entries[0]);
    final [first, second] = await app.practice.getExerciseScoreEntries(
      exercise,
    );
    await app.practice.moveExerciseScore(exercise, second.id, after: null);
    await app.practice.removeExerciseScore(exercise, first.id);
    await app.practice.renameCategory(category.id, "Technique");
    await app.practice.duplicateRoutine(routine);
    await app.practice.updateRecord(
      record,
      duration: const Duration(minutes: 9),
    );
    await expectSame();
    expect(await app.scores.getScore(owned), isNull);

    await app.practice.deleteCategory(category.id);
    await app.practice.deleteExercise(spare);
    await app.scores.deleteTag(tag.id);
    await app.scores.deleteScore(suite);
    await expectSame();

    await app.practice.deleteExercise(exercise);
    await app.practice.deleteRoutine(routine);
    await app.setlists.deleteSetlist(setlist.id);
    await app.scores.deleteScore(etude);
    await expectSame();
  });

  test("changes of the same lists on two devices are combined", () async {
    final other = await _App.start(Directory("${tempDir.path}/b"));
    Future<void> syncBoth() async {
      await app.sync.storedRows.capture();
      await other.sync.storedRows.capture();
      await other.mergeFrom(app);
      await app.mergeFrom(other);
      expect(await other.content(), await app.content());
    }

    final scores = [
      for (final name in ["a", "b", "c", "d"]) await importScore(name),
    ];
    final setlist = (await app.setlists.createSetlist(name: "Set")).id;
    await app.setlists.addScores(setlist, scores);
    final exercises = [
      for (final name in ["Scales", "Thirds", "Etude"])
        await createExercise(name),
    ];
    final routine = await app.practice.createRoutine(
      name: "Morning",
      description: "",
    );
    await app.practice.addRoutineEntries(routine, exercises);
    await syncBoth();

    // both screens have loaded the lists before
    final [a, b, c, d] = await entryIds(app, setlist);
    final entries = (await app.practice.getRoutine(routine))!.entries;
    await app.setlists.moveEntry(setlist, d, after: null);
    await other.setlists.removeEntry(setlist, b);
    await other.setlists.addScores(setlist, [scores.first]);
    await app.practice.setRoutineEntryDuration(
      routine,
      entries[0].id,
      const Duration(minutes: 5),
    );
    await other.practice.removeRoutineEntry(routine, entries[1].id);
    await other.practice.moveRoutineEntry(routine, entries[2].id, after: null);
    await syncBoth();

    expect((await entryIds(app, setlist)).take(3), [d, a, c]);
    expect(await entryIds(app, setlist), hasLength(4));
    final merged = (await other.practice.getRoutine(routine))!.entries;
    expect(merged.map((e) => e.id), [entries[2].id, entries[0].id]);
    expect(merged.last.targetDuration, const Duration(minutes: 5));

    // the first screen is still open and does not know about that
    await app.setlists.moveEntry(setlist, d, after: c);
    await app.practice.moveRoutineEntry(
      routine,
      entries[0].id,
      after: entries[1].id,
    );
    await app.practice.moveRoutineEntry(routine, entries[1].id, after: null);
    await syncBoth();
    expect((await entryIds(app, setlist)).take(3), [a, c, d]);
    expect(await entryIds(app, setlist), hasLength(4));
    expect((await app.practice.getRoutine(routine))!.entries, hasLength(2));
  });

  test("local columns follow a synced score", () async {
    final other = await _App.start(Directory("${tempDir.path}/b"));
    final id = await importScore("Suite");
    await app.scores.updateScore(
      id,
      title: "Suite",
      composer: "Bach",
      arranger: "",
      partOf: "",
      notes: "",
    );
    await app.sync.storedRows.capture();
    await other.mergeFrom(app);

    expect(await other.scores.getScoreIds(filter: "bach"), [id]);
    Future<DateTime> fileChangedAt(_App app) async =>
        (await app.db.managers.scoresTable.filter((f) => f.id(id)).getSingle())
            .fileChangedAt;
    final imported = await fileChangedAt(other);
    expect(
      imported.difference(await fileChangedAt(app)).abs(),
      lessThan(const Duration(seconds: 5)),
    );

    // another column does not move the score to the top of the library
    await app.scores.updateScoreTitle(id, "Partita");
    await app.sync.storedRows.capture();
    await other.mergeFrom(app);
    expect(await other.scores.getScoreIds(filter: "partita bach"), [id]);
    expect(await fileChangedAt(other), imported);
  });

  test("a file that arrives is announced", () async {
    final listener = ShownChangesListener(
      db: app.db,
      storedRows: app.sync.storedRows,
      localFiles: app.sync.files,
      scoresRepo: app.scores,
      setlistsRepo: app.setlists,
      practiceRepo: app.practice,
    );
    addTearDown(listener.dispose);
    final waiting = await importScore("Suite");
    await importScore("Etude");
    final hash = LocalFiles.hashOf(
      (await app.scores.getScore(waiting))!.fileReference,
    );
    final content = await app.sync.files.file(hash).readAsBytes();
    await app.sync.files.delete(hash);
    expect((await app.scores.getScore(waiting))!.file, isNull);
    await pumpEventQueue(times: 100);

    final announced = <String>{};
    final sub = app.scores.updatedScoreIds.skip(1).listen(announced.addAll);
    addTearDown(sub.cancel);
    final source = File("${tempDir.path}/found.pdf");
    await source.writeAsBytes(content);
    await app.sync.files.import(source, extension: ".pdf");
    await waitFor(() async => announced.isNotEmpty);

    expect(announced, {waiting});
    expect((await app.scores.getScore(waiting))!.file, isNotNull);
  });

  test("changes made by sync are announced", () async {
    final other = await _App.start(Directory("${tempDir.path}/b"));
    final listener = ShownChangesListener(
      db: other.db,
      storedRows: other.sync.storedRows,
      localFiles: other.sync.files,
      scoresRepo: other.scores,
      setlistsRepo: other.setlists,
      practiceRepo: other.practice,
    );
    addTearDown(listener.dispose);
    final scores = <String>{};
    final locallyChanged = <String>{};
    final deleted = <String>{};
    final setlists = <String>{};
    final exercises = <String>{};
    final routines = <String>{};
    for (final sub in [
      other.scores.updatedScoreIds.listen(scores.addAll),
      other.scores.locallyUpdatedScoreIds.listen(locallyChanged.addAll),
      other.scores.deletedScoreIds.listen(deleted.addAll),
      other.setlists.updatedSetlistIds.listen(setlists.addAll),
      other.practice.updatedExerciseIds.listen(exercises.addAll),
      other.practice.updatedRoutineIds.listen(routines.addAll),
    ]) {
      addTearDown(sub.cancel);
    }
    Future<void> sync() async {
      await app.sync.storedRows.capture();
      for (final ids in [scores, deleted, setlists, exercises, routines]) {
        ids.clear();
      }
      await other.mergeFrom(app);
      await pumpEventQueue(times: 100);
    }

    final score = await importScore("Suite");
    final kept = await importScore("Kept");
    final setlist = await app.setlists.createSetlist(name: "Set");
    final exercise = await createExercise("Scales");
    final category = await app.practice.createCategory("Warmup");
    await app.practice.updateExerciseCategory(exercise, category.id);
    final routine = await app.practice.createRoutine(
      name: "Morning",
      description: "",
    );
    await sync();
    expect(scores, {score, kept});
    expect(setlists, {setlist.id});
    expect(exercises, {exercise});
    expect(routines, {routine});

    // only rows that belong to them
    await app.scores.setBookmark(score, 1, "Coda");
    await app.setlists.addScores(setlist.id, [score, kept]);
    await app.practice.renameCategory(category.id, "Technique");
    await app.practice.addRoutineEntries(routine, [exercise]);
    await sync();
    expect(scores, {score});
    expect(setlists, {setlist.id});
    expect(exercises, {exercise});
    expect(routines, {routine});

    await app.scores.deleteScore(score);
    await sync();
    expect(deleted, {score});
    expect(setlists, {setlist.id});
    expect(locallyChanged, isEmpty);
  });
}
