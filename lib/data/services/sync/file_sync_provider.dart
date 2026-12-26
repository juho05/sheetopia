/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:convert';
import 'dart:typed_data';

import 'package:sheetopia/data/services/database/database.dart';
import 'package:sheetopia/data/services/sync/models/device_head.dart';
import 'package:sheetopia/data/services/sync/models/head_result.dart';
import 'package:sheetopia/data/services/sync/models/sync_file_content.dart';
import 'package:sheetopia/data/services/sync/sync_codec.dart';
import 'package:sheetopia/data/services/sync/sync_exception.dart';
import 'package:sheetopia/data/services/sync/sync_provider.dart';
import 'package:sheetopia/utils/hash_file.dart';

typedef RemoteFile = ({Uint8List bytes, String etag});

/// A [SyncProvider] for every backend that can store files.
///
/// Paths are relative to the workspace and use / as a separator.
/// It is assumed that the backend accepts files of <=10 MB.
abstract class FileSyncProvider extends SyncProvider {
  static const workspacePath = "workspace.json";

  static const _headsDir = "heads/";
  static const _blobsDir = "blobs/";

  static final _headPattern = RegExp(r"^heads/([\w-]+)\.json$");

  static final _partPattern = RegExp(
    r"^blobs/[0-9a-f]{2}/([0-9a-f]{64})\.([\w-]+)\.(\d+)$",
  );

  /// A single part of a path that does not start with a dot
  static final _name = RegExp(r"^[^./\\][^/\\]*$");

  static bool _isValid(BlobPart part) =>
      isFileHash(part.hash) && _name.hasMatch(part.uploadId);

  static String headPath(String device) => "$_headsDir$device.json";

  static String deviceDir(String device) => "devices/$device/";

  static String filePath(String device, String name) =>
      "${deviceDir(device)}$name.gz";

  static String partPath(BlobPart part) =>
      "$_blobsDir${part.hash.substring(0, 2)}/"
      "${part.hash}.${part.uploadId}.${part.index}";

  /// Returns all path->etag recursively in dir.
  Future<Map<String, String>> list(String dir);

  /// Returns null if the file is missing. The etag may be older than the
  /// content but never newer.
  Future<RemoteFile?> get(String path, {bool skipCache = false});

  /// Writes a file and the directories it needs. Returns its etag if the backend
  /// tells it.
  ///
  /// With [onlyIfAbsent] a file that is already there stays without an error.
  /// Only as good as the backend can do it.
  Future<String?> put(
    String path,
    Uint8List bytes, {
    bool onlyIfAbsent = false,
  });

  /// Deleting a missing file is a no-op.
  Future<void> delete(String path);

  @override
  Future<String?> readWorkspaceId() async {
    final file = await get(workspacePath, skipCache: true);
    if (file == null) return null;
    try {
      final json = jsonDecode(utf8.decode(file.bytes)) as Map<String, Object?>;
      return json['workspaceId'] as String;
    } catch (_) {
      throw const TemporaryException("$workspacePath is damaged");
    }
  }

  @override
  Future<String> createWorkspace() async {
    await put(
      workspacePath,
      utf8.encode(jsonEncode({'workspaceId': Database.uuid.v4()})),
      onlyIfAbsent: true,
    );
    // another device may have been faster
    final id = await readWorkspaceId();
    if (id == null) {
      throw const TemporaryException("$workspacePath is not there yet");
    }
    return id;
  }

  @override
  Future<Map<String, String>> listHeads() async {
    final heads = (await list(_headsDir)).entries;
    return {
      for (final MapEntry(key: path, value: etag) in heads)
        if (_headPattern.firstMatch(path) case final match?) match[1]!: etag,
    };
  }

  @override
  Future<HeadResult> readHead(String device, {bool skipCache = false}) async {
    final file = await get(headPath(device), skipCache: skipCache);
    if (file == null) return const HeadMissing();
    final head = decodeHead(file.bytes);
    return head == null
        ? HeadDamaged(etag: file.etag)
        : HeadRead(head: head, etag: file.etag);
  }

  @override
  Future<SyncFileContent?> readFile(String device, String name) async {
    if (!_name.hasMatch(name)) return null;
    final file = await get(filePath(device, name));
    return file == null ? null : await decodeRows(file.bytes);
  }

  @override
  Future<String?> publish(DeviceHead head, List<SyncFilePublish> files) async {
    final attempted = <String>[];
    try {
      for (final file in files) {
        final bytes = await encodeRows(
          file.rows,
          format: head.format,
          device: head.device,
        );
        attempted.add(file.name);
        await put(filePath(head.device, file.name), bytes);
      }
      return await put(headPath(head.device), encodeHead(head));
    } on StorageFullException {
      try {
        await deleteFiles(head.device, attempted);
      } on SyncException {
        // the next launch deletes what is left
      }
      rethrow;
    }
  }

  @override
  Future<Set<String>> listFiles(String device) async {
    const ext = ".gz";
    final dir = deviceDir(device);
    final paths = (await list(dir)).keys;
    return {
      for (final path in paths)
        if (path.endsWith(ext))
          path.substring(dir.length, path.length - ext.length),
    };
  }

  @override
  Future<void> deleteFiles(String device, Iterable<String> names) async {
    for (final name in names) {
      await delete(filePath(device, name));
    }
  }

  @override
  Future<void> deleteHead(String device) => delete(headPath(device));

  @override
  Future<void> writeBlobPart(BlobPart part, Uint8List bytes) =>
      put(partPath(part), bytes);

  @override
  Future<Uint8List?> readBlobPart(BlobPart part) async =>
      _isValid(part) ? (await get(partPath(part)))?.bytes : null;

  @override
  Future<void> deleteBlobParts(Iterable<BlobPart> parts) async {
    for (final part in parts.where(_isValid)) {
      await delete(partPath(part));
    }
  }

  @override
  Future<Set<BlobPart>> listBlobParts() async {
    final parts = <BlobPart>{};
    final paths = (await list(_blobsDir)).keys;
    for (final path in paths) {
      final match = _partPattern.firstMatch(path);
      if (match == null) continue;
      final part = (
        hash: match[1]!,
        uploadId: match[2]!,
        index: int.parse(match[3]!),
      );
      // e.g. in the wrong folder
      if (partPath(part) == path) parts.add(part);
    }
    return parts;
  }
}
