/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

typedef Cell = ({Object? value, int time});

class StoredRow {
  const StoredRow({this.live, this.dead, this.cells = const {}});

  final int? live;
  final int? dead;
  final Map<String, Cell> cells;

  bool get exists => (live ?? 0) > (dead ?? 0);

  factory StoredRow.fromJson(Map<String, Object?> json) => StoredRow(
    live: json['live'] as int?,
    dead: json['dead'] as int?,
    cells: (json['c'] as Map<String, Object?>).map((column, cell) {
      final [value, time as int] = cell as List;
      return MapEntry(column, (value: value, time: time));
    }),
  );

  Map<String, Object?> toJson() => {
    'c': {
      for (final column in cells.keys.toList()..sort())
        column: [cells[column]!.value, cells[column]!.time],
    },
    'dead': ?dead,
    'live': ?live,
  };
}
