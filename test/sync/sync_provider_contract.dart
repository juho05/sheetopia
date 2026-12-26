/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sheetopia/data/services/sync/file_sync_provider.dart';
import 'package:sheetopia/data/services/sync/models/device_head.dart';
import 'package:sheetopia/data/services/sync/models/head_result.dart';
import 'package:sheetopia/data/services/sync/models/sync_archive.dart';
import 'package:sheetopia/data/services/sync/models/sync_file.dart';
import 'package:sheetopia/data/services/sync/models/sync_file_content.dart';
import 'package:sheetopia/data/services/sync/models/sync_row.dart';
import 'package:sheetopia/data/services/sync/sync_exception.dart';
import 'package:sheetopia/data/services/sync/sync_provider.dart';

// What the engine relies on. Every backend has to pass these tests. Each of them
// has to add its own for a full backend, for the classes of its errors and for
// close.

const _maxFileBytes = 10 * 1000 * 1000;

DeviceHead testHead(
  String device,
  List<String> files, {
  int format = SyncProvider.format,
}) => DeviceHead(
  format: format,
  device: device,
  deviceName: 'ä "quoted" 🎵',
  writtenAt: 1795940530000,
  files: [
    for (final name in files)
      SyncFile(name: name, full: name.startsWith("full")),
  ],
  archive: [
    SyncArchive(
      at: DateTime.fromMillisecondsSinceEpoch(1790582000000, isUtc: true),
      files: ["archived"],
    ),
  ],
);

SyncRowPublish testRow(String key, {String title = "title"}) => SyncRowPublish(
  table: "scores",
  key: key,
  stateJson: jsonEncode({
    "c": {
      "title": [title, 5],
    },
    "live": 5,
  }),
);

SyncFilePublish testFile(String name, [List<SyncRowPublish>? rows]) =>
    SyncFilePublish(name: name, rows: rows ?? [testRow(name)]);

List<String> _lines(SyncFileContent content) => [
  for (final row in content.rows) jsonEncode([row.table, row.key, row.state]),
];

/// [create] returns a new client. All of them within one test use the same
/// empty backend.
void testSyncProvider(Future<SyncProvider> Function() create) {
  late SyncProvider provider;

  setUp(() async => provider = await create());

  Future<HeadRead> read(String device) async =>
      await provider.readHead(device, skipCache: true) as HeadRead;

  test("everything is empty at first", () async {
    expect(await provider.readWorkspaceId(), isNull);
    expect(await provider.listHeads(), isEmpty);
    expect(await provider.listFiles("a"), isEmpty);
    expect(await provider.listBlobParts(), isEmpty);
  });

  test("two devices that create the workspace get the same ID", () async {
    final other = await create();
    final [first, second] = await Future.wait([
      provider.createWorkspace(),
      other.createWorkspace(),
    ]);
    expect(first, second);
    expect(await provider.readWorkspaceId(), first);
    expect(await other.createWorkspace(), first);
  });

  test("a head comes back as it was published", () async {
    final head = testHead("a", ["change 1", "full 1", "full 2"]);
    await provider.publish(head, []);
    expect(jsonEncode((await read("a")).head), jsonEncode(head));
  });

  test("rows come back as they were published", () async {
    final rows = [
      testRow("1", title: 'two\nlines \r \u2028 \u0085 "ä" 🎵'),
      SyncRowPublish(
        table: "a_new_table",
        key: '["a","b"]',
        stateJson:
            '{"c":{"big":[9007199254740993,1],"new":[null,2],"real":[0.1,3],'
            '"round":[1.0,4]},"dead":1,"live":2}',
      ),
      SyncRowPublish(table: "scores", key: "3", stateJson: '{"c":{},"dead":9}'),
    ];
    await provider.publish(testHead("a", ["full 1", "full 2"]), [
      testFile("full 1", rows),
      testFile("full 2", []),
    ]);
    final content = (await provider.readFile("a", "full 1"))!;
    expect(content.format, SyncProvider.format);
    expect(_lines(content), [for (final row in rows) row.toJson()]);
    expect((await provider.readFile("a", "full 2"))!.rows, isEmpty);
  });

  test("a changed head has a new etag, the one that is listed", () async {
    final returned = await provider.publish(testHead("a", ["full 1"]), []);
    await provider.publish(testHead("b", ["full 1"]), []);
    final before = await read("a");
    expect(returned, anyOf(isNull, before.etag));
    expect(await provider.listHeads(), {
      "a": before.etag,
      "b": (await read("b")).etag,
    });

    await provider.publish(testHead("a", ["full 1", "change 1"]), []);
    final after = await read("a");
    expect(after.etag, isNot(before.etag));
    expect((await provider.listHeads())["a"], after.etag);
  });

  test("what is missing is reported as missing", () async {
    expect(await provider.readHead("a"), isA<HeadMissing>());
    expect(await provider.readFile("a", "change 1"), isNull);
    await provider.publish(testHead("a", ["full 1"]), []);
    final heads = await provider.readHeads(["a", "b"]);
    expect(heads["a"], isA<HeadRead>());
    expect(heads["b"], isA<HeadMissing>());
  });

  test("files are read in the order asked for, past a missing one", () async {
    final names = ["full 1", "change 1", "change 2"];
    await provider.publish(testHead("a", names), names.map(testFile).toList());
    final read = await provider.readFiles("a", [
      "change 2",
      "missing",
      "full 1",
    ]).toList();
    expect(
      [for (final (:name, :content) in read) (name, content?.rows.single.key)],
      [("change 2", "change 2"), ("missing", null), ("full 1", "full 1")],
    );
  });

  test("a publish without files changes only the head", () async {
    await provider.publish(testHead("a", ["full 1"]), [testFile("full 1")]);
    await provider.publish(testHead("a", ["full 1"]), []);
    expect(await provider.listFiles("a"), {"full 1"});
  });

  test("a higher format is reported", () async {
    const format = SyncProvider.format + 1;
    await provider.publish(testHead("a", ["full 1"], format: format), [
      testFile("full 1"),
    ]);
    final updateRequired = throwsA(isA<UpdateRequiredException>());
    await expectLater(provider.readHead("a"), updateRequired);
    await expectLater(provider.readHeads(["a"]), updateRequired);
    await expectLater(provider.readFile("a", "full 1"), updateRequired);
  });

  test("files and heads are deleted, also missing ones", () async {
    for (final device in ["a", "ab"]) {
      await provider.publish(testHead(device, ["full 1", "change 1"]), [
        testFile("full 1"),
        testFile("change 1"),
      ]);
    }
    expect(await provider.listFiles("a"), {"full 1", "change 1"});
    await provider.deleteFiles("a", ["full 1", "missing"]);
    expect(await provider.listFiles("a"), {"change 1"});
    await provider.deleteHead("a");
    await provider.deleteHead("a");
    expect((await provider.listHeads()).keys, ["ab"]);
    expect(await provider.listFiles("ab"), {"full 1", "change 1"});
  });

  group("parts of uploads", () {
    BlobPart part(int index, {String start = "7b", String upload = "up-1"}) =>
        (hash: start.padRight(64, "0"), uploadId: upload, index: index);

    test("come back, also large ones and if written twice", () async {
      final bytes = Uint8List(_maxFileBytes);
      for (var i = 0; i < bytes.length; i++) {
        bytes[i] = i * i ~/ 7;
      }
      await provider.writeBlobPart(part(0), bytes);
      await provider.writeBlobPart(part(0), bytes);
      final read = await provider.readBlobPart(part(0));
      // expect would compare every byte on its own, which takes long
      expect(base64Encode(read!) == base64Encode(bytes), isTrue);
      expect(await provider.readBlobPart(part(1)), isNull);
    });

    test("are listed and deleted", () async {
      final parts = {
        for (var i = 0; i < 12; i++) part(i),
        part(0, upload: "up-2"),
        part(0, start: "01"),
      };
      for (final part in [...parts, part(3)]) {
        await provider.writeBlobPart(part, Uint8List.fromList([1]));
      }
      expect(await provider.listBlobParts(), parts);
      await provider.deleteBlobParts([part(3), part(99)]);
      expect(await provider.listBlobParts(), parts.difference({part(3)}));
    });

    test("are written during a publish", () async {
      await Future.wait([
        provider.publish(testHead("a", ["full 1"]), [testFile("full 1")]),
        for (var i = 0; i < 3; i++)
          provider.writeBlobPart(part(i), Uint8List.fromList([i])),
      ]);
      expect((await provider.listBlobParts()).length, 3);
      expect(await provider.readBlobPart(part(2)), [2]);
      expect((await provider.readFile("a", "full 1"))!.rows, hasLength(1));
    });
  });
}

/// The tests for a [FileSyncProvider], including those of [testSyncProvider].
void testFileSyncProvider(Future<FileSyncProvider> Function() create) {
  testSyncProvider(create);

  late FileSyncProvider provider;

  setUp(() async => provider = await create());

  final bytes = Uint8List.fromList([0, 255, 10, 13]);

  test("a file comes back with the etag that is listed", () async {
    await provider.put("devices/a/b.gz", bytes);
    final file = (await provider.get("devices/a/b.gz"))!;
    expect(file.bytes, bytes);
    expect(await provider.list("devices/a/"), {"devices/a/b.gz": file.etag});
    expect(await provider.get("devices/a/c.gz"), isNull);
    await provider.delete("devices/a/c.gz");
  });

  test("a listing includes the folders below", () async {
    await provider.put("blobs/01/x", bytes);
    await provider.put("blobs/02/y", bytes);
    await provider.put("heads/a.json", bytes);
    expect((await provider.list("blobs/")).keys, {"blobs/01/x", "blobs/02/y"});
    expect(await provider.list("missing/"), isEmpty);
  });

  test("files of other tools are ignored", () async {
    await provider.publish(testHead("a", ["full 1"]), []);
    await provider.put("heads/a.sync-conflict-20261226-ABC.json", bytes);
    await provider.put("heads/a (conflicted copy).json", bytes);
    await provider.put("heads/.tmp", bytes);
    await provider.put("blobs/7b/.tmp", bytes);
    final hash = "7b".padRight(64, "0");
    await provider.put("blobs/01/$hash.up-1.0", bytes); // the wrong folder
    expect((await provider.listHeads()).keys, ["a"]);
    expect(await provider.listBlobParts(), isEmpty);
  });

  test("a damaged head keeps its etag", () async {
    for (final content in ["", '{"format":1', "[]", '{"device":"a"}', "\xff"]) {
      await provider.put(
        FileSyncProvider.headPath("a"),
        latin1.encode(content),
      );
      final result = await provider.readHead("a", skipCache: true);
      expect(result, isA<HeadDamaged>(), reason: content);
      expect(
        (result as HeadDamaged).etag,
        (await provider.listHeads())["a"],
        reason: content,
      );
    }
  });

  test("a damaged workspace is not a missing one", () async {
    for (final content in ["", "{}", '{"workspaceId":']) {
      await provider.put(FileSyncProvider.workspacePath, utf8.encode(content));
      await expectLater(
        provider.readWorkspaceId(),
        throwsA(isA<TemporaryException>()),
        reason: content,
      );
    }
  });
}
