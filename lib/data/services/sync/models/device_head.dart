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
}
