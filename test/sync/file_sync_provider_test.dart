/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sheetopia/data/services/sync/file_sync_provider.dart';
import 'package:sheetopia/data/services/sync/models/sync_row.dart';
import 'package:sheetopia/data/services/sync/sync_codec.dart';
import 'package:sheetopia/data/services/sync/sync_exception.dart';
import 'package:sheetopia/data/services/sync/sync_provider.dart';

import 'memory_sync_provider.dart';
import 'sync_provider_contract.dart';

/// Refuses every file after the first [accepted].
class _FullProvider extends MemorySyncProvider {
  int accepted;
  bool failDelete = false;

  new(this.accepted);

  @override
  Future<String?> put(
    String path,
    Uint8List bytes, {
    bool onlyIfAbsent = false,
  }) async {
    if (accepted-- <= 0) throw const StorageFullException();
    return super.put(path, bytes, onlyIfAbsent: onlyIfAbsent);
  }

  @override
  Future<void> delete(String path) async {
    if (failDelete) throw const TemporaryException();
    return super.delete(path);
  }
}

class _RecordingProvider extends MemorySyncProvider {
  final List<String> paths = [];

  @override
  Future<RemoteFile?> get(String path, {bool skipCache = false}) async {
    paths.add(path);
    return null;
  }

  @override
  Future<void> delete(String path) async => paths.add(path);
}

void main() {
  group("contract", () {
    late MemorySyncProvider backend;
    setUp(() => backend = MemorySyncProvider()..workspace = null);
    testFileSyncProvider(() async => backend);
  });

  test("files have the documented layout and content", () async {
    final provider = MemorySyncProvider()..workspace = null;
    final id = await provider.createWorkspace();
    await provider.publish(testHead("dev-1", ["change-1", "full-1"]), [
      testFile("full-1", [testRow("1"), testRow("2")]),
    ]);
    final hash = "7b".padRight(64, "0");
    await provider.writeBlobPart((
      hash: hash,
      uploadId: "up-1",
      index: 1,
    ), Uint8List(1));

    expect(provider.files.keys, {
      "workspace.json",
      "devices/dev-1/full-1.gz",
      "heads/dev-1.json",
      "blobs/7b/$hash.up-1.1",
    });
    String text(String path) => utf8.decode(provider.files[path]!.bytes);
    expect(text("workspace.json"), '{"workspaceId":"$id"}');
    expect(jsonDecode(text("heads/dev-1.json")), {
      "format": 1,
      "device": "dev-1",
      "deviceName": 'ä "quoted" 🎵',
      "writtenAt": 1795940530000,
      "files": [
        {"name": "change-1", "full": false},
        {"name": "full-1", "full": true},
      ],
      "archive": [
        {
          "at": 1790582000000,
          "files": ["archived"],
        },
      ],
    });
    expect(
      utf8.decode(
        gzip.decode(provider.files["devices/dev-1/full-1.gz"]!.bytes),
      ),
      '{"format":1,"device":"dev-1"}\n'
      '["scores","1",{"c":{"title":["title",5]},"live":5}]\n'
      '["scores","2",{"c":{"title":["title",5]},"live":5}]',
    );
  });

  test("the head is written after its files", () async {
    final provider = MemorySyncProvider();
    await provider.publish(testHead("a", ["full 1", "full 2"]), [
      testFile("full 1"),
      testFile("full 2"),
    ]);
    expect(provider.takeRequests(), [
      "put devices/a/full 1.gz",
      "put devices/a/full 2.gz",
      "put heads/a.json",
    ]);
  });

  group("a full backend", () {
    final head = testHead("a", ["full 1", "change 1", "change 2"]);
    final files = [testFile("change 1"), testFile("change 2")];

    for (final accepted in [0, 1, 2]) {
      test("keeps nothing if it accepts $accepted files", () async {
        final provider = _FullProvider(accepted);
        await provider.putRows("a", "full 1", []);
        await expectLater(
          provider.publish(head, files),
          throwsA(isA<StorageFullException>()),
        );
        expect(await provider.listFiles("a"), {"full 1"});
        expect(await provider.listHeads(), isEmpty);
      });
    }

    test("is reported as full also if deleting fails", () async {
      final provider = _FullProvider(1)..failDelete = true;
      await expectLater(
        provider.publish(head, files),
        throwsA(isA<StorageFullException>()),
      );
    });
  });

  test("names from other devices cannot leave their folder", () async {
    final provider = _RecordingProvider();
    final valid = (hash: "a" * 64, uploadId: "up", index: 0);
    final parts = [
      (hash: "../../${"a" * 58}", uploadId: "up", index: 0),
      (hash: "a", uploadId: "up", index: 0),
      (hash: "a" * 64, uploadId: "../up", index: 0),
    ];

    for (final name in ["../x", "..", "a/b", r"a\b", "/x", ""]) {
      expect(await provider.readFile("device", name), isNull);
    }
    for (final part in parts) {
      expect(await provider.readBlobPart(part), isNull);
    }
    await provider.deleteBlobParts([...parts, valid]);

    expect(provider.paths, [FileSyncProvider.partPath(valid)]);
  });

  test("a publish that failed otherwise deletes nothing", () async {
    final provider = MemorySyncProvider()..loseNextHeadAnswer = true;
    await expectLater(
      provider.publish(testHead("a", ["full 1"]), [testFile("full 1")]),
      throwsA(isA<TemporaryException>()),
    );
    expect(await provider.listFiles("a"), {"full 1"});
    expect(await provider.listHeads(), contains("a"));
  });

  group("a file with rows", () {
    final random = Random(1);

    Future<Uint8List> encode(int rows, {int format = SyncProvider.format}) =>
        encodeRows(
          [
            for (var i = 0; i < rows; i++)
              testRow("$i", title: "${random.nextInt(1 << 32)}"),
          ],
          format: format,
          device: "a",
        );

    test("is damaged wherever it is cut off", () async {
      final bytes = await encode(5);
      expect((await decodeRows(bytes))!.rows, hasLength(5));
      for (var length = 0; length < bytes.length; length++) {
        final cut = bytes.sublist(0, length);
        expect(await decodeRows(cut), isNull, reason: "$length bytes");
      }
    });

    test("is damaged if any byte of its content changed", () async {
      final bytes = await encode(5);
      const headerBytes = 10; // e.g. the time, which nobody reads
      for (var i = headerBytes; i < bytes.length; i++) {
        final changed = Uint8List.fromList(bytes)..[i] ^= 1;
        expect(await decodeRows(changed), isNull, reason: "byte $i");
      }
    });

    test("is damaged if it holds something else", () async {
      for (final content in ["", "[]", '{"format":1}\n[]', '{"format":1}\n']) {
        final bytes = gzip.encode(utf8.encode(content)) as Uint8List;
        expect(await decodeRows(bytes), isNull, reason: content);
      }
    });

    test("works the same if it is large", () async {
      const rows = 20000;
      final bytes = await encode(rows);
      expect(bytes.length, greaterThan(100 * 1000));
      final List<SyncRow> read = (await decodeRows(bytes))!.rows;
      expect(read, hasLength(rows));
      expect(read.last.key, "${rows - 1}");
      expect(await decodeRows(bytes.sublist(0, bytes.length ~/ 2)), isNull);
      await expectLater(
        encode(rows, format: SyncProvider.format + 1).then(decodeRows),
        throwsA(isA<UpdateRequiredException>()),
      );
    });
  });
}
