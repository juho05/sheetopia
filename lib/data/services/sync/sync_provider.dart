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
import 'package:sheetopia/data/services/sync/models/sync_file_content.dart';
import 'package:sheetopia/data/services/sync/sync_exception.dart';

typedef BlobPart = ({String hash, String uploadId, int index});

/// When a request fails a [SyncException] is thrown.
abstract class SyncProvider {
  static const int format = 1;

  /// Returns null if there is no workspace and throws if it is damaged.
  Future<String?> readWorkspaceId();

  /// Returns the workspace id.
  Future<String> createWorkspace();

  /// device -> etag
  Future<Map<String, String>> listHeads();

  /// Throws an [UpdateRequiredException] if a head has a higher [format].
  Future<HeadResult> readHead(String device, {bool skipCache = false});

  /// device -> head result
  ///
  /// Throws an [UpdateRequiredException] if a head has a higher [format].
  Future<Map<String, HeadResult>> readHeads(
    Iterable<String> devices, {
    bool skipCache = false,
  }) async => {
    for (final d in devices) d: await readHead(d, skipCache: skipCache),
  };

  /// Reads the change file/full copy of [device] with [name].
  /// When the file is missing or damaged, null is returned.
  ///
  /// Throws an [UpdateRequiredException] at a file with a higher [format].
  Future<SyncFileContent?> readFile(String device, String name);

  /// Reads change files and full copies of [device] in the order of [names]
  /// with one event for each.
  /// When a file is missing or damaged, null is returned.
  ///
  /// Throws an [UpdateRequiredException] at a file with a higher [format].
  Stream<({String name, SyncFileContent? content})> readFiles(
    String device,
    List<String> names,
  ) async* {
    for (final n in names) {
      final f = await readFile(device, n);
      yield (name: n, content: f);
    }
  }

  /// Writes [files] then [head].
  ///
  /// Returns the etag of the new head if it is returned by the backend.
  ///
  /// If the backend refuses anything because it is full, [files] are deleted
  /// again before the [StorageFullException] is thrown. After any other error
  /// they stay.
  Future<String?> publish(DeviceHead head, List<SyncFilePublish> files);

  /// The names of all files in the folder of [device] whether or not its head
  /// lists them.
  Future<Set<String>> listFiles(String device);

  /// Deleting a missing file is a no-op.
  Future<void> deleteFiles(String device, Iterable<String> names);

  /// Deleting a missing head is a no-op.
  Future<void> deleteHead(String device);

  /// Writing the same part again is fine.
  Future<void> writeBlobPart(BlobPart part, Uint8List bytes);

  /// null if the part is missing. Content is not validated.
  Future<Uint8List?> readBlobPart(BlobPart part);

  /// Deleting a missing part is a no-op.
  Future<void> deleteBlobParts(Iterable<BlobPart> parts);

  /// Throws if a complete listing is not possible.
  Future<Set<BlobPart>> listBlobParts();

  /// Aborts everything that is still running.
  Future<void> close();
}
