/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:sheetopia/data/repositories/sync/local_files.dart';
import 'package:sheetopia/data/services/database/database.dart';

import 'sync_test_database.dart';

void main() {
  setUpAll(loadTestRegistries);

  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late Directory directory;
  late Directory folder;
  late Database db;
  late LocalFiles files;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp("local_files");
    addTearDown(() => directory.delete(recursive: true));
    folder = Directory("${directory.path}/files");
    db = await openSyncTestDatabase(() => 1);
    addTearDown(db.close);
    files = LocalFiles(db, folder);
    await files.start();
  });

  Future<File> source(List<int> bytes, {String name = "score.pdf"}) =>
      File("${directory.path}/$name").writeAsBytes(bytes);

  Future<LocalBlobsTableData?> blob(String hash) => db.managers.localBlobsTable
      .filter((f) => f.hash.equals(hash))
      .getSingleOrNull();

  Future<List<String>> names() async => [
    await for (final entry in folder.list(recursive: true))
      if (entry is File) path.relative(entry.path, from: folder.path),
  ];

  Future<void> insertScore(String reference) => db.customStatement(
    "INSERT INTO t_scores(id, file) VALUES ('1', ?)",
    [reference],
  );

  test("only a hash can name a file", () async {
    for (final name in ["", "..", "../x", "/x", "a" * 63, "A" * 64]) {
      expect(() => files.file(name), throwsArgumentError, reason: name);
    }
    expect(path.dirname(files.file("a" * 64).path), folder.path);
  });

  // the large one is hashed in several chunks
  for (final size in [0, 10, 2500 * 1000]) {
    test("an import of $size bytes stores the file with its row", () async {
      final bytes = Uint8List.fromList(List.generate(size, (i) => i * 7 % 251));
      final hash = sha256.convert(bytes).toString();
      final original = await source(bytes);

      final reference = await files.import(
        original,
        extension: ".pdf",
        write: insertScore,
      );

      expect(reference, "$hash.pdf");
      expect(LocalFiles.hashOf(reference), hash);
      expect(await files.file(hash).readAsBytes(), bytes);
      expect(await original.exists(), true);
      expect(await names(), [hash]);
      final marked = await blob(hash);
      expect((marked!.held, marked.size), (true, size));
      expect(
        (await db.customSelect("SELECT file FROM t_scores").getSingle()).data,
        {"file": reference},
      );
    });
  }

  test("importing a file again keeps the one that is there", () async {
    final pdf = await source([1, 2, 3]);
    final hash = LocalFiles.hashOf(await files.import(pdf, extension: ".pdf"));
    final stored = files.file(hash);
    final modified = DateTime(2020);
    await stored.setLastModified(modified);
    await (db.update(db.localBlobsTable))
        .write(const LocalBlobsTableCompanion(unusedSince: Value(1)));

    await files.import(pdf, extension: ".pdf");
    expect(await stored.lastModified(), modified, reason: "it can be open");
    expect(await names(), [hash]);
    expect((await blob(hash))!.unusedSince, isNull);

    await stored.writeAsBytes([1]);
    await files.import(pdf, extension: ".pdf");
    expect(await stored.readAsBytes(), [1, 2, 3], reason: "it was damaged");
  });

  test("an import whose row fails can be repeated", () async {
    final pdf = await source([1, 2, 3]);
    await expectLater(
      files.import(
        pdf,
        extension: ".pdf",
        write: (_) => throw const FormatException(),
      ),
      throwsFormatException,
    );
    expect(await db.managers.localBlobsTable.get(), isEmpty);

    final reference = await files.import(
      pdf,
      extension: ".pdf",
      write: insertScore,
    );
    expect(await names(), [LocalFiles.hashOf(reference)]);
    expect((await blob(LocalFiles.hashOf(reference)))!.held, true);
  });

  test("the name of an imported file does not matter", () async {
    final hash = sha256.convert([1]).toString();
    for (final name in ["score.png", "shared"]) {
      final original = await source([1], name: name);
      expect(await files.import(original, extension: ".pdf"), "$hash.pdf");
    }
  });

  group("at launch", () {
    test("the folder decides what is held", () async {
      final kept = LocalFiles.hashOf(
        await files.import(await source([1]), extension: ".pdf"),
      );
      final lost = LocalFiles.hashOf(
        await files.import(await source([2]), extension: ".pdf"),
      );
      final cut = LocalFiles.hashOf(
        await files.import(await source([3, 3]), extension: ".pdf"),
      );
      final found = LocalFiles.hashOf(
        await files.import(await source([4]), extension: ".pdf"),
      );
      await (db.update(db.localBlobsTable)).write(
        const LocalBlobsTableCompanion(
          upload: Value("upload"),
          partsDone: Value(2),
        ),
      );
      await files.file(lost).delete();
      await files.file(cut).writeAsBytes([3]);
      await db.managers.localBlobsTable
          .filter((f) => f.hash.equals(found))
          .delete();
      await File("${folder.path}/.DS_Store").writeAsBytes([1]);

      for (var launch = 0; launch < 2; launch++) {
        await files.start();
        final blobs = {
          for (final blob in await db.managers.localBlobsTable.get())
            blob.hash: (blob.held, blob.size, blob.upload, blob.partsDone),
        };
        expect(blobs, {
          kept: (true, 1, "upload", 2),
          lost: (false, 1, null, 0),
          cut: (false, 2, null, 0),
          found: (true, 1, null, 0),
        });
      }

      await files.import(await source([3, 3]), extension: ".pdf");
      expect((await blob(cut))!.held, true);
    });

    test("only old temporary files are deleted", () async {
      final old = await files.newTempFile().create();
      await old.setLastModified(
        DateTime.now().subtract(const Duration(days: 2)),
      );
      final recent = await files.newTempFile().create();
      await files.start();
      expect(await old.exists(), false);
      expect(await recent.exists(), true);
    });
  });

  test("the state of a file follows the database", () async {
    final pdf = await source([1, 2, 3]);
    final reference = "${sha256.convert([1, 2, 3])}.pdf";
    final states = <LocalFileState>[];
    final subscription = files.watchState(reference).listen(states.add);
    addTearDown(subscription.cancel);

    Future<void> expectNext(LocalFileState state) async {
      await pumpEventQueue();
      expect(states.last, state);
    }

    Future<void> list(String upload) => db
        .into(db.blobRegistryTable)
        .insertOnConflictUpdate(
          BlobRegistryTableCompanion.insert(
            hash: LocalFiles.hashOf(reference),
            size: 3,
            upload: upload,
          ),
        );

    await expectNext(LocalFileState.missing);
    await db
        .update(db.syncStateTable)
        .write(const SyncStateTableCompanion(workspace: Value("workspace")));
    await expectNext(LocalFileState.notUploaded);
    await list("id.1.zstd");
    await expectNext(LocalFileState.updateRequired);
    await list("id.1.raw");
    await expectNext(LocalFileState.downloading);
    await files.import(pdf, extension: ".pdf");
    await expectNext(LocalFileState.held);
    expect(states.length, 5);
  });
}
