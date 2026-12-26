/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';
import 'dart:ui';

import 'package:sheetopia/data/repositories/scores/difficulty.dart';
import 'package:sheetopia/data/repositories/scores/musical_key.dart';
import 'package:sheetopia/data/repositories/scores/tag.dart';
import 'package:sheetopia/data/services/database/scores_table.dart';

class Score {
  final String id;
  final String title;
  final String? composer;
  final String? arranger;
  final String? partOf;
  final MusicalKey? musicalKey;
  final String? source;
  final String? sourceLink;
  final String? notes;
  final Difficulty? difficulty;

  final List<String> genres;
  final List<String> instruments;
  final List<Tag> tags;

  final ScoreType type;

  /// `<sha256>.<extension>`
  final String fileReference;

  /// null if the file is not on this device
  final File? file;

  final int? processingVersion;
  final Color? backgroundColor;

  final bool cropExcluded;

  Score({
    required this.id,
    required this.title,
    required this.composer,
    required this.arranger,
    required this.partOf,
    required this.musicalKey,
    required this.source,
    required this.sourceLink,
    required this.notes,
    required this.difficulty,
    required this.genres,
    required this.instruments,
    required this.tags,
    required this.type,
    required this.fileReference,
    required this.file,
    required this.processingVersion,
    required this.backgroundColor,
    required this.cropExcluded,
  });

  FileType get fileType => FileType.ofReference(fileReference);

  bool get playable => file != null && fileType.isKnown;

  Score copyWith({String? title}) => Score(
    id: id,
    title: title ?? this.title,
    composer: composer,
    arranger: arranger,
    partOf: partOf,
    musicalKey: musicalKey,
    source: source,
    sourceLink: sourceLink,
    notes: notes,
    difficulty: difficulty,
    genres: genres,
    instruments: instruments,
    tags: tags,
    type: type,
    fileReference: fileReference,
    file: file,
    processingVersion: processingVersion,
    backgroundColor: backgroundColor,
    cropExcluded: cropExcluded,
  );
}
