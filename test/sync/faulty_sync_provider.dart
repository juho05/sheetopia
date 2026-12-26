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

import 'package:collection/collection.dart';
import 'package:sheetopia/data/services/sync/file_sync_provider.dart';
import 'package:sheetopia/data/services/sync/models/stored_row.dart';
import 'package:sheetopia/data/services/sync/sync_codec.dart';
import 'package:sheetopia/data/services/sync/sync_exception.dart';

import 'memory_sync_provider.dart';

/// A backend that lists late, serves old or half-written files for a while,
/// runs full and loses requests, answers and uploads.
class FaultySyncProvider extends MemorySyncProvider {
  /// How long a new file can be late.
  static const _late = 120 * 1000;

  final int maxFileBytes;
  final Map<String, int> _stats;
  final Random _random;
  final int Function() _now;

  /// Turned off for the calm end of a history.
  bool faults = true;
  bool full = false;

  /// Runs before every request, never inside a transaction.
  Future<void> Function() onStep = () async {};

  int requests = 0;

  /// The merge of everything a head has ever listed.
  final Map<(String, String), StoredRow> published = {};

  /// What a head was before it was last written.
  final Map<String, RemoteFile> _oldHeads = {};
  final Map<String, int> _writtenAt = {};

  new(this._random, this._now, this._stats, {required this.maxFileBytes});

  bool _isLate(String path, double probability) {
    final writtenAt = _writtenAt[path];
    return faults &&
        writtenAt != null &&
        _now() - writtenAt < _late &&
        _random.nextDouble() < probability;
  }

  void _maybeFail(double probability) {
    if (faults && _random.nextDouble() < probability) {
      throw const TemporaryException();
    }
  }

  Future<void> _request() async {
    await onStep();
    requests++;
    _maybeFail(0.01);
  }

  static bool _isHead(String path) => path.startsWith("heads/");

  static bool _isBlob(String path) => path.startsWith("blobs/");

  static bool _isRowFile(String path) => path.startsWith("devices/");

  /// The backend loses a part of an upload for good.
  bool loseBlobPart() {
    final paths = blobPaths.toList()..sort();
    if (paths.isEmpty) return false;
    files.remove(paths[_random.nextInt(paths.length)]);
    return true;
  }

  /// [device] stopped in the middle of writing its head. Everything in its
  /// folder still counts.
  Future<bool> damageHead(String? device) async {
    if (device == null) return false;
    final path = FileSyncProvider.headPath(device);
    if (!files.containsKey(path)) return false;
    truncate(path, 9);
    _writtenAt[path] = _now();
    await _addPublished(device, [
      for (final path in files.keys)
        if (path.startsWith(FileSyncProvider.deviceDir(device)))
          path.split("/").last.split(".").first,
    ]);
    return true;
  }

  /// The user deleted the folder and set sync up again.
  void replaceWorkspace(String id) {
    files.clear();
    published.clear();
    _oldHeads.clear();
    _writtenAt.clear();
    workspace = id;
  }

  @override
  Future<Map<String, String>> list(String dir) async {
    await _request();
    final listed = await super.list(dir);
    for (final path in [...listed.keys]) {
      if (!_isHead(path) || !_isLate(path, 0.35)) continue;
      listed.remove(path);
      if (_oldHeads[path] case final old? when _random.nextDouble() < 0.7) {
        listed[path] = old.etag;
      }
    }
    return listed;
  }

  @override
  Future<RemoteFile?> get(String path, {bool skipCache = false}) async {
    await _request();
    var file = await super.get(path);
    if (skipCache) return file;

    if (_isHead(path)) {
      if (_isLate(path, 0.35)) file = _oldHeads[path];
    } else if (_isLate(path, 0.2)) {
      file = null;
    }
    if (file == null || !_isLate(path, 0.1)) return file;

    final kind = _isHead(path) ? "heads" : "files";
    _stats.update("truncated $kind", (n) => n + 1, ifAbsent: () => 1);
    final length = _random.nextInt(file.bytes.length);
    return (bytes: file.bytes.sublist(0, length), etag: file.etag);
  }

  @override
  Future<String?> put(
    String path,
    Uint8List bytes, {
    bool onlyIfAbsent = false,
  }) async {
    await _request();
    // sometimes only after a few files were accepted
    if (full && _random.nextDouble() < 0.7) throw const StorageFullException();

    if (_isRowFile(path)) _checkRowFile(path, bytes);
    if (_isBlob(path)) {
      final old = files[path];
      if (old != null && !const ListEquality<int>().equals(old.bytes, bytes)) {
        throw StateError("$path is written with another content");
      }
      _stats.update("parts uploaded", (n) => n + 1, ifAbsent: () => 1);
    }
    if (_isHead(path)) {
      if (files[path] case final old?) _oldHeads[path] = old;
    }
    final etag = await super.put(path, bytes, onlyIfAbsent: onlyIfAbsent);
    _writtenAt[path] = _now();
    if (_isHead(path)) {
      final head = decodeHead(bytes)!;
      await _addPublished(head.device, head.files.map((f) => f.name));
    }

    // it has arrived, but the answer is lost
    _maybeFail(_isHead(path) ? 0.03 : 0.01);
    return _random.nextDouble() < 0.2 ? null : etag;
  }

  void _checkRowFile(String path, Uint8List bytes) {
    if (files.containsKey(path)) throw StateError("$path is written twice");
    final lines = utf8.decode(gzip.decode(bytes)).split("\n").skip(1);
    var rowBytes = 0;
    for (final line in lines) {
      rowBytes += utf8.encode(line).length + 1;
    }
    if (lines.length > 1 && rowBytes > maxFileBytes) {
      throw StateError("$path has $rowBytes bytes");
    }
  }

  Future<void> _addPublished(String device, Iterable<String> names) async {
    for (final name in names) {
      final stored = files[FileSyncProvider.filePath(device, name)];
      if (stored == null) continue;
      for (final row in (await decodeRows(stored.bytes))!.rows) {
        published.update(
          (row.table, row.key),
          (other) => StoredRow.merge(other, row.state),
          ifAbsent: () => row.state,
        );
      }
    }
  }

  @override
  Future<void> delete(String path) async {
    await _request();
    await super.delete(path);
  }
}
