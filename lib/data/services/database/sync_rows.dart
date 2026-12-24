/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:convert';

import 'package:drift/drift.dart';

@TableIndex.sql(
  'CREATE INDEX _sync_rows_files ON _sync_rows (files) WHERE files IS NOT NULL',
)
@TableIndex.sql('CREATE INDEX _sync_rows_seq ON _sync_rows (seq) WHERE seq > 0')
@TableIndex.sql(
  'CREATE INDEX _sync_rows_incomplete ON _sync_rows (incomplete) WHERE incomplete = 1',
)
class SyncRowsTable extends Table {
  late final tbl = text()();
  late final pk = text()();
  late final state = text()();
  late final seq = integer()();
  late final incomplete = boolean()();
  late final files = text().map(const FileHashesConverter()).nullable()();

  @override
  String? get tableName => "_sync_rows";

  @override
  Set<Column<Object>>? get primaryKey => {tbl, pk};

  @override
  bool get withoutRowId => true;
}

class FileHashesConverter extends TypeConverter<List<String>, String?> {
  const FileHashesConverter();

  @override
  List<String> fromSql(String? fromDb) =>
      fromDb == null ? const [] : (jsonDecode(fromDb) as List).cast<String>();

  @override
  String? toSql(List<String> value) => value.isEmpty ? null : jsonEncode(value);
}
