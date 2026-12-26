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
import 'package:sheetopia/data/services/database/database.dart';
import 'package:sheetopia/data/services/sync/models/blob_upload.dart';
import 'package:sheetopia/utils/hash_file.dart';

enum LocalFileState {
  held,

  /// On the backend but not here yet.
  downloading,

  /// No device has uploaded it yet.
  notUploaded,

  /// Uploaded by a newer app version in a way this one cannot read.
  updateRequired,

  /// Not here and the device is signed out.
  missing,
}

class LocalFiles {
  static const _keepTemporary = Duration(days: 1);

  static const hashLength = 64;

  final Database _db;

  final Directory _directory;

  final StreamController<String> _added = StreamController.broadcast();

  Stream<String> get added => _added.stream;

  new(this._db, this._directory);

  /// On the same volume as the files so that they can be moved.
  Directory get _temporary => Directory(path.join(_directory.path, "tmp"));

  static String hashOf(String reference) => reference.split(".").first;

  File file(String hash) {
    if (!isFileHash(hash)) {
      throw ArgumentError.value(hash, "hash", "not the hash of a file");
    }
    return File(path.join(_directory.path, hash));
  }

  File newTempFile() => File(path.join(_temporary.path, Database.uuid.v4()));

  /// reference -> file
  Future<Map<String, File>> findHeld(Iterable<String> references) async {
    final byHash = {for (final r in references) r: hashOf(r)};
    if (byHash.isEmpty) return const {};
    final blobs = await _db.managers.localBlobsTable
        .filter((f) => f.held(true) & f.hash.isIn(byHash.values.toSet()))
        .get();
    final held = {for (final blob in blobs) blob.hash};
    return {
      for (final MapEntry(key: reference, value: hash) in byHash.entries)
        if (held.contains(hash)) reference: file(hash),
    };
  }

  Future<Set<String>> heldHashes() async {
    final blobs = _db.localBlobsTable;
    final query = _db.selectOnly(blobs)
      ..addColumns([blobs.hash])
      ..where(blobs.held);
    return {for (final row in await query.get()) row.read(blobs.hash)!};
  }

  /// has to run at every launch
  Future<void> start() async {
    await _temporary.create(recursive: true);
    await _db.transaction(() async {
      final sizes = <String, int>{};
      await for (final entry in _directory.list()) {
        final name = path.basename(entry.path);
        if (entry is! File || !isFileHash(name)) continue;
        sizes[name] = await entry.length();
      }

      final blobs = await _db.managers.localBlobsTable.get();
      for (final blob in blobs) {
        final size = sizes.remove(blob.hash);
        final held = size != null && (blob.size == null || blob.size == size);
        if (!held && blob.held) {
          await markMissing(blob.hash);
        } else if (held && !blob.held) {
          await _markHeld(blob.hash, size);
        }
      }
      for (final MapEntry(key: hash, value: size) in sizes.entries) {
        await _markHeld(hash, size);
      }
    });
    await _deleteOldTempFiles();
  }

  Future<void> _deleteOldTempFiles() async {
    final before = DateTime.now().subtract(_keepTemporary);
    await for (final entry in _temporary.list()) {
      try {
        if ((await entry.stat()).modified.isBefore(before)) {
          await entry.delete();
        }
      } on FileSystemException {
        // still open or already gone
        // the next launch tries again
      }
    }
  }

  /// Stores a copy of [source] and returns the reference for a file column.
  /// [extension] is that of its type, e.g. ".pdf", whatever [source] is called.
  /// [write] should write the row that uses the file. It runs in the same
  /// transaction.
  Future<String> import(
    File source, {
    required String extension,
    Future<void> Function(String reference)? write,
  }) async {
    final copy = newTempFile();
    try {
      final (:hash, :size) = await hashFile(source.path, copyTo: copy.path);
      final reference = "$hash$extension";
      await _db.transaction(() async {
        await keep(copy, hash, size);
        await write?.call(reference);
      });
      return reference;
    } finally {
      if (await copy.exists()) await copy.delete();
    }
  }

  /// Moves [temporary] into the folder. [hash] and [size] have to be those of
  /// its content. Has to run in a transaction.
  Future<void> keep(File temporary, String hash, int size) async {
    final target = file(hash);
    final existing = await target.stat();
    if (existing.type != FileSystemEntityType.file || existing.size != size) {
      await temporary.rename(target.path);
    }
    await _markHeld(hash, size, used: true);
  }

  Future<void> _markHeld(String hash, int size, {bool used = false}) async {
    final values = LocalBlobsTableCompanion(
      size: Value(size),
      held: const Value(true),
      failedSince: const Value(null),
      unusedSince: used ? const Value(null) : const Value.absent(),
    );
    await _db
        .into(_db.localBlobsTable)
        .insert(
          values.copyWith(hash: Value(hash)),
          onConflict: DoUpdate((_) => values),
        );
    _added.add(hash);
  }

  Future<void> markMissing(String hash) =>
      (_db.update(
        _db.localBlobsTable,
      )..where((t) => t.hash.equals(hash))).write(
        const LocalBlobsTableCompanion(
          held: Value(false),
          upload: Value(null),
          partsDone: Value(0),
        ),
      );

  /// Deletes the file. The file on disk may remain if it cannot be deleted,
  /// e.g. on Windows when it is currently open.
  Future<void> delete(String hash) async {
    if (isFileHash(hash) && !await _tryDelete(file(hash))) return;
    await _db.managers.localBlobsTable
        .filter((f) => f.hash.equals(hash))
        .delete();
  }

  /// Deletes all files local_blobs does not list.
  Future<void> deleteUnlisted() => _db.transaction(() async {
    final listed = {
      for (final blob in await _db.managers.localBlobsTable.get()) blob.hash,
    };
    await for (final entry in _directory.list()) {
      final name = path.basename(entry.path);
      if (entry is! File || !isFileHash(name)) continue;
      if (!listed.contains(name)) await _tryDelete(entry);
    }
  });

  /// Returns false if the file is still there, e.g. because it is open on
  /// Windows.
  static Future<bool> _tryDelete(File file) async {
    try {
      await file.delete();
    } on PathNotFoundException {
      return true;
    } on FileSystemException {
      return false;
    }
    return true;
  }

  Stream<LocalFileState> watchState(String reference) => _db
      .customSelect(
        "SELECT (SELECT held FROM local_blobs WHERE hash = ?1) AS held, "
        "(SELECT upload FROM blob_registry WHERE hash = ?1) AS upload, "
        "(SELECT workspace FROM _sync_state) AS workspace",
        variables: [Variable.withString(hashOf(reference))],
        readsFrom: {
          _db.localBlobsTable,
          _db.blobRegistryTable,
          _db.syncStateTable,
        },
      )
      .watchSingle()
      .map((row) {
        if (row.readNullable<bool>("held") ?? false) return LocalFileState.held;
        if (row.readNullable<String>("workspace") == null) {
          return LocalFileState.missing;
        }
        final upload = row.readNullable<String>("upload");
        if (upload == null) return LocalFileState.notUploaded;
        return BlobUpload.tryParse(upload) == null
            ? LocalFileState.updateRequired
            : LocalFileState.downloading;
      })
      .distinct();
}
