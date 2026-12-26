/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:sqlite3/sqlite3.dart';

class SyncLock {
  static const _retryAfter = Duration(milliseconds: 250);

  final String _path;

  late final Database _connection = _open();

  int _running = 0;

  /// [_path] is a file next to the database, e.g. `sync.lock`.
  new(this._path);

  Future<bool> tryRun(Future<void> Function() work) async {
    if (!_acquire()) return false;
    try {
      await work();
    } finally {
      _release();
    }
    return true;
  }

  Future<void> run(Future<void> Function() work) async {
    while (!await tryRun(work)) {
      await Future<void>.delayed(_retryAfter);
    }
  }

  Database _open() {
    final connection = sqlite3.open(_path);
    connection.execute("PRAGMA busy_timeout = 0");
    return connection;
  }

  bool _acquire() {
    if (_running == 0) {
      try {
        _connection.execute("BEGIN EXCLUSIVE");
      } on SqliteException catch (e) {
        if (e.resultCode == SqlError.SQLITE_BUSY) return false;
        rethrow;
      }
    }
    _running++;
    return true;
  }

  void _release() {
    _running--;
    if (_running == 0) _connection.execute("ROLLBACK");
  }
}
