/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:convert';

import 'package:sheetopia/data/services/sync/models/stored_row.dart';

class SyncRow {
  final String table;
  final String key;
  final StoredRow state;

  new({required this.table, required this.key, required this.state});

  factory SyncRow.fromLine(String line) {
    final [table as String, key as String, state as Map<String, Object?>] =
        jsonDecode(line) as List;
    return SyncRow(table: table, key: key, state: StoredRow.fromJson(state));
  }
}

class SyncRowPublish {
  final String table;
  final String key;
  final String stateJson;

  new({required this.table, required this.key, required this.stateJson});

  String toJson() => "[${jsonEncode(table)},${jsonEncode(key)},$stateJson]";
}
