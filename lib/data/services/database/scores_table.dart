/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:drift/drift.dart';
import 'package:sheetopia/data/services/database/exercises_table.dart';

const currentProcessingVersion = 2;

@TableIndex(name: "search_text_index", columns: {#searchText})
@TableIndex(name: "recent_time_index", columns: {#recentTime})
@TableIndex(name: "scores_owner_exercise_index", columns: {#ownerExercise})
class ScoresTable extends Table {
  late final id = text()();
  late final title = text()();
  late final composer = text().nullable()();
  late final arranger = text().nullable()();
  late final partOf = text().nullable()();
  late final musicalKey = text().nullable()();
  late final difficulty = integer().nullable()();
  late final source = text().nullable()();
  late final sourceLink = text().nullable()();
  late final notes = text().nullable()();

  /// `<sha256>.<extension>`
  late final file = text()();

  late final type = text()
      .map(const ScoreTypeConverter())
      .withDefault(Constant(ScoreType.score.name))();

  /// Set exactly for scores of type exercise.
  late final ownerExercise = text().nullable().references(
    ExercisesTable,
    #id,
    onDelete: KeyAction.cascade,
    initiallyDeferred: true,
  )();

  late final cropExcluded = boolean().withDefault(const Constant(false))();

  late final searchText = text().withDefault(const Constant(""))();

  late final lastOpened = dateTime().nullable()();

  // when the file was added or replaced
  late final fileChangedAt = dateTime().withDefault(
    Constant(DateTime.utc(1970)),
  )();

  late final recentTime = dateTime().generatedAs(
    CustomExpression(
      "MAX(COALESCE(${lastOpened.name}, ${fileChangedAt.name}), "
      "${fileChangedAt.name})",
    ),
  )();

  late final processingVersion = integer().nullable()();
  late final backgroundColor = integer().nullable()();
  late final marginLeft = real().nullable()();
  late final marginTop = real().nullable()();
  late final marginRight = real().nullable()();
  late final marginBottom = real().nullable()();

  @override
  Set<Column<Object>>? get primaryKey => {id};

  @override
  String? get tableName => "scores";
}

class FileType {
  static const pdf = FileType._("pdf");

  static const known = [pdf];

  final String name;

  const FileType._(this.name);

  factory FileType.byName(String name) =>
      known.firstWhere((t) => t.name == name, orElse: () => FileType._(name));

  /// The type of a file reference (`<sha256>.<extension>`).
  factory FileType.ofReference(String reference) =>
      FileType.byName(reference.split(".").last);

  bool get isKnown => known.contains(this);

  @override
  bool operator ==(Object other) => other is FileType && other.name == name;

  @override
  int get hashCode => name.hashCode;

  @override
  String toString() => name;
}

class ScoreType {
  static const score = ScoreType._("score");
  static const exercise = ScoreType._("exercise");

  static const known = [score, exercise];

  final String name;

  const ScoreType._(this.name);

  factory ScoreType.byName(String name) =>
      known.firstWhere((t) => t.name == name, orElse: () => ScoreType._(name));

  bool get isKnown => known.contains(this);

  @override
  bool operator ==(Object other) => other is ScoreType && other.name == name;

  @override
  int get hashCode => name.hashCode;

  @override
  String toString() => name;
}

class ScoreTypeConverter extends TypeConverter<ScoreType, String>
    with JsonTypeConverter<ScoreType, String> {
  const ScoreTypeConverter();

  @override
  ScoreType fromSql(String fromDb) => ScoreType.byName(fromDb);

  @override
  String toSql(ScoreType value) => value.name;
}

FileType? fileTypeFromExtension(String ext) {
  ext = ext.toLowerCase();
  if (ext == ".pdf") {
    return FileType.pdf;
  }
  return null;
}

FileType? fileTypeFromMimeType(String? mimeType) {
  if (mimeType == null) return null;
  if (mimeType == "application/pdf") {
    return FileType.pdf;
  }
  return null;
}

const _pdfMagicBytes = [0x25, 0x50, 0x44, 0x46, 0x2D];

FileType? fileTypeFromMagicBytes(List<int> bytes) {
  if (_startsWith(bytes, _pdfMagicBytes)) {
    return FileType.pdf;
  }
  return null;
}

int get maxMagicBytesLength => _pdfMagicBytes.length;

bool _startsWith(List<int> bytes, List<int> magic) {
  if (bytes.length < magic.length) return false;
  for (int i = 0; i < magic.length; i++) {
    if (bytes[i] != magic[i]) return false;
  }
  return true;
}

String fileTypeExtension(FileType fileType) =>
    ".${_storageName(fileType.name)}";

String _storageName(String name) {
  final safe = name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9_-]'), "");
  return safe.isEmpty ? "bin" : safe;
}

String? fileTypeToMimeType(FileType fileType) =>
    fileType == FileType.pdf ? "application/pdf" : null;
