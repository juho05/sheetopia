/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:diacritic/diacritic.dart';
import 'package:drift/drift.dart';
import 'package:file_selector/file_selector.dart';
import 'package:path/path.dart' as path;
import 'package:rxdart/rxdart.dart';
import 'package:sheetopia/data/repositories/logger/log.dart';
import 'package:sheetopia/data/repositories/scores/difficulty.dart';
import 'package:sheetopia/data/repositories/scores/filter_match_type.dart';
import 'package:sheetopia/data/repositories/scores/musical_key.dart';
import 'package:sheetopia/data/repositories/scores/score.dart';
import 'package:sheetopia/data/repositories/scores/score_bookmark.dart';
import 'package:sheetopia/data/repositories/scores/stroke.dart';
import 'package:sheetopia/data/repositories/scores/tag.dart';
import 'package:sheetopia/data/repositories/sync/local_files.dart';
import 'package:sheetopia/data/services/database/database.dart';
import 'package:sheetopia/data/services/database/instr_expression.dart';
import 'package:sheetopia/data/services/database/scores_table.dart';
import 'package:sheetopia/data/services/database/tags_table.dart';
import 'package:sheetopia/data/services/pdf_validation_service.dart';
import 'package:sheetopia/data/services/score_processing/page_margins.dart';
import 'package:sheetopia/data/services/thumbnail_service.dart';
import 'package:sheetopia/utils/compare_names.dart';
import 'package:sheetopia/utils/hash_file.dart';

sealed class ScoreFileException implements Exception {
  const ScoreFileException();

  String get userMessage;
}

class InvalidFileTypeException extends ScoreFileException {
  final String filePath;

  const InvalidFileTypeException({required this.filePath});

  @override
  String get userMessage => "Unsupported file type!";

  @override
  String toString() {
    final ext = path.extension(filePath);
    return "Invalid file type $ext: $filePath";
  }
}

class InvalidPdfException extends ScoreFileException {
  final String fileName;

  const InvalidPdfException({required this.fileName});

  @override
  String get userMessage => "Invalid or damaged PDF!";

  @override
  String toString() => "Invalid or damaged PDF: $fileName";
}

class PasswordProtectedPdfException extends ScoreFileException {
  final String fileName;

  const PasswordProtectedPdfException({required this.fileName});

  @override
  String get userMessage => "Password protected PDFs are not supported!";

  @override
  String toString() => "Password protected PDF: $fileName";
}

enum ScoreStatus {
  /// Imported for an exercise that is not created yet.
  uncreatedParent,

  /// Imported, but the user has not edited it on the import page yet.
  needsFirstEdit,

  created,
}

/// What a deleted score was part of.
typedef ScoreParents = ({
  Set<String> setlists,
  Set<String> exercises,
  Set<String> routines,
});

typedef _NewFile = ({File temporary, String hash, int size, String reference});

class ScoresRepository {
  final Database _db;
  final ThumbnailService _thumbnailService;
  final PdfValidationService _pdfValidationService;
  final LocalFiles _localFiles;

  /// In the order of the import.
  final LinkedHashSet<String> _waitingForEdit = LinkedHashSet();

  // TODO keep the files in staged_exercise_files until the exercise is saved
  final Set<String> _withoutParent = {};

  static const List<XTypeGroup> scoreFileTypeGroup = [
    XTypeGroup(
      label: "PDF",
      extensions: <String>["pdf"],
      mimeTypes: ["application/pdf"],
      uniformTypeIdentifiers: ["com.adobe.pdf"],
    ),
  ];

  final BehaviorSubject<({Set<String> changed, bool remoteTriggered})>
  _updatedScoreIds = BehaviorSubject();

  Stream<Set<String>> get updatedScoreIds =>
      _updatedScoreIds.stream.map((event) => event.changed);

  Stream<Set<String>> get locallyUpdatedScoreIds => _updatedScoreIds.stream
      .where((event) => !event.remoteTriggered)
      .map((event) => event.changed);

  final BehaviorSubject<({Set<String> changed, bool remoteTriggered})>
  _updatedTagIds = BehaviorSubject();

  Stream<Set<String>> get updatedTagIds =>
      _updatedTagIds.stream.map((event) => event.changed);

  Stream<Set<String>> get locallyUpdatedTagIds => _updatedTagIds.stream
      .where((event) => !event.remoteTriggered)
      .map((event) => event.changed);

  final BehaviorSubject<Set<String>> _deletedScoreIds = BehaviorSubject();

  Stream<Set<String>> get deletedScoreIds => _deletedScoreIds.stream;

  final PublishSubject<ScoreParents> _deletedFrom = PublishSubject();

  /// What the scores that were just deleted on this device were part of.
  Stream<ScoreParents> get deletedFrom => _deletedFrom.stream;

  final BehaviorSubject<Set<String>> _untaggedExerciseIds = BehaviorSubject();

  Stream<Set<String>> get untaggedExerciseIds => _untaggedExerciseIds.stream;

  final BehaviorSubject<String> _lastOpenedChanged = BehaviorSubject();

  Stream<String> get lastOpenedChanged => _lastOpenedChanged.stream;

  final PublishSubject<Set<String>> _processingRequests = PublishSubject();

  Stream<Set<String>> get processingRequests => _processingRequests.stream;

  ScoresRepository({
    required this._db,
    required this._thumbnailService,
    required this._pdfValidationService,
    required this._localFiles,
  });

  Future<Score?> getScore(String id) async {
    final result = await _db.managers.scoresTable
        .filter((f) => f.id(id))
        .withReferences(
          (prefetch) => prefetch(
            genresTableRefs: true,
            instrumentsTableRefs: true,
            scoreTagsTableRefs: false,
          ),
        )
        .getSingleOrNull();
    if (result == null) return null;
    final score = result.$1;
    final data = result.$2;
    final files = await filesOf([score.file]);

    return _toScore(
      score,
      genres:
          (data.genresTableRefs.prefetchedData ?? [])
              .map((e) => e.genre)
              .toList()
            ..sort(compareNames),
      instruments:
          (data.instrumentsTableRefs.prefetchedData ?? [])
              .map((e) => e.instrument)
              .toList()
            ..sort(compareNames),
      tags: await _getScoreTags(score.id),
      file: files[score.file],
    );
  }

  String? getNextScoreIdThatNeedsEdit({String? skipId}) =>
      _waitingForEdit.where((id) => id != skipId).firstOrNull;

  Future<List<Score>> getScoresWithUncreatedParent() =>
      getScoresById(_withoutParent);

  // in the order of the given ids, ids without a score are skipped
  Future<List<Score>> getScoresById(Iterable<String> scoreIds) async {
    if (scoreIds.isEmpty) return [];
    final rows = await (_db.select(
      _db.scoresTable,
    )..where((t) => t.id.isIn(scoreIds))).get();
    final byId = {for (final row in rows) row.id: row};
    return hydrateScores([for (final id in scoreIds) ?byId[id]]);
  }

  /// loads genres, instruments, tags for the score rows
  Future<List<Score>> hydrateScores(List<ScoresTableData> rows) async {
    if (rows.isEmpty) return [];
    final ids = rows.map((row) => row.id).toList();

    final scoreGenres = await _getScoresGenres(ids);
    final scoreInstruments = await _getScoresInstruments(ids);
    final scoreTags = await _getScoresTags(ids);
    final files = await filesOf(rows.map((row) => row.file));

    return rows
        .map(
          (row) => _toScore(
            row,
            genres: scoreGenres[row.id] ?? const [],
            instruments: scoreInstruments[row.id] ?? const [],
            tags: scoreTags[row.id] ?? const [],
            file: files[row.file],
          ),
        )
        .toList();
  }

  /// The files that are on this device (reference -> file).
  Future<Map<String, File>> filesOf(Iterable<String> references) =>
      _localFiles.findHeld(references);

  Score _toScore(
    ScoresTableData score, {
    required List<String> genres,
    required List<String> instruments,
    required List<Tag> tags,
    required File? file,
  }) {
    return Score(
      id: score.id,
      title: score.title,
      composer: score.composer,
      arranger: score.arranger,
      partOf: score.partOf,
      musicalKey: MusicalKey.parse(score.musicalKey),
      source: score.source,
      sourceLink: score.sourceLink,
      notes: score.notes,
      difficulty: Difficulty.fromLevel(score.difficulty),
      genres: genres,
      instruments: instruments,
      tags: tags,
      type: score.type,
      fileReference: score.file,
      file: file,
      processingVersion: score.processingVersion,
      backgroundColor: score.backgroundColor != null
          ? Color(score.backgroundColor!)
          : null,
      cropExcluded: score.cropExcluded,
    );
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
    required Iterable<String> instruments,
    required Iterable<String> genres,
    required Iterable<String> tagIds,
    required FilterMatchType genreMatch,
    required FilterMatchType instrumentMatch,
    required FilterMatchType tagMatch,
  }) {
    final tagsSubQ = _db.selectOnly(_db.scoreTagsTable).join([]);
    tagsSubQ.addColumns([_db.scoreTagsTable.score]);
    tagsSubQ.groupBy(
      [_db.scoreTagsTable.score],
      having: _matchHaving(
        tagMatch,
        _db.scoreTagsTable.tag.count(
          distinct: true,
          filter: _db.scoreTagsTable.tag.isIn(tagIds),
        ),
        _db.scoreTagsTable.tag.count(distinct: true),
        tagIds.length,
      ),
    );
    final assignedToTags = Subquery(tagsSubQ, 'assigned_to_tags');

    final instrumentsSubQ = _db.selectOnly(_db.instrumentsTable).join([]);
    instrumentsSubQ.addColumns([_db.instrumentsTable.score]);
    instrumentsSubQ.groupBy(
      [_db.instrumentsTable.score],
      having: _matchHaving(
        instrumentMatch,
        _db.instrumentsTable.instrument.count(
          distinct: true,
          filter: _db.instrumentsTable.instrument.isIn(instruments),
        ),
        _db.instrumentsTable.instrument.count(distinct: true),
        instruments.length,
      ),
    );
    final hasInstruments = Subquery(instrumentsSubQ, 'has_instruments');

    final genresSubQ = _db.selectOnly(_db.genresTable).join([]);
    genresSubQ.addColumns([_db.genresTable.score]);
    genresSubQ.groupBy(
      [_db.genresTable.score],
      having: _matchHaving(
        genreMatch,
        _db.genresTable.genre.count(
          distinct: true,
          filter: _db.genresTable.genre.isIn(genres),
        ),
        _db.genresTable.genre.count(distinct: true),
        genres.length,
      ),
    );
    final assignedToGenres = Subquery(genresSubQ, 'assigned_to_genres');

    return [
      if (tagIds.isNotEmpty)
        innerJoin(
          assignedToTags,
          assignedToTags
              .ref(_db.scoreTagsTable.score)
              .equalsExp(_db.scoresTable.id),
          useColumns: false,
        ),
      if (instruments.isNotEmpty)
        innerJoin(
          hasInstruments,
          hasInstruments
              .ref(_db.instrumentsTable.score)
              .equalsExp(_db.scoresTable.id),
          useColumns: false,
        ),
      if (genres.isNotEmpty)
        innerJoin(
          assignedToGenres,
          assignedToGenres
              .ref(_db.genresTable.score)
              .equalsExp(_db.scoresTable.id),
          useColumns: false,
        ),
    ];
  }

  void _applyScoreFilters(
    JoinedSelectStatement q,
    Iterable<String> searchFields,
    String composer,
    String arranger,
    String partOf,
    Iterable<MusicalKey> musicalKeys,
    String source,
    Iterable<Difficulty?> difficulties,
    ScoreType? type,
  ) {
    for (final s in searchFields) {
      q.where(_db.scoresTable.searchText.contains(s));
    }
    if (type != null) {
      q.where(_db.scoresTable.type.equalsValue(type));
    }
    if (composer.isNotEmpty) {
      q.where(_db.scoresTable.composer.equals(composer));
    }
    if (arranger.isNotEmpty) {
      q.where(_db.scoresTable.arranger.equals(arranger));
    }
    if (partOf.isNotEmpty) {
      q.where(_db.scoresTable.partOf.equals(partOf));
    }
    if (musicalKeys.isNotEmpty) {
      q.where(
        _db.scoresTable.musicalKey.isIn(musicalKeys.expand((k) => k.spellings)),
      );
    }
    if (difficulties.isNotEmpty) {
      final levels = difficulties.nonNulls.map((d) => d.level);
      q.where(
        difficulties.contains(null)
            ? _db.scoresTable.difficulty.isNull() |
                  _db.scoresTable.difficulty.isIn(levels)
            : _db.scoresTable.difficulty.isIn(levels),
      );
    }
    if (source.isNotEmpty) {
      q.where(_db.scoresTable.source.equals(source));
    }
  }

  Future<int> countScores({
    String filter = "",
    String composer = "",
    String arranger = "",
    String partOf = "",
    Iterable<MusicalKey> musicalKeys = const [],
    String source = "",
    Iterable<Difficulty?> difficulties = const [],
    ScoreType? type,
    Iterable<String> instruments = const [],
    Iterable<String> genres = const [],
    Iterable<String> tagIds = const [],
    FilterMatchType genreMatch = FilterMatchType.any,
    FilterMatchType instrumentMatch = FilterMatchType.exact,
    FilterMatchType tagMatch = FilterMatchType.all,
  }) async {
    final searchFields = _generateSearchFields(filter);
    final countExpr = _db.scoresTable.id.count(distinct: true);
    final q = _db
        .selectOnly(_db.scoresTable)
        .join(
          _filterJoins(
            instruments: instruments,
            genres: genres,
            tagIds: tagIds,
            genreMatch: genreMatch,
            instrumentMatch: instrumentMatch,
            tagMatch: tagMatch,
          ),
        );
    q.addColumns([countExpr]);
    _applyScoreFilters(
      q,
      searchFields,
      composer,
      arranger,
      partOf,
      musicalKeys,
      source,
      difficulties,
      type,
    );
    final row = await q.getSingle();
    return row.read(countExpr) ?? 0;
  }

  Future<List<String>> getScoreIds({
    String filter = "",
    String composer = "",
    String arranger = "",
    String partOf = "",
    Iterable<MusicalKey> musicalKeys = const [],
    String source = "",
    Iterable<Difficulty?> difficulties = const [],
    ScoreType? type,
    Iterable<String> instruments = const [],
    Iterable<String> genres = const [],
    Iterable<String> tagIds = const [],
    FilterMatchType genreMatch = FilterMatchType.any,
    FilterMatchType instrumentMatch = FilterMatchType.exact,
    FilterMatchType tagMatch = FilterMatchType.all,
  }) async {
    final searchFields = _generateSearchFields(filter);
    final q = _db
        .selectOnly(_db.scoresTable)
        .join(
          _filterJoins(
            instruments: instruments,
            genres: genres,
            tagIds: tagIds,
            genreMatch: genreMatch,
            instrumentMatch: instrumentMatch,
            tagMatch: tagMatch,
          ),
        );
    q.addColumns([_db.scoresTable.id]);
    _applyScoreFilters(
      q,
      searchFields,
      composer,
      arranger,
      partOf,
      musicalKeys,
      source,
      difficulties,
      type,
    );
    q.orderBy([
      ...searchFields
          .take(3)
          .map(
            (s) => OrderingTerm.asc(
              InstrExpression(
                string: _db.scoresTable.searchText,
                substring: Variable(s),
              ),
            ),
          ),
      OrderingTerm.desc(_db.scoresTable.recentTime),
      OrderingTerm.asc(_db.scoresTable.id),
    ]);
    final rows = await q.get();
    return rows.map((row) => row.read(_db.scoresTable.id)!).toList();
  }

  Future<Iterable<Score>> getScores({
    required int size,
    int offset = 0,
    String filter = "",
    String composer = "",
    String arranger = "",
    String partOf = "",
    Iterable<MusicalKey> musicalKeys = const [],
    String source = "",
    Iterable<Difficulty?> difficulties = const [],
    ScoreType? type,
    Iterable<String> instruments = const [],
    Iterable<String> genres = const [],
    Iterable<String> tagIds = const [],
    FilterMatchType genreMatch = FilterMatchType.any,
    FilterMatchType instrumentMatch = FilterMatchType.exact,
    FilterMatchType tagMatch = FilterMatchType.all,
  }) async {
    final searchFields = _generateSearchFields(filter);

    final q = _db
        .select(_db.scoresTable)
        .join(
          _filterJoins(
            instruments: instruments,
            genres: genres,
            tagIds: tagIds,
            genreMatch: genreMatch,
            instrumentMatch: instrumentMatch,
            tagMatch: tagMatch,
          ),
        );
    _applyScoreFilters(
      q,
      searchFields,
      composer,
      arranger,
      partOf,
      musicalKeys,
      source,
      difficulties,
      type,
    );
    q.orderBy([
      ...searchFields
          .take(3)
          .map(
            (s) => OrderingTerm.asc(
              InstrExpression(
                string: _db.scoresTable.searchText,
                substring: Variable(s),
              ),
            ),
          ),
      OrderingTerm.desc(_db.scoresTable.recentTime),
      OrderingTerm.asc(_db.scoresTable.id),
    ]);
    q.limit(size, offset: offset);

    final scores = (await q.get())
        .map((row) => row.readTable(_db.scoresTable))
        .toList();
    return hydrateScores(scores);
  }

  Future<Map<String, List<String>>> _getScoresGenres(
    Iterable<String> scoreIds,
  ) async {
    final rows = await (_db.select(
      _db.genresTable,
    )..where((t) => t.score.isIn(scoreIds))).get();

    final result = <String, List<String>>{};
    for (final row in rows) {
      (result[row.score] ??= []).add(row.genre);
    }
    for (final genres in result.values) {
      genres.sort(compareNames);
    }
    return result;
  }

  Future<Map<String, List<String>>> _getScoresInstruments(
    Iterable<String> scoreIds,
  ) async {
    final rows = await (_db.select(
      _db.instrumentsTable,
    )..where((t) => t.score.isIn(scoreIds))).get();

    final result = <String, List<String>>{};
    for (final row in rows) {
      (result[row.score] ??= []).add(row.instrument);
    }
    for (final instruments in result.values) {
      instruments.sort(compareNames);
    }
    return result;
  }

  Future<List<Tag>> _getScoreTags(String scoreId) async {
    return (await _db.managers.tagsTable
            .filter((f) => f.scoreTagsTableRefs((f) => f.score.id(scoreId)))
            .get())
        .map(
          (t) =>
              Tag(id: t.id, name: t.name, color: Color(t.color), type: t.type),
        )
        .toList()
      ..sort(Tag.compareByName);
  }

  Future<Map<String, List<Tag>>> _getScoresTags(
    Iterable<String> scoreIds,
  ) async {
    Map<String, List<Tag>> scoreTags = {};

    final tags = await _db.managers.tagsTable
        .filter((f) => f.scoreTagsTableRefs((f) => f.score.id.isIn(scoreIds)))
        .withReferences((prefetch) => prefetch(scoreTagsTableRefs: true))
        .get(distinct: true);
    for (final t in tags) {
      final tag = Tag(
        id: t.$1.id,
        name: t.$1.name,
        color: Color(t.$1.color),
        type: t.$1.type,
      );
      for (final s
          in t.$2.scoreTagsTableRefs.prefetchedData ?? <ScoreTagsTableData>[]) {
        if (!scoreTags.containsKey(s.score)) {
          scoreTags[s.score] = [tag];
        } else {
          scoreTags[s.score]!.add(tag);
        }
      }
    }
    for (final tags in scoreTags.values) {
      tags.sort(Tag.compareByName);
    }

    return scoreTags;
  }

  Future<void> updateScore(
    String scoreId, {
    String? title,
    required String composer,
    required String arranger,
    required String partOf,
    required String notes,
    ({String name, String link})? source,
  }) async {
    await _db.transaction(() async {
      final searchTitle =
          title ??
          (await _db.managers.scoresTable
                  .filter((f) => f.id(scoreId))
                  .getSingleOrNull())
              ?.title ??
          "";
      await _db.managers.scoresTable
          .filter((f) => f.id(scoreId))
          .update(
            (o) => o(
              title: title != null ? Value(title) : const Value.absent(),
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
              composer: composer.isNotEmpty
                  ? Value(composer)
                  : const Value(null),
              arranger: arranger.isNotEmpty
                  ? Value(arranger)
                  : const Value(null),
              partOf: partOf.isNotEmpty ? Value(partOf) : const Value(null),
              notes: notes.isNotEmpty ? Value(notes) : const Value(null),
              searchText: Value(
                generateSearchText([searchTitle, composer, arranger, partOf]),
              ),
            ),
          );
      _waitingForEdit.removeAll([scoreId]);
    });
    _updatedScoreIds.add((changed: {scoreId}, remoteTriggered: false));
  }

  void markEdited(String scoreId) => _waitingForEdit.remove(scoreId);

  Future<void> updateScoreTitle(String scoreId, String title) async {
    await _db.transaction(() async {
      final query = _db.selectOnly(_db.scoresTable)
        ..addColumns([
          _db.scoresTable.composer,
          _db.scoresTable.arranger,
          _db.scoresTable.partOf,
        ])
        ..where(_db.scoresTable.id.equals(scoreId));
      final row = await query.getSingleOrNull();
      final composer = row?.read(_db.scoresTable.composer);
      final arranger = row?.read(_db.scoresTable.arranger);
      final partOf = row?.read(_db.scoresTable.partOf);

      await _db.managers.scoresTable
          .filter((f) => f.id(scoreId))
          .update(
            (o) => o(
              title: Value(title),
              searchText: Value(
                generateSearchText([title, composer, arranger, partOf]),
              ),
            ),
          );
      _waitingForEdit.removeAll([scoreId]);
    });
    _updatedScoreIds.add((changed: {scoreId}, remoteTriggered: false));
  }

  Future<void> updateScoreSource(
    String scoreId, {
    required String source,
    required String sourceLink,
  }) async {
    await _db.transaction(() async {
      await _db.managers.scoresTable
          .filter((f) => f.id(scoreId))
          .update(
            (o) => o(
              source: source.isNotEmpty ? Value(source) : const Value(null),
              sourceLink: source.isNotEmpty && sourceLink.isNotEmpty
                  ? Value(sourceLink)
                  : const Value(null),
            ),
          );
      _waitingForEdit.removeAll([scoreId]);
    });
    _updatedScoreIds.add((changed: {scoreId}, remoteTriggered: false));
  }

  Future<void> updateScoreDifficulty(
    String scoreId,
    Difficulty? difficulty,
  ) async {
    await bulkEditScoreDifficulty([scoreId], difficulty);
  }

  Future<void> bulkEditScoreDifficulty(
    Iterable<String> scoreIds,
    Difficulty? difficulty,
  ) async {
    if (scoreIds.isEmpty) return;
    await _db.transaction(() async {
      await _db.managers.scoresTable
          .filter((f) => f.id.isIn(scoreIds))
          .update((o) => o(difficulty: Value(difficulty?.level)));
      _waitingForEdit.removeAll(scoreIds);
    });
    _updatedScoreIds.add((changed: scoreIds.toSet(), remoteTriggered: false));
  }

  Future<void> updateScoreMusicalKey(
    String scoreId,
    MusicalKey? musicalKey,
  ) async {
    await bulkEditScoreMusicalKey([scoreId], musicalKey);
  }

  Future<void> bulkEditScoreMusicalKey(
    Iterable<String> scoreIds,
    MusicalKey? musicalKey,
  ) async {
    if (scoreIds.isEmpty) return;
    await _db.transaction(() async {
      await _db.managers.scoresTable
          .filter((f) => f.id.isIn(scoreIds))
          .update((o) => o(musicalKey: Value(musicalKey?.name)));
      _waitingForEdit.removeAll(scoreIds);
    });
    _updatedScoreIds.add((changed: scoreIds.toSet(), remoteTriggered: false));
  }

  Future<void> bulkEditScoreSource(
    Iterable<String> scoreIds,
    String source,
    String sourceLink,
  ) async {
    if (scoreIds.isEmpty) return;
    await _db.transaction(() async {
      await _db.managers.scoresTable
          .filter((f) => f.id.isIn(scoreIds))
          .update(
            (o) => o(
              source: source.isNotEmpty ? Value(source) : const Value(null),
              sourceLink: source.isNotEmpty && sourceLink.isNotEmpty
                  ? Value(sourceLink)
                  : const Value(null),
            ),
          );
      _waitingForEdit.removeAll(scoreIds);
    });
    _updatedScoreIds.add((changed: scoreIds.toSet(), remoteTriggered: false));
  }

  Future<void> bulkEditScoreComposer(
    Iterable<String> scoreIds,
    String composer,
  ) async {
    await _bulkEditSearchableFields(scoreIds, composer: composer);
  }

  Future<void> bulkEditScoreArranger(
    Iterable<String> scoreIds,
    String arranger,
  ) async {
    await _bulkEditSearchableFields(scoreIds, arranger: arranger);
  }

  Future<void> bulkEditScorePartOf(
    Iterable<String> scoreIds,
    String partOf,
  ) async {
    await _bulkEditSearchableFields(scoreIds, partOf: partOf);
  }

  // null keeps the current value, "" clears it
  Future<void> _bulkEditSearchableFields(
    Iterable<String> scoreIds, {
    String? composer,
    String? arranger,
    String? partOf,
  }) async {
    if (scoreIds.isEmpty) return;
    await _db.transaction(() async {
      await _db.managers.scoresTable
          .filter((f) => f.id.isIn(scoreIds))
          .update(
            (o) => o(
              composer: composer == null
                  ? const Value.absent()
                  : Value(composer.isNotEmpty ? composer : null),
              arranger: arranger == null
                  ? const Value.absent()
                  : Value(arranger.isNotEmpty ? arranger : null),
              partOf: partOf == null
                  ? const Value.absent()
                  : Value(partOf.isNotEmpty ? partOf : null),
            ),
          );

      final query = _db.selectOnly(_db.scoresTable)
        ..addColumns([
          _db.scoresTable.id,
          _db.scoresTable.title,
          _db.scoresTable.composer,
          _db.scoresTable.arranger,
          _db.scoresTable.partOf,
        ])
        ..where(_db.scoresTable.id.isIn(scoreIds));
      final rows = await query.get();
      await _db.batch((batch) {
        for (final r in rows) {
          batch.update(
            _db.scoresTable,
            ScoresTableCompanion(
              searchText: Value(
                generateSearchText([
                  r.read(_db.scoresTable.title),
                  r.read(_db.scoresTable.composer),
                  r.read(_db.scoresTable.arranger),
                  r.read(_db.scoresTable.partOf),
                ]),
              ),
            ),
            where: (t) => t.id.equals(r.read(_db.scoresTable.id)!),
          );
        }
      });
      _waitingForEdit.removeAll(scoreIds);
    });
    _updatedScoreIds.add((changed: scoreIds.toSet(), remoteTriggered: false));
  }

  Future<void> updateLastOpened(String scoreId) async {
    await _db.managers.scoresTable
        .filter((f) => f.id(scoreId))
        .update((o) => o(lastOpened: Value(DateTime.now().toUtc())));
    _lastOpenedChanged.add(scoreId);
  }

  Future<Map<int, List<Stroke>>> getAnnotations(String scoreId) async {
    final rows = await _db.managers.scoreAnnotationsTable
        .filter((f) => f.score.id(scoreId))
        .get();
    final pages = {
      for (final row in rows) row.page: decodeStrokes(row.strokes),
    };
    return pages..removeWhere((_, strokes) => strokes.isEmpty);
  }

  Future<bool> getCropExcluded(String scoreId) async {
    final query = _db.selectOnly(_db.scoresTable)
      ..addColumns([_db.scoresTable.cropExcluded])
      ..where(_db.scoresTable.id.equals(scoreId));
    final row = await query.getSingleOrNull();
    return row?.read(_db.scoresTable.cropExcluded) ?? false;
  }

  Future<void> setCropExcluded(String scoreId, bool excluded) async {
    await _db.managers.scoresTable
        .filter((f) => f.id(scoreId))
        .update((o) => o(cropExcluded: Value(excluded)));
    _updatedScoreIds.add((changed: {scoreId}, remoteTriggered: false));
  }

  Future<List<ScoreBookmark>> getBookmarks(String scoreId) async {
    final rows = await _db.managers.scoreBookmarksTable
        .filter((f) => f.score.id(scoreId))
        .orderBy((o) => o.page.asc())
        .get();
    return rows
        .map((r) => ScoreBookmark(page: r.page, label: r.label))
        .toList();
  }

  static String? _bookmarkLabel(String? label) {
    final trimmed = label?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }

  Future<void> setBookmark(String scoreId, int page, String? label) async {
    final value = _bookmarkLabel(label);
    final written = await _db.transaction(() async {
      if (!await _bookmarkedScoreExists(scoreId)) return false;
      await _db.managers.scoreBookmarksTable.create(
        (o) => o(score: scoreId, page: page, label: Value(value)),
        onConflict: DoUpdate.withExcluded(
          (old, excluded) =>
              ScoreBookmarksTableCompanion.custom(label: excluded.label),
        ),
      );
      return true;
    });
    if (written) {
      _updatedScoreIds.add((changed: {scoreId}, remoteTriggered: false));
    }
  }

  Future<void> addBookmarks(
    String scoreId,
    List<ScoreBookmark> bookmarks,
  ) async {
    if (bookmarks.isEmpty) return;
    final written = await _db.transaction(() async {
      if (!await _bookmarkedScoreExists(scoreId)) return false;
      await _db.managers.scoreBookmarksTable.bulkCreate(
        (o) => bookmarks.map(
          (b) => o(
            score: scoreId,
            page: b.page,
            label: Value(_bookmarkLabel(b.label)),
          ),
        ),
        mode: InsertMode.insertOrIgnore,
      );
      return true;
    });
    if (written) {
      _updatedScoreIds.add((changed: {scoreId}, remoteTriggered: false));
    }
  }

  Future<bool> _bookmarkedScoreExists(String scoreId) async {
    final exists = await _db.managers.scoresTable
        .filter((f) => f.id(scoreId))
        .exists();
    if (!exists) Log.warn("Skipped bookmarks of deleted score $scoreId");
    return exists;
  }

  Future<void> removeBookmark(String scoreId, int page) async {
    final removed = await _db.managers.scoreBookmarksTable
        .filter((f) => f.score.id(scoreId) & f.page.equals(page))
        .delete();
    if (removed > 0) {
      _updatedScoreIds.add((changed: {scoreId}, remoteTriggered: false));
    }
  }

  Future<PageMargins?> getPageMargins(String scoreId) async {
    final s = _db.scoresTable;
    final query = _db.selectOnly(s)
      ..addColumns([
        s.processingVersion,
        s.marginLeft,
        s.marginTop,
        s.marginRight,
        s.marginBottom,
      ])
      ..where(s.id.equals(scoreId));
    final row = await query.getSingleOrNull();
    final version = row?.read(s.processingVersion);
    if (row == null || version == null || version < currentProcessingVersion) {
      return null;
    }
    final left = row.read(s.marginLeft);
    final top = row.read(s.marginTop);
    final right = row.read(s.marginRight);
    final bottom = row.read(s.marginBottom);
    if (left == null || top == null || right == null || bottom == null) {
      return null;
    }
    return PageMargins(left: left, top: top, right: right, bottom: bottom);
  }

  Future<void> saveAnnotations(
    String scoreId,
    Map<int, List<Stroke>> pages,
  ) async {
    final written = {
      for (final MapEntry(key: page, value: strokes) in pages.entries)
        if (strokes.isNotEmpty) page: encodeStrokes(strokes),
    };
    final saved = await _db.transaction(() async {
      final exists = await _db.managers.scoresTable
          .filter((f) => f.id(scoreId))
          .exists();
      if (!exists) return false;
      await _db.managers.scoreAnnotationsTable
          .filter((f) => f.score.id(scoreId) & f.page.isIn(written.keys).not())
          .delete();
      await _db.managers.scoreAnnotationsTable.bulkCreate(
        (o) => written.entries.map(
          (e) => o(score: scoreId, page: e.key, strokes: e.value),
        ),
        onConflict: DoUpdate.withExcluded(
          (old, excluded) =>
              ScoreAnnotationsTableCompanion.custom(strokes: excluded.strokes),
        ),
      );
      return true;
    });
    if (!saved) return;
    _updatedScoreIds.add((changed: {scoreId}, remoteTriggered: false));
  }

  Future<Tag> createTag({
    required String name,
    required Color color,
    required TagType type,
  }) async {
    final tag = await _db.managers.tagsTable.createReturning(
      (o) => o(
        id: _db.newId(),
        name: name,
        color: color.toARGB32(),
        type: Value(type),
      ),
    );
    _updatedTagIds.add((changed: {tag.id}, remoteTriggered: false));
    return Tag(
      id: tag.id,
      name: tag.name,
      color: Color(tag.color),
      type: tag.type,
    );
  }

  Future<List<Tag>> getTags({
    String? filter,
    TagType? type,
    int? size,
    int offset = 0,
    Iterable<String> excludeTagIds = const [],
  }) async {
    final q = _db.select(_db.tagsTable);
    if (filter != null) {
      q.where((tbl) => tbl.name.contains(filter));
    }
    if (type != null) {
      q.where((tbl) => tbl.type.equalsValue(type));
    }
    if (excludeTagIds.isNotEmpty) {
      q.where((tbl) => tbl.id.isNotIn(excludeTagIds));
    }
    if (size != null) {
      q.limit(size, offset: offset);
    }
    q.orderBy([
      (t) => OrderingTerm.asc(t.name.lower()),
      (t) => OrderingTerm.asc(t.name),
      (t) => OrderingTerm.asc(t.id),
    ]);
    final rows = await q.get();
    return rows
        .map(
          (t) =>
              Tag(id: t.id, name: t.name, color: Color(t.color), type: t.type),
        )
        .toList();
  }

  Future<List<Tag>> getTagsById(Iterable<String> tagIds) async {
    if (tagIds.isEmpty) return [];
    final q = _db.select(_db.tagsTable);
    q.where((tbl) => tbl.id.isIn(tagIds));
    q.orderBy([
      (t) => OrderingTerm.asc(t.name.lower()),
      (t) => OrderingTerm.asc(t.name),
      (t) => OrderingTerm.asc(t.id),
    ]);
    final rows = await q.get();
    return rows
        .map(
          (t) =>
              Tag(id: t.id, name: t.name, color: Color(t.color), type: t.type),
        )
        .toList();
  }

  Future<void> updateTag(
    String tagId, {
    required String name,
    required Color color,
  }) async {
    await _db.managers.tagsTable
        .filter((f) => f.id(tagId))
        .update((o) => o(name: Value(name), color: Value(color.toARGB32())));
    final affectedScores = await _db.managers.scoreTagsTable
        .filter((f) => f.tag.id(tagId))
        .map((s) => s.score)
        .get();
    _updatedScoreIds.add((
      changed: affectedScores.toSet(),
      remoteTriggered: false,
    ));
    _updatedTagIds.add((changed: {tagId}, remoteTriggered: false));
  }

  Future<void> deleteTag(String tagId) async {
    await _db.transaction(() async {
      final affectedScores = await _db.managers.scoreTagsTable
          .filter((f) => f.tag.id(tagId))
          .map((s) => s.score)
          .get();
      final affectedExercises = await _db.managers.exerciseTagsTable
          .filter((f) => f.tag.id(tagId))
          .map((e) => e.exercise)
          .get();
      await _db.managers.tagsTable.filter((f) => f.id(tagId)).delete();
      _updatedScoreIds.add((
        changed: affectedScores.toSet(),
        remoteTriggered: false,
      ));
      _updatedTagIds.add((changed: {tagId}, remoteTriggered: false));
      if (affectedExercises.isNotEmpty) {
        _untaggedExerciseIds.add(affectedExercises.toSet());
      }
    });
  }

  Future<void> addScoreInstruments(
    String scoreId,
    Iterable<String> instruments,
  ) async {
    await _db.transaction(() async {
      await _db.managers.instrumentsTable.bulkCreate(
        (o) => instruments.map((i) => o(score: scoreId, instrument: i)),
        onConflict: DoNothing(),
      );
      _waitingForEdit.removeAll([scoreId]);
    });
    _updatedScoreIds.add((changed: {scoreId}, remoteTriggered: false));
  }

  Future<void> removeScoreInstruments(
    String scoreId,
    Iterable<String> instruments,
  ) async {
    await _db.transaction(() async {
      await _db.managers.instrumentsTable
          .filter((f) => f.score.id(scoreId) & f.instrument.isIn(instruments))
          .delete();
      _waitingForEdit.removeAll([scoreId]);
    });
    _updatedScoreIds.add((changed: {scoreId}, remoteTriggered: false));
  }

  Future<void> addScoreGenre(String scoreId, Iterable<String> genres) async {
    await _db.transaction(() async {
      await _db.managers.genresTable.bulkCreate(
        (o) => genres.map((g) => o(score: scoreId, genre: g)),
        onConflict: DoNothing(),
      );
      _waitingForEdit.removeAll([scoreId]);
    });
    _updatedScoreIds.add((changed: {scoreId}, remoteTriggered: false));
  }

  Future<void> removeScoreGenres(
    String scoreId,
    Iterable<String> genres,
  ) async {
    await _db.transaction(() async {
      await _db.managers.genresTable
          .filter((f) => f.score.id(scoreId) & f.genre.isIn(genres))
          .delete();
      _waitingForEdit.removeAll([scoreId]);
    });
    _updatedScoreIds.add((changed: {scoreId}, remoteTriggered: false));
  }

  Future<void> bulkEditScoreTags(
    Iterable<String> scoreIds,
    Iterable<String> addTagIds,
    Iterable<String> removeTagIds,
  ) async {
    if (scoreIds.isEmpty) return;
    await _db.transaction(() async {
      if (addTagIds.isNotEmpty) {
        await _db.managers.scoreTagsTable.bulkCreate(
          (o) =>
              scoreIds.expand((s) => addTagIds.map((t) => o(score: s, tag: t))),
          onConflict: DoNothing(),
        );
      }
      if (removeTagIds.isNotEmpty) {
        await _db.managers.scoreTagsTable
            .filter(
              (f) => f.score.id.isIn(scoreIds) & f.tag.id.isIn(removeTagIds),
            )
            .delete();
      }
      _waitingForEdit.removeAll(scoreIds);
    });
    _updatedScoreIds.add((changed: scoreIds.toSet(), remoteTriggered: false));
  }

  Future<void> bulkEditScoreInstruments(
    Iterable<String> scoreIds,
    Iterable<String> addInstruments,
    Iterable<String> removeInstruments,
  ) async {
    if (scoreIds.isEmpty) return;
    await _db.transaction(() async {
      if (addInstruments.isNotEmpty) {
        await _db.managers.instrumentsTable.bulkCreate(
          (o) => scoreIds.expand(
            (s) => addInstruments.map((i) => o(score: s, instrument: i)),
          ),
          onConflict: DoNothing(),
        );
      }
      if (removeInstruments.isNotEmpty) {
        await _db.managers.instrumentsTable
            .filter(
              (f) =>
                  f.score.id.isIn(scoreIds) &
                  f.instrument.isIn(removeInstruments),
            )
            .delete();
      }
      _waitingForEdit.removeAll(scoreIds);
    });
    _updatedScoreIds.add((changed: scoreIds.toSet(), remoteTriggered: false));
  }

  Future<void> bulkEditScoreGenres(
    Iterable<String> scoreIds,
    Iterable<String> addGenres,
    Iterable<String> removeGenres,
  ) async {
    if (scoreIds.isEmpty) return;
    await _db.transaction(() async {
      if (addGenres.isNotEmpty) {
        await _db.managers.genresTable.bulkCreate(
          (o) => scoreIds.expand(
            (s) => addGenres.map((g) => o(score: s, genre: g)),
          ),
          onConflict: DoNothing(),
        );
      }
      if (removeGenres.isNotEmpty) {
        await _db.managers.genresTable
            .filter(
              (f) => f.score.id.isIn(scoreIds) & f.genre.isIn(removeGenres),
            )
            .delete();
      }
      _waitingForEdit.removeAll(scoreIds);
    });
    _updatedScoreIds.add((changed: scoreIds.toSet(), remoteTriggered: false));
  }

  Future<void> addScoreTags(String scoreId, Iterable<String> tagIds) async {
    await _db.transaction(() async {
      await _db.managers.scoreTagsTable.bulkCreate(
        (o) => tagIds.map((id) => o(score: scoreId, tag: id)),
        onConflict: DoNothing(),
      );
      _waitingForEdit.removeAll([scoreId]);
    });
    _updatedScoreIds.add((changed: {scoreId}, remoteTriggered: false));
  }

  Future<void> removeScoreTag(String scoreId, String tagId) async {
    await _db.transaction(() async {
      await _db.managers.scoreTagsTable
          .filter((f) => f.score.id(scoreId) & f.tag.id(tagId))
          .delete();
      _waitingForEdit.removeAll([scoreId]);
    });
    _updatedScoreIds.add((changed: {scoreId}, remoteTriggered: false));
  }

  Future<List<Score>> importAll(
    Iterable<XFile> files, {
    required ScoreStatus status,
    ScoreType type = ScoreType.score,
  }) async {
    final imported = <({String id, String title, _NewFile file})>[];
    try {
      for (final file in files) {
        imported.add((
          id: _db.newId(),
          title: path.basenameWithoutExtension(file.name),
          file: await _prepareFile(file),
        ));
      }

      final now = DateTime.now().toUtc();
      await _db.transaction(() async {
        for (final score in imported) {
          await _keepFile(score.file);
        }
        await _db.managers.scoresTable.bulkCreate(
          (o) => imported.map(
            (score) => o(
              id: score.id,
              title: score.title,
              file: score.file.reference,
              type: Value(type),
              searchText: Value(generateSearchText([score.title])),
              fileChangedAt: Value(now),
            ),
          ),
        );
      });
    } finally {
      for (final score in imported) {
        await _deleteIfExists(score.file.temporary);
      }
    }

    final ids = imported.map((score) => score.id).toSet();
    switch (status) {
      case ScoreStatus.needsFirstEdit:
        _waitingForEdit.addAll(ids);
      case ScoreStatus.uncreatedParent:
        _withoutParent.addAll(ids);
      case ScoreStatus.created:
        break;
    }
    _updatedScoreIds.add((changed: ids, remoteTriggered: false));
    _processingRequests.add(ids);
    return getScoresById(ids);
  }

  /// Copies [file] next to the local files and checks it. The caller has to
  /// delete the copy if it does not end up in [_keepFile].
  Future<_NewFile> _prepareFile(XFile file) async {
    final fileType = await _getFileType(file);
    if (fileType == null) throw InvalidFileTypeException(filePath: file.path);

    final temporary = _localFiles.newTempFile();
    try {
      await temporary.parent.create(recursive: true);
      await file.saveTo(temporary.path);
      await _validateFile(temporary, fileType, name: file.name);
      final (:hash, :size) = await hashFile(temporary.path);
      return (
        temporary: temporary,
        hash: hash,
        size: size,
        reference: "$hash${fileTypeExtension(fileType)}",
      );
    } catch (_) {
      await _deleteIfExists(temporary);
      rethrow;
    }
  }

  /// Has to run in the transaction that writes the row using the file.
  Future<void> _keepFile(_NewFile file) =>
      _localFiles.keep(file.temporary, file.hash, file.size);

  static Future<void> _deleteIfExists(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } on FileSystemException catch (e, st) {
      // deleted at a later launch
      Log.warn("Could not delete a temporary file", e: e, st: st);
    }
  }

  Future<void> updateScoreFile(String scoreId, XFile file) async {
    final newFile = await _prepareFile(file);
    try {
      await _db.transaction(() async {
        await _keepFile(newFile);
        await _db.managers.scoresTable
            .filter((f) => f.id(scoreId))
            .update(
              (o) => o(
                file: Value(newFile.reference),
                fileChangedAt: Value(DateTime.now().toUtc()),
              ),
            );
        await _db.clearProcessingResult(scoreId);
      });
    } finally {
      await _deleteIfExists(newFile.temporary);
    }
    _waitingForEdit.remove(scoreId);

    await _thumbnailService.invalidateThumbnails([scoreId]);
    _updatedScoreIds.add((changed: {scoreId}, remoteTriggered: false));
    _processingRequests.add({scoreId});
  }

  Future<List<String>> getInstruments({
    String filter = "",
    int? size,
    int offset = 0,
    Iterable<String> exclude = const [],
  }) async {
    final query = _db.selectOnly(_db.instrumentsTable, distinct: true)
      ..addColumns([_db.instrumentsTable.instrument]);
    if (filter.isNotEmpty) {
      query.where(_db.instrumentsTable.instrument.contains(filter));
    }
    if (exclude.isNotEmpty) {
      query.where(_db.instrumentsTable.instrument.isNotIn(exclude));
    }
    query.orderBy([
      OrderingTerm.asc(_db.instrumentsTable.instrument.lower()),
      OrderingTerm.asc(_db.instrumentsTable.instrument),
    ]);
    if (size != null) {
      query.limit(size, offset: offset);
    }
    return await query
        .map((r) => r.read(_db.instrumentsTable.instrument)!)
        .get();
  }

  Future<List<String>> getGenres({
    String filter = "",
    int? size,
    int offset = 0,
    Iterable<String> exclude = const [],
  }) async {
    final query = _db.selectOnly(_db.genresTable, distinct: true)
      ..addColumns([_db.genresTable.genre]);
    if (filter.isNotEmpty) {
      query.where(_db.genresTable.genre.contains(filter));
    }
    if (exclude.isNotEmpty) {
      query.where(_db.genresTable.genre.isNotIn(exclude));
    }
    query.orderBy([
      OrderingTerm.asc(_db.genresTable.genre.lower()),
      OrderingTerm.asc(_db.genresTable.genre),
    ]);
    if (size != null) {
      query.limit(size, offset: offset);
    }
    return await query.map((r) => r.read(_db.genresTable.genre)!).get();
  }

  Future<List<String>> getComposers({
    String filter = "",
    int? size,
    int offset = 0,
  }) async {
    final query = _db.selectOnly(_db.scoresTable, distinct: true)
      ..addColumns([_db.scoresTable.composer]);
    if (filter.isEmpty) {
      query.where(_db.scoresTable.composer.isNotNull());
    } else {
      query.where(
        _db.scoresTable.composer.isNotNull() &
            _db.scoresTable.composer.contains(filter),
      );
    }
    query.orderBy([
      OrderingTerm.asc(_db.scoresTable.composer.lower()),
      OrderingTerm.asc(_db.scoresTable.composer),
    ]);
    if (size != null) {
      query.limit(size, offset: offset);
    }
    return await query.map((r) => r.read(_db.scoresTable.composer)!).get();
  }

  Future<List<String>> getArrangers({
    String filter = "",
    int? size,
    int offset = 0,
  }) async {
    final query = _db.selectOnly(_db.scoresTable, distinct: true)
      ..addColumns([_db.scoresTable.arranger]);
    if (filter.isEmpty) {
      query.where(_db.scoresTable.arranger.isNotNull());
    } else {
      query.where(
        _db.scoresTable.arranger.isNotNull() &
            _db.scoresTable.arranger.contains(filter),
      );
    }
    query.orderBy([
      OrderingTerm.asc(_db.scoresTable.arranger.lower()),
      OrderingTerm.asc(_db.scoresTable.arranger),
    ]);
    if (size != null) {
      query.limit(size, offset: offset);
    }
    return await query.map((r) => r.read(_db.scoresTable.arranger)!).get();
  }

  Future<List<String>> getPartOfs({
    String filter = "",
    int? size,
    int offset = 0,
  }) async {
    final query = _db.selectOnly(_db.scoresTable, distinct: true)
      ..addColumns([_db.scoresTable.partOf]);
    if (filter.isEmpty) {
      query.where(_db.scoresTable.partOf.isNotNull());
    } else {
      query.where(
        _db.scoresTable.partOf.isNotNull() &
            _db.scoresTable.partOf.contains(filter),
      );
    }
    query.orderBy([
      OrderingTerm.asc(_db.scoresTable.partOf.lower()),
      OrderingTerm.asc(_db.scoresTable.partOf),
    ]);
    if (size != null) {
      query.limit(size, offset: offset);
    }
    return await query.map((r) => r.read(_db.scoresTable.partOf)!).get();
  }

  Future<List<String>> getSources({
    String filter = "",
    int? size,
    int offset = 0,
  }) async {
    final query = _db.selectOnly(_db.scoresTable, distinct: true)
      ..addColumns([_db.scoresTable.source]);
    if (filter.isEmpty) {
      query.where(_db.scoresTable.source.isNotNull());
    } else {
      query.where(
        _db.scoresTable.source.isNotNull() &
            _db.scoresTable.source.contains(filter),
      );
    }
    query.orderBy([
      OrderingTerm.asc(_db.scoresTable.source.lower()),
      OrderingTerm.asc(_db.scoresTable.source),
    ]);
    if (size != null) {
      query.limit(size, offset: offset);
    }
    return await query.map((r) => r.read(_db.scoresTable.source)!).get();
  }

  Future<void> deleteScore(String scoreId) async {
    await deleteScores({scoreId});
  }

  Future<void> deleteScores(Set<String> scoreIds) async {
    if (scoreIds.isEmpty) return;
    final parents = await _db.transaction(() async {
      final parents = await _parentsOf(scoreIds);
      await _db.managers.scoresTable
          .filter((f) => f.id.isIn(scoreIds))
          .delete();
      return parents;
    });
    _forget(scoreIds);

    await _thumbnailService.invalidateThumbnails(scoreIds);
    _updatedScoreIds.add((changed: scoreIds, remoteTriggered: false));
    _deletedScoreIds.add(scoreIds);
    _deletedFrom.add(parents);
  }

  void _forget(Set<String> deletedIds) {
    _waitingForEdit.removeAll(deletedIds);
    _withoutParent.removeAll(deletedIds);
  }

  Future<ScoreParents> _parentsOf(Set<String> scoreIds) async {
    Future<Set<String>> select(
      TableInfo table,
      GeneratedColumn<String> parent,
      GeneratedColumn<String> score,
    ) async {
      final query = _db.selectOnly(table, distinct: true)
        ..addColumns([parent])
        ..where(score.isIn(scoreIds));
      return {for (final row in await query.get()) row.read(parent)!};
    }

    final setlistEntries = _db.setlistEntriesTable;
    final exerciseScores = _db.exerciseScoresTable;
    final routineEntries = _db.practiceRoutineEntriesTable;
    return (
      setlists: await select(
        setlistEntries,
        setlistEntries.setlist,
        setlistEntries.score,
      ),
      exercises: await select(
        exerciseScores,
        exerciseScores.exercise,
        exerciseScores.score,
      ),
      routines: await select(
        routineEntries,
        routineEntries.routine,
        routineEntries.defaultScore,
      ),
    );
  }

  /// Do not call this while the user could be on a page where they create
  /// one such parent.
  Future<void> deleteScoresWithUncreatedParent() =>
      deleteScores(Set.of(_withoutParent));

  /// The exercise of these scores was created.
  void markParentCreated(Iterable<String> scoreIds) =>
      _withoutParent.removeAll(scoreIds);

  void remoteChangedTags(Set<String> tagIds) {
    if (tagIds.isEmpty) return;
    _updatedTagIds.add((changed: tagIds, remoteTriggered: true));
  }

  void remoteChangedScores(Set<String> scoreIds) {
    if (scoreIds.isEmpty) return;
    _updatedScoreIds.add((changed: scoreIds, remoteTriggered: true));
  }

  void requestProcessing(Set<String> scoreIds) {
    if (scoreIds.isEmpty) return;
    _processingRequests.add(scoreIds);
  }

  void announceDeletedScores(Set<String> scoreIds) {
    if (scoreIds.isEmpty) return;
    _forget(scoreIds);
    _deletedScoreIds.add(scoreIds);
  }

  static final _whitespaceRegex = RegExp(r'\s+');

  static String generateSearchText(Iterable<String?> dataFields) {
    String result = dataFields
        .where((f) => f != null && f.isNotEmpty)
        .map((f) {
          return f!.trim().toLowerCase().replaceAll(_whitespaceRegex, " ");
        })
        .join(" ");
    result = removeDiacritics(result);
    return " $result ";
  }

  Iterable<String> _generateSearchFields(String input) {
    if (input.isEmpty) return const [];
    input = input.trim().toLowerCase().replaceAll(_whitespaceRegex, " ");
    input = removeDiacritics(input);
    return input.split(" ").map((s) => " $s");
  }

  Future<void> _validateFile(
    File file,
    FileType fileType, {
    required String name,
  }) async {
    if (fileType != FileType.pdf) return;
    switch (await _pdfValidationService.validate(file.path)) {
      case PdfValidity.valid:
        return;
      case PdfValidity.invalid:
        throw InvalidPdfException(fileName: name);
      case PdfValidity.passwordProtected:
        throw PasswordProtectedPdfException(fileName: name);
    }
  }

  Future<FileType?> _getFileType(XFile file) async {
    FileType? ft = fileTypeFromMimeType(file.mimeType);
    if (ft != null) return ft;
    ft = fileTypeFromExtension(path.extension(file.name));
    if (ft != null) return ft;
    return fileTypeFromMagicBytes(await _readHeader(file, maxMagicBytesLength));
  }

  Future<List<int>> _readHeader(XFile file, int length) async {
    final builder = BytesBuilder(copy: false);
    try {
      await for (final chunk in file.openRead(0, length)) {
        builder.add(chunk);
        if (builder.length >= length) break;
      }
    } catch (e, st) {
      Log.warn("Could not read header of ${file.name}", e: e, st: st);
      return const [];
    }
    return builder.takeBytes();
  }
}
