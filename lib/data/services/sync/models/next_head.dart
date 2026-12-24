/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:sheetopia/data/services/sync/models/sync_archive.dart';
import 'package:sheetopia/data/services/sync/models/sync_file.dart';

/// The head that is about to be written. Its values are taken over into the
/// sync state once it is known to have arrived.
class NextHead {
  final List<SyncFile> files;
  final List<SyncArchive> archive;

  /// Rows up to this number are published with this head.
  final int seq;

  /// When the last full copy in [files] was written, in unix millis.
  final int fullAt;

  new({
    required this.files,
    required this.archive,
    required this.seq,
    required this.fullAt,
  });

  factory NextHead.fromJson(Map<String, Object?> json) => NextHead(
    files: [
      for (final file in json['files'] as List)
        SyncFile.fromJson(file as Map<String, Object?>),
    ],
    archive: [
      for (final copy in json['archive'] as List)
        SyncArchive.fromJson(copy as Map<String, Object?>),
    ],
    seq: json['seq'] as int,
    fullAt: json['full_at'] as int,
  );

  Map<String, Object?> toJson() => {
    'files': files,
    'archive': archive,
    'seq': seq,
    'full_at': fullAt,
  };
}
