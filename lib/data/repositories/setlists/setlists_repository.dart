/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';
import 'dart:ui';

import 'package:drift/drift.dart';
import 'package:rxdart/rxdart.dart';
import 'package:sheetopia/data/repositories/scores/difficulty.dart';
import 'package:sheetopia/data/repositories/scores/musical_key.dart';
import 'package:sheetopia/data/repositories/scores/score.dart';
import 'package:sheetopia/data/repositories/scores/scores_repository.dart';
import 'package:sheetopia/data/repositories/setlists/setlist.dart';
import 'package:sheetopia/data/services/database/database.dart';
import 'package:sheetopia/utils/fractional_index.dart';

class SetlistsRepository {
  final Database _db;
  final ScoresRepository _scoresRepo;

  final BehaviorSubject<({Set<String> changed, bool needsUpload})>
  _updatedSetlistIds = BehaviorSubject();

  Stream<Set<String>> get updatedSetlistIds =>
      _updatedSetlistIds.stream.map((event) => event.changed);

  Stream<Set<String>> get locallyUpdatedSetlistIds => _updatedSetlistIds.stream
      .where((event) => event.needsUpload)
      .map((event) => event.changed);

  SetlistsRepository({required this._db, required this._scoresRepo}) {
    _scoresRepo.deletedFrom.listen((parents) {
      if (parents.setlists.isEmpty) return;
      _updatedSetlistIds.add((changed: parents.setlists, needsUpload: true));
    });
  }

  Future<List<Setlist>> getSetlists({String filter = ""}) async {
    final count = _db.setlistEntriesTable.position.count();
    final query =
        _db.selectOnly(_db.setlistsTable).join([
            leftOuterJoin(
              _db.setlistEntriesTable,
              _db.setlistEntriesTable.setlist.equalsExp(_db.setlistsTable.id),
              useColumns: false,
            ),
          ])
          ..addColumns([_db.setlistsTable.id, _db.setlistsTable.name, count])
          ..groupBy([_db.setlistsTable.id])
          ..orderBy([
            OrderingTerm.asc(_db.setlistsTable.name.lower()),
            OrderingTerm.asc(_db.setlistsTable.id),
          ]);
    if (filter.isNotEmpty) {
      query.where(_db.setlistsTable.name.contains(filter));
    }
    return (await query.get())
        .map(
          (row) => Setlist(
            id: row.read(_db.setlistsTable.id)!,
            name: row.read(_db.setlistsTable.name)!,
            entryCount: row.read(count)!,
          ),
        )
        .toList();
  }

  Future<int> countSetlists() async {
    final count = _db.setlistsTable.id.count();
    final query = _db.selectOnly(_db.setlistsTable)..addColumns([count]);
    return (await query.getSingle()).read(count) ?? 0;
  }

  Future<Setlist?> getSetlist(String id) async {
    final setlist = await _db.managers.setlistsTable
        .filter((f) => f.id(id))
        .getSingleOrNull();
    if (setlist == null) return null;

    final query =
        _db.select(_db.setlistEntriesTable).join([
            innerJoin(
              _db.scoresTable,
              _db.scoresTable.id.equalsExp(_db.setlistEntriesTable.score),
            ),
          ])
          ..where(_db.setlistEntriesTable.setlist.equals(id))
          ..orderBy([
            OrderingTerm.asc(_db.setlistEntriesTable.position),
            OrderingTerm.asc(_db.setlistEntriesTable.id),
          ]);

    final rows = [
      for (final row in await query.get()) row.readTable(_db.scoresTable),
    ];
    final files = await _scoresRepo.filesOf(rows.map((score) => score.file));
    final entries = [
      for (final score in rows)
        SetlistEntry(
          scoreId: score.id,
          score: _entryScore(score, files[score.file]),
        ),
    ];

    return Setlist(
      id: setlist.id,
      name: setlist.name,
      entryCount: entries.length,
      entries: entries,
    );
  }

  // Tags, genres and instruments are left empty: the setlist views only show
  // title, composer and the thumbnail, and the play view refetches the full
  // score through ScoresRepository.getScore.
  Score _entryScore(ScoresTableData score, File? file) {
    return Score(
      id: score.id,
      title: score.title,
      composer: score.composer,
      arranger: score.arranger,
      partOf: score.partOf,
      musicalKey: MusicalKey.parse(score.musicalKey),
      source: score.source,
      sourceLink: score.sourceLink,
      difficulty: Difficulty.fromLevel(score.difficulty),
      notes: score.notes,
      genres: const [],
      instruments: const [],
      tags: const [],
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

  Future<Setlist> createSetlist({required String name}) async {
    final setlist = await _db.managers.setlistsTable.createReturning(
      (o) => o(id: _db.newId(), name: name),
    );
    _updatedSetlistIds.add((changed: {setlist.id}, needsUpload: true));
    return Setlist(id: setlist.id, name: setlist.name, entryCount: 0);
  }

  Future<void> renameSetlist(String id, String name) async {
    await _db.managers.setlistsTable
        .filter((f) => f.id(id))
        .update((o) => o(name: Value(name)));
    _updatedSetlistIds.add((changed: {id}, needsUpload: true));
  }

  Future<String?> duplicateSetlist(String id, {String? name}) async {
    final source = await _db.managers.setlistsTable
        .filter((f) => f.id(id))
        .getSingleOrNull();
    if (source == null) return null;

    final copyId = _db.newId();
    await _db.transaction(() async {
      await _db.managers.setlistsTable.create(
        (o) => o(id: copyId, name: name ?? "${source.name} (copy)"),
      );
      final query = _db.select(_db.setlistEntriesTable)
        ..where((t) => t.setlist.equals(id))
        ..orderBy([
          (t) => OrderingTerm.asc(t.position),
          (t) => OrderingTerm.asc(t.id),
        ]);
      final entries = await query.get();
      if (entries.isEmpty) return;
      await _db.managers.setlistEntriesTable.bulkCreate(
        (o) => entries.map(
          (e) => o(
            id: _db.newId(),
            setlist: copyId,
            score: e.score,
            position: e.position,
          ),
        ),
      );
    });
    _updatedSetlistIds.add((changed: {copyId}, needsUpload: true));
    return copyId;
  }

  Future<List<String>> duplicateSetlists(Iterable<String> ids) async {
    final copyIds = <String>[];
    for (final id in ids) {
      final copyId = await duplicateSetlist(id);
      if (copyId != null) copyIds.add(copyId);
    }
    return copyIds;
  }

  Future<void> deleteSetlist(String id) => deleteSetlists({id});

  Future<void> deleteSetlists(Set<String> ids) async {
    if (ids.isEmpty) return;
    await _db.transaction(() async {
      await _db.managers.setlistsTable.filter((f) => f.id.isIn(ids)).delete();
    });
    _updatedSetlistIds.add((changed: ids, needsUpload: true));
  }

  Future<void> addScores(String setlistId, List<String> scoreIds) async {
    if (scoreIds.isEmpty) return;
    await _db.transaction(() async {
      final maxPosition = _db.setlistEntriesTable.position.max();
      final query = _db.selectOnly(_db.setlistEntriesTable)
        ..addColumns([maxPosition])
        ..where(_db.setlistEntriesTable.setlist.equals(setlistId));
      final last = (await query.getSingle()).read(maxPosition);
      final positions = keysAfter(last, scoreIds.length);
      await _db.managers.setlistEntriesTable.bulkCreate(
        (o) => scoreIds.indexed.map(
          (e) => o(
            id: _db.newId(),
            setlist: setlistId,
            score: e.$2,
            position: positions[e.$1],
          ),
        ),
      );
    });
    _updatedSetlistIds.add((changed: {setlistId}, needsUpload: true));
  }

  Future<void> removeEntry(String setlistId, int index) async {
    await _db.transaction(() async {
      final entry = (await _orderedEntries(setlistId))[index];
      await _db.managers.setlistEntriesTable
          .filter((f) => f.id(entry.id))
          .delete();
    });
    _updatedSetlistIds.add((changed: {setlistId}, needsUpload: true));
  }

  Future<void> moveEntry(String setlistId, int from, int to) async {
    await _db.transaction(() async {
      final entries = await _orderedEntries(setlistId);
      entries.insert(to, entries.removeAt(from));
      final positions = keysAfter(null, entries.length);
      for (final (i, entry) in entries.indexed) {
        if (entry.position == positions[i]) continue;
        await _db.managers.setlistEntriesTable
            .filter((f) => f.id(entry.id))
            .update((o) => o(position: Value(positions[i])));
      }
    });
    _updatedSetlistIds.add((changed: {setlistId}, needsUpload: true));
  }

  Future<List<SetlistEntriesTableData>> _orderedEntries(String setlistId) {
    final query = _db.select(_db.setlistEntriesTable)
      ..where((t) => t.setlist.equals(setlistId))
      ..orderBy([
        (t) => OrderingTerm.asc(t.position),
        (t) => OrderingTerm.asc(t.id),
      ]);
    return query.get();
  }

  void remoteChangedSetlists(Set<String> setlistIds) {
    if (setlistIds.isEmpty) return;
    _updatedSetlistIds.add((changed: setlistIds, needsUpload: false));
  }
}
