/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:drift/drift.dart';

class BlobRegistryTable extends Table {
  late final hash = text()();

  late final size = integer()();

  /// See `BlobUpload`.
  late final upload = text()();

  @override
  String? get tableName => "blob_registry";

  @override
  Set<Column<Object>>? get primaryKey => {hash};
}
