/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:convert';
import 'dart:typed_data';

import 'package:sheetopia/data/services/sync/file_sync_provider.dart';
import 'package:sheetopia/data/services/sync/models/device_head.dart';
import 'package:sheetopia/data/services/sync/models/sync_file.dart';
import 'package:sheetopia/data/services/sync/models/sync_row.dart';
import 'package:sheetopia/data/services/sync/sync_codec.dart';
import 'package:sheetopia/data/services/sync/sync_exception.dart';
import 'package:sheetopia/data/services/sync/sync_provider.dart';

/// A backend in memory. Tests can change [files] directly.
class MemorySyncProvider extends FileSyncProvider {
  /// path -> content
  final Map<String, RemoteFile> files = {};

  /// Etags that [list] shows instead of the real ones, also for files that are
  /// not there.
  final Map<String, String> listedEtags = {};

  /// The next [put] fails without writing anything.
  bool failNextPut = false;

  /// The next head is written, but the answer is lost.
  bool loseNextHeadAnswer = false;

  /// Runs before a head is written and again afterwards.
  Future<void> Function() onHeadPut = () async {};

  /// Runs after a part of an upload is written.
  Future<void> Function(BlobPart part) onBlobPut = (_) async {};

  /// Runs before a part of an upload is read.
  Future<void> Function() onBlobGet = () async {};

  /// Runs after the parts of uploads were listed and before the answer arrives.
  Future<void> Function() onBlobsListed = () async {};

  /// No request works.
  bool offline = false;

  bool closed = false;

  /// The backend is full once [files] have this many bytes.
  int? quota;

  /// Every request since the last [takeRequests].
  final List<String> _requests = [];

  var _etag = 0;

  new() {
    workspace = "workspace";
  }

  String? get workspace {
    final file = files[FileSyncProvider.workspacePath];
    if (file == null) return null;
    return (jsonDecode(utf8.decode(file.bytes)) as Map)["workspaceId"]
        as String;
  }

  set workspace(String? id) {
    files.remove(FileSyncProvider.workspacePath);
    if (id == null) return;
    store(
      FileSyncProvider.workspacePath,
      utf8.encode(jsonEncode({"workspaceId": id})),
    );
  }

  int get usedBytes =>
      files.values.fold(0, (sum, file) => sum + file.bytes.length);

  Set<String> get blobPaths => {
    for (final path in files.keys)
      if (path.startsWith("blobs/")) path,
  };

  List<String> takeRequests() {
    final requests = [..._requests];
    _requests.clear();
    return requests;
  }

  /// Returns the new etag.
  String store(String path, Uint8List bytes) {
    final etag = "etag${++_etag}";
    files[path] = (bytes: bytes, etag: etag);
    return etag;
  }

  /// Leaves only the first [length] bytes, by default half of them.
  void truncate(String path, [int? length]) {
    final bytes = files[path]!.bytes;
    store(path, bytes.sublist(0, length ?? bytes.length ~/ 2));
  }

  Future<void> putRows(
    String device,
    String name,
    List<SyncRow> rows, {
    int format = SyncProvider.format,
  }) async {
    final bytes = await encodeRows(
      [
        for (final row in rows)
          SyncRowPublish(
            table: row.table,
            key: row.key,
            stateJson: jsonEncode(row.state),
          ),
      ],
      format: format,
      device: device,
    );
    store(FileSyncProvider.filePath(device, name), bytes);
  }

  /// Publishes [names] for a device that has no database. A name with a leading
  /// "full" is a full copy.
  void putDevice(
    String device,
    List<String> names, {
    int format = SyncProvider.format,
  }) {
    final head = DeviceHead(
      format: format,
      device: device,
      deviceName: "name of $device",
      writtenAt: 0,
      files: [
        for (final name in names)
          SyncFile(name: name, full: name.startsWith("full")),
      ],
      archive: [],
    );
    store(FileSyncProvider.headPath(device), encodeHead(head));
  }

  @override
  Future<Map<String, String>> list(String dir) async {
    _requests.add("list $dir");
    _checkOnline();
    final etags = {
      for (final MapEntry(key: path, value: file) in files.entries)
        path: file.etag,
      ...listedEtags,
    };
    return etags..removeWhere((path, _) => !path.startsWith(dir));
  }

  @override
  Future<RemoteFile?> get(String path, {bool skipCache = false}) async {
    _requests.add("get $path");
    _checkOnline();
    return files[path];
  }

  @override
  Future<String?> put(
    String path,
    Uint8List bytes, {
    bool onlyIfAbsent = false,
  }) async {
    _requests.add("put $path");
    _checkOnline();
    if (failNextPut) {
      failNextPut = false;
      throw const TemporaryException();
    }
    if (onlyIfAbsent && files.containsKey(path)) return null;
    if (quota case final quota? when usedBytes + bytes.length > quota) {
      throw const StorageFullException();
    }

    final isHead = path.startsWith("heads/");
    if (isHead) await onHeadPut();
    final etag = store(path, bytes);
    if (isHead) await onHeadPut();
    if (isHead && loseNextHeadAnswer) {
      loseNextHeadAnswer = false;
      throw const TemporaryException();
    }
    return etag;
  }

  @override
  Future<void> delete(String path) async {
    _requests.add("delete $path");
    _checkOnline();
    files.remove(path);
  }

  @override
  Future<void> writeBlobPart(BlobPart part, Uint8List bytes) async {
    await super.writeBlobPart(part, bytes);
    await onBlobPut(part);
  }

  @override
  Future<Uint8List?> readBlobPart(BlobPart part) async {
    await onBlobGet();
    return super.readBlobPart(part);
  }

  @override
  Future<Set<BlobPart>> listBlobParts() async {
    final parts = await super.listBlobParts();
    await onBlobsListed();
    return parts;
  }

  void _checkOnline() {
    if (offline) throw const TemporaryException("offline");
  }

  @override
  Future<void> close() async => closed = true;
}
