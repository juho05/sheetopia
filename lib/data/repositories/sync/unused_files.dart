/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:drift/drift.dart';
import 'package:sheetopia/data/repositories/sync/local_files.dart';
import 'package:sheetopia/data/repositories/sync/stored_rows.dart';
import 'package:sheetopia/data/services/database/database.dart';

class UnusedFiles {
  static const _keepFor = Duration(days: 3);

  static const _usedQuery =
      "SELECT f.value FROM _sync_rows AS s, json_each(s.files) AS f "
      "WHERE s.files IS NOT NULL";

  final Database _db;
  final StoredRows _storedRows;
  final LocalFiles _localFiles;
  final DateTime Function() _now;

  new({
    required this._db,
    required this._storedRows,
    required this._localFiles,
    this._now = DateTime.now,
  });

  /// Takes expired files off the upload list and returns the removed entries. Their
  /// parts should only be deleted once that is published.
  Future<List<BlobRegistryTableData>> unlistExpired() =>
      _db.transaction(() async {
        final expired = await _markUnused();
        return (_db.delete(_db.blobRegistryTable)..where(
              (t) => t.hash.isInQuery(
                _db.selectOnly(_db.localBlobsTable)
                  ..addColumns([_db.localBlobsTable.hash])
                  ..where(expired),
              ),
            ))
            .goAndReturn();
      });

  Future<void> deleteExpiredLocalFiles() => _db.transaction(() async {
    final expired = await _markUnused();
    final blobs = await (_db.select(
      _db.localBlobsTable,
    )..where((_) => expired)).get();
    for (final blob in blobs) {
      await _localFiles.delete(blob.hash);
    }
  });

  /// Stores since when every listed or local file is unused. Returns the
  /// condition for those in local_blobs that have been for long enough.
  Future<Expression<bool>> _markUnused() async {
    await _storedRows.capture();
    final now = _now().millisecondsSinceEpoch;
    await _db.customUpdate(
      "UPDATE local_blobs SET unused_since = NULL "
      "WHERE unused_since IS NOT NULL AND hash IN ($_usedQuery)",
      updates: {_db.localBlobsTable},
    );
    await _db.customUpdate(
      "INSERT INTO local_blobs(hash, unused_since) SELECT hash, ?1 FROM "
      "(SELECT hash FROM local_blobs UNION SELECT hash FROM blob_registry) "
      "WHERE hash NOT IN ($_usedQuery) "
      "ON CONFLICT DO UPDATE SET unused_since = ?1 "
      "WHERE unused_since IS NULL OR unused_since > ?1",
      variables: [Variable.withInt(now)],
      updates: {_db.localBlobsTable},
    );
    return _db.localBlobsTable.unusedSince.isSmallerThanValue(
      now - _keepFor.inMilliseconds,
    );
  }
}
