/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:sheetopia/data/repositories/scores/score.dart';

class ExerciseScore {
  /// id of the entry
  final String id;
  final Score score;

  const ExerciseScore({required this.id, required this.score});

  ExerciseScore withScore(Score score) => ExerciseScore(id: id, score: score);
}
