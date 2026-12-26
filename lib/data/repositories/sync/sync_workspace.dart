/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:drift/drift.dart';
import 'package:sheetopia/data/repositories/sync/stored_rows.dart';
import 'package:sheetopia/data/repositories/sync/sync_registry.dart';
import 'package:sheetopia/data/services/database/database.dart';

/// Connects the database to a workspace and disconnects it. Has to run under
/// the sync lock and not next to a pass.
class SyncWorkspace {
  static const nothingPublished = SyncStateTableCompanion(
    files: Value([]),
    nextHead: Value(null),
    fullAt: Value(null),
    archive: Value([]),
    headEtag: Value(null),
    headAt: Value(null),
  );

  static const _uploadList = "blob_registry";

  final Database _db;
  final SyncRegistry _registry;
  final StoredRows _storedRows;
  final DateTime Function() _now;

  new({
    required this._db,
    required this._registry,
    required this._storedRows,
    required this._now,
  });

  Future<void> enter(String workspace) => _db.transaction(() async {
    await _forgetWorkspace();
    await _updateState(
      SyncStateTableCompanion(
        workspace: Value(workspace),
        device: Value(_db.newId()),
        joiningSince: Value(_now().millisecondsSinceEpoch),
      ),
    );
  });

  Future<void> leave() => _db.transaction(_forgetWorkspace);

  /// Leaves the workspace and empties the library without deleting anything on
  /// other devices.
  Future<void> leaveAndDeleteLibrary() => _db.transaction(() async {
    await _forgetWorkspace();
    await _db.batch((batch) {
      for (final table in _registry.tables.reversed) {
        batch.customStatement('DELETE FROM "${table.name}"', const [], [
          TableUpdate(table.name),
        ]);
      }
    });
    // TODO clear other relevant tables
    await _db.delete(_db.syncRowsTable).go();
    await _db.delete(_db.localBlobsTable).go();
    await _db.delete(_db.syncDirtyTable).go();
  });

  Future<void> _forgetWorkspace() async {
    await _storedRows.capture();

    await _db.managers.blobRegistryTable.delete();
    await _db.managers.syncRowsTable
        .filter((f) => f.tbl.equals(_uploadList))
        .delete();
    await _db.managers.syncDirtyTable
        .filter((f) => f.tbl.equals(_uploadList))
        .delete();

    await _db.managers.syncPeersTable.delete();
    await _db
        .update(_db.localBlobsTable)
        .write(
          const LocalBlobsTableCompanion(
            upload: Value(null),
            partsDone: Value(0),
            failedSince: Value(null),
          ),
        );
    await _updateState(
      nothingPublished.copyWith(
        workspace: const Value(null),
        device: const Value(null),
        joiningSince: const Value(null),
      ),
    );
  }

  Future<void> _updateState(SyncStateTableCompanion values) =>
      _db.update(_db.syncStateTable).write(values);
}
