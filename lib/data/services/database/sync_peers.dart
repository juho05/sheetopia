/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:drift/drift.dart';

class SyncPeersTable extends Table {
  late final device = text()();
  late final lastFile = text().nullable()();
  late final etag = text()();
  late final done = boolean()();
  late final seenAt = integer()(); // unix millis
  late final name = text().nullable()();

  @override
  String? get tableName => "_sync_peers";

  @override
  Set<Column<Object>>? get primaryKey => {device};
}
