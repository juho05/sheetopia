/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

class ScoreBookmark {
  final int page;
  final String? label;

  const ScoreBookmark({required this.page, this.label});

  @override
  bool operator ==(Object other) =>
      other is ScoreBookmark && other.page == page && other.label == label;

  @override
  int get hashCode => Object.hash(page, label);

  @override
  String toString() => "ScoreBookmark($page, $label)";
}
