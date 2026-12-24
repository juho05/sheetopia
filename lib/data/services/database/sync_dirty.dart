/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:drift/drift.dart';

class SyncDirtyTable extends Table {
  late final n = integer()();
  late final tbl = text()();
  late final pk = text()();
  late final at = integer()(); // unix millis

  @override
  String? get tableName => "_sync_dirty";

  @override
  Set<Column<Object>>? get primaryKey => {n};
}
