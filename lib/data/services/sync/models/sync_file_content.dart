/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:sheetopia/data/services/sync/models/sync_row.dart';

class SyncFileContent {
  final int format;
  final List<SyncRow> rows;

  new({required this.format, required this.rows});
}

class SyncFilePublish {
  final String name;
  final List<SyncRowPublish> rows;

  new({required this.name, required this.rows});
}
