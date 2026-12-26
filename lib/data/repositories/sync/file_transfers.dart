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
import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:sheetopia/data/repositories/sync/local_files.dart';
import 'package:sheetopia/data/repositories/sync/stored_rows.dart';
import 'package:sheetopia/data/services/database/database.dart';
import 'package:sheetopia/data/services/sync/models/blob_upload.dart';
import 'package:sheetopia/data/services/sync/sync_exception.dart';
import 'package:sheetopia/data/services/sync/sync_lock.dart';
import 'package:sheetopia/data/services/sync/sync_provider.dart';
import 'package:sheetopia/utils/hash_file.dart';
import 'package:uuid/data.dart';

typedef _Download = ({String hash, int size, String listed, BlobUpload upload});

class FileTransfers {
  static const defaultPartBytes = 10 * 1000 * 1000; // 10 MB

  static const _continueUploadFor = Duration(days: 7);

  static const _waitForFirstPass = Duration(days: 1);

  static const _giveUpDownloadAfter = Duration(days: 1);

  static const _minRetryDelay = Duration(minutes: 1);
  static const _maxRetryDelay = Duration(hours: 1);

  static const _keepFreeBytes = 200 * 1000 * 1000; // 200 MB

  static const _noUpload = LocalBlobsTableCompanion(
    upload: Value(null),
    partsDone: Value(0),
  );

  final SyncProvider _provider;
  final Database _db;
  final StoredRows _storedRows;
  final LocalFiles _localFiles;
  final SyncLock _lock;
  final DateTime Function() _now;
  final int _maxPartBytes;

  /// The free space on the volume of the files.
  final Future<int?> Function()? _freeBytes;

  final Map<String, ({DateTime at, Duration delay})> _failed = {};

  Future<bool>? _running;
  bool _runAgain = false;
  bool _closed = false;

  new({
    required this._provider,
    required this._db,
    required this._storedRows,
    required this._localFiles,
    required this._lock,
    this._now = DateTime.now,
    this._maxPartBytes = defaultPartBytes,
    this._freeBytes,
  });

  Future<bool> run() {
    _runAgain = true;
    return _running ??= _lock
        .tryRun(() async {
          while (_runAgain) {
            _runAgain = false;
            await _transferAll();
          }
        })
        .whenComplete(() => _running = null);
  }

  /// Stops between two parts. The provider has to be closed as well to end the
  /// requests that are running.
  Future<void> close() async {
    _closed = true;
    try {
      await _running;
    } catch (_) {
      // goes to the caller of run
    }
  }

  Future<void> _transferAll() async {
    if (_closed) return;
    await _storedRows.capture();
    final state = await _db.managers.syncStateTable.getSingle();
    if (state.device == null) return;

    var uploads = _mayUpload(state)
        ? await _dueUploads(state.device!)
        : <String>[];
    var downloads = await _dueDownloads();

    SyncException? problem;
    for (var i = 0; i < max(uploads.length, downloads.length); i++) {
      if (_closed) return;
      try {
        if (i < uploads.length) await _upload(uploads[i]);
      } on StorageFullException catch (e) {
        problem ??= e;
        uploads = const [];
      } on TooLargeException catch (e) {
        problem ??= e;
      }
      try {
        if (i < downloads.length) await _download(downloads[i]);
      } on DeviceFullException catch (e) {
        problem ??= e;
        downloads = const [];
      }
    }
    if (problem != null) throw problem;
  }

  /// Until the first complete pass it is not known what others have uploaded.
  bool _mayUpload(SyncStateTableData state) =>
      state.joiningSince == null ||
      !_isWithin(state.joiningSince!, _waitForFirstPass);

  /// Whether less than [duration] has passed since [since]. A time in the
  /// future is from a clock that was corrected and does not count.
  bool _isWithin(int since, Duration duration) {
    final age = _now().millisecondsSinceEpoch - since;
    return age >= 0 && age < duration.inMilliseconds;
  }

  Future<List<String>> _dueUploads(String device) async {
    final rows = await _db
        .customSelect(
          "SELECT DISTINCT f.value AS hash FROM _sync_rows AS s, "
          "json_each(s.files) AS f JOIN local_blobs AS b ON b.hash = f.value "
          "WHERE s.files IS NOT NULL AND b.held = 1 "
          "AND f.value NOT IN (SELECT hash FROM blob_registry)",
        )
        .get();
    return rows
        .map((r) => r.read<String>("hash"))
        .sortedBy(
          (hash) => sha256.convert(utf8.encode("$device$hash")).toString(),
        );
  }

  Future<List<_Download>> _dueDownloads() async {
    final rows = await _db
        .customSelect(
          "SELECT DISTINCT r.hash, r.size, r.upload FROM _sync_rows AS s, "
          "json_each(s.files) AS f JOIN blob_registry AS r ON r.hash = f.value "
          "LEFT JOIN local_blobs AS b ON b.hash = r.hash "
          "WHERE s.files IS NOT NULL AND coalesce(b.held, 0) = 0 ORDER BY r.hash",
        )
        .get();
    return [
      for (final row in rows)
        if (BlobUpload.tryParse(row.read("upload")) case final upload?)
          if (!_isWaiting(row.read("upload")))
            (
              hash: row.read("hash"),
              size: row.read("size"),
              listed: row.read("upload"),
              upload: upload,
            ),
    ];
  }

  bool _isWaiting(String listed) {
    final failed = _failed[listed];
    return failed != null &&
        _isWithin(failed.at.millisecondsSinceEpoch, failed.delay);
  }

  Future<void> _upload(String hash) async {
    final file = _localFiles.file(hash);
    final blob = await _blob(hash).getSingleOrNull();
    if (blob == null) return;
    final stat = await file.stat();
    if (stat.type != FileSystemEntityType.file || stat.size != blob.size) {
      await _localFiles.markMissing(hash);
      return;
    }

    var id = blob.upload;
    var done = blob.partsDone;
    final startedAt = id == null ? null : BlobUpload.startOf(id);
    if (id == null ||
        startedAt == null ||
        !_isWithin(startedAt.millisecondsSinceEpoch, _continueUploadFor)) {
      id = Database.uuid.v7(
        config: V7Options(_now().millisecondsSinceEpoch, null),
      );
      done = 0;
      await _updateBlob(
        hash,
        LocalBlobsTableCompanion(upload: Value(id), partsDone: Value(done)),
      );
    }
    final upload = BlobUpload(
      id: id,
      parts: max(1, (stat.size / _maxPartBytes).ceil()),
    );
    final parts = upload.partsOf(hash);

    while (done < parts.length) {
      if (_closed || !await _isUploadDue(hash, id)) break;
      final start = done * _maxPartBytes;
      final bytes = await _read(
        file,
        start,
        min(start + _maxPartBytes, stat.size),
      );
      try {
        await _provider.writeBlobPart(parts[done], bytes);
      } on StorageFullException {
        await _updateBlob(hash, _noUpload, upload: id);
        try {
          await _provider.deleteBlobParts(parts.take(done + 1));
        } on SyncException {
          // deleted by the monthly check
        }
        rethrow;
      }
      done++;
      await _updateBlob(
        hash,
        LocalBlobsTableCompanion(partsDone: Value(done)),
        upload: id,
      );
    }
    await _finishUpload(hash, stat.size, upload, done);
  }

  /// Whether to go on with the upload [id]. A pass can have changed that since
  /// the last part.
  Future<bool> _isUploadDue(String hash, String id) => _db
      .customSelect(
        "SELECT EXISTS(SELECT 1 FROM _sync_rows AS s, json_each(s.files) AS f "
        "WHERE s.files IS NOT NULL AND f.value = ?1) "
        "AND NOT EXISTS(SELECT 1 FROM blob_registry WHERE hash = ?1) "
        "AND EXISTS(SELECT 1 FROM local_blobs WHERE hash = ?1 AND upload = ?2) "
        "AS due",
        variables: [Variable.withString(hash), Variable.withString(id)],
      )
      .map((row) => row.read<bool>("due"))
      .getSingle();

  Future<void> _finishUpload(
    String hash,
    int size,
    BlobUpload upload,
    int done,
  ) async {
    final otherUploadListed = await _db.transaction(() async {
      final blob = await _blob(hash).getSingleOrNull();
      if (blob?.upload != upload.id) return false;

      final listed = await _listed(hash).getSingleOrNull();
      if (listed == null) {
        if (done < upload.parts) return false;
        await _db
            .into(_db.blobRegistryTable)
            .insert(
              BlobRegistryTableCompanion.insert(
                hash: hash,
                size: size,
                upload: upload.toString(),
              ),
            );
      }
      await _updateBlob(hash, _noUpload);
      return listed != null && listed.upload.split(".").first != upload.id;
    });
    if (otherUploadListed) {
      await _provider.deleteBlobParts(upload.partsOf(hash).take(done));
    }
  }

  Future<void> _download(_Download download) async {
    final (:hash, :size, :listed, :upload) = download;
    final free = await _freeBytes?.call();
    if (free != null && free - size < _keepFreeBytes) {
      throw DeviceFullException(size);
    }

    final temporary = _localFiles.newTempFile();
    try {
      final complete = await _readParts(upload.partsOf(hash), temporary);
      final digest = complete ? await hashFile(temporary.path) : null;
      if (digest?.hash == hash) {
        await _db.transaction(
          () => _localFiles.keep(temporary, hash, digest!.size),
        );
        _failed.remove(listed);
      } else {
        await _markDownloadFailed(hash, listed);
      }
    } on FileSystemException catch (e) {
      const deviceFullCodes = {28, 39, 112}; // ENOSPC and its Windows versions
      if (!deviceFullCodes.contains(e.osError?.errorCode)) rethrow;
      throw DeviceFullException(size);
    } finally {
      if (await temporary.exists()) await temporary.delete();
    }
  }

  /// Returns false if a part is missing.
  Future<bool> _readParts(List<BlobPart> parts, File target) async {
    final output = await target.open(mode: FileMode.writeOnly);
    try {
      for (final part in parts) {
        final bytes = await _provider.readBlobPart(part);
        if (bytes == null) return false;
        await output.writeFrom(bytes);
      }
      await output.flush();
    } finally {
      await output.close();
    }
    return true;
  }

  /// If the file still cannot be downloaded after a day the list is wrong. A
  /// device that holds the file uploads it again once it is no longer listed.
  Future<void> _markDownloadFailed(String hash, String listed) async {
    final now = _now();
    final since = await _db.transaction(() async {
      final since =
          (await _blob(hash).getSingleOrNull())?.failedSince ??
          now.millisecondsSinceEpoch;
      final giveUp =
          now.millisecondsSinceEpoch - since >
          _giveUpDownloadAfter.inMilliseconds;
      if (giveUp) {
        await (_db.delete(
          _db.blobRegistryTable,
        )..where((t) => t.hash.equals(hash) & t.upload.equals(listed))).go();
      }
      final values = LocalBlobsTableCompanion(
        failedSince: Value(giveUp ? null : since),
      );
      await _db
          .into(_db.localBlobsTable)
          .insert(
            values.copyWith(hash: Value(hash)),
            onConflict: DoUpdate((_) => values),
          );
      return since;
    });

    final failingFor = now.millisecondsSinceEpoch - since;
    _failed[listed] = (
      at: now,
      delay: Duration(
        milliseconds: failingFor.clamp(
          _minRetryDelay.inMilliseconds,
          _maxRetryDelay.inMilliseconds,
        ),
      ),
    );
  }

  static Future<Uint8List> _read(File file, int start, int end) async {
    final bytes = BytesBuilder(copy: false);
    await file.openRead(start, end).forEach(bytes.add);
    return bytes.takeBytes();
  }

  Selectable<LocalBlobsTableData> _blob(String hash) =>
      _db.select(_db.localBlobsTable)..where((t) => t.hash.equals(hash));

  Selectable<BlobRegistryTableData> _listed(String hash) =>
      _db.select(_db.blobRegistryTable)..where((t) => t.hash.equals(hash));

  Future<void> _updateBlob(
    String hash,
    LocalBlobsTableCompanion values, {
    String? upload,
  }) =>
      (_db.update(_db.localBlobsTable)..where(
            (t) =>
                t.hash.equals(hash) &
                (upload == null
                    ? const Constant(true)
                    : t.upload.equals(upload)),
          ))
          .write(values);
}
