/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:drift/drift.dart';
import 'package:sheetopia/data/services/database/exercises_table.dart';
import 'package:sheetopia/data/services/database/scores_table.dart';

class TagType {
  static const score = TagType._("score");
  static const exercise = TagType._("exercise");

  static const known = [score, exercise];

  final String name;

  const TagType._(this.name);

  factory TagType.byName(String name) =>
      known.firstWhere((t) => t.name == name, orElse: () => TagType._(name));

  bool get isKnown => known.contains(this);

  @override
  bool operator ==(Object other) => other is TagType && other.name == name;

  @override
  int get hashCode => name.hashCode;

  @override
  String toString() => name;
}

class TagTypeConverter extends TypeConverter<TagType, String>
    with JsonTypeConverter<TagType, String> {
  const TagTypeConverter();

  @override
  TagType fromSql(String fromDb) => TagType.byName(fromDb);

  @override
  String toSql(TagType value) => value.name;
}

class TagsTable extends Table {
  late final id = text()();
  late final name = text()();
  late final color = integer()();
  late final type = text()
      .map(const TagTypeConverter())
      .withDefault(Constant(TagType.score.name))();

  @override
  String? get tableName => "tags";

  @override
  Set<Column<Object>>? get primaryKey => {id};
}

@TableIndex(name: "score_tags_tag_index", columns: {#tag})
class ScoreTagsTable extends Table {
  late final score = text().references(
    ScoresTable,
    #id,
    onDelete: KeyAction.cascade,
    initiallyDeferred: true,
  )();
  late final tag = text().references(
    TagsTable,
    #id,
    onDelete: KeyAction.cascade,
    initiallyDeferred: true,
  )();

  @override
  String? get tableName => "score_tags";

  @override
  Set<Column<Object>>? get primaryKey => {score, tag};
}

@TableIndex(name: "exercise_tags_tag_index", columns: {#tag})
class ExerciseTagsTable extends Table {
  late final exercise = text().references(
    ExercisesTable,
    #id,
    onDelete: KeyAction.cascade,
    initiallyDeferred: true,
  )();
  late final tag = text().references(
    TagsTable,
    #id,
    onDelete: KeyAction.cascade,
    initiallyDeferred: true,
  )();

  @override
  String? get tableName => "exercise_tags";

  @override
  Set<Column<Object>>? get primaryKey => {exercise, tag};
}
