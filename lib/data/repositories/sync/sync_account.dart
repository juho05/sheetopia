/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:sheetopia/data/repositories/encrypted_storage/encrypted_storage.dart';
import 'package:sheetopia/data/repositories/sync/file_transfers.dart';
import 'package:sheetopia/data/repositories/sync/housekeeping.dart';
import 'package:sheetopia/data/repositories/sync/local_files.dart';
import 'package:sheetopia/data/repositories/sync/stored_rows.dart';
import 'package:sheetopia/data/repositories/sync/sync_registry.dart';
import 'package:sheetopia/data/repositories/sync/sync_repository.dart';
import 'package:sheetopia/data/repositories/sync/sync_workspace.dart';
import 'package:sheetopia/data/repositories/sync/unused_files.dart';
import 'package:sheetopia/data/services/database/database.dart';
import 'package:sheetopia/data/services/sync/sync_exception.dart';
import 'package:sheetopia/data/services/sync/sync_lock.dart';
import 'package:sheetopia/data/services/sync/sync_provider.dart';

class SyncSession {
  final SyncRepository repository;
  final FileTransfers transfers;
  final Housekeeping housekeeping;
  final SyncProvider _provider;

  new _(this._provider, this.repository, this.transfers, this.housekeeping);

  Future<void> _close() async {
    final running = [repository.close(), transfers.close()];
    await _provider.close();
    await running.wait;
  }
}

class SyncAccount {
  static const credentialsKey = "sync.credentials";

  final Database _db;
  final SyncRegistry _registry;
  final StoredRows _storedRows;
  final LocalFiles _localFiles;
  final SyncLock _lock;
  final EncryptedStorage _encryptedStorage;

  /// The credentials name the backend and what it needs to connect.
  final SyncProvider Function(String credentials) _openProvider;

  final DateTime Function() _now;
  final SyncLimits _limits;
  final int _maxPartBytes;
  final Future<int?> Function()? _freeBytes;

  late final _workspace = SyncWorkspace(
    db: _db,
    registry: _registry,
    storedRows: _storedRows,
    now: _now,
  );

  late final _unusedFiles = UnusedFiles(
    db: _db,
    storedRows: _storedRows,
    localFiles: _localFiles,
    now: _now,
  );

  SyncSession? _session;

  new({
    required this._db,
    required this._registry,
    required this._storedRows,
    required this._localFiles,
    required this._lock,
    required this._encryptedStorage,
    required this._openProvider,
    this._now = DateTime.now,
    this._limits = const SyncLimits(),
    this._maxPartBytes = FileTransfers.defaultPartBytes,
    this._freeBytes,
  });

  /// null when signed out or before [start].
  SyncSession? get session => _session;

  /// Has to run at every launch after [StoredRows.start] and [LocalFiles.start].
  /// Opens the [session] and finishes what a kill has interrupted. If that needs
  /// the backend and fails, a [SyncException] is thrown and this can be called
  /// again later.
  Future<void> start() async {
    final credentials = await _encryptedStorage.read(credentialsKey);
    final workspace = await _currentWorkspace();

    if (credentials != null && workspace != null) {
      _session ??= _newSession(credentials, _openProvider(credentials));
    } else if (credentials != null) {
      await signIn(credentials);
    } else if (workspace != null) {
      await _lock.run(() async {
        if (await _encryptedStorage.read(credentialsKey) == null) {
          await _workspace.leave();
        }
      });
    } else {
      await _lock.tryRun(() async {
        if (await _currentWorkspace() != null) return;
        await _unusedFiles.unlistExpired();
        await _unusedFiles.deleteExpiredLocalFiles();
      });
    }
  }

  Future<void> signIn(String credentials) => _lock.run(() async {
    final provider = _openProvider(credentials);
    final bool isCurrent;
    final String workspace;
    try {
      final existing = await provider.readWorkspaceId();
      if (existing == null || existing != await _currentWorkspace()) {
        await _tryLastPass();
      }
      workspace = existing ?? await provider.createWorkspace();
      isCurrent = workspace == await _currentWorkspace();
    } catch (_) {
      await provider.close();
      rethrow;
    }

    if (isCurrent) {
      await _closeSession();
    } else {
      await _leave(_workspace.leave);
    }
    await _encryptedStorage.write(credentialsKey, credentials);
    if (!isCurrent) await _workspace.enter(workspace);
    _session = _newSession(credentials, provider);
  });

  Future<void> signOut() => _lock.run(() async {
    await _tryLastPass();
    await _leave(_workspace.leave);
  });

  /// Signs out and empties the library on this device only.
  Future<void> deleteLocalData() => _lock.run(() async {
    await _tryLastPass();
    await _leave(_workspace.leaveAndDeleteLibrary);
    await _localFiles.deleteUnlisted();
  });

  Future<({int rows, int files})> countNotUploaded() async {
    await _storedRows.capture();
    final row = await _db
        .customSelect(
          "SELECT (SELECT count(*) FROM _sync_rows, _sync_state "
          "WHERE tbl <> 'blob_registry' "
          "AND (_sync_state.files = '[]' OR _sync_rows.seq > published)) "
          "AS changed, "
          "(SELECT count(*) FROM local_blobs WHERE held = 1 "
          "AND hash NOT IN (SELECT hash FROM blob_registry) AND hash IN "
          "(SELECT f.value FROM _sync_rows AS s, json_each(s.files) AS f "
          "WHERE s.files IS NOT NULL)) AS files",
        )
        .getSingle();
    return (rows: row.read<int>("changed"), files: row.read<int>("files"));
  }

  Future<void> _tryLastPass() async {
    try {
      await _session?.repository.sync();
    } on SyncException {
      // Others get the latest edits later or not at all, but signing out always
      // has to work.
    }
  }

  Future<void> _leave(Future<void> Function() leaveWorkspace) async {
    await _closeSession();
    await _encryptedStorage.delete(credentialsKey);
    await leaveWorkspace();
  }

  Future<void> _closeSession() async {
    final session = _session;
    _session = null;
    await session?._close();
  }

  Future<String?> _currentWorkspace() async =>
      (await _db.managers.syncStateTable.getSingle()).workspace;

  SyncSession _newSession(String credentials, SyncProvider provider) {
    final repository = SyncRepository(
      provider: provider,
      db: _db,
      registry: _registry,
      storedRows: _storedRows,
      lock: _lock,
      now: _now,
      limits: _limits,
      isSignedIn: () async =>
          await _encryptedStorage.read(credentialsKey) == credentials,
    );
    return SyncSession._(
      provider,
      repository,
      FileTransfers(
        provider: provider,
        db: _db,
        storedRows: _storedRows,
        localFiles: _localFiles,
        lock: _lock,
        now: _now,
        maxPartBytes: _maxPartBytes,
        freeBytes: _freeBytes,
      ),
      Housekeeping(
        provider: provider,
        db: _db,
        storedRows: _storedRows,
        unusedFiles: _unusedFiles,
        repository: repository,
        now: _now,
      ),
    );
  }
}
