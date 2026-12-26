/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:convert';

import 'package:sheetopia/data/repositories/sync/stored_rows.dart';
import 'package:sheetopia/data/repositories/sync/sync_repository.dart';
import 'package:sheetopia/data/repositories/sync/unused_files.dart';
import 'package:sheetopia/data/services/database/database.dart';
import 'package:sheetopia/data/services/sync/models/blob_upload.dart';
import 'package:sheetopia/data/services/sync/sync_exception.dart';
import 'package:sheetopia/data/services/sync/sync_provider.dart';

enum _Job {
  cleanUp("sync.cleaned_up_at", Duration(days: 1)),
  checkUploads("sync.uploads_checked_at", Duration(days: 30)),
  retireDevices("sync.devices_retired_at", Duration(days: 30));

  /// key_value key of when it last ran (unix millis)
  final String key;
  final Duration interval;

  const new(this.key, this.interval);
}

class Housekeeping {
  static const _retryAfter = Duration(hours: 1);

  static const _keepHiddenRows = Duration(days: 30);

  static const _keepUnlistedUploads = Duration(days: 30);

  final SyncProvider _provider;
  final Database _db;
  final StoredRows _storedRows;
  final UnusedFiles _unusedFiles;
  final SyncRepository _repository;
  final DateTime Function() _now;

  DateTime? _lastRun;

  new({
    required this._provider,
    required this._db,
    required this._storedRows,
    required this._unusedFiles,
    required this._repository,
    this._now = DateTime.now,
  });

  Future<bool> run() => _repository.runAlone(() async {
    final due = {
      for (final job in _Job.values)
        if (await _isDue(job)) job,
    };
    if (due.isEmpty || _isWithin(_lastRun, _retryAfter)) return;
    _lastRun = _now();

    var complete = await _repository.pass(ignoreFull: true);

    if (complete && due.contains(_Job.cleanUp)) {
      complete = await _cleanUp();
      await _markDone(_Job.cleanUp);
    }
    if (complete && due.contains(_Job.checkUploads)) {
      await _checkUploads();
      await _markDone(_Job.checkUploads);
    }
    if (due.contains(_Job.retireDevices)) {
      try {
        await _repository.retireSilentDevices();
        await _markDone(_Job.retireDevices);
      } on StorageFullException {
        // tried again later
      }
    }
  });

  /// Returns whether the last pass was still complete.
  Future<bool> _cleanUp() async {
    await _storedRows.deleteHiddenRows(
      before: _now().subtract(_keepHiddenRows),
    );

    var complete = true;
    final unlisted = await _unusedFiles.unlistExpired();
    if (unlisted.isNotEmpty) {
      complete = await _repository.pass(ignoreFull: true);
      for (final entry in unlisted) {
        final upload = BlobUpload.tryParseAny(entry.upload);
        if (upload == null) continue;
        await _provider.deleteBlobParts(upload.partsOf(entry.hash));
      }
    }
    await _unusedFiles.deleteExpiredLocalFiles();
    return complete;
  }

  /// Compares the upload list with what is on the backend.
  Future<void> _checkUploads() async {
    // An upload that finishes during the listing may be missing in it.
    final before = await _listed();
    final existing = await _provider.listBlobParts();

    await _db.transaction(() async {
      for (final MapEntry(key: hash, value: entry)
          in (await _listed()).entries) {
        final upload = BlobUpload.tryParseAny(entry);
        if (upload == null ||
            entry != before[hash] ||
            existing.containsAll(upload.partsOf(hash))) {
          continue;
        }
        // a device that holds the file uploads it again
        await _db.managers.blobRegistryTable
            .filter((f) => f.hash.equals(hash))
            .delete();
      }
    });

    final listed = {
      for (final MapEntry(key: hash, value: entry) in (await _listed()).entries)
        (hash, entry.split(".").first),
    };
    final leftOver = existing.where((part) {
      final startedAt = BlobUpload.startOf(part.uploadId);
      return startedAt != null &&
          _now().difference(startedAt) > _keepUnlistedUploads &&
          !listed.contains((part.hash, part.uploadId));
    });
    await _provider.deleteBlobParts(leftOver.toList());
  }

  /// hash -> upload
  Future<Map<String, String>> _listed() async => {
    for (final row in await _db.select(_db.blobRegistryTable).get())
      row.hash: row.upload,
  };

  Future<bool> _isDue(_Job job) async {
    final entry = await _db.managers.keyValueTable
        .filter((f) => f.key.equals(job.key))
        .getSingleOrNull();
    if (entry == null) return true;
    final last = DateTime.fromMillisecondsSinceEpoch(
      jsonDecode(entry.value) as int,
    );
    return !_isWithin(last, job.interval);
  }

  Future<void> _markDone(_Job job) => _db
      .into(_db.keyValueTable)
      .insertOnConflictUpdate(
        KeyValueTableCompanion.insert(
          key: job.key,
          value: jsonEncode(_now().millisecondsSinceEpoch),
        ),
      );

  /// A time in the future is from a clock that was corrected and does not count.
  bool _isWithin(DateTime? since, Duration duration) {
    if (since == null) return false;
    final age = _now().difference(since);
    return !age.isNegative && age < duration;
  }
}
