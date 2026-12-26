/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:math';

import 'package:drift/drift.dart';
import 'package:sheetopia/data/repositories/sync/stored_rows.dart';
import 'package:sheetopia/data/repositories/sync/sync_registry.dart';
import 'package:sheetopia/data/repositories/sync/sync_workspace.dart';
import 'package:sheetopia/data/services/database/database.dart';
import 'package:sheetopia/data/services/sync/models/device_head.dart';
import 'package:sheetopia/data/services/sync/models/head_result.dart';
import 'package:sheetopia/data/services/sync/models/next_head.dart';
import 'package:sheetopia/data/services/sync/models/sync_archive.dart';
import 'package:sheetopia/data/services/sync/models/sync_file.dart';
import 'package:sheetopia/data/services/sync/models/sync_file_content.dart';
import 'package:sheetopia/data/services/sync/models/sync_row.dart';
import 'package:sheetopia/data/services/sync/sync_exception.dart';
import 'package:sheetopia/data/services/sync/sync_lock.dart';
import 'package:sheetopia/data/services/sync/sync_provider.dart';

class SyncLimits {
  /// Limit for the rows in one file before compression.
  final int maxFileBytes;

  /// Change files after the last full copy before a new one is written.
  final int maxChangeFiles;

  /// Earlier change files that stay listed next to a new full copy.
  final int keepChangeFiles;

  /// How long the head of a device has to be unchanged until others retire it.
  final Duration retireAfter;

  const new({
    this.maxFileBytes = 8 * 1000 * 1000,
    this.maxChangeFiles = 200,
    this.keepChangeFiles = 100,
    this.retireAfter = const Duration(days: 90),
  });
}

class SyncRepository {
  static const _refreshHeadAfter = Duration(days: 7);

  static const _archiveAfter = Duration(days: 30);

  final SyncProvider _provider;
  final Database _db;
  final SyncRegistry _registry;
  final StoredRows _storedRows;
  final SyncLock _lock;
  final DateTime Function() _now;
  final SyncLimits _limits;

  final Future<bool> Function()? _isSignedIn;

  late final _workspace = SyncWorkspace(
    db: _db,
    registry: _registry,
    storedRows: _storedRows,
    now: _now,
  );

  /// Loaded at the start of every pass.
  late String _deviceId;

  /// Completes when everything that was started with [runAlone] is done.
  Future<void> _queue = Future.value();
  bool _closed = false;

  new({
    required this._provider,
    required this._db,
    required this._registry,
    required this._storedRows,
    required this._lock,
    this._now = DateTime.now,
    this._limits = const SyncLimits(),
    this._isSignedIn,
  });

  Future<bool> sync({bool launch = false}) async {
    await _storedRows.capture();
    return runAlone(() => pass(launch: launch));
  }

  /// Runs [work] under the sync lock and after everything else that was started
  /// with this. Only transfers go on next to it. Returns false without running
  /// it if another engine has the lock or after [close].
  Future<bool> runAlone(Future<void> Function() work) {
    final result = _queue.then(
      (_) async => !_closed && await _lock.tryRun(work),
    );
    _queue = result.then((_) {}, onError: (_) {});
    return result;
  }

  /// Waits for what is running nothing runs afterwards.
  /// File transfers are not handled here.
  Future<void> close() {
    _closed = true;
    return _queue;
  }

  /// Only inside of [runAlone]. Returns whether the pass was complete, i.e.
  /// everything every device has published is merged.
  /// With [ignoreFull] it does not throw if publishing fails because the backend is full.
  Future<bool> pass({bool launch = false, bool ignoreFull = false}) async {
    await _storedRows.capture();
    final device = (await _db.managers.syncStateTable.getSingle()).device;
    if (device == null) return false;
    _deviceId = device;

    final heads = await _provider.listHeads();
    if (!launch && !(await _hasChanges(heads))) return true;

    await _checkOwnHead();
    if (launch) await _checkOwnFiles();

    final complete = await _mergeRemote(await _getChangedPeers(heads));
    if (complete) {
      await _updateState(
        const SyncStateTableCompanion(joiningSince: Value(null)),
      );
    }

    try {
      await _publish();
    } on StorageFullException {
      if (!ignoreFull) rethrow;
    }
    return complete;
  }

  /// Only run inside of [runAlone] and after a [pass]. A device that is
  /// still alive notices that its head is gone and publishes everything again.
  Future<void> retireSilentDevices() async {
    if ((await _silentPeers()).isEmpty) return;
    await _checkOwnHead();

    final merged = <SyncPeersTableData>[];
    for (final peer in await _silentPeers()) {
      try {
        final result = await _provider.readHead(peer.device);
        if (result is HeadMissing) {
          await _deletePeer(peer.device);
        } else if (_etagOf(result) == peer.etag) {
          if (!peer.done) await _mergeWhatIsLeft(peer, result);
          merged.add(peer);
        }
      } on UpdateRequiredException {
        // left to a device with a newer app version
      }
    }
    if (merged.isEmpty) return;

    // Merging does not publish and trigger updates on other devides.
    // Create a full copy that includes the merged state, so that other devices
    // notice the merged changes after the devices dir is deleted.
    await _publish(startOver: true);

    for (final peer in merged) {
      final result = await _provider.readHead(peer.device, skipCache: true);
      if (_etagOf(result) != peer.etag) continue;
      final files = await _provider.listFiles(peer.device);
      await _provider.deleteFiles(peer.device, files);
      await _provider.deleteHead(peer.device);
      await _deletePeer(peer.device);
    }
  }

  Future<List<SyncPeersTableData>> _silentPeers() {
    final before = _now().subtract(_limits.retireAfter);
    return (_db.select(_db.syncPeersTable)
          ..where(
            (t) => t.seenAt.isSmallerThanValue(before.millisecondsSinceEpoch),
          )
          ..orderBy([(t) => OrderingTerm.asc(t.device)]))
        .get();
  }

  Future<void> _deletePeer(String device) => _db.managers.syncPeersTable
      .filter((f) => f.device.equals(device))
      .delete();

  static String? _etagOf(HeadResult result) => switch (result) {
    HeadMissing() => null,
    HeadDamaged(:final etag) || HeadRead(:final etag) => etag,
  };

  Future<void> _mergeWhatIsLeft(
    SyncPeersTableData peer,
    HeadResult result,
  ) async {
    final names = switch (result) {
      HeadRead(:final head) when head.files.any((f) => f.full) => [
        for (final file in _unreadFiles(head.files, peer.lastFile)) file.name,
      ],
      _ => (await _provider.listFiles(peer.device)).toList(),
    };
    final contents = _provider.readFiles(peer.device, names);
    await for (final (name: _, :content) in contents) {
      if (content != null) await _storedRows.merge(content.rows);
    }
    // Not lastFile because the device could still be alive and publish the lost files
    // again.
    await _updatePeer(
      peer.device,
      const SyncPeersTableCompanion(done: Value(true)),
    );
  }

  Future<bool> _hasChanges(Map<String, String> heads) async {
    final state = await _db.managers.syncStateTable.getSingle();

    final ownEtag = heads[_deviceId];
    if (ownEtag == null || ownEtag != state.headEtag) return true;

    if (state.files.isEmpty || state.seq > state.published) return true;

    if (_isHeadOld(state)) return true;

    return (await _getChangedPeers(heads)).isNotEmpty;
  }

  bool _isHeadOld(SyncStateTableData state) {
    if (state.headAt == null) return true;
    final headAge = _now().millisecondsSinceEpoch - state.headAt!;
    return headAge < 0 || headAge >= _refreshHeadAfter.inMilliseconds;
  }

  Future<Set<String>> _getChangedPeers(Map<String, String> heads) async {
    final peers = await _db.managers.syncPeersTable.get();
    final mergedEtags = {
      for (final peer in peers)
        if (peer.done) peer.device: peer.etag,
    };

    return {
      for (final MapEntry(key: device, value: etag) in heads.entries)
        if (device != _deviceId && mergedEtags[device] != etag) device,
    };
  }

  /// Returns whether everything the [changedPeers] have published is merged.
  Future<bool> _mergeRemote(Set<String> changedPeers) async {
    if (changedPeers.isEmpty) return true;

    final heads = await _provider.readHeads(changedPeers);
    var complete = true;
    for (final device in changedPeers) {
      complete &= await _mergePeer(device, heads[device]!);
    }
    return complete;
  }

  /// Returns false if something is not there yet. The next pass tries again.
  Future<bool> _mergePeer(String device, HeadResult result) async {
    switch (result) {
      case HeadMissing():
        return false;
      case HeadDamaged(:final etag):
        await _storePeerHead(device, etag);
        return false;
      case HeadRead(:final head, :final etag):
        final lastFile = await _storePeerHead(
          device,
          etag,
          name: head.deviceName,
        );
        if (!head.files.any((f) => f.full)) return false;

        final files = _unreadFiles(head.files, lastFile);
        final contents = _provider.readFiles(
          device,
          files.map((f) => f.name).toList(),
        );
        var read = 0;
        await for (final (:name, :content) in contents) {
          if (content == null) return false;
          await _storedRows.merge(content.rows);

          // The parts of a full copy count as one file.
          read++;
          final next = files.elementAtOrNull(read);
          if (next == null || !next.full) {
            await _updatePeer(
              device,
              SyncPeersTableCompanion(lastFile: Value(name)),
            );
          }
        }

        await _updatePeer(
          device,
          const SyncPeersTableCompanion(done: Value(true)),
        );
        return true;
    }
  }

  /// [etag] has to be the one returned with the content of the head. The listing
  /// can be ahead of it.
  /// Returns the last file merged from [device].
  Future<String?> _storePeerHead(
    String device,
    String etag, {
    String? name,
  }) async {
    final peer = await _db.managers.syncPeersTable
        .filter((f) => f.device.equals(device))
        .getSingleOrNull();
    await _db
        .into(_db.syncPeersTable)
        .insertOnConflictUpdate(
          SyncPeersTableCompanion.insert(
            device: device,
            etag: etag,
            done: false,
            seenAt: peer != null && peer.etag == etag
                ? peer.seenAt
                : _now().millisecondsSinceEpoch,
            name: Value.absentIfNull(name),
          ),
        );
    return peer?.lastFile;
  }

  Future<void> _updatePeer(String device, SyncPeersTableCompanion values) =>
      (_db.update(
        _db.syncPeersTable,
      )..where((t) => t.device.equals(device))).write(values);

  /// The change files after [lastFile] or the last full copy and the change
  /// files after it if [lastFile] is not listed.
  static List<SyncFile> _unreadFiles(List<SyncFile> files, String? lastFile) {
    final last = files.indexWhere((f) => f.name == lastFile);
    if (last != -1) {
      return files.skip(last + 1).where((f) => !f.full).toList();
    }

    var start = files.lastIndexWhere((f) => f.full);
    while (start > 0 && files[start - 1].full) {
      start--;
    }
    return files.sublist(start);
  }

  /// Checks that the own head is the one this database wrote.
  /// Can change [_deviceId].
  Future<void> _checkOwnHead() async {
    final result = await _provider.readHead(_deviceId, skipCache: true);
    switch (result) {
      case HeadMissing():
        await _handleMissingOwnHead();
      case HeadDamaged():
        await _takeNewDeviceId();
      case HeadRead():
        final state = await _db.managers.syncStateTable.getSingle();
        final newest = result.head.files.lastOrNull?.name;
        final next = state.nextHead;

        if (newest == null) {
          await _takeNewDeviceId();
        } else if (state.files.any((f) => f.name == newest)) {
          // Checked before next: if only the head was to be rewritten, both have
          // the same files, and it is unknown whether the new head arrived.
          await _updateState(
            SyncStateTableCompanion(headEtag: Value(result.etag)),
          );
        } else if (next != null && next.files.lastOrNull?.name == newest) {
          // killed right after the head was written
          await _confirmPublished(next, result.etag);
        } else {
          await _takeNewDeviceId();
        }
    }
  }

  Future<void> _handleMissingOwnHead() async {
    final workspace = await _provider.readWorkspaceId();
    if (workspace == null) throw const WorkspaceMissingException();

    final state = await _db.managers.syncStateTable.getSingle();
    if (workspace == state.workspace) {
      await _updateState(SyncWorkspace.nothingPublished);
    } else {
      if (!(await _isSignedIn?.call() ?? true)) {
        throw const NotSignedInException("signed in elsewhere");
      }
      await _workspace.enter(workspace);
      _deviceId = (await _db.managers.syncStateTable.getSingle()).device!;
    }
  }

  Future<void> _takeNewDeviceId() async {
    final device = _db.newId();
    await _updateState(
      SyncWorkspace.nothingPublished.copyWith(device: Value(device)),
    );
    _deviceId = device;
  }

  /// Takes over the values of [head], which is known to have arrived.
  Future<void> _confirmPublished(NextHead head, String? etag) => _updateState(
    SyncStateTableCompanion(
      files: Value(head.files),
      published: Value(head.seq),
      fullAt: Value(head.fullAt),
      archive: Value(head.archive),
      nextHead: const Value(null),
      headEtag: Value(etag),
      headAt: Value(_now().millisecondsSinceEpoch),
    ),
  );

  Future<void> _checkOwnFiles() async {
    final state = await _db.managers.syncStateTable.getSingle();
    if (state.files.isEmpty) return;

    final existing = await _provider.listFiles(_deviceId);
    if (!state.files.every((f) => existing.contains(f.name))) {
      await _updateState(SyncWorkspace.nothingPublished);
      return;
    }

    final archive = [
      for (final copy in state.archive)
        if (existing.containsAll(copy.files)) copy,
    ];
    if (archive.length != state.archive.length) {
      await _updateState(SyncStateTableCompanion(archive: Value(archive)));
      return;
    }

    final leftOver = existing.difference(_listedNames(state.files, archive));
    if (leftOver.isNotEmpty) await _provider.deleteFiles(_deviceId, leftOver);
  }

  /// With [startOver] the new head lists a full copy and nothing else.
  Future<void> _publish({bool startOver = false}) async {
    final plan = await _planPublish(startOver);
    if (plan == null) return;

    final head = DeviceHead(
      format: SyncProvider.format,
      device: _deviceId,
      deviceName: "TODO",
      writtenAt: _now().millisecondsSinceEpoch,
      files: plan.head.files,
      archive: plan.head.archive,
    );

    final etag = await _provider.publish(head, plan.files);

    final old = await _db.managers.syncStateTable.getSingle();
    await _confirmPublished(plan.head, etag);

    final unlisted = _listedNames(
      old.files,
      old.archive,
    ).difference(_listedNames(plan.head.files, plan.head.archive));
    if (unlisted.isNotEmpty) await _provider.deleteFiles(_deviceId, unlisted);
  }

  Set<String> _listedNames(List<SyncFile> files, List<SyncArchive> archive) => {
    for (final file in files) file.name,
    for (final copy in archive) ...copy.files,
  };

  Future<({NextHead head, List<SyncFilePublish> files})?> _planPublish(
    bool startOver,
  ) => _db.transaction(() async {
    await _storedRows.capture();

    final state = await _db.managers.syncStateTable.getSingle();
    final published = startOver ? const <SyncFile>[] : state.files;
    final hasPublished = published.isNotEmpty;
    final hasUnpublished = state.seq > state.published;
    if (hasPublished && !hasUnpublished && !_isHeadOld(state)) return null;

    final changeFiles = hasPublished && hasUnpublished
        ? await _collectFiles(after: state.published)
        : const <SyncFilePublish>[];

    final newChanges = [
      for (final file in changeFiles) SyncFile(name: file.name, full: false),
    ];
    var listed = [...published, ...newChanges];
    var fullCopy = const <SyncFilePublish>[];
    var fullAt = state.fullAt;
    var archive = state.archive;

    final changeFilesSinceFull =
        listed.length - 1 - listed.lastIndexWhere((f) => f.full);
    if (!hasPublished || changeFilesSinceFull > _limits.maxChangeFiles) {
      final now = _now();
      archive = _archiveFullCopy(state, now);
      fullAt = now.millisecondsSinceEpoch;
      fullCopy = await _collectFiles();

      final oldChanges = published.where((f) => !f.full).toList();
      listed = [
        ...oldChanges.skip(max(0, oldChanges.length - _limits.keepChangeFiles)),
        ...newChanges,
        for (final file in fullCopy) SyncFile(name: file.name, full: true),
      ];
    }

    final head = NextHead(
      files: listed,
      archive: archive,
      seq: state.seq,
      fullAt: fullAt!,
    );
    await _updateState(SyncStateTableCompanion(nextHead: Value(head)));

    return (head: head, files: [...changeFiles, ...fullCopy]);
  });

  List<SyncArchive> _archiveFullCopy(SyncStateTableData state, DateTime now) {
    if (state.fullAt == null) return state.archive;

    final newest = state.archive.lastOrNull;
    if (newest != null && now.difference(newest.at) <= _archiveAfter) {
      return state.archive;
    }

    return [
      ?newest,
      SyncArchive(
        at: DateTime.fromMillisecondsSinceEpoch(state.fullAt!, isUtc: true),
        files: [
          for (final file in state.files)
            if (file.full) file.name,
        ],
      ),
    ];
  }

  /// Splits the stored rows with a seq above [after], or all of them, into
  /// files of at most [SyncLimits.maxFileBytes]. A single larger row gets its own file.
  /// No rows -> one empty file.
  Future<List<SyncFilePublish>> _collectFiles({int? after}) async {
    // The seq > 0 is needed for SQLite to use the partial index. It has to come
    // second because SQLite starts the index range at the first condition.
    final where = after == null ? "" : "WHERE seq > ? AND seq > 0";
    // Parents first, otherwise a reader has to hide the children until then.
    final tables = _registry.tables;
    final order = [
      for (final (i, table) in tables.indexed) "WHEN '${table.name}' THEN $i",
      "ELSE ${tables.length}",
    ].join(" ");
    final rows = await _db
        .customSelect(
          "SELECT tbl, pk, state, octet_length(state) AS state_bytes "
          "FROM _sync_rows $where ORDER BY CASE tbl $order END, tbl, pk",
          variables: [if (after != null) Variable.withInt(after)],
          readsFrom: {_db.syncRowsTable},
        )
        .get();

    final files = <SyncFilePublish>[];
    var fileRows = <SyncRowPublish>[];
    var fileBytes = 0;

    void closeFile() {
      files.add(SyncFilePublish(name: Database.uuid.v7(), rows: fileRows));
      fileRows = [];
      fileBytes = 0;
    }

    for (final row in rows) {
      final table = row.read<String>("tbl");
      final key = row.read<String>("pk");
      // estimated
      final rowBytes =
          row.read<int>("state_bytes") + table.length + 2 * key.length + 8;

      if (fileRows.isNotEmpty && fileBytes + rowBytes > _limits.maxFileBytes) {
        closeFile();
      }
      fileRows.add(
        SyncRowPublish(
          table: table,
          key: key,
          stateJson: row.read<String>("state"),
        ),
      );
      fileBytes += rowBytes;
    }
    if (fileRows.isNotEmpty || files.isEmpty) closeFile();

    return files;
  }

  Future<void> _updateState(SyncStateTableCompanion values) =>
      _db.update(_db.syncStateTable).write(values);
}
