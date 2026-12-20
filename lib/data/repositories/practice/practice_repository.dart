/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:ui';

import 'package:drift/drift.dart';
import 'package:rxdart/rxdart.dart';
import 'package:sheetopia/data/repositories/practice/exercise.dart';
import 'package:sheetopia/data/repositories/practice/exercise_category.dart';
import 'package:sheetopia/data/repositories/practice/practice_progress.dart';
import 'package:sheetopia/data/repositories/practice/practice_record.dart';
import 'package:sheetopia/data/repositories/practice/practice_routine.dart';
import 'package:sheetopia/data/repositories/scores/difficulty.dart';
import 'package:sheetopia/data/repositories/scores/filter_match_type.dart';
import 'package:sheetopia/data/repositories/scores/score.dart';
import 'package:sheetopia/data/repositories/scores/scores_repository.dart';
import 'package:sheetopia/data/repositories/scores/tag.dart';
import 'package:sheetopia/data/services/database/database.dart';
import 'package:sheetopia/data/services/database/scores_table.dart';
import 'package:sheetopia/utils/compare_names.dart';

typedef ExercisePracticeTotal = ({
  String exerciseId,
  String name,
  Duration duration,
  bool deleted,
});

class PracticeRepository {
  final Database _db;
  final ScoresRepository _scoresRepo;

  final BehaviorSubject<({Set<String> changed, bool needsUpload})>
  _updatedExerciseIds = BehaviorSubject();

  Stream<Set<String>> get updatedExerciseIds =>
      _updatedExerciseIds.stream.map((event) => event.changed);

  Stream<Set<String>> get locallyUpdatedExerciseIds => _updatedExerciseIds
      .stream
      .where((event) => event.needsUpload)
      .map((event) => event.changed);

  final BehaviorSubject<({Set<String> changed, bool needsUpload})>
  _updatedCategoryIds = BehaviorSubject();

  Stream<Set<String>> get updatedCategoryIds =>
      _updatedCategoryIds.stream.map((event) => event.changed);

  Stream<Set<String>> get locallyUpdatedCategoryIds => _updatedCategoryIds
      .stream
      .where((event) => event.needsUpload)
      .map((event) => event.changed);

  final BehaviorSubject<({Set<String> changed, bool needsUpload})>
  _updatedRoutineIds = BehaviorSubject();

  Stream<Set<String>> get updatedRoutineIds =>
      _updatedRoutineIds.stream.map((event) => event.changed);

  Stream<Set<String>> get locallyUpdatedRoutineIds => _updatedRoutineIds.stream
      .where((event) => event.needsUpload)
      .map((event) => event.changed);

  final BehaviorSubject<({Set<String> changed, bool needsUpload})>
  _updatedRecordIds = BehaviorSubject();

  Stream<Set<String>> get updatedRecordIds =>
      _updatedRecordIds.stream.map((event) => event.changed);

  Stream<Set<String>> get locallyUpdatedRecordIds => _updatedRecordIds.stream
      .where((event) => event.needsUpload)
      .map((event) => event.changed);

  final Duration minRecordDuration;

  PracticeRepository({
    required this._db,
    required this._scoresRepo,
    this.minRecordDuration = const Duration(seconds: 3),
  }) {
    _scoresRepo.deletedScoreIds.listen(removeDeletedScoreEntries);
    _scoresRepo.untaggedExerciseIds.listen(
      (ids) => _updatedExerciseIds.add((changed: ids, needsUpload: false)),
    );
  }

  static final _whitespaceRegex = RegExp(r'\s+');

  Iterable<String> _searchWords(String filter) {
    filter = filter.trim();
    if (filter.isEmpty) return const [];
    return filter.split(_whitespaceRegex);
  }

  Expression<bool> _matchHaving(
    FilterMatchType type,
    Expression<int> matchingCount,
    Expression<int> totalCount,
    int selectedLen,
  ) {
    switch (type) {
      case FilterMatchType.any:
        return matchingCount.isBiggerThanValue(0);
      case FilterMatchType.all:
        return matchingCount.equals(selectedLen);
      case FilterMatchType.exact:
        return matchingCount.equals(selectedLen) &
            totalCount.equals(selectedLen);
    }
  }

  List<Join> _filterJoins({
    required Iterable<String> tagIds,
    required FilterMatchType tagMatch,
  }) {
    final tagsSubQ = _db.selectOnly(_db.exerciseTagsTable).join([]);
    tagsSubQ.addColumns([_db.exerciseTagsTable.exercise]);
    tagsSubQ.groupBy(
      [_db.exerciseTagsTable.exercise],
      having: _matchHaving(
        tagMatch,
        _db.exerciseTagsTable.tag.count(
          distinct: true,
          filter: _db.exerciseTagsTable.tag.isIn(tagIds),
        ),
        _db.exerciseTagsTable.tag.count(distinct: true),
        tagIds.length,
      ),
    );
    final assignedToTags = Subquery(tagsSubQ, 'assigned_to_tags');

    return [
      leftOuterJoin(
        _db.exerciseCategoriesTable,
        _db.exerciseCategoriesTable.id.equalsExp(_db.exercisesTable.category),
      ),
      if (tagIds.isNotEmpty)
        innerJoin(
          assignedToTags,
          assignedToTags
              .ref(_db.exerciseTagsTable.exercise)
              .equalsExp(_db.exercisesTable.id),
          useColumns: false,
        ),
    ];
  }

  void _applyExerciseFilters(
    JoinedSelectStatement q,
    Iterable<String> searchWords,
    String? categoryId,
    String instrument,
    String source,
    Iterable<Difficulty?> difficulties,
  ) {
    for (final word in searchWords) {
      q.where(_db.exercisesTable.name.contains(word));
    }
    if (difficulties.isNotEmpty) {
      final levels = difficulties.nonNulls.map((d) => d.level);
      q.where(
        difficulties.contains(null)
            ? _db.exercisesTable.difficulty.isNull() |
                  _db.exercisesTable.difficulty.isIn(levels)
            : _db.exercisesTable.difficulty.isIn(levels),
      );
    }
    if (categoryId != null) {
      q.where(_db.exercisesTable.category.equals(categoryId));
    }
    if (instrument.isNotEmpty) {
      q.where(_db.exercisesTable.instrument.equals(instrument));
    }
    if (source.isNotEmpty) {
      q.where(_db.exercisesTable.source.equals(source));
    }
  }

  List<OrderingTerm> get _exerciseOrdering => [
    OrderingTerm.asc(
      _db.exerciseCategoriesTable.position,
      nulls: NullsOrder.last,
    ),
    OrderingTerm.asc(_db.exerciseCategoriesTable.id),
    OrderingTerm.asc(_db.exercisesTable.name.lower()),
    OrderingTerm.asc(_db.exercisesTable.id),
  ];

  Future<int> countExercises({
    String filter = "",
    String? categoryId,
    String instrument = "",
    String source = "",
    Iterable<Difficulty?> difficulties = const [],
    Iterable<String> tagIds = const [],
    FilterMatchType tagMatch = FilterMatchType.all,
  }) async {
    final countExpr = _db.exercisesTable.id.count(distinct: true);
    final q = _db
        .selectOnly(_db.exercisesTable)
        .join(_filterJoins(tagIds: tagIds, tagMatch: tagMatch));
    q.addColumns([countExpr]);
    _applyExerciseFilters(
      q,
      _searchWords(filter),
      categoryId,
      instrument,
      source,
      difficulties,
    );
    return (await q.getSingle()).read(countExpr) ?? 0;
  }

  Future<List<String>> getExerciseIds({
    String filter = "",
    String? categoryId,
    String instrument = "",
    String source = "",
    Iterable<Difficulty?> difficulties = const [],
    Iterable<String> tagIds = const [],
    FilterMatchType tagMatch = FilterMatchType.all,
  }) async {
    final q = _db
        .selectOnly(_db.exercisesTable)
        .join(_filterJoins(tagIds: tagIds, tagMatch: tagMatch));
    q.addColumns([_db.exercisesTable.id]);
    _applyExerciseFilters(
      q,
      _searchWords(filter),
      categoryId,
      instrument,
      source,
      difficulties,
    );
    q.orderBy(_exerciseOrdering);
    final rows = await q.get();
    return rows.map((row) => row.read(_db.exercisesTable.id)!).toList();
  }

  Future<List<Exercise>> getExercises({
    required int size,
    int offset = 0,
    String filter = "",
    String? categoryId,
    String instrument = "",
    String source = "",
    Iterable<Difficulty?> difficulties = const [],
    Iterable<String> tagIds = const [],
    FilterMatchType tagMatch = FilterMatchType.all,
  }) async {
    final q = _db
        .select(_db.exercisesTable)
        .join(_filterJoins(tagIds: tagIds, tagMatch: tagMatch));
    _applyExerciseFilters(
      q,
      _searchWords(filter),
      categoryId,
      instrument,
      source,
      difficulties,
    );
    q.orderBy(_exerciseOrdering);
    q.limit(size, offset: offset);

    final rows = [
      for (final row in await q.get())
        (
          row.readTable(_db.exercisesTable),
          row.readTableOrNull(_db.exerciseCategoriesTable),
        ),
    ];
    final tags = await _getExercisesTags(rows.map((r) => r.$1.id));

    return [
      for (final (exercise, category) in rows)
        Exercise(
          id: exercise.id,
          name: exercise.name,
          category: category == null
              ? null
              : ExerciseCategory(id: category.id, name: category.name),
          instrument: exercise.instrument,
          difficulty: Difficulty.fromLevel(exercise.difficulty),
          tags: tags[exercise.id] ?? const [],
          description: exercise.description,
          source: exercise.source,
          sourceLink: exercise.sourceLink,
        ),
    ];
  }

  Future<List<ExerciseCategory>> getAllCategories() async {
    return (await _orderedCategories())
        .map((c) => ExerciseCategory(id: c.id, name: c.name))
        .toList();
  }

  Future<ExerciseCategory?> getCategory(String categoryId) async {
    final row = await _db.managers.exerciseCategoriesTable
        .filter((f) => f.id(categoryId))
        .getSingleOrNull();
    if (row == null) return null;
    return ExerciseCategory(id: row.id, name: row.name);
  }

  Future<Map<String, int>> countExercisesPerCategory() async {
    final countExpr = _db.exercisesTable.id.count();
    final q = _db.selectOnly(_db.exercisesTable)
      ..addColumns([_db.exercisesTable.category, countExpr])
      ..where(_db.exercisesTable.category.isNotNull())
      ..groupBy([_db.exercisesTable.category]);
    return {
      for (final row in await q.get())
        row.read(_db.exercisesTable.category)!: row.read(countExpr) ?? 0,
    };
  }

  Future<ExerciseCategory> createCategory(String name) async {
    final categoryId = _db.newId();
    await _db.transaction(() async {
      final maxPosition = _db.exerciseCategoriesTable.position.max();
      final q = _db.selectOnly(_db.exerciseCategoriesTable)
        ..addColumns([maxPosition]);
      final position = ((await q.getSingle()).read(maxPosition) ?? -1) + 1;
      await _db.managers.exerciseCategoriesTable.create(
        (o) => o(
          id: categoryId,
          name: name,
          position: position,
          updatedAt: Value(DateTime.now().toUtc()),
        ),
      );
    });
    _updatedCategoryIds.add((changed: {categoryId}, needsUpload: true));
    return ExerciseCategory(id: categoryId, name: name);
  }

  Future<void> renameCategory(String categoryId, String name) async {
    await _db.managers.exerciseCategoriesTable
        .filter((f) => f.id(categoryId))
        .update(
          (o) => o(
            name: Value(name),
            updatedAt: Value(DateTime.now().toUtc()),
            uploaded: const Value(false),
          ),
        );
    _updatedCategoryIds.add((changed: {categoryId}, needsUpload: true));
  }

  Future<void> deleteCategory(String categoryId) async {
    final exerciseIds = <String>{};
    final movedIds = <String>{};
    await _db.transaction(() async {
      final query = _db.select(_db.exercisesTable)
        ..where((t) => t.category.equals(categoryId));
      exerciseIds.addAll((await query.get()).map((e) => e.id));
      if (exerciseIds.isNotEmpty) {
        await _db.managers.exercisesTable
            .filter((f) => f.id.isIn(exerciseIds))
            .update(
              (o) => o(
                category: const Value(null),
                updatedAt: Value(DateTime.now().toUtc()),
                uploaded: const Value(false),
              ),
            );
      }
      await _db.managers.exerciseCategoriesTable
          .filter((f) => f.id(categoryId))
          .delete();
      await _db.managers.deletedExerciseCategoriesTable.create(
        (o) =>
            o(categoryId: categoryId, deletedAt: Value(DateTime.now().toUtc())),
        onConflict: DoUpdate.withExcluded(
          (old, excluded) => DeletedExerciseCategoriesTableCompanion.custom(
            deletedAt: excluded.deletedAt,
          ),
        ),
      );
      movedIds.addAll(
        await _writeCategoryPositions(await _orderedCategories()),
      );
    });
    if (exerciseIds.isNotEmpty) {
      _updatedExerciseIds.add((changed: exerciseIds, needsUpload: true));
    }
    _updatedCategoryIds.add((
      changed: {categoryId, ...movedIds},
      needsUpload: true,
    ));
  }

  Future<void> moveCategory(int from, int to) async {
    final movedIds = <String>{};
    await _db.transaction(() async {
      final categories = await _orderedCategories();
      if (from < 0 || from >= categories.length) return;
      if (to < 0 || to >= categories.length) return;
      categories.insert(to, categories.removeAt(from));
      movedIds.addAll(await _writeCategoryPositions(categories));
    });
    if (movedIds.isEmpty) return;
    _updatedCategoryIds.add((changed: movedIds, needsUpload: true));
  }

  Future<List<ExerciseCategoriesTableData>> _orderedCategories() async {
    final query = _db.select(_db.exerciseCategoriesTable)
      ..orderBy([
        (t) => OrderingTerm.asc(t.position),
        (t) => OrderingTerm.asc(t.name.lower()),
        (t) => OrderingTerm.asc(t.name),
        (t) => OrderingTerm.asc(t.id),
      ]);
    return await query.get();
  }

  Future<Set<String>> _writeCategoryPositions(
    List<ExerciseCategoriesTableData> categories,
  ) async {
    final changed = <String>{};
    for (final (position, category) in categories.indexed) {
      if (category.position == position) continue;
      await _db.managers.exerciseCategoriesTable
          .filter((f) => f.id(category.id))
          .update(
            (o) => o(
              position: Value(position),
              updatedAt: Value(DateTime.now().toUtc()),
              uploaded: const Value(false),
            ),
          );
      changed.add(category.id);
    }
    return changed;
  }

  Future<Exercise?> getExercise(String exerciseId) async {
    final query = _db.select(_db.exercisesTable).join([
      leftOuterJoin(
        _db.exerciseCategoriesTable,
        _db.exerciseCategoriesTable.id.equalsExp(_db.exercisesTable.category),
      ),
    ])..where(_db.exercisesTable.id.equals(exerciseId));
    final row = await query.getSingleOrNull();
    if (row == null) return null;

    final exercise = row.readTable(_db.exercisesTable);
    final category = row.readTableOrNull(_db.exerciseCategoriesTable);

    return Exercise(
      id: exercise.id,
      name: exercise.name,
      category: category == null
          ? null
          : ExerciseCategory(id: category.id, name: category.name),
      instrument: exercise.instrument,
      difficulty: Difficulty.fromLevel(exercise.difficulty),
      tags: await _getExerciseTags(exercise.id),
      description: exercise.description,
      source: exercise.source,
      sourceLink: exercise.sourceLink,
    );
  }

  Future<List<Tag>> _getExerciseTags(String exerciseId) async {
    return (await _db.managers.tagsTable
            .filter(
              (f) => f.exerciseTagsTableRefs((f) => f.exercise.id(exerciseId)),
            )
            .get())
        .map(
          (t) => Tag(
            id: t.id,
            name: t.name,
            color: Color(t.color),
            type: t.type,
            updatedAt: t.updatedAt.toUtc(),
          ),
        )
        .toList()
      ..sort(Tag.compareByName);
  }

  Future<Map<String, List<Tag>>> _getExercisesTags(
    Iterable<String> exerciseIds,
  ) async {
    if (exerciseIds.isEmpty) return const {};
    final exerciseTags = <String, List<Tag>>{};

    final tags = await _db.managers.tagsTable
        .filter(
          (f) =>
              f.exerciseTagsTableRefs((f) => f.exercise.id.isIn(exerciseIds)),
        )
        .withReferences((prefetch) => prefetch(exerciseTagsTableRefs: true))
        .get(distinct: true);
    for (final t in tags) {
      final tag = Tag(
        id: t.$1.id,
        name: t.$1.name,
        color: Color(t.$1.color),
        type: t.$1.type,
        updatedAt: t.$1.updatedAt.toUtc(),
      );
      final refs =
          t.$2.exerciseTagsTableRefs.prefetchedData ??
          <ExerciseTagsTableData>[];
      for (final ref in refs) {
        (exerciseTags[ref.exercise] ??= []).add(tag);
      }
    }
    for (final tags in exerciseTags.values) {
      tags.sort(Tag.compareByName);
    }

    return exerciseTags;
  }

  Future<String> createExercise({
    required String name,
    required String description,
    required String instrument,
    required String source,
    required String sourceLink,
    required Iterable<String> tagIds,
    Iterable<String> scoreIds = const [],
    String? categoryId,
    Difficulty? difficulty,
  }) async {
    final exerciseId = _db.newId();
    await _db.transaction(() async {
      await _db.managers.exercisesTable.create(
        (o) => o(
          id: exerciseId,
          name: name,
          category: Value(categoryId),
          description: description.isNotEmpty
              ? Value(description)
              : const Value(null),
          instrument: instrument.isNotEmpty
              ? Value(instrument)
              : const Value(null),
          source: source.isNotEmpty ? Value(source) : const Value(null),
          sourceLink: source.isNotEmpty && sourceLink.isNotEmpty
              ? Value(sourceLink)
              : const Value(null),
          difficulty: Value(difficulty?.level),
          updatedAt: Value(DateTime.now().toUtc()),
        ),
      );
      if (tagIds.isNotEmpty) {
        await _db.managers.exerciseTagsTable.bulkCreate(
          (o) => tagIds.map((id) => o(exercise: exerciseId, tag: id)),
          onConflict: DoNothing(),
        );
      }
      if (scoreIds.isNotEmpty) {
        await _db.managers.exerciseScoresTable.bulkCreate(
          (o) => scoreIds.indexed.map(
            (e) => o(exercise: exerciseId, score: e.$2, position: e.$1),
          ),
        );
        await _db.managers.scoresTable
            .filter(
              (s) =>
                  s.type.equals(ScoreType.exercise) &
                  s.status.equals(ScoreStatus.uncreatedParent) &
                  s.id.isIn(scoreIds),
            )
            .update((o) => o(status: const Value(ScoreStatus.created)));
      }
    });
    _updatedExerciseIds.add((changed: {exerciseId}, needsUpload: true));
    return exerciseId;
  }

  Future<void> updateExercise(
    String exerciseId, {
    String? name,
    required String description,
    required String instrument,
    ({String name, String link})? source,
  }) async {
    await _db.managers.exercisesTable
        .filter((f) => f.id(exerciseId))
        .update(
          (o) => o(
            name: name != null ? Value(name) : const Value.absent(),
            source: source != null
                ? Value(source.name.isNotEmpty ? source.name : null)
                : const Value.absent(),
            sourceLink: source != null
                ? Value(
                    source.name.isNotEmpty && source.link.isNotEmpty
                        ? source.link
                        : null,
                  )
                : const Value.absent(),
            description: description.isNotEmpty
                ? Value(description)
                : const Value(null),
            instrument: instrument.isNotEmpty
                ? Value(instrument)
                : const Value(null),
            updatedAt: Value(DateTime.now().toUtc()),
            uploaded: const Value(false),
          ),
        );
    _updatedExerciseIds.add((changed: {exerciseId}, needsUpload: true));
  }

  Future<void> updateExerciseCategory(
    String exerciseId,
    String? categoryId,
  ) async {
    await _db.managers.exercisesTable
        .filter((f) => f.id(exerciseId))
        .update(
          (o) => o(
            category: Value(categoryId),
            updatedAt: Value(DateTime.now().toUtc()),
            uploaded: const Value(false),
          ),
        );
    _updatedExerciseIds.add((changed: {exerciseId}, needsUpload: true));
  }

  Future<void> updateExerciseSource(
    String exerciseId, {
    required String source,
    required String sourceLink,
  }) async {
    await _db.managers.exercisesTable
        .filter((f) => f.id(exerciseId))
        .update(
          (o) => o(
            source: source.isNotEmpty ? Value(source) : const Value(null),
            sourceLink: source.isNotEmpty && sourceLink.isNotEmpty
                ? Value(sourceLink)
                : const Value(null),
            updatedAt: Value(DateTime.now().toUtc()),
            uploaded: const Value(false),
          ),
        );
    _updatedExerciseIds.add((changed: {exerciseId}, needsUpload: true));
  }

  Future<void> bulkUpdateExerciseCategory(
    Iterable<String> exerciseIds,
    String? categoryId,
  ) async {
    if (exerciseIds.isEmpty) return;
    await _db.managers.exercisesTable
        .filter((f) => f.id.isIn(exerciseIds))
        .update(
          (o) => o(
            category: Value(categoryId),
            updatedAt: Value(DateTime.now().toUtc()),
            uploaded: const Value(false),
          ),
        );
    _updatedExerciseIds.add((changed: exerciseIds.toSet(), needsUpload: true));
  }

  Future<void> updateExerciseDifficulty(
    String exerciseId,
    Difficulty? difficulty,
  ) async {
    await bulkUpdateExerciseDifficulty([exerciseId], difficulty);
  }

  Future<void> bulkUpdateExerciseDifficulty(
    Iterable<String> exerciseIds,
    Difficulty? difficulty,
  ) async {
    if (exerciseIds.isEmpty) return;
    await _db.managers.exercisesTable
        .filter((f) => f.id.isIn(exerciseIds))
        .update(
          (o) => o(
            difficulty: Value(difficulty?.level),
            updatedAt: Value(DateTime.now().toUtc()),
            uploaded: const Value(false),
          ),
        );
    _updatedExerciseIds.add((changed: exerciseIds.toSet(), needsUpload: true));
  }

  Future<void> bulkUpdateExerciseInstrument(
    Iterable<String> exerciseIds,
    String instrument,
  ) async {
    if (exerciseIds.isEmpty) return;
    await _db.managers.exercisesTable
        .filter((f) => f.id.isIn(exerciseIds))
        .update(
          (o) => o(
            instrument: instrument.isNotEmpty
                ? Value(instrument)
                : const Value(null),
            updatedAt: Value(DateTime.now().toUtc()),
            uploaded: const Value(false),
          ),
        );
    _updatedExerciseIds.add((changed: exerciseIds.toSet(), needsUpload: true));
  }

  Future<void> bulkUpdateExerciseSource(
    Iterable<String> exerciseIds, {
    required String source,
    required String sourceLink,
  }) async {
    if (exerciseIds.isEmpty) return;
    await _db.managers.exercisesTable
        .filter((f) => f.id.isIn(exerciseIds))
        .update(
          (o) => o(
            source: source.isNotEmpty ? Value(source) : const Value(null),
            sourceLink: source.isNotEmpty && sourceLink.isNotEmpty
                ? Value(sourceLink)
                : const Value(null),
            updatedAt: Value(DateTime.now().toUtc()),
            uploaded: const Value(false),
          ),
        );
    _updatedExerciseIds.add((changed: exerciseIds.toSet(), needsUpload: true));
  }

  Future<void> bulkEditExerciseTags(
    Iterable<String> exerciseIds,
    Iterable<String> addTagIds,
    Iterable<String> removeTagIds,
  ) async {
    if (exerciseIds.isEmpty) return;
    await _db.transaction(() async {
      if (addTagIds.isNotEmpty) {
        await _db.managers.exerciseTagsTable.bulkCreate(
          (o) => exerciseIds.expand(
            (e) => addTagIds.map((t) => o(exercise: e, tag: t)),
          ),
          onConflict: DoNothing(),
        );
      }
      if (removeTagIds.isNotEmpty) {
        await _db.managers.exerciseTagsTable
            .filter(
              (f) =>
                  f.exercise.id.isIn(exerciseIds) & f.tag.id.isIn(removeTagIds),
            )
            .delete();
      }
      await _db.managers.exercisesTable
          .filter((f) => f.id.isIn(exerciseIds))
          .update(
            (o) => o(
              updatedAt: Value(DateTime.now().toUtc()),
              uploaded: const Value(false),
            ),
          );
    });
    _updatedExerciseIds.add((changed: exerciseIds.toSet(), needsUpload: true));
  }

  Future<void> addExerciseTags(
    String exerciseId,
    Iterable<String> tagIds,
  ) async {
    if (tagIds.isEmpty) return;
    await _db.transaction(() async {
      await _db.managers.exerciseTagsTable.bulkCreate(
        (o) => tagIds.map((id) => o(exercise: exerciseId, tag: id)),
        onConflict: DoNothing(),
      );
      await _markUpdated(exerciseId);
    });
    _updatedExerciseIds.add((changed: {exerciseId}, needsUpload: true));
  }

  Future<void> removeExerciseTag(String exerciseId, String tagId) async {
    await _db.transaction(() async {
      await _db.managers.exerciseTagsTable
          .filter((f) => f.exercise.id(exerciseId) & f.tag.id(tagId))
          .delete();
      await _markUpdated(exerciseId);
    });
    _updatedExerciseIds.add((changed: {exerciseId}, needsUpload: true));
  }

  Future<List<String>> getExerciseScoreIds(String exerciseId) async {
    final query =
        _db.select(_db.exerciseScoresTable).join([
            innerJoin(
              _db.scoresTable,
              _db.scoresTable.id.equalsExp(_db.exerciseScoresTable.score),
            ),
          ])
          ..where(_db.exerciseScoresTable.exercise.equals(exerciseId))
          ..orderBy([OrderingTerm.asc(_db.exerciseScoresTable.position)]);
    return [
      for (final row in await query.get())
        row.readTable(_db.exerciseScoresTable).score,
    ];
  }

  Future<List<Score>> getExerciseScores(String exerciseId) async {
    final query =
        _db.select(_db.exerciseScoresTable).join([
            innerJoin(
              _db.scoresTable,
              _db.scoresTable.id.equalsExp(_db.exerciseScoresTable.score),
            ),
          ])
          ..where(_db.exerciseScoresTable.exercise.equals(exerciseId))
          ..orderBy([OrderingTerm.asc(_db.exerciseScoresTable.position)]);
    return _scoresRepo.hydrateScores([
      for (final row in await query.get()) row.readTable(_db.scoresTable),
    ]);
  }

  Future<void> setExerciseScores(
    String exerciseId,
    List<String> scoreIds,
  ) async {
    Iterable<String?> scoreIdsToDelete = {};
    await _db.transaction(() async {
      final oldScores = await getExerciseScoreIds(exerciseId);

      await _db.managers.exerciseScoresTable
          .filter((f) => f.exercise.id(exerciseId))
          .delete();
      await _db.managers.exerciseScoresTable.bulkCreate(
        (o) => scoreIds.indexed.map(
          (e) => o(exercise: exerciseId, score: e.$2, position: e.$1),
        ),
      );

      final linkedScoreIdsQuery = _db.selectOnly(_db.exerciseScoresTable)
        ..addColumns([_db.exerciseScoresTable.score])
        ..where(_db.exerciseScoresTable.exercise.equals(exerciseId));

      scoreIdsToDelete =
          (await (_db.selectOnly(_db.scoresTable)
                    ..addColumns([_db.scoresTable.id])
                    ..where(
                      _db.scoresTable.id.isIn(oldScores) &
                          _db.scoresTable.type.equalsValue(ScoreType.exercise) &
                          _db.scoresTable.id.isNotInQuery(linkedScoreIdsQuery),
                    ))
                  .get())
              .map((rs) => rs.read(_db.scoresTable.id));

      await _markUpdated(exerciseId);
    });
    await _scoresRepo.deleteScores(scoreIdsToDelete.nonNulls.toSet());
    _updatedExerciseIds.add((changed: {exerciseId}, needsUpload: true));
  }

  Future<void> removeDeletedScoreEntries(Set<String> scoreIds) async {
    if (scoreIds.isEmpty) return;
    final affected = <String>{};
    final affectedRoutines = <String>{};
    await _db.transaction(() async {
      final routine = _db.practiceRoutineEntriesTable.routine;
      final routineQuery =
          _db.selectOnly(_db.practiceRoutineEntriesTable, distinct: true)
            ..addColumns([routine])
            ..where(
              _db.practiceRoutineEntriesTable.defaultScore.isIn(scoreIds),
            );
      affectedRoutines.addAll(
        (await routineQuery.get()).map((row) => row.read(routine)!),
      );
      if (affectedRoutines.isNotEmpty) {
        await _db.managers.practiceRoutineEntriesTable
            .filter((f) => f.defaultScore.isIn(scoreIds))
            .update((o) => o(defaultScore: const Value(null)));
        for (final routineId in affectedRoutines) {
          await _markRoutineUpdated(routineId);
        }
      }

      final exercise = _db.exerciseScoresTable.exercise;
      final query = _db.selectOnly(_db.exerciseScoresTable, distinct: true)
        ..addColumns([exercise])
        ..where(_db.exerciseScoresTable.score.isIn(scoreIds));
      affected.addAll((await query.get()).map((row) => row.read(exercise)!));
      if (affected.isEmpty) return;
      await _db.managers.exerciseScoresTable
          .filter((f) => f.score.isIn(scoreIds))
          .delete();
      await _db.managers.exercisesTable
          .filter((f) => f.id.isIn(affected))
          .update(
            (o) => o(
              updatedAt: Value(DateTime.now().toUtc()),
              uploaded: const Value(false),
            ),
          );
    });
    if (affectedRoutines.isNotEmpty) {
      _updatedRoutineIds.add((changed: affectedRoutines, needsUpload: true));
    }
    if (affected.isEmpty) return;
    _updatedExerciseIds.add((changed: affected, needsUpload: true));
  }

  Future<void> deleteExercise(String exerciseId) =>
      deleteExercises({exerciseId});

  Future<void> deleteExercises(Set<String> exerciseIds) async {
    if (exerciseIds.isEmpty) return;
    Iterable<String?> scoreIdsToDelete = {};
    final routineIds = <String>{};
    await _db.transaction(() async {
      routineIds.addAll(
        await _db.managers.practiceRoutineEntriesTable
            .filter((f) => f.exercise.id.isIn(exerciseIds))
            .map((e) => e.routine)
            .get(),
      );
      if (routineIds.isNotEmpty) {
        await _db.managers.practiceRoutineEntriesTable
            .filter((f) => f.exercise.id.isIn(exerciseIds))
            .delete();
        for (final routineId in routineIds) {
          await _renumberRoutineEntries(routineId);
        }
        await _db.managers.practiceRoutinesTable
            .filter((f) => f.id.isIn(routineIds))
            .update(
              (o) => o(
                updatedAt: Value(DateTime.now().toUtc()),
                uploaded: const Value(false),
              ),
            );
      }
      final q =
          (_db.selectOnly(
            _db.exerciseScoresTable,
          )..addColumns([_db.exerciseScoresTable.score])).join([
            innerJoin(
              _db.scoresTable,
              _db.scoresTable.id.equalsExp(_db.exerciseScoresTable.score),
            ),
          ]);

      scoreIdsToDelete =
          (await (q..where(
                    _db.scoresTable.type.equalsValue(ScoreType.exercise) &
                        _db.exerciseScoresTable.exercise.isIn(exerciseIds),
                  ))
                  .get())
              .map((s) => s.read(_db.exerciseScoresTable.score))
              .where((id) => id != null)
              .map((id) => id!);
      await _db.managers.exercisesTable
          .filter((f) => f.id.isIn(exerciseIds))
          .delete();
      await _db.managers.deletedExercisesTable.bulkCreate(
        (o) => exerciseIds.map(
          (exerciseId) => o(
            exerciseId: exerciseId,
            deletedAt: Value(DateTime.now().toUtc()),
          ),
        ),
        onConflict: DoUpdate.withExcluded(
          (old, excluded) => DeletedExercisesTableCompanion.custom(
            deletedAt: excluded.deletedAt,
          ),
        ),
      );
    });
    await _scoresRepo.deleteScores(scoreIdsToDelete.nonNulls.toSet());
    _updatedExerciseIds.add((changed: exerciseIds, needsUpload: true));
    if (routineIds.isNotEmpty) {
      _updatedRoutineIds.add((changed: routineIds, needsUpload: true));
    }
  }

  Future<List<String>> getInstruments({String filter = "", int? size}) async {
    final exerciseQuery = _db.selectOnly(_db.exercisesTable, distinct: true)
      ..addColumns([_db.exercisesTable.instrument])
      ..where(_db.exercisesTable.instrument.isNotNull());
    final scoreQuery = _db.selectOnly(_db.instrumentsTable, distinct: true)
      ..addColumns([_db.instrumentsTable.instrument]);
    if (filter.isNotEmpty) {
      exerciseQuery.where(_db.exercisesTable.instrument.contains(filter));
      scoreQuery.where(_db.instrumentsTable.instrument.contains(filter));
    }
    return _merge([
      ...(await exerciseQuery.get()).map(
        (r) => r.read(_db.exercisesTable.instrument)!,
      ),
      ...(await scoreQuery.get()).map(
        (r) => r.read(_db.instrumentsTable.instrument)!,
      ),
    ], size);
  }

  Future<List<String>> getSources({String filter = "", int? size}) async {
    final exerciseQuery = _db.selectOnly(_db.exercisesTable, distinct: true)
      ..addColumns([_db.exercisesTable.source])
      ..where(_db.exercisesTable.source.isNotNull());
    final scoreQuery = _db.selectOnly(_db.scoresTable, distinct: true)
      ..addColumns([_db.scoresTable.source])
      ..where(_db.scoresTable.source.isNotNull());
    if (filter.isNotEmpty) {
      exerciseQuery.where(_db.exercisesTable.source.contains(filter));
      scoreQuery.where(_db.scoresTable.source.contains(filter));
    }
    return _merge([
      ...(await exerciseQuery.get()).map(
        (r) => r.read(_db.exercisesTable.source)!,
      ),
      ...(await scoreQuery.get()).map((r) => r.read(_db.scoresTable.source)!),
    ], size);
  }

  List<String> _merge(Iterable<String> values, int? size) {
    final merged = values.toSet().toList()..sort(compareNames);
    if (size == null || merged.length <= size) return merged;
    return merged.sublist(0, size);
  }

  Expression<bool> _routineInstrumentFilter(String instrument) {
    final q = _db.selectOnly(_db.practiceRoutineEntriesTable).join([
      innerJoin(
        _db.exercisesTable,
        _db.exercisesTable.id.equalsExp(
          _db.practiceRoutineEntriesTable.exercise,
        ),
        useColumns: false,
      ),
    ]);
    q.addColumns([_db.practiceRoutineEntriesTable.routine]);
    q.where(_db.exercisesTable.instrument.equals(instrument));
    return _db.practiceRoutinesTable.id.isInQuery(q);
  }

  Expression<bool> _routineSourceFilter(String source) {
    final q = _db.selectOnly(_db.practiceRoutineEntriesTable).join([
      innerJoin(
        _db.exercisesTable,
        _db.exercisesTable.id.equalsExp(
          _db.practiceRoutineEntriesTable.exercise,
        ),
        useColumns: false,
      ),
    ]);
    q.addColumns([_db.practiceRoutineEntriesTable.routine]);
    q.where(_db.exercisesTable.source.equals(source));
    return _db.practiceRoutinesTable.id.isInQuery(q);
  }

  Expression<bool> _routineTagFilter(
    Iterable<String> tagIds,
    FilterMatchType tagMatch,
  ) {
    final tag = _db.exerciseTagsTable.tag;
    final q = _db.selectOnly(_db.practiceRoutineEntriesTable).join([
      innerJoin(
        _db.exerciseTagsTable,
        _db.exerciseTagsTable.exercise.equalsExp(
          _db.practiceRoutineEntriesTable.exercise,
        ),
        useColumns: false,
      ),
    ]);
    q.addColumns([_db.practiceRoutineEntriesTable.routine]);
    q.groupBy(
      [_db.practiceRoutineEntriesTable.routine],
      having: _matchHaving(
        tagMatch,
        tag.count(distinct: true, filter: tag.isIn(tagIds)),
        tag.count(distinct: true),
        tagIds.length,
      ),
    );
    return _db.practiceRoutinesTable.id.isInQuery(q);
  }

  void _applyRoutineFilters(
    JoinedSelectStatement q,
    String filter,
    String instrument,
    String source,
    Iterable<String> tagIds,
    FilterMatchType tagMatch,
  ) {
    for (final word in _searchWords(filter)) {
      q.where(_db.practiceRoutinesTable.name.contains(word));
    }
    if (instrument.isNotEmpty) {
      q.where(_routineInstrumentFilter(instrument));
    }
    if (source.isNotEmpty) {
      q.where(_routineSourceFilter(source));
    }
    if (tagIds.isNotEmpty) {
      q.where(_routineTagFilter(tagIds, tagMatch));
    }
  }

  List<OrderingTerm> get _routineOrdering => [
    OrderingTerm.asc(_db.practiceRoutinesTable.name.lower()),
    OrderingTerm.asc(_db.practiceRoutinesTable.id),
  ];

  Future<int> countRoutines({
    String filter = "",
    String instrument = "",
    String source = "",
    Iterable<String> tagIds = const [],
    FilterMatchType tagMatch = FilterMatchType.all,
  }) async {
    final countExpr = _db.practiceRoutinesTable.id.count(distinct: true);
    final q = _db.selectOnly(_db.practiceRoutinesTable);
    q.addColumns([countExpr]);
    _applyRoutineFilters(q, filter, instrument, source, tagIds, tagMatch);
    return (await q.getSingle()).read(countExpr) ?? 0;
  }

  Future<List<String>> getRoutineIds({
    String filter = "",
    String instrument = "",
    String source = "",
    Iterable<String> tagIds = const [],
    FilterMatchType tagMatch = FilterMatchType.all,
  }) async {
    final q = _db.selectOnly(_db.practiceRoutinesTable);
    q.addColumns([_db.practiceRoutinesTable.id]);
    _applyRoutineFilters(q, filter, instrument, source, tagIds, tagMatch);
    q.orderBy(_routineOrdering);
    final rows = await q.get();
    return rows.map((row) => row.read(_db.practiceRoutinesTable.id)!).toList();
  }

  Future<List<PracticeRoutine>> getRoutines({
    required int size,
    int offset = 0,
    String filter = "",
    String instrument = "",
    String source = "",
    Iterable<String> tagIds = const [],
    FilterMatchType tagMatch = FilterMatchType.all,
  }) async {
    final entries = _db.practiceRoutineEntriesTable;
    final countExpr = entries.id.count();
    final durationExpr = entries.targetDuration.sum();
    final q = _db.selectOnly(_db.practiceRoutinesTable).join([
      leftOuterJoin(
        entries,
        entries.routine.equalsExp(_db.practiceRoutinesTable.id),
        useColumns: false,
      ),
    ]);
    q.addColumns([
      _db.practiceRoutinesTable.id,
      _db.practiceRoutinesTable.name,
      _db.practiceRoutinesTable.description,
      _db.practiceRoutinesTable.updatedAt,
      countExpr,
      durationExpr,
    ]);
    _applyRoutineFilters(q, filter, instrument, source, tagIds, tagMatch);
    q.groupBy([_db.practiceRoutinesTable.id]);
    q.orderBy(_routineOrdering);
    q.limit(size, offset: offset);

    return [
      for (final row in await q.get())
        PracticeRoutine(
          id: row.read(_db.practiceRoutinesTable.id)!,
          name: row.read(_db.practiceRoutinesTable.name)!,
          description: row.read(_db.practiceRoutinesTable.description),
          exerciseCount: row.read(countExpr) ?? 0,
          targetDuration: Duration(milliseconds: row.read(durationExpr) ?? 0),
          updatedAt: row.read(_db.practiceRoutinesTable.updatedAt)!.toUtc(),
        ),
    ];
  }

  Future<PracticeRoutine?> getRoutine(String routineId) async {
    final routine = await _db.managers.practiceRoutinesTable
        .filter((f) => f.id(routineId))
        .getSingleOrNull();
    if (routine == null) return null;

    final query = _db.select(_db.practiceRoutineEntriesTable)
      ..where((t) => t.routine.equals(routineId))
      ..orderBy([(t) => OrderingTerm.asc(t.position)]);
    final rows = await query.get();
    final exercises = await getExercisesById(rows.map((e) => e.exercise));

    final entries = [
      for (final row in rows)
        if (exercises[row.exercise] case final exercise?)
          PracticeRoutineEntry(
            id: row.id,
            exercise: exercise,
            targetDuration: row.targetDuration,
            defaultScoreId: row.defaultScore,
          ),
    ];

    return PracticeRoutine(
      id: routine.id,
      name: routine.name,
      description: routine.description,
      exerciseCount: entries.length,
      targetDuration: entries.fold(
        Duration.zero,
        (sum, e) => sum + (e.targetDuration ?? Duration.zero),
      ),
      updatedAt: routine.updatedAt.toUtc(),
      entries: entries,
    );
  }

  Future<Map<String, Exercise>> getExercisesById(Iterable<String> ids) async {
    if (ids.isEmpty) return const {};
    final query = _db.select(_db.exercisesTable).join([
      leftOuterJoin(
        _db.exerciseCategoriesTable,
        _db.exerciseCategoriesTable.id.equalsExp(_db.exercisesTable.category),
      ),
    ])..where(_db.exercisesTable.id.isIn(ids));
    final rows = [
      for (final row in await query.get())
        (
          row.readTable(_db.exercisesTable),
          row.readTableOrNull(_db.exerciseCategoriesTable),
        ),
    ];
    final tags = await _getExercisesTags(rows.map((r) => r.$1.id));

    return {
      for (final (exercise, category) in rows)
        exercise.id: Exercise(
          id: exercise.id,
          name: exercise.name,
          category: category == null
              ? null
              : ExerciseCategory(id: category.id, name: category.name),
          instrument: exercise.instrument,
          difficulty: Difficulty.fromLevel(exercise.difficulty),
          tags: tags[exercise.id] ?? const [],
          description: exercise.description,
          source: exercise.source,
          sourceLink: exercise.sourceLink,
        ),
    };
  }

  String newRoutineEntryId() => _db.newId();

  Future<String> createRoutine({
    required String name,
    required String description,
    List<PracticeRoutineEntry> entries = const [],
  }) async {
    final routineId = _db.newId();
    await _db.transaction(() async {
      await _db.managers.practiceRoutinesTable.create(
        (o) => o(
          id: routineId,
          name: name,
          description: description.isNotEmpty
              ? Value(description)
              : const Value(null),
          updatedAt: Value(DateTime.now().toUtc()),
        ),
      );
      await _writeRoutineEntries(routineId, entries);
    });
    _updatedRoutineIds.add((changed: {routineId}, needsUpload: true));
    return routineId;
  }

  Future<void> updateRoutine(
    String routineId, {
    String? name,
    required String description,
  }) async {
    await _db.managers.practiceRoutinesTable
        .filter((f) => f.id(routineId))
        .update(
          (o) => o(
            name: name != null ? Value(name) : const Value.absent(),
            description: description.isNotEmpty
                ? Value(description)
                : const Value(null),
            updatedAt: Value(DateTime.now().toUtc()),
            uploaded: const Value(false),
          ),
        );
    _updatedRoutineIds.add((changed: {routineId}, needsUpload: true));
  }

  Future<void> setRoutineEntries(
    String routineId,
    List<PracticeRoutineEntry> entries,
  ) async {
    await _db.transaction(() async {
      await _writeRoutineEntries(routineId, entries);
      await _markRoutineUpdated(routineId);
    });
    _updatedRoutineIds.add((changed: {routineId}, needsUpload: true));
  }

  Future<void> _writeRoutineEntries(
    String routineId,
    List<PracticeRoutineEntry> entries,
  ) async {
    final keptIds = entries.map((e) => e.id).toSet();
    await (_db.delete(_db.practiceRoutineEntriesTable)..where(
          (t) => keptIds.isEmpty
              ? t.routine.equals(routineId)
              : t.routine.equals(routineId) & t.id.isIn(keptIds).not(),
        ))
        .go();

    final existingIds =
        (await _db.managers.practiceRoutineEntriesTable
                .filter((f) => f.routine.id(routineId))
                .map((e) => e.id)
                .get())
            .toSet();

    for (final (position, entry) in entries.indexed) {
      if (existingIds.contains(entry.id)) {
        await _db.managers.practiceRoutineEntriesTable
            .filter((f) => f.id(entry.id))
            .update(
              (o) => o(
                exercise: Value(entry.exercise.id),
                position: Value(position),
                targetDuration: Value(entry.targetDuration),
                defaultScore: Value(entry.defaultScoreId),
              ),
            );
        continue;
      }
      await _db.managers.practiceRoutineEntriesTable.create(
        (o) => o(
          id: entry.id,
          routine: routineId,
          exercise: entry.exercise.id,
          position: position,
          targetDuration: Value(entry.targetDuration),
          defaultScore: Value(entry.defaultScoreId),
        ),
      );
    }
  }

  Future<String?> duplicateRoutine(String routineId, {String? name}) async {
    final source = await _db.managers.practiceRoutinesTable
        .filter((f) => f.id(routineId))
        .getSingleOrNull();
    if (source == null) return null;

    final copyId = _db.newId();
    await _db.transaction(() async {
      await _db.managers.practiceRoutinesTable.create(
        (o) => o(
          id: copyId,
          name: name ?? "${source.name} (copy)",
          description: Value(source.description),
          updatedAt: Value(DateTime.now().toUtc()),
        ),
      );
      final query = _db.select(_db.practiceRoutineEntriesTable)
        ..where((t) => t.routine.equals(routineId))
        ..orderBy([(t) => OrderingTerm.asc(t.position)]);
      final entries = await query.get();
      if (entries.isEmpty) return;
      await _db.managers.practiceRoutineEntriesTable.bulkCreate(
        (o) => entries.indexed.map(
          (e) => o(
            id: _db.newId(),
            routine: copyId,
            exercise: e.$2.exercise,
            position: e.$1,
            extraNotes: Value(e.$2.extraNotes),
            targetDuration: Value(e.$2.targetDuration),
            defaultScore: Value(e.$2.defaultScore),
          ),
        ),
      );
    });
    _updatedRoutineIds.add((changed: {copyId}, needsUpload: true));
    return copyId;
  }

  Future<List<String>> duplicateRoutines(Iterable<String> routineIds) async {
    final copyIds = <String>[];
    for (final routineId in routineIds) {
      final copyId = await duplicateRoutine(routineId);
      if (copyId != null) copyIds.add(copyId);
    }
    return copyIds;
  }

  Future<void> addRoutineEntries(
    String routineId,
    Iterable<String> exerciseIds,
  ) async {
    if (exerciseIds.isEmpty) return;
    await _db.transaction(() async {
      final maxPosition = _db.practiceRoutineEntriesTable.position.max();
      final query = _db.selectOnly(_db.practiceRoutineEntriesTable)
        ..addColumns([maxPosition])
        ..where(_db.practiceRoutineEntriesTable.routine.equals(routineId));
      final start = ((await query.getSingle()).read(maxPosition) ?? -1) + 1;
      await _db.managers.practiceRoutineEntriesTable.bulkCreate(
        (o) => exerciseIds.indexed.map(
          (e) => o(
            id: _db.newId(),
            routine: routineId,
            exercise: e.$2,
            position: start + e.$1,
          ),
        ),
      );
      await _markRoutineUpdated(routineId);
    });
    _updatedRoutineIds.add((changed: {routineId}, needsUpload: true));
  }

  Future<void> deleteRoutine(String routineId) => deleteRoutines({routineId});

  Future<void> deleteRoutines(Set<String> routineIds) async {
    if (routineIds.isEmpty) return;
    await _db.transaction(() async {
      await _db.managers.practiceRoutinesTable
          .filter((f) => f.id.isIn(routineIds))
          .delete();
      await _db.managers.deletedPracticeRoutinesTable.bulkCreate(
        (o) => routineIds.map(
          (routineId) =>
              o(routineId: routineId, deletedAt: Value(DateTime.now().toUtc())),
        ),
        onConflict: DoUpdate.withExcluded(
          (old, excluded) => DeletedPracticeRoutinesTableCompanion.custom(
            deletedAt: excluded.deletedAt,
          ),
        ),
      );
    });
    _updatedRoutineIds.add((changed: routineIds, needsUpload: true));
  }

  Future<void> _markRoutineUpdated(String routineId) async {
    await _db.managers.practiceRoutinesTable
        .filter((f) => f.id(routineId))
        .update(
          (o) => o(
            updatedAt: Value(DateTime.now().toUtc()),
            uploaded: const Value(false),
          ),
        );
  }

  Future<void> renumberRoutineEntries(Iterable<String> routineIds) async {
    for (final routineId in routineIds) {
      await _renumberRoutineEntries(routineId);
    }
  }

  Future<void> _renumberRoutineEntries(String routineId) async {
    final query = _db.select(_db.practiceRoutineEntriesTable)
      ..where((t) => t.routine.equals(routineId))
      ..orderBy([(t) => OrderingTerm.asc(t.position)]);
    final entries = await query.get();
    for (final (position, entry) in entries.indexed) {
      if (entry.position == position) continue;
      await _db.managers.practiceRoutineEntriesTable
          .filter((f) => f.id(entry.id))
          .update((o) => o(position: Value(position)));
    }
  }

  static const Duration progressLookback = Duration(days: 3);

  PracticeRecord _toRecord(PracticeRecordsTableData row) => PracticeRecord(
    id: row.id,
    exerciseId: row.exercise,
    routineId: row.routine,
    routineEntryId: row.routineEntry,
    startedAt: row.startedAt.toLocal(),
    duration: row.duration,
    notes: row.notes,
    runningSince: row.runningSince?.toLocal(),
  );

  Future<PracticeRecord> startRecord({
    required String exerciseId,
    String? routineId,
    String? routineEntryId,
  }) async {
    final now = DateTime.now();
    final record = await _createRecord(
      exerciseId: exerciseId,
      routineId: routineId,
      routineEntryId: routineEntryId,
      startedAt: now,
      runningSince: now,
    );
    _updatedRecordIds.add((changed: {record.id}, needsUpload: true));
    return record;
  }

  Future<String> createRecord({
    required String exerciseId,
    required DateTime startedAt,
    required Duration duration,
    String notes = "",
  }) async {
    _checkManualRecord(startedAt, duration);
    final recordId = _db.newId();
    await _db.managers.practiceRecordsTable.create(
      (o) => o(
        id: recordId,
        exercise: exerciseId,
        startedAt: startedAt.toUtc(),
        duration: Value(duration),
        notes: notes.isNotEmpty ? Value(notes) : const Value(null),
        updatedAt: Value(DateTime.now().toUtc()),
        uploaded: const Value(false),
      ),
    );
    _updatedRecordIds.add((changed: {recordId}, needsUpload: true));
    return recordId;
  }

  void _checkManualRecord(DateTime startedAt, Duration duration) {
    if (duration <= Duration.zero) {
      throw ArgumentError.value(duration, "duration", "must be positive");
    }
    final end = startedAt.add(duration);
    if (end.isAfter(DateTime.now())) {
      throw ArgumentError.value(startedAt, "startedAt", "ends in the future");
    }
    final nextDay = PracticeProgress.startOfDay(
      PracticeProgress.startOfDay(
        startedAt,
      ).add(const Duration(days: 1, hours: 12)),
    );
    if (end.isAfter(nextDay)) {
      throw ArgumentError.value(startedAt, "startedAt", "spans midnight");
    }
  }

  Future<List<PracticeRecord>> getRecords({
    required int size,
    int offset = 0,
  }) async {
    final query = _db.select(_db.practiceRecordsTable)
      ..orderBy([
        (t) => OrderingTerm.desc(t.startedAt),
        (t) => OrderingTerm.desc(t.id),
      ])
      ..limit(size, offset: offset);
    return (await query.get()).map(_toRecord).toList();
  }

  Future<Map<String, String>> getRoutineNames(Iterable<String> ids) async {
    if (ids.isEmpty) return const {};
    final rows = await _db.managers.practiceRoutinesTable
        .filter((f) => f.id.isIn(ids))
        .get();
    return {for (final row in rows) row.id: row.name};
  }

  Future<PracticeRecord> _createRecord({
    required String exerciseId,
    required String? routineId,
    required String? routineEntryId,
    required DateTime startedAt,
    required DateTime runningSince,
  }) async {
    final recordId = _db.newId();
    await _db.managers.practiceRecordsTable.create(
      (o) => o(
        id: recordId,
        exercise: exerciseId,
        routine: Value(routineId),
        routineEntry: Value(routineEntryId),
        startedAt: startedAt.toUtc(),
        duration: const Value(Duration.zero),
        runningSince: Value(runningSince.toUtc()),
        updatedAt: Value(DateTime.now().toUtc()),
        uploaded: const Value(false),
      ),
    );
    return PracticeRecord(
      id: recordId,
      exerciseId: exerciseId,
      routineId: routineId,
      routineEntryId: routineEntryId,
      startedAt: startedAt,
      duration: Duration.zero,
      notes: null,
      runningSince: runningSince,
    );
  }

  /// Updates the stored duration in the database. The record is only
  /// marked for upload if stop or publish is true.
  Future<PracticeRecord> checkpointRecord(
    PracticeRecord record, {
    DateTime? now,
    bool stop = false,
    bool publish = false,
  }) async {
    var current = record;
    var runningSince = current.runningSince;
    if (runningSince == null) return current;
    var at = now ?? DateTime.now();
    if (at.isBefore(runningSince)) {
      if (!stop) return current;
      at = runningSince;
    }

    final changed = <String>{};
    while (!PracticeProgress.sameDay(runningSince!, at)) {
      final dayEnd = PracticeProgress.startOfDay(
        PracticeProgress.startOfDay(
          runningSince,
        ).add(const Duration(days: 1, hours: 12)),
      );
      await _writeRecord(
        current.id,
        duration: current.duration + dayEnd.difference(runningSince),
        runningSince: null,
        publish: true,
      );
      changed.add(current.id);
      current = await _createRecord(
        exerciseId: current.exerciseId,
        routineId: current.routineId,
        routineEntryId: current.routineEntryId,
        startedAt: dayEnd,
        runningSince: dayEnd,
      );
      changed.add(current.id);
      runningSince = dayEnd;
    }

    final duration = current.duration + at.difference(runningSince);
    if (stop && duration < minRecordDuration) {
      if (changed.isNotEmpty) {
        _updatedRecordIds.add((changed: changed, needsUpload: true));
      }
      await _deleteRecords({current.id});
      return PracticeRecord(
        id: current.id,
        exerciseId: current.exerciseId,
        routineId: current.routineId,
        routineEntryId: current.routineEntryId,
        startedAt: current.startedAt,
        duration: Duration.zero,
        notes: current.notes,
        runningSince: null,
      );
    }
    await _writeRecord(
      current.id,
      duration: duration,
      runningSince: stop ? null : at,
      publish: stop || publish,
    );
    if (stop || publish) changed.add(current.id);
    if (changed.isNotEmpty) {
      _updatedRecordIds.add((changed: changed, needsUpload: true));
    }
    return PracticeRecord(
      id: current.id,
      exerciseId: current.exerciseId,
      routineId: current.routineId,
      routineEntryId: current.routineEntryId,
      startedAt: current.startedAt,
      duration: duration,
      notes: current.notes,
      runningSince: stop ? null : at,
    );
  }

  Future<void> _writeRecord(
    String recordId, {
    required Duration duration,
    required DateTime? runningSince,
    required bool publish,
  }) async {
    await _db.managers.practiceRecordsTable
        .filter((f) => f.id(recordId))
        .update(
          (o) => o(
            duration: Value(duration),
            runningSince: Value(runningSince?.toUtc()),
            updatedAt: publish
                ? Value(DateTime.now().toUtc())
                : const Value.absent(),
            uploaded: publish ? const Value(false) : const Value.absent(),
          ),
        );
  }

  Future<void> discardRecord(PracticeRecord record) =>
      _deleteRecords({record.id});

  Future<void> _deleteRecords(Set<String> recordIds) async {
    await _db.transaction(() async {
      await _db.managers.practiceRecordsTable
          .filter((f) => f.id.isIn(recordIds))
          .delete();
      await _db.managers.deletedPracticeRecordsTable.bulkCreate(
        (o) => recordIds.map(
          (id) => o(recordId: id, deletedAt: Value(DateTime.now().toUtc())),
        ),
        onConflict: DoUpdate.withExcluded(
          (old, excluded) => DeletedPracticeRecordsTableCompanion.custom(
            deletedAt: excluded.deletedAt,
          ),
        ),
      );
    });
    _updatedRecordIds.add((changed: recordIds, needsUpload: true));
  }

  Future<PracticeRecord?> getRecord(String recordId) async {
    final row = await _db.managers.practiceRecordsTable
        .filter((f) => f.id(recordId))
        .getSingleOrNull();
    return row == null ? null : _toRecord(row);
  }

  Future<PracticeRecord?> getRunningRecord() async {
    final query = _db.select(_db.practiceRecordsTable)
      ..where((t) => t.runningSince.isNotNull())
      ..orderBy([(t) => OrderingTerm.desc(t.runningSince)])
      ..limit(1);
    final row = await query.getSingleOrNull();
    return row == null ? null : _toRecord(row);
  }

  Future<List<PracticeRecord>> _progressRecords(
    Expression<bool> Function($PracticeRecordsTableTable t) filter,
    DateTime? resetAt,
    DateTime now,
  ) async {
    var from = now.subtract(progressLookback);
    if (resetAt != null && resetAt.isAfter(from)) from = resetAt;
    final query = _db.select(_db.practiceRecordsTable)
      ..where((t) => filter(t) & t.startedAt.isBiggerOrEqualValue(from.toUtc()))
      ..orderBy([(t) => OrderingTerm.asc(t.startedAt)]);
    return (await query.get()).map(_toRecord).toList();
  }

  Future<PracticeProgress> getRoutineProgress(
    String routineId, {
    // summed target duration of the routine, setting it avoids an extra query
    Duration? target,
    DateTime? now,
  }) async {
    now ??= DateTime.now();
    final routine = await _db.managers.practiceRoutinesTable
        .filter((f) => f.id(routineId))
        .getSingleOrNull();
    if (target == null) {
      final entries = _db.practiceRoutineEntriesTable;
      final targetExpr = entries.targetDuration.sum();
      final targetQuery = _db.selectOnly(entries)
        ..addColumns([targetExpr])
        ..where(entries.routine.equals(routineId));
      target = Duration(
        milliseconds: (await targetQuery.getSingle()).read(targetExpr) ?? 0,
      );
    }
    final records = await _progressRecords(
      (t) => t.routine.equals(routineId),
      routine?.progressResetAt,
      now,
    );
    return PracticeProgress.current(
      records,
      window: PracticeProgress.routineWindow(target),
      sameDayLinks: true,
      now: now,
    );
  }

  Future<PracticeProgress> getExerciseProgress(
    String exerciseId, {
    DateTime? now,
  }) async {
    now ??= DateTime.now();
    final exercise = await _db.managers.exercisesTable
        .filter((f) => f.id(exerciseId))
        .getSingleOrNull();
    final records = await _progressRecords(
      (t) => t.routine.isNull() & t.exercise.equals(exerciseId),
      exercise?.progressResetAt,
      now,
    );
    return PracticeProgress.current(
      records,
      window: PracticeProgress.adHocWindow,
      sameDayLinks: false,
      now: now,
    );
  }

  Future<void> _stopRunningRecords(
    Expression<bool> Function($PracticeRecordsTableTable t) filter,
  ) async {
    final query = _db.select(_db.practiceRecordsTable)
      ..where((t) => filter(t) & t.runningSince.isNotNull());
    for (final record in (await query.get()).map(_toRecord)) {
      await checkpointRecord(record, now: record.runningSince, stop: true);
    }
  }

  Future<void> resetRoutineProgress(String routineId) async {
    await _stopRunningRecords((t) => t.routine.equals(routineId));
    final now = DateTime.now().toUtc();
    await _db.managers.practiceRoutinesTable
        .filter((f) => f.id(routineId))
        .update(
          (o) => o(
            progressResetAt: Value(now),
            updatedAt: Value(now),
            uploaded: const Value(false),
          ),
        );
    _updatedRoutineIds.add((changed: {routineId}, needsUpload: true));
  }

  Future<void> resetExerciseProgress(String exerciseId) async {
    await _stopRunningRecords(
      (t) => t.routine.isNull() & t.exercise.equals(exerciseId),
    );
    final now = DateTime.now().toUtc();
    await _db.managers.exercisesTable
        .filter((f) => f.id(exerciseId))
        .update(
          (o) => o(
            progressResetAt: Value(now),
            updatedAt: Value(now),
            uploaded: const Value(false),
          ),
        );
    _updatedExerciseIds.add((changed: {exerciseId}, needsUpload: true));
  }

  Future<void> updateRecord(
    String recordId, {
    DateTime? startedAt,
    Duration? duration,
    String? notes,
  }) async {
    final record = await getRecord(recordId);
    if (record == null) return;
    if (record.running) {
      throw StateError("Practice record $recordId is still running");
    }
    _checkManualRecord(
      startedAt ?? record.startedAt,
      duration ?? record.duration,
    );
    await _db.managers.practiceRecordsTable
        .filter((f) => f.id(recordId))
        .update(
          (o) => o(
            startedAt: startedAt == null
                ? const Value.absent()
                : Value(startedAt.toUtc()),
            duration: duration == null ? const Value.absent() : Value(duration),
            notes: notes == null
                ? const Value.absent()
                : (notes.isNotEmpty ? Value(notes) : const Value(null)),
            updatedAt: Value(DateTime.now().toUtc()),
            uploaded: const Value(false),
          ),
        );
    _updatedRecordIds.add((changed: {recordId}, needsUpload: true));
  }

  Future<void> deleteRecord(String recordId) async {
    final record = await getRecord(recordId);
    if (record == null) return;
    if (record.running) {
      throw StateError("Practice record $recordId is still running");
    }
    await _deleteRecords({recordId});
  }

  Future<int> deleteStoppedRecords(Set<String> recordIds) async {
    if (recordIds.isEmpty) return 0;
    final stoppedIds =
        (await _db.managers.practiceRecordsTable
                .filter((f) => f.id.isIn(recordIds) & f.runningSince.isNull())
                .map((r) => r.id)
                .get())
            .toSet();
    if (stoppedIds.isEmpty) return 0;
    await _deleteRecords(stoppedIds);
    return stoppedIds.length;
  }

  Future<List<String>> getStoppedRecordIds() => _db
      .managers
      .practiceRecordsTable
      .filter((f) => f.runningSince.isNull())
      .map((r) => r.id)
      .get();

  Future<int> countStoppedRecords() => _db.managers.practiceRecordsTable
      .filter((f) => f.runningSince.isNull())
      .count();

  Future<({String routineId, int index})?> getRoutineEntryLocation(
    String routineEntryId,
  ) async {
    final entry = await _db.managers.practiceRoutineEntriesTable
        .filter((f) => f.id(routineEntryId))
        .getSingleOrNull();
    if (entry == null) return null;
    final query = _db.select(_db.practiceRoutineEntriesTable)
      ..where((t) => t.routine.equals(entry.routine))
      ..orderBy([(t) => OrderingTerm.asc(t.position)]);
    final entries = await query.get();
    final index = entries.indexWhere((e) => e.id == routineEntryId);
    if (index < 0) return null;
    return (routineId: entry.routine, index: index);
  }

  Future<Duration> getPracticedOn(DateTime day) async {
    final from = PracticeProgress.startOfDay(day);
    final to = PracticeProgress.startOfDay(
      from.add(const Duration(days: 1, hours: 12)),
    );
    final rows =
        await (_db.select(_db.practiceRecordsTable)..where(
              (t) =>
                  t.startedAt.isBiggerOrEqualValue(from.toUtc()) &
                  t.startedAt.isSmallerThanValue(to.toUtc()),
            ))
            .get();
    final now = DateTime.now();
    var total = Duration.zero;
    for (final row in rows) {
      total += _toRecord(row).elapsedAt(now);
    }
    return total;
  }

  /// Oldest first, [to] is exclusive.
  Future<List<PracticeRecord>> getRecordsBetween(
    DateTime from,
    DateTime to,
  ) async {
    final query = _db.select(_db.practiceRecordsTable)
      ..where(
        (t) =>
            t.startedAt.isBiggerOrEqualValue(from.toUtc()) &
            t.startedAt.isSmallerThanValue(to.toUtc()),
      )
      ..orderBy([
        (t) => OrderingTerm.asc(t.startedAt),
        (t) => OrderingTerm.asc(t.id),
      ]);
    return (await query.get()).map(_toRecord).toList();
  }

  /// Every exercise matching [filter], most practiced since [from] first.
  Future<List<ExercisePracticeTotal>> getExercisePracticeTotals({
    required int size,
    int offset = 0,
    String filter = "",
    DateTime? from,
    String? deletedName,
  }) async {
    final exercises = _db.exercisesTable;
    final records = _db.practiceRecordsTable;
    final total = records.duration.sum();
    final sortName = exercises.name.lower();
    var on = records.exercise.equalsExp(exercises.id);
    if (from != null) {
      on = on & records.startedAt.isBiggerOrEqualValue(from.toUtc());
    }
    final q = _db.selectOnly(exercises).join([
      leftOuterJoin(records, on, useColumns: false),
    ]);
    const existing = Constant<bool>(false);
    q.addColumns([exercises.id, exercises.name, total, sortName, existing]);
    final words = _searchWords(filter);
    for (final word in words) {
      q.where(exercises.name.contains(word));
    }
    q.groupBy([exercises.id]);

    final sortDeletedName = deletedName?.toLowerCase();
    if (deletedName != null &&
        words.every((w) => sortDeletedName!.contains(w.toLowerCase()))) {
      final deleted = _db.selectOnly(records)
        ..addColumns([
          records.exercise,
          Variable<String>(deletedName),
          total,
          Variable<String>(sortDeletedName),
          const Constant<bool>(true),
        ])
        ..where(
          records.exercise.isNotInQuery(
            _db.selectOnly(exercises)..addColumns([exercises.id]),
          ),
        )
        ..groupBy([records.exercise]);
      if (from != null) {
        deleted.where(records.startedAt.isBiggerOrEqualValue(from.toUtc()));
      }
      q.unionAll(deleted);
    }

    q.orderBy([
      OrderingTerm.desc(
        const CustomExpression<int>("3"),
        nulls: NullsOrder.last,
      ),
      OrderingTerm.asc(const CustomExpression<String>("4")),
      OrderingTerm.asc(const CustomExpression<String>("1")),
    ]);
    q.limit(size, offset: offset);
    return [
      for (final row in await q.get())
        (
          exerciseId: row.read(exercises.id)!,
          name: row.read(exercises.name)!,
          duration: Duration(milliseconds: row.read(total) ?? 0),
          deleted: row.read(existing)!,
        ),
    ];
  }

  Future<List<DateTime>> getRecordStartTimes() async {
    final table = _db.practiceRecordsTable;
    final query = _db.selectOnly(table)..addColumns([table.startedAt]);
    return [
      for (final row in await query.get()) row.read(table.startedAt)!.toLocal(),
    ];
  }

  void remoteChangedRecords(Set<String> recordIds) {
    if (recordIds.isEmpty) return;
    _updatedRecordIds.add((changed: recordIds, needsUpload: false));
  }

  Future<void> deleteAll() async {
    final wipedCategories = <String>{};
    final wipedExercises = <String>{};
    final wipedRoutines = <String>{};
    final wipedRecords = <String>{};
    await _db.transaction(() async {
      wipedCategories.addAll(
        await _db.managers.exerciseCategoriesTable.map((c) => c.id).get(),
      );
      wipedExercises.addAll(
        await _db.managers.exercisesTable.map((e) => e.id).get(),
      );
      wipedRoutines.addAll(
        await _db.managers.practiceRoutinesTable.map((r) => r.id).get(),
      );
      wipedRecords.addAll(
        await _db.managers.practiceRecordsTable.map((r) => r.id).get(),
      );

      await _db.managers.practiceRecordsTable.delete();
      await _db.managers.practiceRoutinesTable.delete();
      await _db.managers.exercisesTable.delete();
      await _db.managers.exerciseCategoriesTable.delete();

      await _db.managers.deletedPracticeRecordsTable.delete();
      await _db.managers.deletedPracticeRoutinesTable.delete();
      await _db.managers.deletedExercisesTable.delete();
      await _db.managers.deletedExerciseCategoriesTable.delete();
    });
    if (wipedCategories.isNotEmpty) {
      _updatedCategoryIds.add((changed: wipedCategories, needsUpload: false));
    }
    if (wipedExercises.isNotEmpty) {
      _updatedExerciseIds.add((changed: wipedExercises, needsUpload: false));
    }
    if (wipedRoutines.isNotEmpty) {
      _updatedRoutineIds.add((changed: wipedRoutines, needsUpload: false));
    }
    if (wipedRecords.isNotEmpty) {
      _updatedRecordIds.add((changed: wipedRecords, needsUpload: false));
    }
  }

  void remoteChangedExercises(Set<String> exerciseIds) {
    if (exerciseIds.isEmpty) return;
    _updatedExerciseIds.add((changed: exerciseIds, needsUpload: false));
  }

  void remoteChangedCategories(Set<String> categoryIds) {
    if (categoryIds.isEmpty) return;
    _updatedCategoryIds.add((changed: categoryIds, needsUpload: false));
  }

  void remoteChangedRoutines(Set<String> routineIds) {
    if (routineIds.isEmpty) return;
    _updatedRoutineIds.add((changed: routineIds, needsUpload: false));
  }

  Future<void> _markUpdated(String exerciseId) async {
    await _db.managers.exercisesTable
        .filter((f) => f.id(exerciseId))
        .update(
          (o) => o(
            updatedAt: Value(DateTime.now().toUtc()),
            uploaded: const Value(false),
          ),
        );
  }
}
