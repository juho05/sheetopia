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
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:rxdart/rxdart.dart';
import 'package:sheetopia/data/repositories/logger/log.dart';
import 'package:sheetopia/data/repositories/scores/difficulty.dart';
import 'package:sheetopia/data/repositories/scores/filter_match_type.dart';
import 'package:sheetopia/data/repositories/scores/musical_key.dart';
import 'package:sheetopia/data/repositories/scores/score.dart';
import 'package:sheetopia/data/repositories/scores/score_bookmark.dart';
import 'package:sheetopia/data/repositories/scores/stroke.dart';
import 'package:sheetopia/data/repositories/scores/tag.dart';
import 'package:sheetopia/data/services/database/database.dart';
import 'package:sheetopia/data/services/database/instr_expression.dart';
import 'package:sheetopia/data/services/database/scores_table.dart';
import 'package:sheetopia/data/services/database/tags_table.dart';
import 'package:sheetopia/data/services/pdf_validation_service.dart';
import 'package:sheetopia/data/services/score_processing/page_margins.dart';
import 'package:sheetopia/data/services/thumbnail_service.dart';
import 'package:sheetopia/utils/compare_names.dart';
import 'package:sheetopia/utils/id_path.dart';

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

class ScoresRepository {
  final Database _db;
  final ThumbnailService _thumbnailService;
  final PdfValidationService _pdfValidationService;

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
    );
  }

  Future<String?> getNextScoreIdThatNeedsEdit({String? skipId}) async {
    final q = _db.selectOnly(_db.scoresTable);
    q.addColumns([_db.scoresTable.id]);
    q.where(_db.scoresTable.status.equals(ScoreStatus.needsFirstEdit.name));
    if (skipId != null) {
      q.where(_db.scoresTable.id.equals(skipId).not());
    }
    q.orderBy([
      OrderingTerm.asc(_db.scoresTable.metadataUpdatedAt),
      OrderingTerm.asc(_db.scoresTable.id),
    ]);
    q.limit(1);
    final result = await q.getSingleOrNull();
    return result?.read(_db.scoresTable.id);
  }

  Future<List<Score>> getScoresWithUncreatedParent({
    required ScoreType type,
  }) async {
    final rows =
        await (_db.select(_db.scoresTable)..where(
              (t) =>
                  t.type.equals(type.name) &
                  t.status.equals(ScoreStatus.uncreatedParent.name),
            ))
            .get();
    return hydrateScores(rows);
  }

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

    return Future.wait(
      rows.map(
        (row) => _toScore(
          row,
          genres: scoreGenres[row.id] ?? const [],
          instruments: scoreInstruments[row.id] ?? const [],
          tags: scoreTags[row.id] ?? const [],
        ),
      ),
    );
  }

  Future<Score> _toScore(
    ScoresTableData score, {
    required List<String> genres,
    required List<String> instruments,
    required List<Tag> tags,
  }) async {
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
      annotations: score.annotations,
      genres: genres,
      instruments: instruments,
      tags: tags,
      type: score.type,
      metadataUpdatedAt: score.metadataUpdatedAt.toUtc(),
      fileUpdatedAt: score.fileUpdatedAt.toUtc(),
      fileType: score.fileType,
      file: score.fileDownloaded
          ? await scoreFile(score.id, score.fileType)
          : null,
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
    final scoreIds = scores.map((s) => s.id).toList();

    final scoreGenres = await _getScoresGenres(scoreIds);
    final scoreInstruments = await _getScoresInstruments(scoreIds);
    final scoreTags = await _getScoresTags(scoreIds);

    return Future.wait(
      scores.map(
        (s) => _toScore(
          s,
          genres: scoreGenres[s.id] ?? const [],
          instruments: scoreInstruments[s.id] ?? const [],
          tags: scoreTags[s.id] ?? const [],
        ),
      ),
    );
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
        updatedAt: t.$1.updatedAt.toUtc(),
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
              metadataUpdatedAt: Value(DateTime.now().toUtc()),
              metadataUploaded: const Value(false),
            ),
          );
      await updateScoreStatus([scoreId]);
    });
    _updatedScoreIds.add((changed: {scoreId}, remoteTriggered: false));
  }

  Future<void> updateScoreStatus(Iterable<String> scoreIds) async {
    if (scoreIds.isEmpty) return;
    await _db.managers.scoresTable
        .filter(
          (f) =>
              f.id.isIn(scoreIds) & f.status.equals(ScoreStatus.needsFirstEdit),
        )
        .update((o) => o(status: const Value(ScoreStatus.created)));
  }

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
              metadataUpdatedAt: Value(DateTime.now().toUtc()),
              metadataUploaded: const Value(false),
            ),
          );
      await updateScoreStatus([scoreId]);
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
              metadataUpdatedAt: Value(DateTime.now().toUtc()),
              metadataUploaded: const Value(false),
            ),
          );
      await updateScoreStatus([scoreId]);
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
          .update(
            (o) => o(
              difficulty: Value(difficulty?.level),
              metadataUpdatedAt: Value(DateTime.now().toUtc()),
              metadataUploaded: const Value(false),
            ),
          );
      await updateScoreStatus(scoreIds);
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
          .update(
            (o) => o(
              musicalKey: Value(musicalKey?.name),
              metadataUpdatedAt: Value(DateTime.now().toUtc()),
              metadataUploaded: const Value(false),
            ),
          );
      await updateScoreStatus(scoreIds);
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
              metadataUpdatedAt: Value(DateTime.now().toUtc()),
              metadataUploaded: const Value(false),
            ),
          );
      await updateScoreStatus(scoreIds);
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
              metadataUpdatedAt: Value(DateTime.now().toUtc()),
              metadataUploaded: const Value(false),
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
      await updateScoreStatus(scoreIds);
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
    final query = _db.selectOnly(_db.scoresTable)
      ..addColumns([_db.scoresTable.annotations])
      ..where(_db.scoresTable.id.equals(scoreId));
    final row = await query.getSingleOrNull();
    return decodeAnnotations(row?.read(_db.scoresTable.annotations));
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
        .update(
          (o) => o(
            cropExcluded: Value(excluded),
            metadataUpdatedAt: Value(DateTime.now().toUtc()),
            metadataUploaded: const Value(false),
          ),
        );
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
      await _markMetadataChanged([scoreId]);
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
      await _markMetadataChanged([scoreId]);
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
    final removed = await _db.transaction(() async {
      final removed = await _db.managers.scoreBookmarksTable
          .filter((f) => f.score.id(scoreId) & f.page.equals(page))
          .delete();
      if (removed > 0) await _markMetadataChanged([scoreId]);
      return removed;
    });
    if (removed > 0) {
      _updatedScoreIds.add((changed: {scoreId}, remoteTriggered: false));
    }
  }

  Future<void> _markMetadataChanged(Iterable<String> scoreIds) async {
    await _db.managers.scoresTable
        .filter((f) => f.id.isIn(scoreIds))
        .update(
          (o) => o(
            metadataUpdatedAt: Value(DateTime.now().toUtc()),
            metadataUploaded: const Value(false),
          ),
        );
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
    await _db.managers.scoresTable
        .filter((f) => f.id(scoreId))
        .update(
          (o) => o(
            annotations: Value(encodeAnnotations(pages)),
            metadataUpdatedAt: Value(DateTime.now().toUtc()),
            metadataUploaded: const Value(false),
          ),
        );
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
        updatedAt: Value(DateTime.now().toUtc()),
      ),
    );
    _updatedTagIds.add((changed: {tag.id}, remoteTriggered: false));
    return Tag(
      id: tag.id,
      name: tag.name,
      color: Color(tag.color),
      type: tag.type,
      updatedAt: tag.updatedAt.toUtc(),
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
          (t) => Tag(
            id: t.id,
            name: t.name,
            updatedAt: t.updatedAt.toUtc(),
            color: Color(t.color),
            type: t.type,
          ),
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
          (t) => Tag(
            id: t.id,
            name: t.name,
            updatedAt: t.updatedAt.toUtc(),
            color: Color(t.color),
            type: t.type,
          ),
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
        .update(
          (o) => o(
            name: Value(name),
            color: Value(color.toARGB32()),
            updatedAt: Value(DateTime.now().toUtc()),
            uploaded: const Value(false),
          ),
        );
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
      await _db.managers.deletedTagsTable.create(
        (o) => o(tagId: tagId, deletedAt: Value(DateTime.now().toUtc())),
        onConflict: DoUpdate.withExcluded(
          (old, excluded) =>
              DeletedTagsTableCompanion.custom(deletedAt: excluded.deletedAt),
        ),
      );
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
      await _markMetadataChanged([scoreId]);
      await updateScoreStatus([scoreId]);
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
      await _markMetadataChanged([scoreId]);
      await updateScoreStatus([scoreId]);
    });
    _updatedScoreIds.add((changed: {scoreId}, remoteTriggered: false));
  }

  Future<void> addScoreGenre(String scoreId, Iterable<String> genres) async {
    await _db.transaction(() async {
      await _db.managers.genresTable.bulkCreate(
        (o) => genres.map((g) => o(score: scoreId, genre: g)),
        onConflict: DoNothing(),
      );
      await _markMetadataChanged([scoreId]);
      await updateScoreStatus([scoreId]);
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
      await _markMetadataChanged([scoreId]);
      await updateScoreStatus([scoreId]);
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
      await _markMetadataChanged(scoreIds);
      await updateScoreStatus(scoreIds);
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
      await _markMetadataChanged(scoreIds);
      await updateScoreStatus(scoreIds);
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
      await _markMetadataChanged(scoreIds);
      await updateScoreStatus(scoreIds);
    });
    _updatedScoreIds.add((changed: scoreIds.toSet(), remoteTriggered: false));
  }

  Future<void> addScoreTags(String scoreId, Iterable<String> tagIds) async {
    await _db.transaction(() async {
      await _db.managers.scoreTagsTable.bulkCreate(
        (o) => tagIds.map((id) => o(score: scoreId, tag: id)),
        onConflict: DoNothing(),
      );
      await _markMetadataChanged([scoreId]);
      await updateScoreStatus([scoreId]);
    });
    _updatedScoreIds.add((changed: {scoreId}, remoteTriggered: false));
  }

  Future<void> removeScoreTag(String scoreId, String tagId) async {
    await _db.transaction(() async {
      await _db.managers.scoreTagsTable
          .filter((f) => f.score.id(scoreId) & f.tag.id(tagId))
          .delete();
      await _markMetadataChanged([scoreId]);
      await updateScoreStatus([scoreId]);
    });
    _updatedScoreIds.add((changed: {scoreId}, remoteTriggered: false));
  }

  Future<List<Score>> importAll(
    Iterable<XFile> files, {
    required ScoreStatus status,
    ScoreType type = ScoreType.score,
  }) async {
    List<Score> scores = [];
    final List<Directory> createdDirs = [];
    try {
      for (final f in files) {
        final fileType = await _getFileType(f);
        if (fileType == null) {
          throw InvalidFileTypeException(filePath: f.path);
        }

        final id = _db.newId();
        final title = path.basenameWithoutExtension(f.name);

        createdDirs.add(await createScoreDir(id));
        final file = await scoreFile(id, fileType);

        await f.saveTo(file.path);
        await _validateFile(file, fileType, name: f.name);

        final now = DateTime.now().toUtc();
        scores.add(
          Score(
            id: id,
            title: title,
            composer: null,
            arranger: null,
            partOf: null,
            musicalKey: null,
            source: null,
            sourceLink: null,
            notes: null,
            difficulty: null,
            annotations: null,
            genres: const [],
            instruments: const [],
            tags: const [],
            type: type,
            fileUpdatedAt: now,
            metadataUpdatedAt: now,
            fileType: fileType,
            file: file,
            processingVersion: null,
            backgroundColor: null,
            cropExcluded: false,
          ),
        );
      }

      await _db.managers.scoresTable.bulkCreate(
        (o) => scores.map(
          (s) => o(
            id: s.id,
            title: s.title,
            searchText: generateSearchText([s.title]),
            metadataUpdatedAt: Value(s.metadataUpdatedAt.toUtc()),
            fileUpdatedAt: Value(s.fileUpdatedAt.toUtc()),
            fileDownloaded: true,
            fileType: s.fileType,
            type: Value(s.type),
            status: Value(status),
          ),
        ),
      );
    } catch (_) {
      for (final dir in createdDirs) {
        try {
          await dir.delete(recursive: true);
        } catch (_) {}
      }
      rethrow;
    }

    final ids = scores.map((s) => s.id).toSet();
    _updatedScoreIds.add((changed: ids, remoteTriggered: false));
    _processingRequests.add(ids);
    return scores;
  }

  static Future<void> replaceFile(File source, File target) async {
    try {
      await source.rename(target.path);
    } on FileSystemException {
      await source.copy(target.path);
      try {
        await source.delete();
      } catch (_) {}
    }
  }

  Future<void> updateScoreFile(String scoreId, XFile file) async {
    final score = (await getScore(scoreId))!;

    final fileType = await _getFileType(file);
    if (fileType == null) {
      throw InvalidFileTypeException(filePath: file.path);
    }

    final target = await scoreFile(scoreId, fileType);
    final newFile = File("${target.path}.new");
    try {
      await createScoreDir(scoreId);
      await file.saveTo(newFile.path);
      await _validateFile(newFile, fileType, name: file.name);
    } catch (_) {
      try {
        await newFile.delete();
      } catch (_) {}
      rethrow;
    }

    try {
      await _db.transaction(() async {
        await _db.managers.scoresTable
            .filter((f) => f.id(scoreId))
            .update(
              (o) => o(
                fileUpdatedAt: Value(DateTime.now().toUtc()),
                fileType: Value(fileType),
                fileUploaded: const Value(false),
                fileDownloaded: const Value(true),
              ),
            );
        await _db.clearProcessingResult(scoreId);
        await updateScoreStatus([scoreId]);
        await replaceFile(newFile, target);
      });
    } catch (_) {
      try {
        await newFile.delete();
      } catch (_) {}
      rethrow;
    }

    await _thumbnailService.invalidateThumbnails([scoreId]);
    if (fileTypeExtension(fileType) != fileTypeExtension(score.fileType)) {
      try {
        await (await scoreFile(score.id, score.fileType)).delete();
      } catch (_) {}
    }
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
    await _db.transaction(() async {
      await _db.managers.scoresTable
          .filter((f) => f.id.isIn(scoreIds))
          .delete();
      await _db.managers.deletedScoresTable.bulkCreate(
        (o) => scoreIds.map(
          (scoreId) =>
              o(scoreId: scoreId, deletedAt: Value(DateTime.now().toUtc())),
        ),
        onConflict: DoUpdate.withExcluded(
          (old, excluded) =>
              DeletedScoresTableCompanion.custom(deletedAt: excluded.deletedAt),
        ),
      );
    });

    for (final scoreId in scoreIds) {
      await cleanupScoreFilesAfterDelete(scoreId);
    }
    _updatedScoreIds.add((changed: scoreIds, remoteTriggered: false));
    _deletedScoreIds.add(scoreIds);
  }

  /// Do not call this while the user could be on a page where they create
  /// one such parent.
  Future<void> deleteScoresWithUncreatedParent() async {
    final q = _db.selectOnly(_db.scoresTable);
    q.addColumns([_db.scoresTable.id]);
    q.where(_db.scoresTable.status.equals(ScoreStatus.uncreatedParent.name));
    final scoreIds = (await q.get())
        .map((r) => r.read(_db.scoresTable.id))
        .nonNulls;
    await deleteScores(scoreIds.toSet());
  }

  /// Deletes all scores not of type score that have no owner.
  /// Scores stored or modified in the last 3h are not deleted.
  Future<void> deleteAbandonedScores() async {
    final cutoff = DateTime.now().subtract(const Duration(hours: 3)).toUtc();
    final linkedScoreIds = _db.selectOnly(_db.exerciseScoresTable)
      ..addColumns([_db.exerciseScoresTable.score]);
    final query = _db.selectOnly(_db.scoresTable)
      ..addColumns([_db.scoresTable.id])
      ..where(
        _db.scoresTable.type.equalsValue(ScoreType.exercise) &
            _db.scoresTable.id.isNotInQuery(linkedScoreIds) &
            _db.scoresTable.insertedAt.isSmallerThanValue(cutoff) &
            _db.scoresTable.metadataUpdatedAt.isSmallerThanValue(cutoff) &
            _db.scoresTable.fileUpdatedAt.isSmallerThanValue(cutoff),
      );
    await deleteScores(
      (await query.get())
          .map((row) => row.read(_db.scoresTable.id))
          .nonNulls
          .toSet(),
    );
  }

  static const _cleanupRetries = 5;
  static const _cleanupInitialDelay = Duration(milliseconds: 500);

  final Set<String> _pendingCleanups = {};

  Future<void> cleanupScoreFilesAfterDelete(String scoreId) async {
    final Directory dir;
    try {
      dir = await scoreDir(scoreId);
      await _thumbnailService.invalidateThumbnails([scoreId]);
    } catch (e, st) {
      Log.error(
        "Failed to clean up files of deleted score $scoreId",
        e: e,
        st: st,
      );
      return;
    }
    if (_pendingCleanups.contains(scoreId)) return;
    try {
      await _deleteDirIfExists(dir);
    } on FileSystemException catch (_) {
      _pendingCleanups.add(scoreId);
      unawaited(
        _retryCleanup(
          scoreId,
          dir,
        ).whenComplete(() => _pendingCleanups.remove(scoreId)),
      );
    }
  }

  Future<void> _retryCleanup(String scoreId, Directory dir) async {
    var delay = _cleanupInitialDelay;
    for (var i = 0; i < _cleanupRetries; i++, delay *= 2) {
      await Future.delayed(delay);
      try {
        await _db.transaction(() async {
          if (await _db.managers.scoresTable
              .filter((f) => f.id(scoreId))
              .exists()) {
            return;
          }
          await _deleteDirIfExists(dir);
        });
        return;
      } catch (e, st) {
        if (i == _cleanupRetries - 1) {
          Log.error(
            "Failed to clean up files of deleted score $scoreId",
            e: e,
            st: st,
          );
        }
      }
    }
  }

  static Future<void> _deleteDirIfExists(Directory dir) async {
    if (await dir.exists()) await dir.delete(recursive: true);
  }

  Future<void> deleteAll() async {
    await _db.transaction(() async {
      await _db.managers.deletedScoresTable.delete();
      await _db.managers.deletedTagsTable.delete();
      await _db.managers.scoresTable.delete();
      await _db.managers.tagsTable.delete();
      await _db.managers.instrumentsTable.delete();
      await _db.managers.genresTable.delete();
      await _db.managers.scoreBookmarksTable.delete();
    });
    _updatedScoreIds.add((changed: {}, remoteTriggered: false));
    _updatedTagIds.add((changed: {}, remoteTriggered: false));
    (await scoresDir).delete(recursive: true);
    _cachedScoresDir = null;
  }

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
    _deletedScoreIds.add(scoreIds);
  }

  Directory? _cachedScoresDir;

  Future<Directory> get scoresDir async {
    if (_cachedScoresDir != null) return SynchronousFuture(_cachedScoresDir!);
    final dir = Directory(
      path.join(
        (await getApplicationSupportDirectory()).absolute.path,
        "scores",
      ),
    );
    await dir.create(recursive: true);
    _cachedScoresDir = dir;
    return dir;
  }

  Future<Directory> scoreDir(String id) async {
    return Directory(idPath((await scoresDir).path, id));
  }

  Future<Directory> createScoreDir(String id) async {
    final dir = await scoreDir(id);
    await dir.create(recursive: true);
    return dir;
  }

  Future<File> scoreFile(String id, FileType fileType) async {
    return File(
      path.join(
        (await scoreDir(id)).path,
        "score${fileTypeExtension(fileType)}",
      ),
    );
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
