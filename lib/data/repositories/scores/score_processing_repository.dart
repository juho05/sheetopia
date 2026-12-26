/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';

import 'package:drift/drift.dart';
import 'package:sheetopia/data/repositories/logger/log.dart';
import 'package:sheetopia/data/repositories/scores/scores_repository.dart';
import 'package:sheetopia/data/repositories/sync/local_files.dart';
import 'package:sheetopia/data/services/database/database.dart';
import 'package:sheetopia/data/services/database/scores_table.dart';
import 'package:sheetopia/data/services/score_processing/score_processing_service.dart';

class ScoreProcessingRepository {
  final Database _db;
  final ScoresRepository _scoresRepo;
  final ScoreProcessingService _service;

  late final StreamSubscription _unprocessed;

  // references of the files that failed in this session
  final Set<String> _failed = {};

  Future<void>? _run;
  bool _rerun = false;
  bool _disposed = false;

  ScoreProcessingRepository({
    required this._db,
    required this._scoresRepo,
    required this._service,
  }) {
    _unprocessed = _unprocessedFiles().watchSingleOrNull().listen(
      (file) {
        if (file != null) process();
      },
      onError: (Object e, StackTrace st) =>
          Log.error("Failed to look for unprocessed scores", e: e, st: st),
    );
  }

  void dispose() {
    _disposed = true;
    _unprocessed.cancel();
    _service.stop();
  }

  /// Completes once no outdated score is left.
  Future<void> process() {
    if (_disposed) return Future.value();
    final run = _run;
    if (run != null) {
      _rerun = true;
      return run;
    }
    return _run = _processAll();
  }

  Future<void> _processAll() async {
    try {
      do {
        _rerun = false;
        while (!_disposed) {
          final next = await _unprocessedFiles(except: _failed)
              .getSingleOrNull();
          if (next == null) break;
          await _processFile(next);
        }
      } while (_rerun && !_disposed);
    } catch (e, st) {
      Log.error("Score processing failed", e: e, st: st);
    } finally {
      _service.stop();
      _run = null;
    }
  }

  /// The file to process next, if any.
  Selectable<String> _unprocessedFiles({Set<String> except = const {}}) {
    final s = _db.scoresTable;
    final blobs = _db.localBlobsTable;
    final q = _db.selectOnly(s)
      ..addColumns([s.file])
      ..where(
        s.file.like("%${fileTypeExtension(FileType.pdf)}") &
            s.file
                .substr(1, LocalFiles.hashLength)
                .isInQuery(
                  _db.selectOnly(blobs)
                    ..addColumns([blobs.hash])
                    ..where(blobs.held),
                ) &
            (s.processingVersion.isNull() |
                s.processingVersion.isSmallerThanValue(
                  currentProcessingVersion,
                )),
      )
      ..orderBy([OrderingTerm.desc(s.recentTime), OrderingTerm.asc(s.id)])
      ..limit(1);
    if (except.isNotEmpty) q.where(s.file.isNotIn(except));
    return q.map((row) => row.read(s.file)!);
  }

  Future<void> _processFile(String reference) async {
    final stopwatch = Stopwatch()..start();
    final ScoreProcessingResult result;
    try {
      final files = await _scoresRepo.filesOf([reference]);
      result = await _service.processPdf(files[reference]!.path);
    } catch (e, st) {
      if (_disposed) return;
      Log.error("Failed to process $reference", e: e, st: st);
      _failed.add(reference);
      return;
    }

    final saved =
        await (_db.update(
          _db.scoresTable,
        )..where((t) => t.file.equals(reference))).write(
          ScoresTableCompanion(
            processingVersion: const Value(currentProcessingVersion),
            backgroundColor: Value(result.backgroundColor),
            marginLeft: Value(result.margins?.left),
            marginTop: Value(result.margins?.top),
            marginRight: Value(result.margins?.right),
            marginBottom: Value(result.margins?.bottom),
          ),
        );
    final color = result.backgroundColor?.toRadixString(16).padLeft(8, "0");
    Log.debug(
      "Processed $reference (${result.pageCount} pages, background "
      "${color ?? "none"}, margins ${result.margins ?? "none"}) in "
      "${stopwatch.elapsedMilliseconds} ms"
      "${saved > 0 ? "" : ", no longer used"}",
    );
  }
}
