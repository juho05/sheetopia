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
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sheetopia/data/repositories/scores/scores_repository.dart';
import 'package:sheetopia/data/repositories/setlists/setlists_repository.dart';
import 'package:sheetopia/data/services/database/database.dart';
import 'package:sheetopia/data/services/pdf_validation_service.dart';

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

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late Database db;
  late ScoresRepository scoresRepo;
  late SetlistsRepository repo;

  Future<void> insertScore(String id, {bool downloaded = true}) async {
    await db.managers.scoresTable.create(
      (o) => o(
        id: id,
        title: "Title $id",
        composer: Value("Composer $id"),
        searchText: Value("title $id"),
        file: testReference(id),
      ),
    );
    if (downloaded) await holdTestFile(db, testReference(id));
  }

  Future<List<SetlistEntriesTableData>> entriesOf(String setlistId) {
    final query = db.select(db.setlistEntriesTable)
      ..where((t) => t.setlist.equals(setlistId))
      ..orderBy([(t) => OrderingTerm.asc(t.position)]);
    return query.get();
  }

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp("setlists_test");
    PathProviderPlatform.instance = _FakePathProvider(tempDir.path);
    db = Database(NativeDatabase.memory());
    await db.customStatement("PRAGMA foreign_keys = ON");
    scoresRepo = ScoresRepository(
      db: db,
      pdfValidationService: const PdfValidationService(),
      localFiles: testLocalFiles(db),
    );
    repo = SetlistsRepository(db: db, scoresRepo: scoresRepo);
  });

  tearDown(() async {
    await db.close();
    await tempDir.delete(recursive: true);
  });

  test("an empty setlist is listed with a count of 0", () async {
    await repo.createSetlist(name: "Empty");
    final setlists = await repo.getSetlists();
    expect(setlists, hasLength(1));
    expect(setlists.single.name, "Empty");
    expect(setlists.single.entryCount, 0);
    expect(setlists.single.entries, isEmpty);
  });

  test("setlists are ordered by name, then id", () async {
    final first = await repo.createSetlist(name: "Set");
    final second = await repo.createSetlist(name: "Set");
    await repo.createSetlist(name: "Another");

    final setlists = await repo.getSetlists();
    expect(setlists.map((s) => s.name), ["Another", "Set", "Set"]);
    expect(
      setlists.skip(1).map((s) => s.id).toList(),
      [first.id, second.id]..sort(),
    );
  });

  test("entryCount counts scores without a local file", () async {
    final setlist = await repo.createSetlist(name: "Set");
    await insertScore("a");
    await insertScore("b", downloaded: false);
    await repo.addScores(setlist.id, ["a", "b", "a"]);
    expect((await repo.getSetlists()).single.entryCount, 3);
  });

  test("getSetlist keeps entries without a local file", () async {
    final setlist = await repo.createSetlist(name: "Set");
    await insertScore("a");
    await insertScore("c", downloaded: false);
    await repo.addScores(setlist.id, ["a", "c"]);

    final full = (await repo.getSetlist(setlist.id))!;
    expect(full.entries.map((e) => e.scoreId), ["a", "c"]);
    expect(full.entryCount, 2);

    expect(full.entries[0].score, isNotNull);
    expect(full.entries[0].playable, isTrue);

    expect(full.entries[1].score, isNotNull);
    expect(full.entries[1].score!.file, isNull);
    expect(full.entries[1].playable, isFalse);
  });

  test("duplicate scores are kept as separate entries", () async {
    final setlist = await repo.createSetlist(name: "Set");
    await insertScore("a");
    await repo.addScores(setlist.id, ["a", "a", "a"]);
    expect((await repo.getSetlist(setlist.id))!.entries, hasLength(3));
  });

  test("addScores appends without changing the other entries", () async {
    final setlist = await repo.createSetlist(name: "Set");
    await insertScore("a");
    await insertScore("b");
    await insertScore("c");
    await repo.addScores(setlist.id, ["a", "b", "c"]);
    await scoresRepo.deleteScore("b");
    final before = await entriesOf(setlist.id);
    expect(before.map((e) => e.score), ["a", "c"]);

    await insertScore("d");
    await repo.addScores(setlist.id, ["d"]);

    final after = await entriesOf(setlist.id);
    expect(after.take(2), before);
    expect(after.last.score, "d");
  });

  test("entries can be moved and removed", () async {
    final setlist = await repo.createSetlist(name: "Set");
    for (final id in ["a", "b", "c", "d"]) {
      await insertScore(id);
    }
    await repo.addScores(setlist.id, ["a", "b", "c", "d", "a"]);
    await scoresRepo.deleteScore("b");
    final before = await entriesOf(setlist.id);
    expect(before.map((e) => e.score), ["a", "c", "d", "a"]);

    await forgetEdits(db);
    await repo.moveEntry(setlist.id, before[2].id, after: null);
    expect(await editedRows(db), {"setlist_entries ${before[2].id}"});
    final moved = await entriesOf(setlist.id);
    expect(moved.map((e) => e.id), [
      before[2].id,
      before[0].id,
      before[1].id,
      before[3].id,
    ]);

    // the other entry of the same score stays
    await repo.removeEntry(setlist.id, moved[1].id);
    expect(await entriesOf(setlist.id), [moved[0], moved[2], moved[3]]);
  });

  test(
    "deleting a score removes its entries and announces the setlists",
    () async {
      final setlist = await repo.createSetlist(name: "Set");
      await insertScore("a");
      await insertScore("b");
      await repo.addScores(setlist.id, ["a", "b", "a"]);

      final events = <Set<String>>[];
      final sub = repo.locallyUpdatedSetlistIds.listen(events.add);
      await scoresRepo.deleteScore("a");
      await pumpEventQueue();
      await sub.cancel();
      expect(events.last, {setlist.id});

      final full = (await repo.getSetlist(setlist.id))!;
      expect(full.entries.map((e) => e.scoreId), ["b"]);
    },
  );

  test("getSetlist returns null for an unknown id", () async {
    expect(await repo.getSetlist("nope"), isNull);
  });

  test("deleteSetlists removes them all and their entries", () async {
    await insertScore("s1");
    final first = await repo.createSetlist(name: "First");
    final second = await repo.createSetlist(name: "Second");
    final kept = await repo.createSetlist(name: "Kept");
    await repo.addScores(first.id, ["s1"]);

    await repo.deleteSetlists({first.id, second.id});

    expect((await repo.getSetlists()).map((s) => s.name), ["Kept"]);
    expect(await repo.getSetlist(kept.id), isNotNull);
    expect(await db.managers.setlistEntriesTable.count(), 0);
  });

  test("deleteSetlists announces every deleted id at once", () async {
    final first = await repo.createSetlist(name: "First");
    final second = await repo.createSetlist(name: "Second");
    final events = <Set<String>>[];
    final sub = repo.updatedSetlistIds.listen(events.add);

    await repo.deleteSetlists({first.id, second.id});
    await pumpEventQueue();
    await sub.cancel();

    expect(events.last, {first.id, second.id});
  });

  test("deleting an empty selection does nothing", () async {
    await repo.createSetlist(name: "First");

    await repo.deleteSetlists({});

    expect(await repo.countSetlists(), 1);
  });
}
