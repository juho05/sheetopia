/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:drift/drift.dart';

class LocalBlobsTable extends Table {
  late final hash = text()();

  late final size = integer().nullable()();

  late final held = boolean().withDefault(const Constant(false))();

  late final upload = text().nullable()();
  late final partsDone = integer().withDefault(const Constant(0))();

  late final unusedSince = integer().nullable()(); // unix millis

  late final failedSince = integer().nullable()(); // unix millis

  @override
  String? get tableName => "local_blobs";

  @override
  Set<Column<Object>>? get primaryKey => {hash};
}
