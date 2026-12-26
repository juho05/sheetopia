/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:sheetopia/data/services/sync/models/sync_archive.dart';
import 'package:sheetopia/data/services/sync/models/sync_file.dart';

class DeviceHead {
  final int format;
  final String device;
  final String deviceName;
  final int writtenAt;
  final List<SyncFile> files;
  final List<SyncArchive> archive;

  new({
    required this.format,
    required this.device,
    required this.deviceName,
    required this.writtenAt,
    required this.files,
    required this.archive,
  });

  factory DeviceHead.fromJson(Map<String, Object?> json) => DeviceHead(
    format: json['format'] as int,
    device: json['device'] as String,
    deviceName: json['deviceName'] as String,
    writtenAt: json['writtenAt'] as int,
    files: [
      for (final file in json['files'] as List)
        SyncFile.fromJson(file as Map<String, Object?>),
    ],
    archive: [
      for (final copy in json['archive'] as List)
        SyncArchive.fromJson(copy as Map<String, Object?>),
    ],
  );

  Map<String, Object?> toJson() => {
    'format': format,
    'device': device,
    'deviceName': deviceName,
    'writtenAt': writtenAt,
    'files': files,
    'archive': archive,
  };
}
