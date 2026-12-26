/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:typed_data';

import 'package:sheetopia/data/services/sync/models/device_head.dart';
import 'package:sheetopia/data/services/sync/models/head_result.dart';
import 'package:sheetopia/data/services/sync/models/sync_file.dart';
import 'package:sheetopia/data/services/sync/models/sync_file_content.dart';
import 'package:sheetopia/data/services/sync/models/sync_row.dart';
import 'package:sheetopia/data/services/sync/sync_exception.dart';
import 'package:sheetopia/data/services/sync/sync_provider.dart';

/// A backend in memory without files (blobs).
class MemorySyncProvider extends SyncProvider {
  String? workspace = "workspace";

  /// What [listHeads] shows. A test can replace [heads] only to let the listing
  /// be ahead.
  final Map<String, String> listing = {};
  final Map<String, HeadResult> heads = {};

  /// device -> name -> rows, null if damaged
  final Map<String, Map<String, List<SyncRow>?>> files = {};

  /// The next publish fails, before anything or after everything is written.
  bool failNextPublish = false;
  bool loseNextAnswer = false;

  /// Runs during a publish, once before the head is written and once after.
  Future<void> Function() onPublishStep = () async {};

  /// Every request since the last [takeRequests].
  final List<String> _requests = [];

  var _etag = 0;

  List<String> takeRequests() {
    final requests = [..._requests];
    _requests.clear();
    return requests;
  }

  void putFile(String device, SyncFilePublish file) {
    (files[device] ??= {})[file.name] = [
      for (final row in file.rows) SyncRow.fromLine(row.toJson()),
    ];
  }

  String putHead(DeviceHead head) {
    final etag = "etag${++_etag}";
    listing[head.device] = etag;
    heads[head.device] = HeadRead(head: head, etag: etag);
    return etag;
  }

  /// Publishes [names] for a device that has no database. A name with a leading
  /// "full" is a full copy.
  void putDevice(String device, List<String> names) => putHead(
    DeviceHead(
      format: SyncProvider.format,
      device: device,
      deviceName: "name of $device",
      writtenAt: 0,
      files: [
        for (final name in names)
          SyncFile(name: name, full: name.startsWith("full")),
      ],
      archive: [],
    ),
  );

  void damageHead(String device) {
    final etag = "etag${++_etag}";
    listing[device] = etag;
    heads[device] = HeadDamaged(etag: etag);
  }

  @override
  Future<String?> readWorkspaceId() async {
    _requests.add("workspace");
    return workspace;
  }

  @override
  Future<String> createWorkspace() async => workspace ??= "workspace";

  @override
  Future<Map<String, String>> listHeads() async {
    _requests.add("list");
    return {...listing};
  }

  @override
  Future<HeadResult> readHead(String device, {bool skipCache = false}) async {
    _requests.add("head $device");
    return heads[device] ?? const HeadMissing();
  }

  @override
  Future<SyncFileContent?> readFile(String device, String name) async {
    _requests.add("file $name");
    final rows = files[device]?[name];
    return rows == null
        ? null
        : SyncFileContent(format: SyncProvider.format, rows: rows);
  }

  @override
  Future<String?> publish(DeviceHead head, List<SyncFilePublish> files) async {
    _requests.add("publish");
    if (failNextPublish) {
      failNextPublish = false;
      throw const TemporaryException();
    }
    for (final file in files) {
      putFile(head.device, file);
    }
    await onPublishStep();
    final etag = putHead(head);
    await onPublishStep();
    if (loseNextAnswer) {
      loseNextAnswer = false;
      throw const TemporaryException();
    }
    return etag;
  }

  @override
  Future<Set<String>> listFiles(String device) async => {
    ...?files[device]?.keys,
  };

  @override
  Future<void> deleteFiles(String device, Iterable<String> names) async =>
      names.forEach(files.putIfAbsent(device, () => {}).remove);

  @override
  Future<void> deleteHead(String device) async {
    listing.remove(device);
    heads.remove(device);
  }

  @override
  Future<void> writeBlobPart(BlobPart part, Uint8List bytes) =>
      throw UnimplementedError();

  @override
  Future<Uint8List?> readBlobPart(BlobPart part) => throw UnimplementedError();

  @override
  Future<void> deleteBlobParts(Iterable<BlobPart> parts) =>
      throw UnimplementedError();

  @override
  Future<Set<BlobPart>> listBlobParts() => throw UnimplementedError();

  @override
  Future<void> close() async {}
}
