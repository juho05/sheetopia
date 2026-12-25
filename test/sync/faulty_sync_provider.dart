/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:convert';
import 'dart:math';

import 'package:collection/collection.dart';
import 'package:sheetopia/data/services/sync/models/device_head.dart';
import 'package:sheetopia/data/services/sync/models/head_result.dart';
import 'package:sheetopia/data/services/sync/models/stored_row.dart';
import 'package:sheetopia/data/services/sync/models/sync_file_content.dart';
import 'package:sheetopia/data/services/sync/sync_exception.dart';

import 'memory_sync_provider.dart';

/// A backend that lists late, serves old or half-written files for a while,
/// runs full and loses requests and answers.
class FaultySyncProvider extends MemorySyncProvider {
  /// How long a new file can be late.
  static const _late = 120 * 1000;

  final int maxFileBytes;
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

  final Map<String, HeadResult> _oldHeads = {};
  final Map<String, int> _headsWrittenAt = {};
  final Map<(String, String), int> _filesWrittenAt = {};

  new(this._random, this._now, {required this.maxFileBytes});

  bool _isLate(int? writtenAt, double probability) =>
      faults &&
      writtenAt != null &&
      _now() - writtenAt < _late &&
      _random.nextDouble() < probability;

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

  /// The user deleted the folder and set sync up again.
  void replaceWorkspace(String id) {
    workspace = id;
    listing.clear();
    heads.clear();
    files.clear();
    published.clear();
    _oldHeads.clear();
    _headsWrittenAt.clear();
    _filesWrittenAt.clear();
  }

  @override
  Future<String?> readWorkspaceId() async {
    await _request();
    return super.readWorkspaceId();
  }

  @override
  Future<Map<String, String>> listHeads() async {
    await _request();
    final listed = await super.listHeads();
    for (final device in heads.keys) {
      if (!_isLate(_headsWrittenAt[device], 0.35)) continue;
      listed.remove(device);
      if (_oldHeads[device] case HeadRead(:final etag)
          when _random.nextDouble() < 0.7) {
        listed[device] = etag;
      }
    }
    return listed;
  }

  @override
  Future<HeadResult> readHead(String device, {bool skipCache = false}) async {
    await _request();
    var head = await super.readHead(device);
    if (skipCache) return head;

    final writtenAt = _headsWrittenAt[device];
    if (_isLate(writtenAt, 0.35)) {
      head = _oldHeads[device] ?? const HeadMissing();
    }
    return switch (head) {
      HeadRead(:final etag) when _isLate(writtenAt, 0.1) => HeadDamaged(
        etag: etag,
      ),
      _ => head,
    };
  }

  @override
  Future<SyncFileContent?> readFile(String device, String name) async {
    await _request();
    if (_isLate(_filesWrittenAt[(device, name)], 0.3)) return null;
    return super.readFile(device, name);
  }

  @override
  Future<String?> publish(DeviceHead head, List<SyncFilePublish> files) async {
    await _request();
    final device = head.device;
    final names = [for (final file in files) file.name];

    Future<void> checkSpace() async {
      if (!full) return;
      await super.deleteFiles(device, names);
      throw const StorageFullException();
    }

    for (final file in files) {
      if (this.files[device]?.containsKey(file.name) ?? false) {
        throw StateError("${file.name} is written twice");
      }
      final bytes = [
        for (final row in file.rows) utf8.encode(row.toJson()).length + 1,
      ].sum;
      if (file.rows.length > 1 && bytes > maxFileBytes) {
        throw StateError("${file.name} has $bytes bytes");
      }
      await checkSpace();
      putFile(device, file);
      _filesWrittenAt[(device, file.name)] = _now();
      await onStep();
      _maybeFail(0.01);
    }
    await checkSpace();

    if (heads[device] case final old?) _oldHeads[device] = old;
    final etag = putHead(head);
    _headsWrittenAt[device] = _now();
    for (final file in head.files) {
      for (final row in this.files[device]?[file.name] ?? const []) {
        published.update(
          (row.table, row.key),
          (other) => StoredRow.merge(other, row.state),
          ifAbsent: () => row.state,
        );
      }
    }

    _maybeFail(0.03); // the head has arrived, but the answer is lost
    return _random.nextDouble() < 0.2 ? null : etag;
  }

  @override
  Future<Set<String>> listFiles(String device) async {
    await _request();
    return super.listFiles(device);
  }

  @override
  Future<void> deleteFiles(String device, Iterable<String> names) async {
    await _request();
    return super.deleteFiles(device, names);
  }
}
