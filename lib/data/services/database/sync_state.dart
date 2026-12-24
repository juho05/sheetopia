/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:sheetopia/data/services/sync/models/next_head.dart';
import 'package:sheetopia/data/services/sync/models/sync_archive.dart';
import 'package:sheetopia/data/services/sync/models/sync_file.dart';

// always has exactly one row
class SyncStateTable extends Table {
  late final Column<int> id = integer().check(id.equals(1))();

  // null when signed out
  late final workspace = text().nullable()();
  late final device = text().nullable()();

  late final seq = integer().withDefault(const Constant(0))();
  late final published = integer().withDefault(const Constant(0))();

  late final files = text()
      .withDefault(const Constant('[]'))
      .map(const SyncFilesConverter())();

  late final nextHead = text().map(const NextHeadConverter()).nullable()();

  late final fullAt = integer().nullable()(); // unix millis
  late final archive = text()
      .withDefault(const Constant('[]'))
      .map(const SyncArchivesConverter())();
  late final headEtag = text().nullable()();
  late final headAt = integer().nullable()(); // unix millis
  late final joiningSince = integer().nullable()(); // unix millis

  @override
  String? get tableName => "_sync_state";

  @override
  Set<Column<Object>>? get primaryKey => {id};
}

class SyncFilesConverter extends TypeConverter<List<SyncFile>, String> {
  const SyncFilesConverter();

  @override
  List<SyncFile> fromSql(String fromDb) => [
    for (final file in jsonDecode(fromDb) as List)
      SyncFile.fromJson(file as Map<String, Object?>),
  ];

  @override
  String toSql(List<SyncFile> value) => jsonEncode(value);
}

class SyncArchivesConverter extends TypeConverter<List<SyncArchive>, String> {
  const SyncArchivesConverter();

  @override
  List<SyncArchive> fromSql(String fromDb) => [
    for (final copy in jsonDecode(fromDb) as List)
      SyncArchive.fromJson(copy as Map<String, Object?>),
  ];

  @override
  String toSql(List<SyncArchive> value) => jsonEncode(value);
}

class NextHeadConverter extends TypeConverter<NextHead, String> {
  const NextHeadConverter();

  @override
  NextHead fromSql(String fromDb) =>
      NextHead.fromJson(jsonDecode(fromDb) as Map<String, Object?>);

  @override
  String toSql(NextHead value) => jsonEncode(value);
}
