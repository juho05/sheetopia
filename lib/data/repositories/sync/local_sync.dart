/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:path/path.dart' as path;
import 'package:sheetopia/data/repositories/logger/log.dart';
import 'package:sheetopia/data/repositories/scores/scores_repository.dart';
import 'package:sheetopia/data/repositories/sync/local_files.dart';
import 'package:sheetopia/data/repositories/sync/stored_rows.dart';
import 'package:sheetopia/data/repositories/sync/unused_files.dart';
import 'package:sheetopia/data/services/database/database.dart';
import 'package:sheetopia/data/services/sync/models/stored_row.dart';
import 'package:sheetopia/data/services/sync/sync_lock.dart';

/// The part of sync that runs whether or not the device is signed in.
class LocalSync {
  static const defaultCaptureDelay = Duration(seconds: 1);

  final Database _db;
  final Duration _captureDelay;

  final StoredRows storedRows;
  final LocalFiles files;
  final SyncLock lock;

  StreamSubscription? _edits;
  Timer? _captureTimer;

  /// [directory] is the one with the database.
  new(this._db, Directory directory, {this._captureDelay = defaultCaptureDelay})
    : storedRows = StoredRows(
        _db,
        _db.syncRegistry,
        onWritten: {"scores": (rows) => updateLocalScoreColumns(_db, rows)},
      ),
      files = LocalFiles(_db, Directory(path.join(directory.path, "files"))),
      lock = SyncLock(path.join(directory.path, "sync.lock"));

  /// Has to run at every launch before the app writes anything.
  Future<void> start() async {
    await storedRows.start();
    await files.start();
    _edits = _db
        .tableUpdates(
          TableUpdateQuery.allOf([
            for (final table in _db.syncRegistry.tables)
              TableUpdateQuery.onTableName(table.name),
          ]),
        )
        .listen((_) => _captureTimer ??= Timer(_captureDelay, _capture));
  }

  Future<void> _capture() async {
    _captureTimer = null;
    try {
      await storedRows.capture();
    } catch (e, st) {
      Log.error("Failed to capture the latest edits", e: e, st: st);
    }
  }

  /// Deletes local files that were not used for a while. Only for devices that
  /// are signed out. The others do this after a sync.
  Future<void> deleteUnusedFiles() async {
    final unusedFiles = UnusedFiles(
      db: _db,
      storedRows: storedRows,
      localFiles: files,
    );
    try {
      await lock.tryRun(unusedFiles.deleteExpiredLocalFiles);
    } catch (e, st) {
      Log.error("Failed to delete unused files", e: e, st: st);
    }
  }

  Future<void> dispose() async {
    _captureTimer?.cancel();
    await _edits?.cancel();
  }
}

/// Sets the columns of scores that do not sync but follow from ones that do.
Future<void> updateLocalScoreColumns(
  Database db,
  Map<String, StoredRow> rows,
) async {
  final scores = await (db.select(
    db.scoresTable,
  )..where((t) => t.id.isIn(rows.keys))).get();
  await db.batch((batch) {
    for (final score in scores) {
      final fileTime = rows[score.id]!.cells["file"]?.time;
      batch.update(
        db.scoresTable,
        ScoresTableCompanion(
          searchText: Value(
            ScoresRepository.generateSearchText([
              score.title,
              score.composer,
              score.arranger,
              score.partOf,
            ]),
          ),
          fileChangedAt: fileTime == null
              ? const Value.absent()
              : Value(
                  DateTime.fromMillisecondsSinceEpoch(fileTime, isUtc: true),
                ),
        ),
        where: (t) => t.id.equals(score.id),
      );
    }
  });
}
